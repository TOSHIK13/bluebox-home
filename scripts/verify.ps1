# Ворота Blue Box Home: unit-тесты + сборка debug-APK. exit 0 = OK, 1 = сбой, 2 = проблема окружения.
param([string]$Only = '')
$ErrorActionPreference = 'Stop'
try { . "$PSScriptRoot\env.ps1" } catch { Write-Output $_.Exception.Message; exit 2 }
Set-Location (Split-Path -Parent $PSScriptRoot)
# @(...) снаружи: одна задача иначе остаётся строкой, и @tasks раскладывает её по символам
$tasks = @(if ($Only) { $Only -split ' ' | Where-Object { $_ } } else { ':app:testDebugUnitTest', ':app:assembleDebug' })
$sw = [Diagnostics.Stopwatch]::StartNew()
$ErrorActionPreference = 'Continue'
# Квитанция для scripts/merge-pr.ps1: полный прогон на чистом дереве -> %LOCALAPPDATA%\BlueBox\home-verify\<HEAD>.ok
function Get-CleanHead { if (git status --porcelain) { return $null }; ((git rev-parse HEAD) | Out-String).Trim() }
$headBefore = if ($Only) { $null } else { Get-CleanHead }
$out = & .\gradlew.bat @tasks --console=plain 2>&1 | ForEach-Object { "$_" }
$rc = $LASTEXITCODE
if ($rc -eq 0) {
    if ($headBefore -and $headBefore -eq (Get-CleanHead)) {
        $rd = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'BlueBox\home-verify'
        New-Item -ItemType Directory -Force $rd | Out-Null
        Set-Content -LiteralPath (Join-Path $rd "$headBefore.ok") -Value (Get-Date -Format o) -Encoding ASCII
    }
    "VERIFY OK ($([int]$sw.Elapsed.TotalSeconds)s)"; exit 0
}
$out | Select-String -Pattern 'error:|e: |FAILED|What went wrong' -Context 0,2 | Select-Object -First 20 | ForEach-Object { $_.ToString() }
"VERIFY FAIL (exit $rc)"; exit 1

