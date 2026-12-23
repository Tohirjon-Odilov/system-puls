#!/usr/bin/env bash
# Puls'ni o'rnatish: ./install.sh     O'chirib tashlash: ./install.sh --uninstall
set -euo pipefail

if [[ "$(uname -s)" == 'Darwin' ]]; then
    exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/macos/install.sh" "$@"
fi

uuid='puls@local'
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/src"
dest="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions/$uuid"

# Yoqilgan kengaytmalar ro'yxatiga qo'shadi yoki undan oladi. Yangi kengaytmani GNOME
# qayta kirmaguncha tanimaydi, shuning uchun `gnome-extensions enable` bu yerda ishlamaydi.
set_enabled() {
    python3 - "$uuid" "$1" <<'PY'
import ast, subprocess, sys
uuid, on = sys.argv[1], sys.argv[2] == 'on'
base = ['gsettings']
def update(key, want):
    raw = subprocess.check_output(base + ['get', 'org.gnome.shell', key], text=True).strip()
    items = ast.literal_eval(raw.removeprefix('@as '))
    new = [x for x in items if x != uuid] + ([uuid] if want else [])
    if new != items:
        subprocess.check_call(base + ['set', 'org.gnome.shell', key, str(new)])
update('enabled-extensions', on)
update('disabled-extensions', False)
PY
}

if [[ "${1:-}" == '--uninstall' ]]; then
    set_enabled off
    rm -rf -- "$dest"
    echo "Puls o'chirib tashlandi."
    exit 0
fi

command -v glib-compile-schemas >/dev/null || {
    echo "glib-compile-schemas topilmadi: sudo apt install libglib2.0-bin" >&2; exit 1; }
rm -rf -- "$dest"
mkdir -p "$dest"
cp -r "$src/." "$dest/"
glib-compile-schemas --strict "$dest/schemas"
set_enabled on
echo "Puls o'rnatildi. Ishga tushishi uchun tizimdan chiqib (Log Out), qayta kiring."
