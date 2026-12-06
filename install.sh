#!/bin/bash
# Файлы на iPhone - установка и обновление одной командой:
#   curl -fsSL https://raw.githubusercontent.com/kolosovtem/iphone-files/main/install.sh | bash
#
# Приложение собирается из открытого кода прямо на вашем Mac.
# Без пароля администратора, без драйверов, без сторонних библиотек.

set -euo pipefail
SELF="${BASH_SOURCE[0]:-}"

main() {

REPO="kolosovtem/iphone-files"
BRANCH="main"

RU=0
case "${IPHONE_FILES_LANG:-}" in
  ru) RU=1 ;;
  en) RU=0 ;;
  *) case "$(defaults read -g AppleLanguages 2>/dev/null | sed -n 2p)" in *ru*) RU=1 ;; esac ;;
esac
export IPHONE_FILES_LANG="$([ "$RU" = 1 ] && echo ru || echo en)"
t() { if [ "$RU" = 1 ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }

say()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
die()  { printf '\n\033[31m%s: %s\033[0m\n' "$(t 'Ошибка' 'Error')" "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "$(t "это установщик для macOS" "this installer is for macOS")"
MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
[ "$MAJOR" -ge 13 ] || die "$(t "нужна macOS 13 Ventura или новее" "macOS 13 Ventura or newer is required")"
[ "$(id -u)" != "0" ] || die "$(t "запускайте команду без sudo" "run without sudo")"

echo "$(t "Файлы на iPhone - обмен файлами между Mac и iPhone по кабелю" "iPhone Files - move files between Mac and iPhone over a cable")"
echo "$(t "Реклама: Агентство Добрых Дел - https://dobroe.agency/" "Ad: Dobroe Agency - https://dobroe.agency/")"

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1 || ! /usr/bin/python3 -c "import ssl" >/dev/null 2>&1; then
  say "$(t "Нужны «Инструменты командной строки» Apple. Открываю установщик..." "Apple Command Line Tools are required. Opening the installer...")"
  xcode-select --install >/dev/null 2>&1 || true
  echo "$(t "Нажмите «Установить» в появившемся окне, дождитесь конца и запустите эту команду ещё раз." "Click Install in the window, wait until it finishes and run this command again.")"
  exit 1
fi

TMP="$(mktemp -d /tmp/iphone-files.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

if [ -n "$SELF" ] && [ -f "$SELF" ] && [ -f "$(dirname "$SELF")/main.swift" ]; then
  say "1/2 $(t "Беру код из папки" "Using code from") $(dirname "$SELF")"
  SRC="$(cd "$(dirname "$SELF")" && pwd)"
else
  say "1/2 $(t "Скачиваю Файлы на iPhone..." "Downloading iPhone Files...")"
  curl -fsSL "https://codeload.github.com/${REPO}/zip/refs/heads/${BRANCH}" -o "$TMP/src.zip"
  unzip -q "$TMP/src.zip" -d "$TMP"
  SRC="$TMP/iphone-files-${BRANCH}"
fi
[ -f "$SRC/main.swift" ] && [ -f "$SRC/iphone-helper.py" ] || die "$(t "архив скачался не полностью, повторите команду" "download was incomplete, run the command again")"

say "2/2 $(t "Собираю приложение (около минуты)..." "Building the app (about a minute)...")"
bash "$SRC/build.sh"

# Счётчик скачиваний: анонимно прибавляет 1, никаких данных не передаёт
curl -fsS -m 5 "https://abacus.jasoncameron.dev/hit/kolosovtem/iphone-files" >/dev/null 2>&1 || true
say "$(t "Готово!" "Done!")"
echo "$(t "Значок iPhone появился в строке меню. Подключите iPhone кабелем, разблокируйте и нажмите «Доверять»." "The iPhone icon is in the menu bar. Connect the iPhone with a cable, unlock it and tap Trust.")"
echo "$(t "Реклама: Агентство Добрых Дел - https://dobroe.agency/" "Ad: Dobroe Agency - https://dobroe.agency/")"
}

main "$@" < /dev/null
