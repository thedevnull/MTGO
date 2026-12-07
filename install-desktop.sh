#!/usr/bin/env bash
# Creates a desktop menu entry (with icon) that starts MTGO through mtgo.sh.
#
#   ./install-desktop.sh            install / update the shortcut
#   ./install-desktop.sh --remove   remove it
#
# The icon is extracted from your installed MTGO.exe (needs icoutils:
# "sudo pacman -S icoutils", "sudo dnf install icoutils" or
# "sudo apt install icoutils"). Without it, a
# generic game icon is used. Run this after MTGO has been installed once.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA="${MTGO_DATA:-$HOME/.local/share/mtgo-wine}"
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
ICONS="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor"
DESKTOP="$APPS/mtgo-wine.desktop"
ICON_NAME="mtgo-wine"

refresh() {
    update-desktop-database "$APPS" >/dev/null 2>&1 || true
    gtk-update-icon-cache -q "$ICONS" >/dev/null 2>&1 || true
    command -v kbuildsycoca6 >/dev/null && kbuildsycoca6 >/dev/null 2>&1 || true
    command -v kbuildsycoca5 >/dev/null && kbuildsycoca5 >/dev/null 2>&1 || true
}

if [ "${1:-}" = "--remove" ]; then
    rm -f "$DESKTOP"
    find "$ICONS" -name "$ICON_NAME.png" -delete 2>/dev/null || true
    refresh
    echo "Shortcut removed."
    exit 0
fi

icon="applications-games"
exe="$(find "$DATA" -path '*Apps/2.0*' -iname 'MTGO.exe' -print -quit 2>/dev/null || true)"

if [ -n "$exe" ] && command -v wrestool >/dev/null && command -v icotool >/dev/null; then
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    if wrestool -x -t 14 -o "$tmp" "$exe" 2>/dev/null; then
        for ico in "$tmp"/*.ico; do
            [ -e "$ico" ] && icotool -x -o "$tmp" "$ico" 2>/dev/null || true
        done
        # Pick the largest PNG extracted
        best="$(find "$tmp" -name '*.png' -printf '%s %p\n' | sort -rn | head -1 | cut -d' ' -f2-)"
        if [ -n "$best" ]; then
            size="$(file "$best" | grep -oE '[0-9]+ x [0-9]+' | head -1 | cut -d' ' -f1)"
            size="${size:-256}"
            mkdir -p "$ICONS/${size}x${size}/apps"
            cp "$best" "$ICONS/${size}x${size}/apps/$ICON_NAME.png"
            icon="$ICON_NAME"
            echo "Icon extracted from MTGO.exe (${size}x${size})."
        fi
    fi
elif [ -z "$exe" ]; then
    echo "MTGO.exe not found in $DATA (run ./mtgo.sh once first); using a generic icon."
else
    echo "icoutils not installed; using a generic icon."
fi

mkdir -p "$APPS"
cat > "$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=Magic: The Gathering Online
GenericName=Card game
Comment=MTGO on Wine with sound
Exec="$HERE/mtgo.sh" run
Path=$HERE
Icon=$icon
Terminal=false
Categories=Game;CardGame;
StartupWMClass=mtgo.exe
EOF
chmod 644 "$DESKTOP"
refresh

echo "Shortcut installed: $DESKTOP"
echo "Look for \"Magic: The Gathering Online\" in your application menu."
