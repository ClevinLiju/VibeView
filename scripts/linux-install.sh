#!/usr/bin/env bash
# Install (or uninstall) the Linux build of VibeView.
#
#   scripts/linux-install.sh [--prefix DIR] [--from STAGED_DIR] [--rebuild]
#   scripts/linux-install.sh --uninstall [--prefix DIR]
#
# --prefix   install prefix (default ~/.local; use /usr/local with sudo for a system-wide install)
# --from     a tree made by scripts/linux-build.sh (default: dist/VibeView-<version>-linux-<arch>, built if missing)
# --rebuild  run scripts/linux-build.sh first even when a staged tree exists
#
# Layout: $PREFIX/lib/vibeview/{VibeView, vibeview-mcp, VibeView_VibeViewLinux.resources, bundled libs},
# $PREFIX/bin/vibeview and $PREFIX/bin/vibeview-mcp (symlinks; vibeview-mcp is the MCP server for AI agents,
# see Preferences > AI Agents), the .desktop entry, shared-mime-info XML and hicolor icons under $PREFIX/share.
set -euo pipefail

APP_ID=io.github.clevinliju.VibeView
PREFIX="$HOME/.local"
FROM=""
UNINSTALL=0
REBUILD=0
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix) PREFIX="$2"; shift ;;
        --prefix=*) PREFIX="${1#--prefix=}" ;;
        --from) FROM="$2"; shift ;;
        --uninstall) UNINSTALL=1 ;;
        --rebuild) REBUILD=1 ;;
        -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
mkdir -p "$PREFIX"
PREFIX="$(cd "$PREFIX" && pwd)"
LIBDIR="$PREFIX/lib/vibeview"
MANIFEST="$LIBDIR/install-manifest.txt"

refresh_caches() {
    local share="$PREFIX/share"
    if command -v update-mime-database >/dev/null 2>&1 && [ -d "$share/mime/packages" ]; then
        update-mime-database "$share/mime" >/dev/null 2>&1 || echo "warning: update-mime-database failed" >&2
    fi
    if command -v update-desktop-database >/dev/null 2>&1 && [ -d "$share/applications" ]; then
        update-desktop-database -q "$share/applications" 2>/dev/null || true
    fi
    if command -v gtk-update-icon-cache >/dev/null 2>&1 && [ -f "$share/icons/hicolor/index.theme" ]; then
        gtk-update-icon-cache -q -t -f "$share/icons/hicolor" 2>/dev/null || true
    fi
}

# --- Uninstall -------------------------------------------------------------------------------------------------
if [ "$UNINSTALL" = 1 ]; then
    if [ ! -f "$MANIFEST" ]; then
        echo "VibeView is not installed in $PREFIX (no $MANIFEST)" >&2
        exit 1
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "$f" in "$PREFIX"/*) ;; *) continue ;; esac   # never touch anything outside the prefix
        if [ -L "$f" ] || [ -f "$f" ]; then rm -f "$f"; fi
    done < "$MANIFEST"
    rm -rf "$LIBDIR"
    # Remove directories this install created if they are now empty.
    for d in "$PREFIX/share/icons/hicolor/256x256/apps" "$PREFIX/share/icons/hicolor/512x512/apps"; do
        rmdir "$d" 2>/dev/null || true
    done
    refresh_caches
    echo "Uninstalled VibeView from $PREFIX"
    echo "Settings and job folders are kept (~/.config, ~/.local/share/VibeView); remove them by hand if you like."
    exit 0
fi

# --- Find the staged tree --------------------------------------------------------------------------------------
if [ -z "$FROM" ]; then
    if [ -x "$HERE/lib/vibeview/VibeView" ]; then
        FROM="$HERE"                                   # running dist/<name>/install.sh
    else
        ROOT="$(cd "$HERE/.." && pwd)"
        VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
        FROM="$ROOT/dist/VibeView-$VERSION-linux-$(uname -m)"
        if [ "$REBUILD" = 1 ] || [ ! -x "$FROM/lib/vibeview/VibeView" ]; then
            "$ROOT/scripts/linux-build.sh"
        fi
    fi
fi
FROM="$(cd "$FROM" && pwd)"
[ -x "$FROM/lib/vibeview/VibeView" ] || { echo "error: $FROM is not a VibeView build tree" >&2; exit 1; }

# --- Install ---------------------------------------------------------------------------------------------------
echo "==> installing into $PREFIX"
if [ -f "$MANIFEST" ]; then
    # Upgrade: drop the previous copy first.
    "$0" --uninstall --prefix "$PREFIX" >/dev/null || true
fi
mkdir -p "$LIBDIR" "$PREFIX/bin" "$PREFIX/share/applications" "$PREFIX/share/mime/packages"
installed=()

cp -R "$FROM/lib/vibeview/." "$LIBDIR/"
rm -f "$LIBDIR/install-manifest.txt"
chmod 755 "$LIBDIR/VibeView"
ln -sfn "$LIBDIR/VibeView" "$PREFIX/bin/vibeview"
installed+=("$PREFIX/bin/vibeview")
if [ -f "$LIBDIR/vibeview-mcp" ]; then
    chmod 755 "$LIBDIR/vibeview-mcp"
    ln -sfn "$LIBDIR/vibeview-mcp" "$PREFIX/bin/vibeview-mcp"
    installed+=("$PREFIX/bin/vibeview-mcp")
fi

# Desktop entry with an absolute Exec (works even when $PREFIX/bin is not on PATH).
desktop="$PREFIX/share/applications/$APP_ID.desktop"
sed -e "s|^Exec=vibeview|Exec=$PREFIX/bin/vibeview|" -e "s|^TryExec=vibeview|TryExec=$PREFIX/bin/vibeview|" \
    "$FROM/share/applications/$APP_ID.desktop" > "$desktop"
installed+=("$desktop")

install -m 644 "$FROM/share/mime/packages/vibeview-mime.xml" "$PREFIX/share/mime/packages/vibeview-mime.xml"
installed+=("$PREFIX/share/mime/packages/vibeview-mime.xml")

for size in 256 512; do
    src="$FROM/share/icons/hicolor/${size}x${size}/apps/$APP_ID.png"
    [ -f "$src" ] || continue
    d="$PREFIX/share/icons/hicolor/${size}x${size}/apps"
    mkdir -p "$d"
    install -m 644 "$src" "$d/$APP_ID.png"
    installed+=("$d/$APP_ID.png")
done

printf '%s\n' "${installed[@]}" > "$MANIFEST"
refresh_caches

# --- Check -----------------------------------------------------------------------------------------------------
if ! env -u LD_LIBRARY_PATH "$PREFIX/bin/vibeview" --version; then
    echo "error: the installed binary does not start" >&2
    exit 1
fi
case ":$PATH:" in
    *":$PREFIX/bin:"*) ;;
    *) echo "note: $PREFIX/bin is not on your PATH; add it, or start VibeView from the applications menu." ;;
esac
if [ -x "$PREFIX/bin/vibeview-mcp" ]; then
    echo "AI agents (MCP): turn on Preferences > AI Agents, then e.g. claude mcp add vibeview -- $PREFIX/bin/vibeview-mcp"
fi
echo "Installed. Run 'vibeview', or uninstall with: $0 --uninstall --prefix $PREFIX"
