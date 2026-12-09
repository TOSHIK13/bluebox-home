<#
Stop-hook: быстрые ворота (verify.ps1 -Only ":app:testDebugUnitTest") перед завершением ответа агента.
exit 0 — можно останавливаться; exit 2 + stderr — Claude продолжает работу и чинит тесты.
Лимит: не больше $MaxBlocks блокировок подряд (счётчик в .claude/stop-hook-state.json, сбрасывается на зелёном),
дальше пропускаем с предупреждением, чтобы не зациклиться. Пропуск, если код (HEAD + git diff) не менялся с последнего
зелёного прогона; проблема окружения (exit 2 у verify.ps1) не блокирует. Адаптировано из репозитория Blue Box.
#>
param([int]$MaxBlocks = 3)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$stateFile = Join-Path $root '.claude\stop-hook-state.json'
try { $null = [Console]::In.ReadToEnd() } catch { }

$state = @{ blocks = 0; greenKey = '' }
if (Test-Path $stateFile) { try { $s = Get-Content $stateFile -Raw | ConvertFrom-Json; $state.blocks = [int]$s.blocks; $state.greenKey = [string]$s.greenKey } catch { } }
function Save-State { New-Item -ItemType Directory -Force (Split-Path $stateFile) | Out-Null; ($state | ConvertTo-Json) | Set-Content $stateFile -Encoding UTF8 }

# Ключ состояния кода: HEAD + SHA1 от `git diff HEAD` по файлам сборки/исходников + хэши новых (untracked) таких файлов.
# Неизменённое (даже грязное) дерево после зелёного прогона повторно не проверяется.
$paths = @('*.kt', '*.kts', '*.toml', '*.xml', '*.properties')
function Get-Sha1([string]$s) {
    $sha = [System.Security.Cryptography.SHA1]::Create()
    ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s))) -replace '-', '').ToLower()
}
$head = ((git -C $root rev-parse HEAD 2>$null) | Out-String).Trim()
$diff = ((git -C $root diff HEAD -- @paths 2>$null) -join "`n")
$untracked = @(git -C $root ls-files --others --exclude-standard -- @paths 2>$null)
foreach ($u in $untracked) {
    $f = Join-Path $root $u
    if (Test-Path -LiteralPath $f -PathType Leaf) { $diff += "`n#untracked $u " + (Get-FileHash -LiteralPath $f -Algorithm SHA1).Hash }
}
$key = if ($diff) { "$head+" + (Get-Sha1 $diff) } else { $head }
if ($state.greenKey -eq $key) { if ($state.blocks) { $state.blocks = 0; Save-State }; exit 0 }

if ($state.blocks -ge $MaxBlocks) {
    [Console]::Error.WriteLine("stop-hook: тесты всё ещё красные после $MaxBlocks попыток подряд — пропускаю. Сообщи владельцу, что сборка сломана.")
    $state.blocks = 0; Save-State; exit 0
}

$out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts\verify.ps1') -Only ':app:testDebugUnitTest' 2>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
if ($code -eq 0) { $state.blocks = 0; $state.greenKey = $key; Save-State; exit 0 }
if ($code -eq 2) {
    # проблема окружения (нет JDK/SDK) — не вина кода: не блокируем, счётчик не трогаем
    [Console]::Error.WriteLine('stop-hook: ПРОБЛЕМА ОКРУЖЕНИЯ — verify.ps1 не смог запуститься, проверка пропущена (не блокирую):')
    $out | Select-Object -Last 5 | ForEach-Object { [Console]::Error.WriteLine($_) }
    exit 0
}
$state.blocks++; Save-State
[Console]::Error.WriteLine("verify.ps1 -Only :app:testDebugUnitTest красный (блокировка $($state.blocks)/$MaxBlocks). Почини до завершения:")
$out | Select-Object -Last 20 | ForEach-Object { [Console]::Error.WriteLine($_) }
exit 2
