#!/usr/bin/env bash
# Puls'ni macOS'ga o'rnatish: ./install.sh     O'chirib tashlash: ./install.sh --uninstall
set -euo pipefail

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ "$(uname -s)" != 'Darwin' ]]; then
    echo "Bu skript faqat macOS'da ishlaydi." >&2
    exit 1
fi

target_dir="/Applications"
if [[ ! -w "$target_dir" ]]; then
    target_dir="$HOME/Applications"
    mkdir -p "$target_dir"
fi
dest="$target_dir/Puls.app"

if [[ "${1:-}" == '--uninstall' ]]; then
    osascript -e 'tell application id "uz.puls.macos" to quit' >/dev/null 2>&1 || true
    killall Puls >/dev/null 2>&1 || true
    rm -rf -- "/Applications/Puls.app" "$HOME/Applications/Puls.app"
    echo "Puls o'chirib tashlandi. (Sozlamalarni ham tozalash uchun: defaults delete uz.puls.macos)"
    exit 0
fi

"$dir/build-app.sh"

osascript -e 'tell application id "uz.puls.macos" to quit' >/dev/null 2>&1 || true
killall Puls >/dev/null 2>&1 || true
sleep 0.4

rm -rf -- "$dest"
cp -R "$dir/build/Puls.app" "$dest"
open "$dest"

echo "Puls o'rnatildi va ishga tushirildi: $dest"
echo "Menyu satrining (Menu Bar) o'ng yuqori qismida Puls ko'rsatkichlari paydo bo'ladi."
