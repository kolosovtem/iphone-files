#!/bin/bash
# Удаление «Файлы на iPhone»:
#   curl -fsSL https://raw.githubusercontent.com/kolosovtem/iphone-files/main/uninstall.sh | bash
RU=0
case "$(defaults read -g AppleLanguages 2>/dev/null | sed -n 2p)" in *ru*) RU=1 ;; esac
t() { if [ "$RU" = 1 ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
pkill -x IPhoneFiles 2>/dev/null || true
for d in /Applications "$HOME/Applications"; do
  rm -rf "$d/Файлы на iPhone.app" 2>/dev/null || true
done
rm -rf "$HOME/Library/Caches/kg.produmano.iphonefiles"
defaults delete kg.produmano.iphonefiles >/dev/null 2>&1 || true
echo "$(t "Файлы на iPhone удалены. Файлы на самом iPhone остались на месте." "iPhone Files removed. Files on the iPhone itself are untouched.")"
