# Blue Box Home

Лёгкий лаунчер для Android TV (приставки с медленной отрисовкой): обычные Views, без Compose и сторонних библиотек.
Показывает «Продолжить просмотр» из Watch Next (`TvContract.WatchNextPrograms`), строки каналов, закреплённые приложения слева.
Отдельное приложение `app.bluebox.home`, связано с приложением Blue Box только контрактом Watch Next.

## Команды (PowerShell, из корня)
| Что | Команда |
|---|---|
| Unit-тесты + debug-APK | `powershell -File scripts/verify.ps1` |
| Только тесты | `powershell -File scripts/verify.ps1 -Only ":app:testDebugUnitTest"` |
| Эмулятор | `scripts/tv.ps1` (`emu`, `install-home`, `start-home`, `home-tour`, `home-grant`, `home-shot`, `scenario scripts/scenarios/m6-home-smoke.txt`) |
| Диагностика реального ТВ | `scripts/tv.ps1 -Device tv -AllowRealTv [-Variant release] <start-home\|home-tour\|keys\|shot\|record\|focus\|log\|adb "shell dumpsys …">` |
| Слить PR (гейт: ветка содержит main + зелёный verify) и выпустить релиз | `powershell -File scripts/merge-pr.ps1 -Pr <N>` |
| Релиз вручную (без `-Publish` — сухой прогон) | `powershell -File scripts/release.ps1 -Bump patch -Publish` |

Полный список подкоманд — `scripts/tv.ps1 help`. GitHub Actions не тратим: проверка и релиз локальные. `release.ps1` собирает подписанный APK во временном worktree (ключи — `%USERPROFILE%\.bluebox-release\release-env.ps1` или `BLUEBOX_RELEASE_ENV`), ставит тег и публикует GitHub Release через `gh`. `.github/workflows/release.yml` остался только запасным, ручным запуском от тега.

## Окружение (`scripts/env.ps1`)
Тулчейн лежит вне репозитория; пути задаются переменными. Личные значения (пути, `BLUEBOX_TV` — host:port реального ТВ) можно держать в `%USERPROFILE%\.bluebox-home.ps1`: `env.ps1` подключает его первым, а хук защиты ТВ берёт оттуда адрес.
| Переменная | Что | По умолчанию |
|---|---|---|
| `BLUEBOX_TOOLS` | каталог с `jdk-home.txt`, `android-sdk`, `android-user-home` | `<repo>\.tools` |
| `BLUEBOX_GRADLE_HOME` | записываемый Gradle-home | `%USERPROFILE%\.bluebox-gradle` |
| `BLUEBOX_GRADLE_RO_CACHE` | кэш зависимостей только для чтения (необязателен) | не задан |

Нет JDK/SDK — `verify.ps1` выходит с кодом 2 «ПРОБЛЕМА ОКРУЖЕНИЯ». В worktree `local.properties` копируется из основного чекаута.

## Защита реального ТВ
`scripts/hooks/guard-real-tv.ps1` подключён как PreToolUse-hook в `.claude/settings.json` (тест: `python scripts/hooks/guard-real-tv.test.py`): `adb` только с `-s emulator-NNNN`; на ТВ — только диагностика через `tv.ps1 -Device tv -AllowRealTv` по запросу владельца, установка запрещена (релиз владелец ставит сам из GitHub Release).

## Документы
- `docs/plan.md` — план и решения по лаунчеру.
- `docs/research/launcher-features.md` — что есть в лаунчерах Android TV.
- `docs/research/launcher-android-tv.md` — проверки на реальном ТВ, что можно читать у других приложений.
- `docs/design/` — макеты экрана.
- `docs/remote-keys.md` — кнопки пульта: распознавание, обучение, план назначения действий (сценарий `scripts/scenarios/remote-keys.txt`).

## Лицензия
MIT, см. LICENSE.
