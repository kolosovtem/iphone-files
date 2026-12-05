#!/bin/bash
# Сборка и установка приложения «Файлы на iPhone».
# Нужны только Command Line Tools: xcode-select --install
set -e
RU=0
case "${IPHONE_FILES_LANG:-}" in
ru) RU=1 ;; en) RU=0 ;;
*) case "$(defaults read -g AppleLanguages 2>/dev/null | sed -n 2p)" in *ru*) RU=1 ;; esac ;;
esac
t() { if [ "$RU" = 1 ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
cd "$(dirname "$0")"

APP_NAME="Файлы на iPhone"
BIN="IPhoneFiles"
BUILD="build"
APP="$BUILD/$APP_NAME.app"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "$(t "Нет компилятора Swift. Установите инструменты командой:" "Swift compiler not found. Install the tools with:") xcode-select --install"
  exit 1
fi
if ! /usr/bin/python3 -c "import ssl, plistlib" >/dev/null 2>&1; then
  echo "$(t "Не запускается /usr/bin/python3. Установите инструменты командой:" "/usr/bin/python3 does not run. Install the tools with:") xcode-select --install"
  exit 1
fi

echo "$(t "Компиляция..." "Compiling...")"
rm -rf "$BUILD"; mkdir -p "$BUILD"
FLAGS=(-O -parse-as-library -swift-version 5
       -framework AppKit -framework SwiftUI -framework ServiceManagement -framework UniformTypeIdentifiers)
ARCH="$(uname -m)"
swiftc "${FLAGS[@]}" -target "${ARCH}-apple-macos13.0" main.swift -o "$BUILD/$BIN"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/$BIN" "$APP/Contents/MacOS/$BIN"
cp Info.plist "$APP/Contents/Info.plist"
cp iphone-helper.py "$APP/Contents/Resources/iphone-helper.py"
mkdir -p "$APP/Contents/Resources/ru.lproj" "$APP/Contents/Resources/en.lproj"
printf '"CFBundleDisplayName" = "Файлы на iPhone";\n"CFBundleName" = "Файлы на iPhone";\n' > "$APP/Contents/Resources/ru.lproj/InfoPlist.strings"
printf '"CFBundleDisplayName" = "iPhone Files";\n"CFBundleName" = "iPhone Files";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"

if [ -f icon-1024.png ]; then
  ICONSET="$BUILD/AppIcon.iconset"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s*2)); sips -z $d $d icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
# -a: закрыть и старое приложение, даже если обновление запущено из него самого
# (без -a pkill в macOS не трогает своих «предков»)
pkill -a -x "$BIN" 2>/dev/null || true
for i in $(seq 1 20); do pgrep -a -x "$BIN" >/dev/null || break; sleep 0.3; done
pkill -9 -a -x "$BIN" 2>/dev/null || true
rm -rf "$DEST/$APP_NAME.app"
cp -R "$APP" "$DEST/"
xattr -dr com.apple.quarantine "$DEST/$APP_NAME.app" 2>/dev/null || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST/$APP_NAME.app" >/dev/null 2>&1 || true
sleep 1
STARTED=0
for i in 1 2 3; do
  if open "$DEST/$APP_NAME.app" 2>/dev/null; then STARTED=1; break; fi
  sleep 2
done
if [ "$STARTED" = 0 ]; then
  nohup "$DEST/$APP_NAME.app/Contents/MacOS/$BIN" >/dev/null 2>&1 &
fi
echo "$(t "Приложение:" "App:") $DEST/$APP_NAME.app"
