# Local merge gate (no GitHub Actions minutes): merge a PR into main only when its HEAD is up to date with origin/main and
# verify.ps1 is green for exactly that commit, then pull main and publish a release (scripts/release.ps1 -Publish).
#   powershell -File scripts/merge-pr.ps1 -Pr 12                 # gate -> merge -> next patch release
#   powershell -File scripts/merge-pr.ps1 -Pr 12 -Bump minor
#   powershell -File scripts/merge-pr.ps1 -Pr 12 -NoRelease      # merge only
#   powershell -File scripts/merge-pr.ps1 -Pr 12 -CheckOnly      # gate only, nothing merged
# Green = a receipt %LOCALAPPDATA%\BlueBox\home-verify\<sha>.ok (full verify.ps1 on a clean tree at that commit) or, without one,
# verify.ps1 in a temporary worktree at the PR HEAD. Exit: 0 merged (and released), 1 gate/merge/release failed, 2 environment problem.
param(
    [Parameter(Mandatory)][int]$Pr,
    [ValidateSet('patch', 'minor', 'major')][string]$Bump = 'patch',
    [switch]$NoRelease,
    [switch]$CheckOnly   # only the gate (steps 1-2), no merge
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Set-Location (Split-Path -Parent $PSScriptRoot)
$repoSlug = 'TOSHIK13/bluebox-home'

$j = (& gh pr view $Pr --repo $repoSlug --json state,isDraft,baseRefName,headRefName,headRefOid | Out-String) | ConvertFrom-Json
if (-not $j) { Write-Host "PR #$Pr не найден."; exit 1 }
if ($j.state -ne 'OPEN' -or $j.isDraft -or $j.baseRefName -ne 'main') { Write-Host "PR #$Pr не открыт, черновик или не в main ($($j.state), base $($j.baseRefName))."; exit 1 }
$sha = $j.headRefOid

# 1) the PR head contains origin/main (otherwise the tested tree is not what main becomes)
& git fetch origin main "+refs/pull/$Pr/head:refs/remotes/origin/pr/$Pr" --quiet
if ($LASTEXITCODE -ne 0) { Write-Host 'git fetch не прошёл.'; exit 2 }
& git merge-base --is-ancestor origin/main $sha
if ($LASTEXITCODE -ne 0) { Write-Host "Ветка $($j.headRefName) не содержит origin/main: влей main в ветку, запушь и повтори."; exit 1 }

# 2) verify.ps1 green for exactly this commit
$receipt = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "BlueBox\home-verify\$sha.ok"
if (Test-Path $receipt) {
    Write-Host "verify: квитанция для $($sha.Substring(0, 10)) от $((Get-Content $receipt -Raw).Trim())"
} else {
    $mainRoot = ((git worktree list --porcelain | Select-Object -First 1) -replace '^worktree ', '').Trim()
    $wt = Join-Path $mainRoot ".claude\worktrees\_gate-pr$Pr"
    & git worktree add --detach --force $wt $sha 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Host "Не удалось создать worktree $wt"; exit 2 }
    try {
        Write-Host "verify: гоняю verify.ps1 на $($sha.Substring(0, 10)) в $wt"
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $wt 'scripts\verify.ps1')
        $vrc = $LASTEXITCODE
    } finally { & git worktree remove --force $wt 2>&1 | Out-Null }
    if ($vrc -eq 2) { Write-Host 'verify: ПРОБЛЕМА ОКРУЖЕНИЯ — не сливаю.'; exit 2 }
    if ($vrc -ne 0) { Write-Host "verify красный для PR #$Pr — не сливаю."; exit 1 }
}

if ($CheckOnly) { Write-Host "Гейт PR #$Pr пройден ($($sha.Substring(0, 10))), -CheckOnly: не сливаю."; exit 0 }

# 3) merge exactly the tested commit; --repo keeps gh away from local branches/worktrees
& gh pr merge $Pr --repo $repoSlug --merge --delete-branch --match-head-commit $sha
if ($LASTEXITCODE -ne 0) { Write-Host "gh pr merge #$Pr не прошёл."; exit 1 }
$m = (& gh pr view $Pr --repo $repoSlug --json state,mergeCommit | Out-String) | ConvertFrom-Json
if ($m.state -ne 'MERGED') { Write-Host "PR #$Pr не в состоянии MERGED ($($m.state))."; exit 1 }
$mergeSha = $m.mergeCommit.oid
Write-Host "PR #$Pr слит: $mergeSha"

# 4) pull main: fetch always; fast-forward the main checkout when it sits on a clean main
& git fetch origin main --quiet
$mainRoot = ((git worktree list --porcelain | Select-Object -First 1) -replace '^worktree ', '').Trim()
$mainBranch = ((git -C $mainRoot rev-parse --abbrev-ref HEAD) | Out-String).Trim()
if ($mainBranch -eq 'main' -and -not (git -C $mainRoot status --porcelain)) {
    & git -C $mainRoot merge --ff-only origin/main --quiet
    Write-Host "main в $mainRoot подтянут до origin/main."
} else { Write-Host "main в $mainRoot не тронут (ветка $mainBranch или есть изменения); origin/main обновлён." }
if ($NoRelease) { exit 0 }

# 5) release from the merge commit (local build + gh release create)
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'release.ps1') -Bump $Bump -Ref $mergeSha -Publish
exit $LASTEXITCODE
