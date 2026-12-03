# VibeView on Linux

The Linux version is a native GTK 4 application with an OpenGL 3.3 renderer. It shares every scientific
module (MolCore, MolIO, MolBuild, MolAnalysis, MolCompute, MolCommand) with the macOS app. Tested on
Ubuntu 25.10 (GNOME, Wayland, GTK 4.20); Ubuntu 24.04 and other distributions with GTK ≥ 4.10 should work too.

![VibeView on Ubuntu (GTK 4, dark theme) with a Gaussian frequency calculation](screenshots/linux-window.png)

## 1. System packages

```sh
sudo apt install libgtk-4-dev libepoxy-dev libopenblas-dev libcurl4-openssl-dev \
                 libgl-dev libegl-dev ffmpeg
```

- `libopenblas-dev`: fast BLAS for orbital grids (the reference BLAS also works).
- `ffmpeg`: GIF/MP4/MOV animation export.
- Optional programs: `xtb` (geometry optimization: `sudo apt install xtb` or `conda install -c conda-forge xtb`),
  ORCA, Gaussian, Q-Chem (set their paths in Preferences ▸ Programs if they're not on `PATH`).

## 2. Swift toolchain

Install Swift 6.x with [swiftly](https://www.swift.org/install/linux/):

```sh
curl -O https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz
tar zxf swiftly-$(uname -m).tar.gz && ./swiftly init
```

On Ubuntu 25.10, which swift.org doesn't list yet, use the **Ubuntu 24.04** toolchain
(`./swiftly init --platform ubuntu24.04`). The 26.04 build needs a newer glibc. That toolchain's `swift-build` also
needs `libxml2.so.2` and ICU 74, which 25.10 no longer ships. Extract both from the 24.04 packages into a
private folder and add it to `LD_LIBRARY_PATH` only while building:

```sh
mkdir -p ~/swift-compat && cd ~/swift-compat
curl -O http://archive.ubuntu.com/ubuntu/pool/main/libx/libxml2/libxml2_2.9.14+dfsg-1.3ubuntu3.10_amd64.deb
curl -O http://archive.ubuntu.com/ubuntu/pool/main/i/icu/libicu74_74.2-1ubuntu3.1_amd64.deb
for d in *.deb; do dpkg-deb -x $d x; done
export LD_LIBRARY_PATH=~/swift-compat/x/usr/lib/x86_64-linux-gnu
```

The installed VibeView binary does **not** need any of this: the Swift runtime is linked statically and the
app has no libxml2 dependency.

## 3. Build and install

```sh
scripts/linux-build.sh            # release build -> dist/VibeView-<version>-linux-x86_64(.tar.gz)
scripts/linux-install.sh          # installs into ~/.local (menu entry, file types, icon)
vibeview molecule.xyz             # or start "VibeView" from the applications menu
```

- System-wide: `sudo scripts/linux-install.sh --prefix /usr/local`
- Uninstall: `scripts/linux-install.sh --uninstall` (same `--prefix` you installed with)
- The `dist/*.tar.gz` can be copied to another machine with the same distribution and installed with the
  `install.sh` inside it.

AI agents (MCP): the install also puts `vibeview-mcp` in `~/.local/bin` (or `$PREFIX/bin`). Turn on
**Preferences ▸ AI Agents** (off by default), then point your MCP client at it, e.g.
`claude mcp add vibeview -- ~/.local/bin/vibeview-mcp`. See AGENTS.md.

Development: `swift build --build-system native` (Swift 6.4 defaults to the new build system, which doesn't
support GNU ld yet), `swift run VibeView`, `swift run vibeview-check`.

## What changed for Linux

| macOS | Linux |
|---|---|
| SwiftUI / AppKit | GTK 4 (`Sources/VibeViewLinux`, thin Swift layer over the C API, `Sources/LinuxCompat/CGtkShim`) |
| SceneKit / Metal | OpenGL 3.3 core renderer (`Sources/MolRender/GL`): sphere impostors, instanced cylinders, PBR shading, shadows, SSAO, outlines, depth cueing, Cairo overlay for labels/measurements |
| `simd`, Accelerate | `Sources/LinuxCompat/simd`, `Sources/LinuxCompat/Accelerate` (+ system BLAS) |
| ImageIO, AVFoundation | gdk-pixbuf (PNG/JPEG/TIFF), ffmpeg (GIF/MP4/MOV). HEIC isn't available |
| FoundationXML (`XMLParser`) | small built-in XML parser (`Sources/MolIO/LinuxXMLParser.swift`) |
| Swift Charts | Cairo-drawn spectra, energy plots and orbital level diagrams |
| NSWorkspace, Finder, Console.app | `xdg-open`, D-Bus `FileManager1.ShowItems`, the default text editor |
| `~/Library/Application Support/VibeView` | `~/.local/share/VibeView` (XDG) |
| Agent socket `~/Library/Application Support/VibeView/agent.sock` | `$XDG_RUNTIME_DIR/VibeView/agent.sock` (else `~/.local/share/VibeView/agent.sock`) |
| Quick Look extension, DMG | `.desktop` entry, shared-mime-info types, hicolor icons, tarball |

Keyboard shortcuts use Ctrl where macOS uses ⌘ (Ctrl+O open, Ctrl+K command palette, Ctrl+1…6 tools, Ctrl+0 fit…).
In the viewport, Ctrl+click toggles atoms in the selection, Alt+drag pans, and right-click opens the context menu.
Sessions (`.vibeview`) are compatible between macOS and Linux.
