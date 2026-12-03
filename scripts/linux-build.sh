#!/usr/bin/env bash
# Release build of the GTK 4 VibeView for Linux.
#
#   scripts/linux-build.sh [--debug] [--no-static] [--scratch DIR] [--out DIR]
#
# Produces dist/VibeView-<version>-linux-<arch>/ (and a .tar.gz next to it) laid out like an install prefix:
#   bin/vibeview -> ../lib/vibeview/VibeView, bin/vibeview-mcp -> ../lib/vibeview/vibeview-mcp
#   lib/vibeview/VibeView, lib/vibeview/vibeview-mcp (MCP server for AI agents, Preferences > AI Agents),
#   lib/vibeview/VibeView_VibeViewLinux.resources/, [Swift runtime libs when not static]
#   share/applications, share/mime/packages, share/icons/hicolor/{256x256,512x512}/apps
# scripts/linux-install.sh installs that tree into ~/.local or another prefix.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG=release
STATIC=1
SCRATCH="${SCRATCH:-$ROOT/.build}"
OUT="$ROOT/dist"
APP_ID=io.github.clevinliju.VibeView

while [ $# -gt 0 ]; do
    case "$1" in
        --debug) CONFIG=debug ;;
        --no-static) STATIC=0 ;;
        --scratch) SCRATCH="$2"; shift ;;
        --out) OUT="$2"; shift ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

# --- Toolchain -------------------------------------------------------------------------------------------------
# Prefer a swift on PATH; otherwise a swiftly-managed toolchain (and its env script, which adds compat libs and a
# local GTK sysroot to PKG_CONFIG_PATH on machines without libgtk-4-dev).
find_toolchain() {
    local tc
    for tc in "${SWIFT_TOOLCHAIN:-}" "$HOME"/.local/share/swiftly/toolchains/*; do
        [ -n "$tc" ] && [ -x "$tc/usr/bin/swift" ] || continue
        if [ -f "$tc/vibeview-env.sh" ]; then
            # shellcheck disable=SC1091
            . "$tc/vibeview-env.sh"
        else
            export PATH="$tc/usr/bin:$PATH"
        fi
        return 0
    done
    return 1
}
if ! command -v swift >/dev/null 2>&1 || [ -n "${SWIFT_TOOLCHAIN:-}" ]; then
    find_toolchain || { echo "error: no Swift toolchain found (install one with swiftly, or set SWIFT_TOOLCHAIN)" >&2; exit 1; }
fi
SWIFT_BIN="$(command -v swift)"
TOOLCHAIN="$(cd "$(dirname "$SWIFT_BIN")/.." && pwd)"
echo "==> Swift: $("$SWIFT_BIN" --version 2>&1 | head -1)  ($TOOLCHAIN)"

if ! pkg-config --exists gtk4 2>/dev/null; then
    echo "error: GTK 4 development files not found (sudo apt install libgtk-4-dev libepoxy-dev)" >&2
    exit 1
fi

VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
ARCH="$(uname -m)"
NAME="VibeView-$VERSION-linux-$ARCH"
DEST="$OUT/$NAME"

# The app reads its version from a bundled copy of VERSION.
printf "%s\n" "$VERSION" > "$ROOT/Sources/VibeViewLinux/Resources/VERSION"

# --- Build -----------------------------------------------------------------------------------------------------
ARGS=(build -c "$CONFIG" --build-system native --product VibeView --scratch-path "$SCRATCH")
[ "$STATIC" = 1 ] && ARGS+=(--static-swift-stdlib)
# Runtime libraries copied next to the binary are found through $ORIGIN.
ARGS+=(-Xlinker -rpath -Xlinker '$ORIGIN')
echo "==> swift ${ARGS[*]}"
LOG="$(mktemp)"
status=0
(cd "$ROOT" && LC_ALL=C "$SWIFT_BIN" "${ARGS[@]}") > "$LOG" 2>&1 || status=$?
grep -v 'prohibited flag\|has been deprecated and will be removed\|you may be able to install\|apt-get install libgtk-4-dev' "$LOG" || true
rm -f "$LOG"
[ "$status" = 0 ] || { echo "error: swift build failed (status $status)" >&2; exit 1; }
# MCP server (stdio) that AI agents launch; it talks to the app's agent socket.
MCP_ARGS=("${ARGS[@]}")
for i in "${!MCP_ARGS[@]}"; do [ "${MCP_ARGS[$i]}" = VibeView ] && MCP_ARGS[$i]=vibeview-mcp; done
echo "==> swift ${MCP_ARGS[*]}"
(cd "$ROOT" && LC_ALL=C "$SWIFT_BIN" "${MCP_ARGS[@]}") > /dev/null 2>&1 || { echo "error: building vibeview-mcp failed" >&2; exit 1; }
BIN_DIR="$(cd "$ROOT" && "$SWIFT_BIN" build -c "$CONFIG" --build-system native --scratch-path "$SCRATCH" --show-bin-path)"
EXE="$BIN_DIR/VibeView"
BUNDLE="$BIN_DIR/VibeView_VibeViewLinux.resources"
[ -x "$EXE" ] || { echo "error: build failed ($EXE missing)" >&2; exit 1; }
[ -x "$BIN_DIR/vibeview-mcp" ] || { echo "error: build failed ($BIN_DIR/vibeview-mcp missing)" >&2; exit 1; }
[ -d "$BUNDLE" ] || { echo "error: resource bundle missing ($BUNDLE)" >&2; exit 1; }

# --- Stage -----------------------------------------------------------------------------------------------------
echo "==> staging $DEST"
rm -rf "$DEST"
mkdir -p "$DEST/bin" "$DEST/lib/vibeview" "$DEST/share/applications" "$DEST/share/mime/packages"
cp "$EXE" "$DEST/lib/vibeview/VibeView"
cp "$BIN_DIR/vibeview-mcp" "$DEST/lib/vibeview/vibeview-mcp"
cp -R "$BUNDLE" "$DEST/lib/vibeview/"
if [ "$CONFIG" = release ]; then
    strip --strip-unneeded "$DEST/lib/vibeview/VibeView" 2>/dev/null || true
    strip --strip-unneeded "$DEST/lib/vibeview/vibeview-mcp" 2>/dev/null || true
fi
ln -s ../lib/vibeview/VibeView "$DEST/bin/vibeview"
ln -s ../lib/vibeview/vibeview-mcp "$DEST/bin/vibeview-mcp"
cp "$ROOT/data/$APP_ID.desktop" "$DEST/share/applications/"
cp "$ROOT/data/vibeview-mime.xml" "$DEST/share/mime/packages/"
cp "$ROOT/LICENSE" "$DEST/lib/vibeview/LICENSE"

# Icons: hicolor 256 and 512 from docs/icon.png (512x512).
ICON_SRC="$ROOT/docs/icon.png"
for size in 256 512; do
    d="$DEST/share/icons/hicolor/${size}x${size}/apps"
    mkdir -p "$d"
    if command -v magick >/dev/null 2>&1; then magick "$ICON_SRC" -resize "${size}x${size}" "$d/$APP_ID.png"
    elif command -v convert >/dev/null 2>&1; then convert "$ICON_SRC" -resize "${size}x${size}" "$d/$APP_ID.png"
    elif command -v gdk-pixbuf-thumbnailer >/dev/null 2>&1; then gdk-pixbuf-thumbnailer -s "$size" "$ICON_SRC" "$d/$APP_ID.png"
    else cp "$ICON_SRC" "$d/$APP_ID.png"
    fi
done

# --- Runtime libraries -----------------------------------------------------------------------------------------
# Any library still resolved from the toolchain (dynamic stdlib, or compat libs such as ICU 74 / libxml2.so.2) is
# copied next to the binary; the $ORIGIN rpath finds it there.
copy_toolchain_libs() {
    local f="$1" lib path
    ldd "$f" 2>/dev/null | awk '/=>/ { print $1, $3 }' | while read -r lib path; do
        case "$path" in
            "$TOOLCHAIN"/*|"$HOME"/.local/share/swiftly/*)
                if [ ! -e "$DEST/lib/vibeview/$lib" ]; then
                    cp -L "$path" "$DEST/lib/vibeview/$lib"
                    echo "    bundled $lib"
                    copy_toolchain_libs "$DEST/lib/vibeview/$lib"
                fi ;;
        esac
    done
}
copy_toolchain_libs "$DEST/lib/vibeview/VibeView"
copy_toolchain_libs "$DEST/lib/vibeview/vibeview-mcp"
# Bundled libs must also find each other through $ORIGIN.
if command -v patchelf >/dev/null 2>&1; then
    for so in "$DEST"/lib/vibeview/*.so*; do [ -f "$so" ] && patchelf --set-rpath '$ORIGIN' "$so" 2>/dev/null || true; done
fi

# Verify: nothing may resolve into the toolchain, and nothing may be missing.
LEAKS="$(env -u LD_LIBRARY_PATH ldd "$DEST/lib/vibeview/VibeView" "$DEST/lib/vibeview/vibeview-mcp" | grep -E "not found|$TOOLCHAIN|swiftly" || true)"
if [ -n "$LEAKS" ]; then
    echo "error: unresolved or toolchain libraries remain:" >&2; echo "$LEAKS" >&2; exit 1
fi
echo "==> libraries OK ($(env -u LD_LIBRARY_PATH ldd "$DEST/lib/vibeview/VibeView" | wc -l) system libs, $(find "$DEST/lib/vibeview" -maxdepth 1 -name '*.so*' | wc -l) bundled)"

# Smoke test (no display needed).
if ! env -u LD_LIBRARY_PATH "$DEST/bin/vibeview" --version; then
    echo "error: the staged binary does not start" >&2; exit 1
fi
if ! env -u LD_LIBRARY_PATH "$DEST/bin/vibeview-mcp" --version; then
    echo "error: the staged vibeview-mcp does not start" >&2; exit 1
fi

cp "$ROOT/scripts/linux-install.sh" "$DEST/install.sh"
chmod +x "$DEST/install.sh"
tar -C "$OUT" -czf "$OUT/$NAME.tar.gz" "$NAME"
echo "==> $DEST"
echo "==> $OUT/$NAME.tar.gz"
echo "Install with: scripts/linux-install.sh  (or: $DEST/install.sh --from \"$DEST\")"
