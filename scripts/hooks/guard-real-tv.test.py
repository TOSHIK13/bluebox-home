"""Тесты PreToolUse-hook scripts/hooks/guard-real-tv.ps1.

Запуск: python scripts/hooks/guard-real-tv.test.py   (exit 0 = ALL OK, 1 = FAILED)
Каждый случай подаёт JSON {"tool_input": {"command": ...}} на stdin hook'а и сверяет exit code: 0 = разрешено, 2 = заблокировано.
Адрес ТВ подменяется фиктивным (BLUEBOX_TV=10.20.30.40:5555), личный $HOME\\.bluebox-home.ps1 не читается.
"""
import json
import os
import subprocess
import sys

HOOK = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'guard-real-tv.ps1')
TV = '10.20.30.40:5555'
T = 'powershell -File scripts/tv.ps1 -Device tv -AllowRealTv'

cases = [
    # эмулятор и безобидное
    ('adb devices', 0),
    ('adb -s emulator-5554 shell pidof x', 0),
    ('D:/sdk/platform-tools/adb.exe -s emulator-5554 install a.apk', 0),
    ('powershell -File scripts/tv.ps1 install-home', 0),
    ('powershell -File scripts/tv.ps1 scenario scripts/scenarios/m6-home-smoke.txt', 0),
    ('git commit -m "guard against real-TV adb commands"', 0),
    ('echo adb shell', 0),
    # adb мимо эмулятора
    ('adb shell pm list packages', 2),
    ('git status && adb install x.apk', 2),
    ('& "D:\\sdk\\adb.exe" shell ls', 2),
    ('cd x; adb.exe shell ls', 2),
    ('adb -s 192.168.1.151:5555 shell ls', 2),
    (f'adb -s {TV} install a.apk', 2),
    (f'adb connect {TV}', 0),
    (f'adb connect {TV} && adb -s {TV} shell ls', 2),
    (f'adb connect {TV}; adb shell ls', 2),
    # диагностика на ТВ — разрешена (решение владельца 2026-12-09)
    (f'{T} start-home', 0),
    (f'{T} -Variant release start-home', 0),
    (f'{T} stop-home', 0),
    (f'{T} home-tour', 0),
    (f'{T} home-shot', 0),
    (f'{T} keys "DOWN*3 CENTER"', 0),
    (f'{T} shot home -Width 960', 0),
    (f'{T} record menu 20', 0),
    (f'{T} focus', 0),
    (f'{T} log -Lines 80 -Pattern "HomeActivity"', 0),
    (f'{T} adb "shell dumpsys activity activities"', 0),
    (f'{T} adb "shell getprop ro.build.version.sdk"', 0),
    (f'{T} expect-no-crash', 0),
    (f'{T} wait-for "Продолжить просмотр" 10', 0),
    ('powershell -NoProfile -ExecutionPolicy Bypass -File D:\\x\\scripts\\tv.ps1 -Device tv -AllowRealTv -Variant release focus', 0),
    # установка на ТВ — запрещена
    (f'{T} install-home', 2),
    (f'{T} install-release', 2),
    (f'{T} -Variant beta install-home', 2),
    (f'{T} -Variant beta install', 2),
    (f'{T} start-release', 2),
    (f'{T} adb "install -r x.apk"', 2),
    (f'{T} adb "shell pm clear app.bluebox.home"', 2),
    # прочее вне разрешённых форм
    (f'{T} scenario x.txt', 2),
    (f'{T} home-grant', 2),
    (f'{T} emu', 2),
    (f'{T} start-home extra', 2),
    (f'{T} KEYS "DOWN"', 2),
    (f'{T} -Variant evil focus', 2),
    (f'{T} keys "DOWN" && adb shell ls', 2),
    (f'{T} keys "$(x)"', 2),
    (f'{T} keys "DOWN" > x.txt', 2),
    (f'{T} shot x -Out C:\\other', 2),
    ('powershell -File scripts/tv.ps1 -Device tv focus', 2),
    ('powershell -File other/tv.ps1x -Device tv -AllowRealTv focus', 2),
    ('powershell -File scripts/mytv.ps1 -Device tv -AllowRealTv focus', 2),
    ('powershell -File scripts/perf-check.ps1 -Device tv -AllowRealTv -Variant beta -Uri main', 2),
    ('powershell -File scripts/tv-deploy.ps1 -AllowRealTv', 2),
]

env = dict(os.environ, BLUEBOX_TV=TV, USERPROFILE=os.path.dirname(HOOK), HOME=os.path.dirname(HOOK))
bad = 0
for cmd, want in cases:
    r = subprocess.run(
        ['powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', HOOK],
        input=json.dumps({'tool_input': {'command': cmd}}),
        capture_output=True, text=True, encoding='utf-8', errors='replace', env=env,
    )
    ok = r.returncode == want
    bad += not ok
    print(('OK ' if ok else 'BAD'), r.returncode, cmd)
print('FAILED' if bad else 'ALL OK')
sys.exit(1 if bad else 0)
