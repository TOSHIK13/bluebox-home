# AGENTS.md — Blue Box Home

Лаунчер Android TV, один модуль `:app` (`app.bluebox.home`), plain Views, без зависимостей кроме `kotlin-test` (причины — `docs/plan.md`). Документы и общение — по-русски, идентификаторы — по-английски.

| Что | Команда |
|---|---|
| Ворота (тесты + debug-APK), exit 0/1/2 | `powershell -File scripts/verify.ps1` |
| Только тесты (их гоняет Stop-hook) | `powershell -File scripts/verify.ps1 -Only ":app:testDebugUnitTest"` |
| Эмулятор | `scripts/tv.ps1 emu`, `install-home`, `start-home`, `home-tour`, `home-shot`, `scenario scripts/scenarios/m6-home-smoke.txt` |
| Диагностика ТВ | `scripts/tv.ps1 -Device tv -AllowRealTv [-Variant release] start-home\|stop-home\|home-tour\|keys\|shot\|record\|focus\|log\|adb "shell dumpsys …"` |
| Слить PR и выпустить релиз | `powershell -File scripts/merge-pr.ps1 -Pr <N> [-Bump minor]` |
| Релиз вручную (сухой прогон без `-Publish`) | `powershell -File scripts/release.ps1 [-Bump minor] -Publish` |

- **Допущения.** Обратимое и дешёвое решай сам и перечисли в описании PR («Допущения»). Останавливайся и спрашивай только про ключи/токены, платное и необратимое.
- **Слияние** — только через локальный гейт `merge-pr.ps1` (GitHub Actions не используем — минуты): ветка PR содержит origin/main, `verify.ps1` зелёный именно для HEAD PR (квитанция чистого прогона или прогон во временном worktree) → `gh pr merge --merge --delete-branch`. Свой PR сливаешь сам; PR, меняющие правила слияния, сливает владелец.
- **Релиз.** После слияния `merge-pr.ps1` подтягивает main и вызывает `release.ps1 -Publish`: подписанный APK собирается локально из merge-коммита, тег `vX.Y.Z` + `gh release create`. С этого релиза владелец сам обновляет ТВ.
- **Реальный ТВ** (адрес — `BLUEBOX_TV` в `%USERPROFILE%\.bluebox-home.ps1`): по запросу владельца — диагностика (меню, логи, скриншоты, видео, фокус, dumpsys); **установка запрещена** (`install-*` на ТВ отклоняют и `tv.ps1`, и хук). `adb` только с `-s emulator-NNNN`.
- **Хуки** (`.claude/settings.json`, уже подключены): `scripts/hooks/guard-real-tv.ps1` (тест: `python scripts/hooks/guard-real-tv.test.py`), Stop — `scripts/hooks/stop-verify.ps1`.
- **Контракт** Watch Next от Blue Box (thumbnail 16:9, poster 2:3, сезон/серия, позиция/длительность) меняется только в репозитории Blue Box (`docs/contracts.md`); что принимает Home — `docs/watch-next-contract.md`.
- Ключи и токены — только `local.properties` или env, в репозиторий не класть.
- **Итоговый отчёт:** сделано (PR/коммит) · проверено: команда → результат · не проверено · принятые допущения.
