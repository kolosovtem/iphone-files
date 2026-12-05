#!/bin/bash
# Проверка на настоящем iPhone: сборка + обмен файлами через помощник.
# Создаёт на iPhone временную папку «iphone-files-test», пишет, читает и удаляет её.
# Итог пишется в test.log рядом со скриптом.
cd "$(dirname "$0")"
LOG="$PWD/test.log"
H="/usr/bin/python3 -I -B $PWD/iphone-helper.py"
exec > >(tee "$LOG") 2>&1
echo "== macOS $(sw_vers -productVersion) $(uname -m)"
echo "== swiftc: $(swiftc --version 2>&1 | head -1)"
echo "== build"
if [ "${SKIP_BUILD:-0}" != 1 ]; then bash build.sh || echo "BUILD FAILED"; fi
echo "== mock test (python 3.9)"; /usr/bin/python3 -B tests/mock_afc_test.py | tail -3
echo "== helper version"; $H version
echo "== devices"; DEV="$($H devices)"; echo "$DEV"
UDID="$(echo "$DEV" | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin).get("devices",[]); print(d[0]["udid"] if d else "")')"
[ -n "$UDID" ] || { echo "NO DEVICE"; exit 0; }
echo "== apps"; APPS="$($H apps "$UDID")"; echo "$APPS"
B="$(echo "$APPS" | /usr/bin/python3 -c 'import json,sys; a=json.load(sys.stdin).get("apps",[]); print(a[0]["bundle"] if a else "")')"
[ -n "$B" ] || { echo "NO APPS"; exit 0; }
echo "== app: $B"
echo "== ls /"; $H ls "$UDID" "$B" /
echo "== space"; $H space "$UDID" "$B"
T="$(mktemp -d /tmp/ipf.XXXX)"; head -c 5000000 /dev/urandom > "$T/тест файл.bin"; echo "привет" > "$T/заметка.txt"
echo "== mkdir"; $H mkdir "$UDID" "$B" /iphone-files-test
echo "== push"; $H push "$UDID" "$B" /iphone-files-test "$T/тест файл.bin" "$T/заметка.txt" | tail -1
echo "== ls test"; $H ls "$UDID" "$B" /iphone-files-test
mkdir "$T/back"
echo "== pull"; $H pull "$UDID" "$B" "$T/back" "/iphone-files-test/тест файл.bin" "/iphone-files-test/заметка.txt" | tail -1
cmp "$T/тест файл.bin" "$T/back/тест файл.bin" && echo "COMPARE BIN OK" || echo "COMPARE BIN FAIL"
cmp "$T/заметка.txt" "$T/back/заметка.txt" && echo "COMPARE TXT OK" || echo "COMPARE TXT FAIL"
echo "== rename"; $H rename "$UDID" "$B" "/iphone-files-test/заметка.txt" "заметка 2.txt"
echo "== rm"; $H rm "$UDID" "$B" /iphone-files-test
echo "== ls / after"; $H ls "$UDID" "$B" /
echo "== icons"; $H icons "$UDID" "$T/icons" "$B"; ls -la "$T/icons"
rm -rf "$T"
echo "== DONE"
