# Local release of Blue Box Home (no GitHub Actions minutes): build the signed APK from a commit, tag it, publish a GitHub Release.
#   powershell -File scripts/release.ps1                          # dry run: prints the next tag and the commit, changes nothing
#   powershell -File scripts/release.ps1 -Publish                 # next patch from origin/main
#   powershell -File scripts/release.ps1 -Bump minor -Publish
#   powershell -File scripts/release.ps1 -Ref HEAD -Publish -BuildOnly    # only build the signed APK + .sha256 (no tag, no release)
#   powershell -File scripts/release.ps1 -Version 0.3.0-beta.1 -Ref <sha> -Publish   # suffix = pre-release
# Steps with -Publish: temporary worktree at -Ref -> gradlew :app:testDebugUnitTest :app:assembleRelease (signed, versionName/Code
# from the tag) -> bluebox-home-<ver>.apk + .sha256 -> annotated tag vX.Y.Z on -Ref, pushed -> gh release create --verify-tag.
# Signing: env HOME_KEYSTORE_FILE / HOME_STORE_PASSWORD / HOME_KEY_ALIAS / HOME_KEY_PASSWORD, loaded from $env:BLUEBOX_RELEASE_ENV
# (default %USERPROFILE%\.bluebox-release\release-env.ps1); values are never printed. Exit: 0 ok, 1 fail, 2 environment problem.
param(
    [ValidateSet('patch', 'minor', 'major')][string]$Bump = 'patch',
    [string]$Version,
    [string]$Ref = 'origin/main',
    [switch]$Publish,
    [switch]$BuildOnly   # with -Publish: build + checksum only, no tag, no release (to check signing locally)
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Set-Location (Split-Path -Parent $PSScriptRoot)
$repoSlug = 'TOSHIK13/bluebox-home'

& git fetch origin main --tags --quiet
if (-not $Version) {
    $last = git tag --list 'v*' --sort=-v:refname | Where-Object { $_ -match '^v\d+\.\d+\.\d+$' } | Select-Object -First 1
    $cur = if ($last) { $last.TrimStart('v') } else { '0.1.0' }
    $p = $cur.Split('.') | ForEach-Object { [int]$_ }
    switch ($Bump) {
        'major' { $p = @(($p[0] + 1), 0, 0) }
        'minor' { $p = @($p[0], ($p[1] + 1), 0) }
        'patch' { $p = @($p[0], $p[1], ($p[2] + 1)) }
    }
    $Version = $p -join '.'
}
if ($Version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$') { Write-Host "Плохая версия: $Version"; exit 1 }
$base = ($Version -split '-')[0].Split('.') | ForEach-Object { [int]$_ }
$code = $base[0] * 10000 + $base[1] * 100 + $base[2]
$pre = $Version -match '-'
$sha = ((git rev-parse --verify "$Ref^{commit}" 2>$null) | Out-String).Trim()
if (-not $sha) { Write-Host "Нет коммита $Ref."; exit 1 }
Write-Host "Релиз v$Version (versionCode $code$(if ($pre) { ', pre-release' })) из $Ref = $($sha.Substring(0, 10))"
if (-not $Publish) { Write-Host 'Сухой прогон: добавьте -Publish, чтобы собрать и опубликовать.'; exit 0 }

if (git tag --list "v$Version") { Write-Host "Тег v$Version уже есть локально."; exit 1 }
if (git ls-remote --tags origin "refs/tags/v$Version") { Write-Host "Тег v$Version уже есть на origin."; exit 1 }

try { . (Join-Path $PSScriptRoot 'env.ps1') } catch { Write-Host $_.Exception.Message; exit 2 }
$relEnv = if ($env:BLUEBOX_RELEASE_ENV) { $env:BLUEBOX_RELEASE_ENV } else { Join-Path $HOME '.bluebox-release\release-env.ps1' }
if (-not (Test-Path $relEnv)) { Write-Host "ПРОБЛЕМА ОКРУЖЕНИЯ: нет файла с ключами подписи $relEnv (BLUEBOX_RELEASE_ENV)"; exit 2 }
. $relEnv
foreach ($v in 'HOME_KEYSTORE_FILE', 'HOME_STORE_PASSWORD', 'HOME_KEY_ALIAS', 'HOME_KEY_PASSWORD') {
    if (-not [Environment]::GetEnvironmentVariable($v)) { Write-Host "ПРОБЛЕМА ОКРУЖЕНИЯ: $relEnv не задаёт $v"; exit 2 }
}
if (-not (Test-Path $env:HOME_KEYSTORE_FILE)) { Write-Host 'ПРОБЛЕМА ОКРУЖЕНИЯ: файл keystore из HOME_KEYSTORE_FILE не найден'; exit 2 }

# temporary worktree next to the others: the build sees exactly the commit, never local edits
$mainRoot = ((git worktree list --porcelain | Select-Object -First 1) -replace '^worktree ', '').Trim()
$wt = Join-Path $mainRoot ".claude\worktrees\_release-v$Version"
$outDir = Join-Path $env:TEMP "bluebox-home-release\v$Version"
$name = "bluebox-home-$Version.apk"
function Build-Release {
    & git worktree add --detach --force $wt $sha 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { return "Не удалось создать worktree $wt" }
    $lp = Join-Path $mainRoot 'local.properties'
    if (Test-Path $lp) { Copy-Item $lp (Join-Path $wt 'local.properties') }
    Push-Location $wt
    try {
        $log = & .\gradlew.bat :app:testDebugUnitTest :app:assembleRelease --console=plain "-PversionName=$Version" "-PversionCode=$code" "-PupdateRepo=$repoSlug" 2>&1 | ForEach-Object { "$_" }
        $rc = $LASTEXITCODE
    } finally { Pop-Location }
    if ($rc -ne 0) {
        $log | Select-String -Pattern 'error:|e: |FAILED|What went wrong' -Context 0, 2 | Select-Object -First 20 | ForEach-Object { Write-Host $_.ToString() }
        return "Сборка v$Version не прошла (exit $rc), тег не поставлен."
    }
    $apk = Join-Path $wt 'app/build/outputs/apk/release/app-release.apk'
    if (-not (Test-Path $apk)) { return 'Нет app-release.apk (APK не подписан?), тег не поставлен.' }
    New-Item -ItemType Directory -Force $outDir | Out-Null
    Copy-Item $apk (Join-Path $outDir $name) -Force
    $hash = (Get-FileHash -Algorithm SHA256 (Join-Path $outDir $name)).Hash.ToLower()
    [IO.File]::WriteAllText((Join-Path $outDir "$name.sha256"), "$hash  $name`n", (New-Object Text.UTF8Encoding($false)))
    return $null
}
try { $err = Build-Release } finally { & git worktree remove --force $wt 2>&1 | Out-Null }
if ($err) { Write-Host $err; exit 1 }
Write-Host "Собран: $(Join-Path $outDir $name)"
if ($BuildOnly) { Write-Host '-BuildOnly: тег и релиз не создаю.'; exit 0 }

& git tag -a "v$Version" -m "Blue Box Home $Version" $sha
if ($LASTEXITCODE -ne 0) { Write-Host "Не удалось поставить тег на $sha."; exit 1 }
& git push origin "v$Version" --quiet
if ($LASTEXITCODE -ne 0) { Write-Host "Не удалось отправить тег v$Version."; exit 1 }
$flags = @('--verify-tag', '--generate-notes')
if ($pre) { $flags += '--prerelease' }
& gh release create "v$Version" (Join-Path $outDir $name) (Join-Path $outDir "$name.sha256") --repo $repoSlug @flags
if ($LASTEXITCODE -ne 0) {
    Write-Host "Тег v$Version отправлен, но релиз не создан. Повторить: gh release create v$Version `"$outDir\$name`" `"$outDir\$name.sha256`" --repo $repoSlug --verify-tag --generate-notes"
    exit 1
}
Write-Host "Опубликован релиз v$Version"
exit 0
