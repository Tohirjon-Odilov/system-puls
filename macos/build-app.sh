#!/usr/bin/env bash
# Puls.app yig'ish (macOS 14+, Apple Silicon va Intel)
set -euo pipefail

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$dir"

if [[ "$(uname -s)" != 'Darwin' ]]; then
    echo "Bu skript faqat macOS'da ishga tushiriladi." >&2
    exit 1
fi

command -v swift >/dev/null || {
    echo "Swift topilmadi. Terminalda 'xcode-select --install' buyrug'ini ishga tushiring." >&2
    exit 1
}

echo "Puls yig'ilmoqda (release)…"
swift build -c release

bin_dir="$(swift build -c release --show-bin-path)"
app_dir="$dir/build/Puls.app"

rm -rf -- "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"

cp "$bin_dir/Puls" "$app_dir/Contents/MacOS/Puls"
cp "$dir/Info.plist" "$app_dir/Contents/Info.plist"
printf 'APPL????' > "$app_dir/Contents/PkgInfo"

# Apple Silicon'da bildirishnomalar va Launch at Login ishlashi uchun ad-hoc imzo
codesign --force --deep --sign - "$app_dir"

echo "Tayyor: $app_dir"
