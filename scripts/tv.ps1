<#
Compact helper for driving Blue Box Home (:app, app.bluebox.home) on an emulator or, for diagnosis only, on the real TV.
Output is deliberately short (token-cheap).

  powershell -File scripts/tv.ps1 <command> [args] [-Device auto|emu|tv|<serial>] [-Variant debug|beta|release] [-AllowRealTv] [-WaitLease <sec>]

Package by -Variant: debug = app.bluebox.home.debug (default), beta = app.bluebox.home.beta, release = app.bluebox.home
(the GitHub release the owner installs on the TV). Activity: <pkg>/app.bluebox.home.HomeActivity.

Emulator lease (parallel sessions): every emulator command first takes a lease on its emulator for THIS worktree
(file in %LOCALAPPDATA%\BlueBox\emu-leases, renewed by each call / scenario step, expires after BLUEBOX_LEASE_TTL_MIN=30 min idle).
A live lease of another worktree -> `BUSY: ...`, exit 3, nothing is sent to the emulator. -Device auto (default) picks the
emulator from the pool BLUEBOX_EMU_POOL (default emulator-5554,emulator-5556): own lease > free running > (emu only) free stopped.
-WaitLease <sec> (or env BLUEBOX_LEASE_WAIT) waits in a queue instead of BUSY. Exit codes: 0 ok, 1 fail, 2 environment problem, 3 BUSY.

Commands:
  devices                        adb devices -l
  leases                         pool status: running/stopped, free/busy, whose lease
  acquire                        take/renew the lease, print `device: <serial>` (for other scripts)
  release [-Kill]                drop own lease(s) (-Device auto: all own); -Kill also shuts that emulator down
  emu                            start the emulator if it does not run, wait for boot (timeout 240 s)
  install-home                   EMULATOR ONLY: adb install -r app/build/outputs/apk/debug/app-debug.apk (gradlew :app:assembleDebug first)
  install-release                EMULATOR ONLY: adb install -r app/build/outputs/apk/release/app-release.apk
  start-home | stop-home         am start HomeActivity / am force-stop of the -Variant package
  home-tour                      one process: start, shots of home, focus, quick panel, access screen (the TV screensaver is fast)
  home-grant                     EMULATOR ONLY: panel -> notification access card -> system switch, shots of the dialog
  home-listings                  panel -> listings card, shots
  home-shot                      screenshot + READ_TV_LISTINGS state of the package
  keys "DOWN DOWN CENTER" [-Delay 0.5]   D-pad keys (UP DOWN LEFT RIGHT CENTER BACK HOME MENU PLAY LONGCENTER or KEYCODE_*; "DOWN*3" repeats)
  tap <x> <y> | tap-text <regex> touch tap at pixel coordinates / on the centre of the first UI node whose text matches
  swipe <x1> <y1> <x2> <y2> [ms] touch swipe (default 300 ms)
  shot <name> [-Width 960] [-Crop x,y,w,h]   screenshot, downscaled, prints the PNG path
  record <name> [sec=10]         screen video (screenrecord, max 180 s), prints the MP4 path
  focus                          focused node as text (class, id, text, bounds) via uiautomator - prefer over shot
  log [-Lines 60] [-Pattern re]  app logcat (errors/exceptions by default)
  wait <sec>                     sleep
  adb "<args>"                   passthrough to adb -s <serial> (install/uninstall/pm clear/-s are refused);
                                 on a non-emulator serial only `shell getprop ...` and `shell dumpsys ...`
  scenario <file> [-DryRun]      EMULATOR ONLY: run scripts/scenarios/*.txt; one command per line, # comments, "quoted args";
                                 a line prefixed with `always ` runs even after a failure (cleanup); ends with SCENARIO PASS|FAIL, exit 0|1.

Assertions (print PASS:/FAIL:, FAIL stops a scenario (only `always` lines still run); standalone -> exit 1):
  expect-focus <regex>           focused node text/desc/inner texts match
  expect-text <regex>            any UI node text/content-desc matches
  expect-no-text <regex>         NO UI node text/content-desc matches
  wait-for <regex> [sec=10]      poll the UI until a node text matches
  expect-alive                   the -Variant package process is running
  expect-no-crash                process alive and no FATAL EXCEPTION for it since the last start-home

Safety: default device auto (emulator pool), `emu` = emulator-5554. Any non-emulator serial (-Device tv = $env:BLUEBOX_TV) needs
-AllowRealTv and is diagnosis only: install-*, scenario, emu, home-grant and adb other than getprop|dumpsys are refused there.
Every adb call carries an explicit -s <serial>. Screenshots/videos go to -Out (default %TEMP%\bluebox-shots\<worktree folder name>).
#>
param(
    [Parameter(Position = 0)][string]$Command = 'help',
    [Parameter(Position = 1)][string]$Arg,
    [Parameter(Position = 2)][string]$Arg2,
    [Parameter(Position = 3)][string]$Arg3,
    [Parameter(ValueFromRemainingArguments)][string[]]$More,   # swipe <x1> <y1> <x2> <y2> [ms] has more than three arguments
    [string]$Device = $(if ($env:BLUEBOX_TV_DEVICE) { $env:BLUEBOX_TV_DEVICE } else { 'auto' }),
    [ValidateSet('debug', 'beta', 'release')][string]$Variant = $(if ($env:BLUEBOX_TV_VARIANT) { $env:BLUEBOX_TV_VARIANT } else { 'debug' }),
    [switch]$AllowRealTv,
    [switch]$DryRun,
    [double]$Delay = 0.5,
    [int]$Width = 960,
    [string]$Crop,
    [int]$Lines = 60,
    [string]$Pattern = '^[EF]/|FATAL|Exception',
    [string]$Out,
    [int]$WaitLease = $(if ($env:BLUEBOX_LEASE_WAIT) { [int]$env:BLUEBOX_LEASE_WAIT } else { 0 }),
    [switch]$Kill
)
$ErrorActionPreference = 'Continue'
$enc = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $enc
$OutputEncoding = $enc
try { . (Join-Path $PSScriptRoot 'env.ps1') }
catch { [Console]::Error.WriteLine($_.Exception.Message); exit 2 }

$repo = $bbRoot
# One folder per worktree: parallel sessions never read each other's fail.png ($PSScriptRoot is empty in a param default on PS 5.1).
if (-not $Out) { $Out = Join-Path (Join-Path $env:TEMP 'bluebox-shots') (Split-Path -Leaf $bbRoot) }
$appId = 'app.bluebox.home'
$suffix = switch ($Variant) { 'beta' { '.beta' } 'release' { '' } default { '.debug' } }
$pkg = "$appId$suffix"
$activity = "$pkg/$appId.HomeActivity"
$serial = switch ($Device) { 'emu' { 'emulator-5554' } 'tv' { if (-not $env:BLUEBOX_TV) { throw 'BLUEBOX_TV (host:port of the TV) is not set: put it into $HOME\.bluebox-home.ps1' }; $env:BLUEBOX_TV } default { $Device } }
$isEmulator = $serial -match '^(emulator-\d+|auto)$'   # 'auto' is resolved to a leased emulator before the command runs
$adbExe = Join-Path $env:ANDROID_HOME 'platform-tools\adb.exe'
function Get-StateFile { Join-Path $env:TEMP ("bluebox-home-start-" + ($serial -replace '[^\w\.-]', '_') + ".txt") }
$stateFile = Get-StateFile

# ---- safety ---------------------------------------------------------------------------------
# Real TV = diagnosis only (owner decision 2026-12-09): the owner installs releases himself; the agent never installs there.
$emulatorOnly = @('emu', 'scenario', 'install-home', 'install-release', 'home-grant')
if (-not $isEmulator -and $Command -notin @('devices', 'help')) {
    if (-not $AllowRealTv) {
        Write-Output "REFUSED: '$serial' is not an emulator. Real devices need -AllowRealTv (diagnosis only)."
        exit 1
    }
    if ($Command -in $emulatorOnly) { Write-Output "REFUSED: '$Command' works with emulators only (real TV: diagnosis only, no install)."; exit 1 }
    if ($Command -eq 'adb' -and (@($Arg, $Arg2, $Arg3) -join ' ').Trim() -notmatch '^shell\s+(getprop|dumpsys)(\s|$)') {
        Write-Output "REFUSED: on a non-emulator serial adb allows only 'shell getprop ...' and 'shell dumpsys ...'."; exit 1
    }
    # a network device (the TV) drops out of adb after sleep / reboot / Wi-Fi loss and adb never reconnects it itself
    if ($Command -ne 'wait' -and -not $DryRun) {
        . (Join-Path $PSScriptRoot 'adb-net.ps1')
        $netErr = Connect-NetDevice $adbExe $serial
        if ($netErr) { Write-Output "ПРОБЛЕМА ОКРУЖЕНИЯ: $netErr"; exit 2 }
    }
}

function Adb { & $adbExe -s $serial @args 2>&1 }
function AdbQuiet { $o = & $adbExe -s $serial @args 2>&1; if ($LASTEXITCODE -ne 0) { throw ($o | Out-String).Trim() } }
function AdbShell([string]$cmdline) { & $adbExe -s $serial shell $cmdline 2>&1 | ForEach-Object { "$_" } }
function ShQuote([string]$s) { "'" + ($s -replace "'", "'\''") + "'" }

class AssertFail : System.Exception { AssertFail([string]$m) : base($m) {} }
function Fail([string]$msg) { throw [AssertFail]::new($msg) }
function Pass([string]$msg) { Write-Output "PASS: $msg" }

# ---- keys / screenshot ----------------------------------------------------------------------
# One adb call per `keys` line: `input keyevent A; sleep <Delay>; input keyevent B` runs on the device (the per-key adb round
# trip is gone, the pause between keys is the same). The pause after the LAST key is lazy ($script:SettleUntil): commands that
# settle by themselves (a uiautomator dump waits for 1 s of UI idle; deeplink/restart start the activity anew) skip it, every
# other command (the next keys, a probe query, wait, shot...) first sleeps out the rest (Wait-Settle in Invoke-One).
$script:SettleUntil = [datetime]::MinValue; $script:InputSettleUntil = [datetime]::MinValue
function Wait-Settle {
    $ms = ($script:SettleUntil - (Get-Date)).TotalMilliseconds
    if ($ms -gt 0) { Start-Sleep -Milliseconds ([int]$ms); $script:Tm.keys += $ms / 1000; $script:Settled += $ms / 1000 }   # counted as keys time
    $script:SettleUntil = [datetime]::MinValue
}
function Send-Keys([string]$spec) {
    $cmds = @()
    foreach ($tok in ($spec -split '\s+' | Where-Object { $_ })) {
        $n = 1
        if ($tok -match '^(.+)\*(\d+)$') { $tok = $Matches[1]; $n = [int]$Matches[2] }
        $code = switch ($tok.ToUpper()) {
            'UP' { 'KEYCODE_DPAD_UP' } 'DOWN' { 'KEYCODE_DPAD_DOWN' } 'LEFT' { 'KEYCODE_DPAD_LEFT' }
            'RIGHT' { 'KEYCODE_DPAD_RIGHT' } 'CENTER' { 'KEYCODE_DPAD_CENTER' } 'OK' { 'KEYCODE_DPAD_CENTER' }
            'BACK' { 'KEYCODE_BACK' } 'HOME' { 'KEYCODE_HOME' } 'MENU' { 'KEYCODE_MENU' }
            'PLAY' { 'KEYCODE_MEDIA_PLAY_PAUSE' } default { if ($tok -like 'KEYCODE_*') { $tok } else { "KEYCODE_$($tok.ToUpper())" } }
        }
        if ($code -notmatch '^KEYCODE_\w+$') { throw "keys: bad key '$tok'" }
        for ($i = 0; $i -lt $n; $i++) {
            $cmds += $(if ($tok.ToUpper() -in @('LONGCENTER', 'LONGOK')) { 'input keyevent --longpress KEYCODE_DPAD_CENTER' } else { "input keyevent $code" })
        }
    }
    if (-not $cmds.Count) { return }
    Wait-Settle
    $pause = '; sleep ' + $Delay.ToString([Globalization.CultureInfo]::InvariantCulture) + '; '
    # `&&`-free on purpose: a key the app ignores is not an error; adb's exit code is the last `input`'s
    AdbQuiet shell ($cmds -join $pause)
    $script:SettleUntil = (Get-Date).AddMilliseconds($Delay * 1000)
}

function Send-Tap([int]$x, [int]$y) { AdbQuiet shell input tap $x $y }

# Centre of the first node whose text / content-desc matches the regex (smallest node wins: the label, not its container).
function Find-NodeCenter([string]$re) {
    $best = $null; $bestArea = [long]::MaxValue
    foreach ($n in (Get-UiDoc).SelectNodes('//node')) {
        if ((("$($n.text)" -notmatch $re) -and (("$($n.'content-desc')") -notmatch $re)) -or (-not "$($n.text)$($n.'content-desc')")) { continue }
        if ($n.bounds -notmatch '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') { continue }
        $x1 = [int]$Matches[1]; $y1 = [int]$Matches[2]; $x2 = [int]$Matches[3]; $y2 = [int]$Matches[4]
        $area = [long]($x2 - $x1) * ($y2 - $y1)
        if ($area -gt 0 -and $area -lt $bestArea) { $bestArea = $area; $best = @([int](($x1 + $x2) / 2), [int](($y1 + $y2) / 2)) }
    }
    $best
}

function Take-Shot([string]$name) {
    if (-not $name) { $name = 'shot' }
    New-Item -ItemType Directory -Force $Out | Out-Null
    $raw = Join-Path $Out "$name.raw.png"; $dst = Join-Path $Out "$name.png"
    AdbQuiet shell screencap -p /sdcard/bluebox_shot.png
    AdbQuiet pull /sdcard/bluebox_shot.png $raw
    Add-Type -AssemblyName System.Drawing
    $img = [System.Drawing.Image]::FromFile($raw)
    try {
        $src = New-Object System.Drawing.Rectangle 0, 0, $img.Width, $img.Height
        if ($Crop) { $c = $Crop -split ',' | ForEach-Object { [int]$_ }; $src = New-Object System.Drawing.Rectangle $c[0], $c[1], $c[2], $c[3] }
        $w = [Math]::Min($Width, $src.Width); $h = [int]($src.Height * $w / $src.Width)
        $bmp = New-Object System.Drawing.Bitmap $w, $h
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = 'HighQualityBicubic'
        $g.DrawImage($img, (New-Object System.Drawing.Rectangle 0, 0, $w, $h), $src, 'Pixel')
        $g.Dispose(); $bmp.Save($dst, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    } finally { $img.Dispose() }
    Remove-Item $raw
    "shot: $dst"
}

# ---- UI dump --------------------------------------------------------------------------------
# Scenario timing (printed as TIMING: and stored in the receipt): where the seconds go.
$script:Tm = @{ dump = 0.0; dumps = 0; hits = 0; query = 0.0; queries = 0; fileQueries = 0; fileQuery = 0.0; tree = 0.0; trees = 0; treeMiss = 0; rescue = 0; wait = 0.0; start = 0.0; keys = 0.0; other = 0.0 }

# Dump cache (scenario only): consecutive expect-text / expect-no-text / expect-focus / tap-text without a key press, tap, deeplink,
# wait or restart in between read ONE dump (a uiautomator dump costs ~2 s). Any command that can change the screen drops the cache;
# wait-for never reads it (it polls); a cached dump older than 3 s is not used. BLUEBOX_NO_DUMP_CACHE=1 turns it off.
$script:UiCache = $null; $script:UiCacheAt = [datetime]::MinValue; $script:UiCacheOn = $false

function Get-UiDoc([switch]$Fresh) {
    if (-not $Fresh -and $script:UiCacheOn -and $script:UiCache -and ((Get-Date) - $script:UiCacheAt).TotalSeconds -lt 3) { $script:Tm.hits++; return $script:UiCache }
    $script:UiCache = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $xml = Join-Path $env:TEMP ('bluebox_ui-' + ($serial -replace '[^\w\.-]', '_') + '-' + (Split-Path -Leaf $bbRoot) + '.xml')   # not shared between sessions/worktrees
        for ($try = 0; $try -lt 3; $try++) {
            # toybox `timeout`: a dump stuck on a busy screen (player) is killed after 15 s (exit 124) and retried, not waited for.
            # Dump and read in ONE adb call (exec-out: raw bytes, no pull round trip); the XML is a single line.
            $o = (& $adbExe -s $serial exec-out 'timeout 15 uiautomator dump /sdcard/bluebox_ui.xml >/dev/null 2>&1 && cat /sdcard/bluebox_ui.xml' 2>&1 | ForEach-Object { "$_" }) -join "`n"
            $at = $o.IndexOf('<?xml')
            if ($LASTEXITCODE -eq 0 -and $at -ge 0 -and $o.TrimEnd().EndsWith('</hierarchy>')) {
                $o = $o.Substring($at)
                [System.IO.File]::WriteAllText($xml, $o, (New-Object System.Text.UTF8Encoding($false)))   # last dump kept for debugging, as before
                [xml]$doc = $o
                $script:UiCache = $doc; $script:UiCacheAt = Get-Date
                return $doc
            }
            Start-Sleep -Milliseconds 300   # only after a failed dump (no sleep on the normal path)
        }
        throw "uiautomator dump failed: $($o.Trim())"
    } finally { $script:Tm.dump += $sw.Elapsed.TotalSeconds; $script:Tm.dumps++ }
}

function Get-FocusInfo($doc) {
    $res = @()
    foreach ($n in $doc.SelectNodes("//node[@focused='true']")) {
        $inner = @($n.SelectNodes('.//node') | ForEach-Object { $_.text; $_.'content-desc' } | Where-Object { $_ } | Select-Object -First 6) -join ' | '
        $res += [pscustomobject]@{
            Class = ($n.class -replace '^.*\.', ''); Id = ($n.'resource-id' -replace '^.*:id/', '')
            Text = $n.text; Desc = $n.'content-desc'; Bounds = $n.bounds; Inner = $inner
        }
    }
    , $res
}

function Get-AllTexts($doc) {
    @($doc.SelectNodes('//node') | ForEach-Object { $_.text; $_.'content-desc' } | Where-Object { $_ })
}

function Show-Focus {
    $f = Get-FocusInfo (Get-UiDoc)
    if (-not $f.Count) { 'focus: nothing focused'; return }
    foreach ($i in $f) { "focus: $($i.Class) id=$($i.Id) text='$($i.Text)' desc='$($i.Desc)' bounds=$($i.Bounds) inner='$($i.Inner)'" }
}

function Show-Log {
    $appPid = (& $adbExe -s $serial shell pidof $pkg 2>$null)
    $a = @('logcat', '-d', '-v', 'brief')
    if ($appPid) { $a += "--pid=$($appPid.Trim())" }
    & $adbExe -s $serial @a 2>$null | Select-String -Pattern $Pattern | Select-Object -Last $Lines | ForEach-Object { $_.Line }
}

# ---- lifecycle ------------------------------------------------------------------------------
function Device-Now { ((AdbShell "date +'%m-%d %H:%M:%S.000'") | Out-String).Trim() }

function Mark-Start { Device-Now | Set-Content -Path $stateFile -Encoding ASCII }

# Emulator animations off for the duration of a scenario / batch (uiautomator waits for idle, focus moves settle at once), then the
# previous values come back. perf-check does NOT use this: performance is measured with animations. BLUEBOX_KEEP_ANIM=1 = leave as is.
$animKeys = @('window_animation_scale', 'transition_animation_scale', 'animator_duration_scale')
$script:AnimSaved = $null
function Disable-Anim {
    if ($script:AnimSaved -or $env:BLUEBOX_KEEP_ANIM -or -not $isEmulator -or $DryRun) { return }
    $cur = @(AdbShell (($animKeys | ForEach-Object { "settings get global $_" }) -join '; ') | ForEach-Object { "$_".Trim() })
    if ($cur.Count -lt $animKeys.Count) { return }   # unreadable: change nothing
    $script:AnimSaved = @{}; for ($i = 0; $i -lt $animKeys.Count; $i++) { $script:AnimSaved[$animKeys[$i]] = $cur[$i] }
    AdbShell (($animKeys | ForEach-Object { "settings put global $_ 0" }) -join '; ') | Out-Null
}
function Restore-Anim {
    if (-not $script:AnimSaved) { return }
    $cmds = foreach ($k in $animKeys) {
        $v = "$($script:AnimSaved[$k])"
        if (-not $v -or $v -eq 'null') { "settings delete global $k" } elseif ($v -match '^[\d.]+$') { "settings put global $k $v" } else { "settings put global $k 1.0" }
    }
    AdbShell ($cmds -join '; ') | Out-Null
    $script:AnimSaved = $null
}

function Wait-Boot([int]$timeoutSec = 240) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    & $adbExe -s $serial wait-for-device 2>&1 | Out-Null
    while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
        $b = (& $adbExe -s $serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
        if ($b -eq '1') { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}

# Own AVD for a second emulator, created next to the repo (never inside D:\Ani). Returns the AVD home dir.
function Ensure-SecondAvd([string]$name) {
    $root = $repo -replace '[\\/]\.claude[\\/]worktrees[\\/].*$', ''   # main checkout even when run from a worktree
    $home2 = if ($env:BLUEBOX_EMU2_AVD_HOME) { $env:BLUEBOX_EMU2_AVD_HOME } else { Join-Path (Split-Path $root -Parent) 'BlueBox-avd' }
    $dir = Join-Path $home2 "$name.avd"
    if (-not (Test-Path (Join-Path $dir 'config.ini'))) {
        New-Item -ItemType Directory -Force $dir | Out-Null
        @('avd.ini.encoding=UTF-8', "path=$dir", 'target=android-36') | Set-Content (Join-Path $home2 "$name.ini") -Encoding ASCII
        @('PlayStore.enabled=no', 'abi.type=x86', 'hw.cpu.arch=x86', 'hw.cpu.ncore=4', 'hw.device.manufacturer=Google', 'hw.device.name=tv_1080p',
          'hw.dPad=yes', 'hw.screen=multi-touch', 'hw.keyboard=no', 'hw.mainKeys=yes', 'hw.gpu.enabled=no', 'hw.gpu.mode=auto',
          'hw.lcd.density=320', 'hw.lcd.depth=16', 'hw.lcd.height=1080', 'hw.lcd.width=1920', 'hw.lcd.vsync=60', 'hw.ramSize=2048',
          'hw.sdCard=no', 'disk.dataPartition.size=6G', 'image.sysdir.1=system-images\android-36\android-tv\x86\',
          'tag.display=Android TV', 'tag.displaynames=Android TV', 'tag.id=android-tv', 'tag.ids=android-tv', 'target=android-36',
          'vm.heapSize=128M', 'showDeviceFrame=no') | Set-Content (Join-Path $dir 'config.ini') -Encoding ASCII
    }
    $home2
}

function Ensure-Emulator {
    $devs = (& $adbExe devices | Out-String)
    if ($devs -match "$serial\s+device") { return "emulator already running: $serial" }
    if ($serial -eq 'emulator-5554') {
        # Ani_TV_API_36 is not -read-only and cannot run twice; a running Bb_TV_2 (5556, 5558) does not block it
        foreach ($s in @([regex]::Matches($devs, '(emulator-\d+)\s+device') | ForEach-Object { $_.Groups[1].Value })) {
            $avd = ((& $adbExe -s $s emu avd name 2>$null | Select-Object -First 1) | Out-String).Trim()
            if ($avd -eq 'Ani_TV_API_36') { throw "AVD Ani_TV_API_36 already runs as $s, not $serial (use -Device $s)" }
        }
    }
    $emuExe = Join-Path $env:ANDROID_HOME 'emulator\emulator.exe'
    if (-not (Test-Path $emuExe)) { throw 'ПРОБЛЕМА ОКРУЖЕНИЯ: emulator.exe не найден в SDK' }
    # stale crash reports make the emulator wait on a hidden "send report?" dialog and never boot
    Remove-Item (Join-Path $env:TEMP 'AndroidEmulator\emu-crash-*') -Recurse -Force -ErrorAction SilentlyContinue
    $avdName = 'Ani_TV_API_36'; $avdHomeOld = $env:ANDROID_AVD_HOME
    $emuArgs = @('-no-snapshot-save', '-no-boot-anim', '-no-audio')
    if ($serial -eq 'emulator-5554') { $emuArgs += @('-port', '5554') }
    if ($serial -match '^emulator-(\d+)$' -and [int]$Matches[1] -ne 5554) {
        # Second instance (-Device emulator-5556): one AVD cannot run twice unless BOTH use -read-only, and the D:\Ani fork
        # is read-only for us -> own AVD (same system image, our AVD home), data in a temp copy (-read-only), clean each boot.
        $avdName = 'Bb_TV_2'; $env:ANDROID_AVD_HOME = Ensure-SecondAvd $avdName
        $emuArgs += @('-port', $Matches[1], '-read-only')
    }
    $emuArgs = @('-avd', $avdName) + $emuArgs
    if ($env:BLUEBOX_EMU_PROXY) {
        $px = $env:BLUEBOX_EMU_PROXY.Trim(); if ($px -notmatch '^https?://') { $px = "http://$px" }
        $emuArgs += @('-http-proxy', $px)
    }
    Start-Process $emuExe -ArgumentList $emuArgs -WindowStyle Minimized
    $env:ANDROID_AVD_HOME = $avdHomeOld
    if (-not (Wait-Boot 240)) { throw 'ПРОБЛЕМА ОКРУЖЕНИЯ: эмулятор не загрузился за 240 с' }
    'emulator booted'
}

# ---- assertions -----------------------------------------------------------------------------
function Assert-Alive {
    $p = (& $adbExe -s $serial shell pidof $pkg 2>$null | Out-String).Trim()
    if (-not $p) { Fail "process $pkg is not running" }
    Pass "process alive ($pkg pid $p)"
}

function Assert-NoCrash {
    $p = (& $adbExe -s $serial shell pidof $pkg 2>$null | Out-String).Trim()
    if (-not $p) { Fail "process $pkg is not running (crashed or never started)" }
    $since = if (Test-Path $stateFile) { (Get-Content $stateFile -Raw).Trim() } else { '01-01 00:00:00.000' }
    $log = (& $adbExe -s $serial shell "logcat -d -v threadtime -T '$since'" 2>&1 | Out-String)
    $m = [regex]::Match($log, "FATAL EXCEPTION[^\r\n]*[\r\n]+[^\r\n]*Process: $([regex]::Escape($pkg))[^\r\n]*[\r\n]+[^\r\n]*[\r\n]+[^\r\n]*")
    if ($m.Success) { Fail ("FATAL EXCEPTION in ${pkg}: " + (($m.Value -split '[\r\n]+' | Select-Object -Last 2) -join ' / ')) }
    Pass "no FATAL EXCEPTION for $pkg since $since"
}


function Find-Text($doc, [string]$re) { Get-AllTexts $doc | Where-Object { $_ -match $re } | Select-Object -First 1 }

function Assert-Focus([string]$re) {
    $f = Get-FocusInfo (Get-UiDoc)
    if (-not $f.Count) { Fail "expect-focus /$re/: nothing is focused" }
    foreach ($i in $f) {
        $hay = "$($i.Text) | $($i.Desc) | $($i.Inner)"
        if ($hay -match $re) { Pass "focus /$re/ -> $($i.Class) '$($i.Text)$($i.Desc)'"; return }
    }
    Fail ("expect-focus /$re/: focused = " + (($f | ForEach-Object { "$($_.Class) '$($_.Text)' '$($_.Desc)' inner='$($_.Inner)'" }) -join '; '))
}

function Assert-Text([string]$re) {
    $hit = Find-Text (Get-UiDoc) $re
    if (-not $hit) { Fail "expect-text /$re/: not found in UI" }
    Pass "text /$re/ -> '$hit'"
}

function Assert-NoText([string]$re) {
    $hit = Find-Text (Get-UiDoc) $re
    if ($hit) { Fail "expect-no-text /$re/: found '$hit' in UI" }
    Pass "no text /$re/ in UI"
}

function Wait-For([string]$re, [double]$sec) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do {
        $hit = $null
        try { $hit = Find-Text (Get-UiDoc -Fresh) $re } catch { $hit = $null }
        if ($hit) { Pass ("wait-for /$re/ -> '$hit' ({0:N1}s)" -f $sw.Elapsed.TotalSeconds); return }
        Test-AppHealth "wait-for /$re/"
        Start-Sleep -Milliseconds 250
    } while ($sw.Elapsed.TotalSeconds -lt $sec)
    Fail "wait-for /$re/: not seen within ${sec}s"
}

# Fail-fast health check inside the polls (wait-for, expect-query/wait-ui, expect-playing): at most every 3 s, one adb call.
# Process gone -> CRASH at once; an ANR / crash dialog -> CRASH; another package's window in front at two checks in a row
# (the launcher after a lost BACK, a system dialog) -> FAIL. Instead of burning the whole timeout.
$script:HealthAt = [datetime]::MinValue; $script:ForeignSeen = 0
function Test-AppHealth([string]$what) {
    if (((Get-Date) - $script:HealthAt).TotalSeconds -lt 3) { return }
    $script:HealthAt = Get-Date
    $o = @(AdbShell "pidof $pkg; dumpsys window | grep -m1 mCurrentFocus" | ForEach-Object { ($_ -replace "`r", '').Trim() } | Where-Object { $_ })
    if (-not ($o | Where-Object { $_ -match '^\d+(\s+\d+)*$' })) { Fail "$what - process $pkg is not running (died while waiting)" }
    $focus = "$($o | Where-Object { $_ -match 'mCurrentFocus' } | Select-Object -First 1)"
    if ($focus -match 'Application Not Responding|Application Error|isn.t responding') {
        if ($focus -match [regex]::Escape($pkg) -or $focus -notmatch 'systemui') { Fail "$what - $pkg is not responding (ANR) or a crash dialog is up: $focus" }
    }
    if ($focus -match '\{\S+ \S+ ([\w.]+)/' -and $Matches[1] -ne $pkg) {
        if ((++$script:ForeignSeen) -ge 2) { Fail "$what - another app's window is in front ($($Matches[1])): $focus" }
    } else { $script:ForeignSeen = 0 }
}

# ---- emulator lease -------------------------------------------------------------------------
# One session = one worktree = one lease owner. Shared by all worktrees of the machine (not $env:TEMP: sessions may override it).
$leaseDir = if ($env:BLUEBOX_LEASE_DIR) { $env:BLUEBOX_LEASE_DIR } else { Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'BlueBox\emu-leases' }
$leaseTtlMin = if ($env:BLUEBOX_LEASE_TTL_MIN) { [double]$env:BLUEBOX_LEASE_TTL_MIN } else { 30 }
$emuPool = @(if ($env:BLUEBOX_EMU_POOL) { $env:BLUEBOX_EMU_POOL -split '[,;\s]+' | Where-Object { $_ -match '^emulator-\d+$' } } else { 'emulator-5554', 'emulator-5556' })
$leaseOwner = [IO.Path]::GetFullPath($(if ($env:BLUEBOX_LEASE_OWNER) { $env:BLUEBOX_LEASE_OWNER } else { $bbRoot })).TrimEnd('\')   # override: tests only

function With-LeaseLock([scriptblock]$body) {
    $m = New-Object System.Threading.Mutex($false, 'Local\BlueBoxEmuLease')
    $held = $false
    try {
        try { $held = $m.WaitOne(15000) } catch [System.Threading.AbandonedMutexException] { $held = $true }
        & $body
    } finally { if ($held) { $m.ReleaseMutex() }; $m.Dispose() }
}

function Get-RunningEmulators { @((& $adbExe devices 2>$null) | ForEach-Object { if ("$_" -match '^(emulator-\d+)\s+device\b') { $Matches[1] } }) }

function Read-Lease([string]$s) {
    $f = Join-Path $leaseDir "$s.json"
    if (-not (Test-Path $f)) { return $null }
    try { $l = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
    $age = ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$l.renewedUnix) / 60
    $l | Add-Member -NotePropertyName ageMin -NotePropertyValue ([math]::Round($age, 1)) -Force
    $l | Add-Member -NotePropertyName live -NotePropertyValue ($age -lt $leaseTtlMin) -Force
    $l | Add-Member -NotePropertyName mine -NotePropertyValue ($l.owner -eq $leaseOwner) -Force
    $l
}

function Write-Lease([string]$s, [string]$cmd, $prev) {
    New-Item -ItemType Directory -Force $leaseDir | Out-Null
    $now = [DateTimeOffset]::UtcNow
    $acq = if ($prev -and $prev.live -and $prev.mine) { $prev.acquired } else { $now.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss') }
    $json = [ordered]@{
        serial = $s; owner = $leaseOwner; worktree = (Split-Path -Leaf $leaseOwner); command = $cmd
        acquired = $acq; renewed = $now.LocalDateTime.ToString('yyyy-MM-dd HH:mm:ss'); renewedUnix = $now.ToUnixTimeSeconds()
    } | ConvertTo-Json
    [IO.File]::WriteAllText((Join-Path $leaseDir "$s.json"), $json, $enc)
}

function Describe-Lease($l) { "$($l.worktree) ($($l.command), $($l.ageMin) мин назад; свободен не позже чем через $([math]::Ceiling($leaseTtlMin - $l.ageMin)) мин)" }

# Takes or renews a lease. $want = 'auto' or a serial. Returns @{Serial; New} or @{Serial=$null; Busy; Stopped}.
function Try-Lease([string]$want, [string]$cmd, [bool]$allowStopped) {
    With-LeaseLock {
        $cands = if ($want -eq 'auto') { $emuPool } else { @($want) }
        $leases = @{}; foreach ($c in $cands) { $leases[$c] = Read-Lease $c }
        $free = { param($c) -not ($leases[$c] -and $leases[$c].live -and -not $leases[$c].mine) }
        $pick = $null; $running = @()
        if ($want -eq 'auto') {
            $running = Get-RunningEmulators
            $pick = $cands | Where-Object { $leases[$_] -and $leases[$_].live -and $leases[$_].mine -and ($allowStopped -or $running -contains $_) } | Select-Object -First 1
            if (-not $pick) { $pick = $cands | Where-Object { $running -contains $_ -and (& $free $_) } | Select-Object -First 1 }
            if (-not $pick -and $allowStopped) { $pick = $cands | Where-Object { (& $free $_) } | Select-Object -First 1 }
        } elseif (& $free $want) { $pick = $want }
        if ($pick) {
            $prev = $leases[$pick]
            Write-Lease $pick $cmd $prev
            return [pscustomobject]@{ Serial = $pick; New = -not ($prev -and $prev.live -and $prev.mine) }
        }
        [pscustomobject]@{
            Serial = $null
            Busy = @($cands | Where-Object { -not (& $free $_) } | ForEach-Object { "$_ — $(Describe-Lease $leases[$_])" })
            Stopped = @($cands | Where-Object { (& $free $_) -and $running -notcontains $_ })
        }
    }
}

function Acquire-Lease([string]$want, [string]$cmd) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $said = $false
    while ($true) {
        $r = Try-Lease $want $cmd ($cmd -eq 'emu' -or $cmd -like 'scenario*')
        if ($r.Serial) {
            if ($r.New) { Write-Host "lease: $($r.Serial) -> $(Split-Path -Leaf $leaseOwner) (новая аренда: приложение там может быть чужой сборки — сделай install)" }
            return $r.Serial
        }
        if (-not $r.Busy.Count) { throw "ПРОБЛЕМА ОКРУЖЕНИЯ: ни один эмулятор пула ($($emuPool -join ', ')) не запущен — сначала tv.ps1 emu" }
        $msg = 'занят: ' + ($r.Busy -join '; ')
        if ($r.Stopped.Count) { $msg += "; свободен, но не запущен: $($r.Stopped -join ', ') (tv.ps1 emu поднимет его)" }
        if ($sw.Elapsed.TotalSeconds -ge $WaitLease) {
            throw "BUSY: $msg. Чужой эмулятор не трогать: подожди (-WaitLease 1800), возьми свободный (-Device auto) или займись тем, что не требует эмулятора."
        }
        if (-not $said) { Write-Host "WAIT: $msg; жду до $WaitLease с"; $said = $true }
        Start-Sleep -Seconds 15
    }
}

function Release-Lease {
    $targets = if ($Device -eq 'auto') { $emuPool } else { @($serial) }
    $done = @(With-LeaseLock {
        foreach ($s in $targets) {
            $l = Read-Lease $s
            if (-not $l -or -not $l.mine) { continue }
            if ($Kill) { & $adbExe -s $s emu kill 2>&1 | Out-Null; "killed: $s" }
            Remove-Item (Join-Path $leaseDir "$s.json") -Force
            "released: $s"
        }
    })
    if ($done.Count) { $done } else { 'release: своей аренды нет' }
}

function Show-Leases {
    $running = Get-RunningEmulators
    foreach ($s in @(@($emuPool) + $running | Select-Object -Unique)) {
        $l = Read-Lease $s
        $st = if ($running -contains $s) { 'running' } else { 'stopped' }
        $who = if ($l -and $l.live) { 'busy: ' + (Describe-Lease $l) + $(if ($l.mine) { ' [моя]' } else { '' }) } else { 'free' }
        "$s  $st  $who"
    }
}

# ---- dispatcher -----------------------------------------------------------------------------
function Install-Apk([string]$rel, [string]$task) {
    if (-not $isEmulator) { Write-Output 'REFUSED: install works with emulators only.'; throw 'refused' }
    $apk = Join-Path $repo $rel
    if (-not (Test-Path $apk)) { throw "no APK: build it first (gradlew $task): $apk" }
    AdbQuiet install -r $apk; "installed: $apk -> $serial"
}

function Start-Home { Mark-Start; AdbQuiet shell am start -n $activity }

function Record-Screen([string]$name, $sec) {
    if (-not $name) { $name = 'rec' }
    $s = if ($sec) { [int]$sec } else { 10 }
    if ($s -lt 1 -or $s -gt 180) { throw 'record <name> [sec 1..180]' }
    New-Item -ItemType Directory -Force $Out | Out-Null
    $dst = Join-Path $Out "$name.mp4"
    AdbQuiet shell screenrecord --time-limit $s /sdcard/bluebox_rec.mp4
    AdbQuiet pull /sdcard/bluebox_rec.mp4 $dst
    AdbShell 'rm -f /sdcard/bluebox_rec.mp4' | Out-Null
    "record: $dst (${s}s)"
}

function Invoke-One([string]$cmd, [string[]]$t) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $d0 = $script:Tm.dump; $script:Settled = 0.0
    # read-only on the screen: expect-*, focus, shot, log keep the dump cache; tap-text reads it and then drops it
    if ($cmd -notin @('expect-focus', 'expect-text', 'expect-no-text', 'focus', 'tap-text', 'wait-for', 'expect-alive', 'expect-no-crash', 'shot', 'log')) {
        $script:UiCache = $null
    }
    # the lazy pause after the last key (Send-Keys): only reads that settle by themselves (a dump waits for idle UI) skip it
    if ($cmd -notin @('keys', 'expect-focus', 'expect-text', 'expect-no-text', 'wait-for', 'tap-text', 'focus')) { Wait-Settle }
    elseif ($cmd -ne 'keys') { $script:SettleUntil = [datetime]::MinValue }
    try { Invoke-OneCore $cmd $t }
    finally {
        if ($cmd -eq 'tap-text') { $script:UiCache = $null }
        $el = $sw.Elapsed.TotalSeconds - $script:Settled; $dd = $script:Tm.dump - $d0
        switch ($cmd) {
            'wait' { $script:Tm.wait += $el }
            'wait-for' { $script:Tm.wait += ($el - $dd) }
            'keys' { $script:Tm.keys += $el }
            default { $script:Tm.other += ($el - $dd) }
        }
    }
}

function Invoke-OneCore([string]$cmd, [string[]]$t) {
    $a0 = if ($t.Count -gt 0) { $t[0] } else { $null }
    $a1 = if ($t.Count -gt 1) { $t[1] } else { $null }
    $joined = $t -join ' '
    switch ($cmd) {
        'devices' { & $adbExe devices -l }
        'leases' { Show-Leases }
        'acquire' { "device: $serial" }
        'release' { Release-Lease }
        'emu' { Ensure-Emulator }
        'install-home' { Install-Apk 'app\build\outputs\apk\debug\app-debug.apk' ':app:assembleDebug' }
        'install-release' { Install-Apk 'app\build\outputs\apk\release\app-release.apk' ':app:assembleRelease' }
        'start-home' { Start-Home; "home started: $pkg" }
        'stop-home' { AdbQuiet shell am force-stop $pkg; "home stopped: $pkg" }
        # one process for a fast tour (the TV's screensaver starts within a minute: separate tv.ps1 launches are too slow)
        'home-tour' {
            Send-Keys 'BACK'; Start-Home; Start-Sleep -Seconds 3
            Take-Shot 'ht-home'; AdbShell 'dumpsys activity activities | grep -m1 mResumedActivity'
            Send-Keys 'UP RIGHT*2'; Take-Shot 'ht-focus'
            Send-Keys 'CENTER'; Start-Sleep -Seconds 2; Take-Shot 'ht-panel'
            Send-Keys 'DOWN*4'; Take-Shot 'ht-panel-access'
            Send-Keys 'CENTER'; Start-Sleep -Seconds 3; Take-Shot 'ht-access'
            AdbShell 'dumpsys activity activities | grep -m1 mResumedActivity'
        }
        # opens the panel, the notification-access card and the system screen, flips the switch, shoots the dialog (emulator only)
        'home-grant' {
            Send-Keys 'BACK'; Start-Home; Start-Sleep -Seconds 3
            Send-Keys 'UP RIGHT*2'; Send-Keys 'CENTER'; Start-Sleep -Seconds 2
            Send-Keys 'DOWN*4'; Send-Keys 'CENTER'; Start-Sleep -Seconds 3
            Take-Shot 'hg-1'; Send-Keys 'CENTER'; Start-Sleep -Seconds 2; Take-Shot 'hg-2'
            AdbShell 'dumpsys activity activities | grep -m1 mResumedActivity'
        }
        'home-listings' {
            Send-Keys 'BACK'; Start-Home; Start-Sleep -Seconds 3
            Send-Keys 'UP RIGHT*2'; Send-Keys 'CENTER'; Start-Sleep -Seconds 2
            Send-Keys 'CENTER'; Start-Sleep -Seconds 2
            Send-Keys 'DOWN*2'; Send-Keys 'RIGHT*2'; Start-Sleep -Seconds 1; Take-Shot 'hl-1'
            Send-Keys 'CENTER'; Start-Sleep -Seconds 2; Take-Shot 'hl-2'
            AdbShell 'dumpsys activity activities | grep -m1 mResumedActivity'
        }
        'home-shot' { Take-Shot 'hs'; AdbShell "dumpsys package $pkg | grep READ_TV_LISTINGS" }
        'keys' { Send-Keys $joined; "keys: $joined" }
        'tap' {
            if ($t.Count -lt 2) { throw 'tap <x> <y>' }
            Send-Tap ([int]$a0) ([int]$a1); "tap: $a0,$a1"
        }
        'tap-text' {
            if (-not $a0) { throw 'tap-text <regex>' }
            $c = Find-NodeCenter $a0
            if (-not $c) { Fail "tap-text /$a0/: no node with matching text" }
            Send-Tap $c[0] $c[1]; Pass "tap-text /$a0/ -> $($c[0]),$($c[1])"
        }
        'swipe' {
            if ($t.Count -lt 4) { throw 'swipe <x1> <y1> <x2> <y2> [ms]' }
            $ms = if ($t.Count -gt 4) { [int]$t[4] } else { 300 }
            AdbQuiet shell input swipe $t[0] $t[1] $t[2] $t[3] $ms; "swipe: $($t[0..3] -join ',') ${ms}ms"
        }
        'wait' { Start-Sleep -Milliseconds ([int]([double]$a0 * 1000)) }
        'shot' { Take-Shot $a0 }
        'record' { Record-Screen $a0 $a1 }
        'focus' { Show-Focus }
        'log' { Show-Log }
        'adb' {
            if (-not $joined) { throw 'adb "<args>"' }
            if (-not $isEmulator -and $joined -notmatch '^shell\s+(getprop|dumpsys)(\s|$)') { Write-Output 'REFUSED: on a non-emulator serial only shell getprop/dumpsys are allowed.'; throw 'refused' }
            if ($joined -match '(^|\s)(-s|install\S*|uninstall|pm\s+clear|pm\s+uninstall)(\s|$)') { Write-Output 'REFUSED: install/uninstall/pm clear/-s are not allowed here.'; throw 'refused' }
            $out = if ($joined -match '^shell\s+(.*)$') { & $adbExe -s $serial shell $Matches[1] 2>&1 } else { & $adbExe -s $serial @($joined -split '\s+') 2>&1 }
            $out | Select-Object -First 80 | ForEach-Object { "$_" }
        }
        'expect-focus' { Assert-Focus $a0 }
        'expect-text' { Assert-Text $a0 }
        'expect-no-text' { Assert-NoText $a0 }
        'wait-for' { Wait-For $a0 $(if ($a1) { [double]$a1 } else { 10 }) }
        'expect-alive' { Assert-Alive }
        'expect-no-crash' { Assert-NoCrash }
        default {
            $hdr = @(); foreach ($l in (Get-Content $PSCommandPath -Encoding UTF8 | Select-Object -Skip 1)) { if ($l -eq '#>') { break }; $hdr += $l }
            $hdr -join "`n" | Write-Output
        }
    }
}

function Split-Line([string]$line) {
    $tok = @()
    foreach ($m in [regex]::Matches($line, '"([^"]*)"|(\S+)')) {
        $tok += $(if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value })
    }
    , $tok
}

# command -> minimum number of arguments (for -DryRun validation)
$knownCommands = @{
    'devices' = 0; 'emu' = 0; 'install-home' = 0; 'install-release' = 0; 'start-home' = 0; 'stop-home' = 0
    'home-tour' = 0; 'home-grant' = 0; 'home-listings' = 0; 'home-shot' = 0
    'keys' = 1; 'tap' = 2; 'tap-text' = 1; 'swipe' = 4; 'wait' = 1; 'shot' = 0; 'record' = 0; 'focus' = 0; 'log' = 0; 'adb' = 1
    'expect-focus' = 1; 'expect-text' = 1; 'expect-no-text' = 1; 'wait-for' = 1; 'expect-alive' = 0; 'expect-no-crash' = 0
}

# Every command that talks to an emulator holds its lease first (auto -> a concrete serial). BUSY = exit 3, nothing sent.
$cmdLower = $Command.ToLower()
if ($cmdLower -eq 'lease') { $cmdLower = 'leases' }
$needsLease = $isEmulator -and -not $DryRun -and $cmdLower -notin @('devices', 'leases', 'release') -and
    ($knownCommands.ContainsKey($cmdLower) -or $cmdLower -in @('scenario', 'acquire'))
if ($needsLease) {
    $leaseCmd = if ($cmdLower -eq 'scenario') { "scenario $([IO.Path]::GetFileNameWithoutExtension("$Arg"))" } else { $cmdLower }
    try { $serial = Acquire-Lease $(if ($Device -eq 'auto') { 'auto' } else { $serial }) $leaseCmd }
    catch {
        $m = $_.Exception.Message; Write-Output $m
        exit $(if ($m -like 'BUSY:*') { 3 } elseif ($m -like 'ПРОБЛЕМА ОКРУЖЕНИЯ*') { 2 } else { 1 })
    }
    # on auto a free STOPPED pool emulator is better than waiting on a busy one - boot it now
    if ($Device -eq 'auto' -and $cmdLower -ne 'emu' -and (Get-RunningEmulators) -notcontains $serial) {
        try { Write-Output (Ensure-Emulator) } catch { Write-Output "ПРОБЛЕМА ОКРУЖЕНИЯ: $($_.Exception.Message)"; exit 2 }
    }
    $stateFile = Get-StateFile
} elseif ($isEmulator -and $Device -eq 'auto' -and $cmdLower -notin @('devices', 'leases', 'release', 'scenario') -and -not $DryRun) {
    $cmdLower = 'help'   # unknown command: print help, never touch an unresolved device
}

function Format-Timing([double]$total) {
    $t = $script:Tm
    'TIMING: total {0:N1}s | dumps {1:N1}s ({2} dumps, {3} cached) | wait {4:N1}s | keys {5:N1}s | other {6:N1}s' -f $total, $t.dump, $t.dumps, $t.hits, $t.wait, $t.keys, $t.other
}

# Runs one scenario file; prints the usual lines; returns the exit code (0 pass, 1 fail, 3 lease lost).
function Run-Scenario([string]$file) {
    $script:Tm = @{ dump = 0.0; dumps = 0; hits = 0; wait = 0.0; keys = 0.0; other = 0.0 }
    $script:HealthAt = [datetime]::MinValue; $script:ForeignSeen = 0; $script:SettleUntil = [datetime]::MinValue
    $totalSw = [Diagnostics.Stopwatch]::StartNew()
    $step = 0; $failed = $false; $badLines = 0; $lostLease = $false
    if (-not $file -or -not (Test-Path $file)) { Write-Output "FAIL: scenario file not found: $file"; $script:ScenExit = 1; return }
    $leaseSw = [Diagnostics.Stopwatch]::StartNew()
    $script:UiCache = $null; $script:UiCacheOn = -not $env:BLUEBOX_NO_DUMP_CACHE
    foreach ($line in Get-Content $file -Encoding UTF8) {
        $line = $line.Trim(); if (-not $line -or $line.StartsWith('#')) { continue }
        $step++
        $tok = Split-Line $line
        $always = $false
        if ($tok[0] -ieq 'always' -and $tok.Count -gt 1) { $always = $true; $tok = @($tok[1..($tok.Count - 1)]) }
        $name = $tok[0].ToLower()
        $rest = @(if ($tok.Count -gt 1) { $tok[1..($tok.Count - 1)] })   # @() keeps a single argument an array
        if ($DryRun) {
            $ok = 'ok '
            if (-not $knownCommands.ContainsKey($name)) { $ok = 'UNKNOWN '; $badLines++ }
            elseif ($rest.Count -lt $knownCommands[$name]) { $ok = 'BAD-ARGS '; $badLines++ }
            elseif ($name -in @('expect-focus', 'expect-text', 'expect-no-text', 'wait-for', 'tap-text')) {
                try { [void][regex]::new($rest[0]) } catch { $ok = 'BAD-REGEX '; $badLines++ }
            }
            Write-Output ($ok + $(if ($always) { 'always ' } else { '' }) + $name + ' | ' + ($rest -join ' | ')); continue
        }
        if ($failed -and -not $always) { continue }   # after a failure only `always` lines (cleanup) run
        if ($leaseSw.Elapsed.TotalSeconds -ge 60) {   # keep the lease alive through a long scenario
            $r = Try-Lease $serial $leaseCmd $true
            if (-not $r.Serial) { Write-Output "FAIL: аренда $serial перехвачена ($($r.Busy -join '; ')) — эмулятор больше не наш"; $failed = $true; $lostLease = $true; break }
            $leaseSw.Restart()
        }
        try { Invoke-One $name $rest }
        catch {
            $msg = $_.Exception.Message
            $tag = if ($failed) { 'FAIL(always)' } else { 'FAIL' }
            if ($_.Exception -is [AssertFail]) { Write-Output "${tag}: $msg  (step ${step}: $line)" }
            elseif ($msg -eq 'refused') { Write-Output "${tag}: step ${step}: $line (refused)" }
            else { Write-Output "${tag}: step ${step}: $line -- $msg" }
            if (-not $failed) { try { Write-Output (Take-Shot 'fail') } catch { } }
            $failed = $true
        }
    }
    $script:UiCacheOn = $false; $script:UiCache = $null
    if ($DryRun) {
        if ($badLines) { Write-Output "DRYRUN FAIL: $badLines bad line(s)"; $script:ScenExit = 1; return }
        Write-Output "DRYRUN OK: $step step(s)"; $script:ScenExit = 0; return
    }
    Write-Output (Format-Timing $totalSw.Elapsed.TotalSeconds)
    if ($lostLease) { Write-Output 'SCENARIO FAIL'; Write-Output 'FAIL-CLASS: BUSY — not an app failure: the emulator was taken by another session'; $script:ScenExit = 3; return }
    if ($failed) { Write-Output 'SCENARIO FAIL'; $script:ScenExit = 1; return }
    Write-Output 'SCENARIO PASS'; $script:ScenExit = 0; return
}

$exitCode = 0
if ($cmdLower -eq 'scenario') {
    # A freshly booted pool emulator has no Home yet: install the debug APK instead of failing at the first step.
    if (-not $DryRun -and $Variant -eq 'debug' -and -not ((AdbShell "pm path $pkg" | Out-String) -match 'package:')) {
        try { Invoke-One 'install-home' @() } catch { Write-Output "install-home: $($_.Exception.Message)" }
    }
    try { Disable-Anim; Run-Scenario $Arg; $exitCode = $script:ScenExit } finally { Restore-Anim }
} else {
    try { Invoke-One $cmdLower @(@($Arg, $Arg2, $Arg3) + @($More) | Where-Object { $_ }) }
    catch {
        $msg = $_.Exception.Message
        if ($msg -ne 'refused') { Write-Output ("FAIL: " + $msg) }
        $exitCode = if ($msg -like 'ПРОБЛЕМА ОКРУЖЕНИЯ*') { 2 } else { 1 }
    }
}
exit $exitCode
