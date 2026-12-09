# Merge a PR into main only after CI is green, then publish a release (tag on the merge commit -> .github/workflows/release.yml).
#   powershell -File scripts/merge-pr.ps1 -Pr 12                 # CI green -> merge --auto --merge --delete-branch -> tag next patch
#   powershell -File scripts/merge-pr.ps1 -Pr 12 -Bump minor
#   powershell -File scripts/merge-pr.ps1 -Pr 12 -NoRelease      # merge only
# Exit: 0 merged (and tagged), 1 CI red / merge failed / timeout.
param(
    [Parameter(Mandatory)][int]$Pr,
    [ValidateSet('patch', 'minor', 'major')][string]$Bump = 'patch',
    [switch]$NoRelease,
    [int]$TimeoutMin = 30
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Set-Location (Split-Path -Parent $PSScriptRoot)

# 1) independent check: every CI check of the PR finished green
& gh pr checks $Pr --watch --fail-fast --interval 20
if ($LASTEXITCODE -ne 0) { Write-Host "CI для PR #$Pr не зелёный — не сливаю."; exit 1 }

# 2) merge (auto: GitHub waits for required checks itself if any are still pending)
& gh pr merge $Pr --auto --merge --delete-branch
if ($LASTEXITCODE -ne 0) { Write-Host "gh pr merge #$Pr не прошёл."; exit 1 }

$sw = [Diagnostics.Stopwatch]::StartNew(); $sha = $null
while ($sw.Elapsed.TotalMinutes -lt $TimeoutMin) {
    $j = (& gh pr view $Pr --json state,mergeCommit | Out-String) | ConvertFrom-Json
    if ($j.state -eq 'MERGED') { $sha = $j.mergeCommit.oid; break }
    if ($j.state -eq 'CLOSED') { Write-Host "PR #$Pr закрыт без слияния."; exit 1 }
    Start-Sleep -Seconds 20
}
if (-not $sha) { Write-Host "PR #$Pr не слит за $TimeoutMin мин (auto-merge включён, ждёт GitHub)."; exit 1 }
Write-Host "PR #$Pr слит: $sha"
if ($NoRelease) { exit 0 }

# 3) release: next vX.Y.Z on the merge commit; release.yml runs tests again, builds the signed APK and publishes the Release
& git fetch origin main --tags --quiet
& powershell -NoProfile -File (Join-Path $PSScriptRoot 'release.ps1') -Bump $Bump -Ref $sha -SkipVerify -Tag -Push
exit $LASTEXITCODE
