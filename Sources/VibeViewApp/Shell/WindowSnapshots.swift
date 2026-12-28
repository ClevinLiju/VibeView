import SwiftUI
import AppKit
import ObjectiveC
import SceneKit
import MolCore
import MolBuild
import MolRender

/// Developer aid for headless UI review: with `VIBEVIEW_SNAPSHOT_DIR` set, every window is written to
/// `<dir>/window-<n>.png` a few seconds after launch (SceneKit views are composited via `snapshot()`).
@MainActor private var settingsDemoWindow: NSWindow?

@MainActor
enum WindowSnapshots {
    static func scheduleIfRequested() {
        guard let dir = AppEnv.value("SNAPSHOT_DIR") else { return }
        let delay = Double(AppEnv.value("SNAPSHOT_DELAY") ?? "") ?? 6
        let url = URL(fileURLWithPath: dir)
        if AppEnv.isSet("GALLERY") {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if let ed = EditorRegistry.live.last { UIGallery.capture(to: url, editor: ed) }
            }
        }
        if AppEnv.value("README_SHOTS") != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { _ = ReadmeShots.runIfRequested(dir: url) }
            return
        }
        if let f = AppEnv.value("LEAKTEST") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { SelfTest.leakTest(file: URL(fileURLWithPath: f), dir: url) }
            return
        }
        if AppEnv.isSet("SELFTEST") {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { SelfTest.run(dir: url) }
        } else {
            if AppEnv.isSet("COLOR_DEMO") {
                // Custom atom colours and a custom background, with one coloured atom selected (inspector row).
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 2) {
                    guard let ed = EditorRegistry.live.last, ed.molecule.atoms.count > 2 else { return }
                    let carbons = ed.atomsOfElement(6)
                    ed.setAtomColor(carbons, SIMD3(1.0, 0.55, 0.10))
                    if let o = ed.atomsOfElement(8).first { ed.setAtomColor([o], SIMD3(0.20, 0.45, 0.95)) }
                    ed.renderOptions.backgroundColor = RGBA(0.93, 0.94, 0.97)
                    if let c = carbons.min() { ed.selection = [c] }
                }
            }
            if let cmd = AppEnv.value("SNAPSHOT_CMD") {
                // A console command (or several, ';'-separated) run before the snapshot.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 3) {
                    guard let ed = EditorRegistry.live.last else { return }
                    ed.console.input = cmd; ed.console.submit()
                }
            }
            if let file = AppEnv.value("COLLECTION_DEMO") {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 5) {
                    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                    w.title = "Collection"
                    w.contentView = NSHostingView(rootView: CollectionView(url: URL(fileURLWithPath: file)))
                    w.makeKeyAndOrderFront(nil)
                    settingsDemoWindow = w
                }
            }
            if let files = AppEnv.value("ENERGY_DEMO") {
                // Energy diagram window with the given output files (comma-separated), optional labels "a|b|c".
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 4) {
                    let model = EnergyDiagramModel.shared
                    model.add(files.split(separator: ",").map { URL(fileURLWithPath: String($0)) })
                    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
                    w.title = "Energy Diagram"
                    w.contentView = NSHostingView(rootView: EnergyDiagramView())
                    w.makeKeyAndOrderFront(nil)
                    settingsDemoWindow = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        if let labels = AppEnv.value("ENERGY_LABELS")?.split(separator: "|") {
                            for (k, l) in labels.enumerated() where model.entries.indices.contains(k) { model.entries[k].label = String(l) }
                        }
                        if let t = AppEnv.value("ENERGY_TITLE") { model.title = t }
                    }
                }
            }
            if let sheet = AppEnv.value("FRAGMENT_SHEET") { FragmentThumbnails.writeContactSheet(to: sheet) }
            if let t = AppEnv.value("TOOL") {
                // Active tool (EditorTool raw value) for checking its inspector card; VIBEVIEW_HIDE_INSPECTOR=1 too.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 2) {
                    guard let ed = EditorRegistry.live.last else { return }
                    if let tool = EditorTool(rawValue: t) { ed.tool = tool }
                    if AppEnv.isSet("HIDE_INSPECTOR") { ed.showInspector = false }
                    if let tab = AppEnv.value("RIGHT_TAB") { UserDefaults.standard.set(tab, forKey: "vibeview.rightSidebar.tab") }
                    if let s = AppEnv.value("SELECT") { ed.selection = Set(s.split(separator: ",").compactMap { Int($0).map { $0 - 1 } }) }
                }
            }
            if AppEnv.isSet("SHOT") {
                // README shots (scripts/readme-shots.sh): window size, results tab and panels, set after SNAPSHOT_CMD ran.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 1.5) {
                    guard let ed = EditorRegistry.live.last else { return }
                    NSApp.activate(ignoringOtherApps: true)
                    if let look = AppEnv.value("ORBITAL_LOOK"), let m = OrbitalLook.modes.first(where: { "\($0)" == look }) {
                        ed.orbitalLook.mode = m   // this window only; not saved to preferences
                    }
                    if let sz = AppEnv.value("WINDOW_SIZE")?.split(separator: "x").compactMap({ Double($0) }), sz.count == 2,
                       let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.contentView != nil && $0.title != "Settings" }) {
                        w.setContentSize(NSSize(width: sz[0], height: sz[1])); w.center(); w.makeKeyAndOrderFront(nil)
                        if !AppEnv.isSet("KEEP_VIEW") { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ed.fitView() } }
                    }
                    // Activate again just before the capture (a background launch doesn't always keep focus).
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                        NSRunningApplication.current.activate(options: [.activateAllWindows])
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    if let t = AppEnv.value("RESULTS_TAB"), let tab = ResultsTab(rawValue: t) { ed.resultsTab = tab; ed.showResults = true }
                    if AppEnv.isSet("HIDE_RESULTS") { ed.showResults = false }
                    if AppEnv.isSet("SHOW_LAYERS") { ed.showLayers = true }
                    if AppEnv.isSet("HIDE_LIBRARY") { ed.showLibrary = false }
                }
            }
            if AppEnv.isSet("FRAGMENT_SEED") && AppEnv.isSet("FRAGMENTS_DIR") {   // never touches the real library
                // My Fragments demo (use with VIBEVIEW_FRAGMENTS_DIR=<temp>): two saved fragments and a pinned one.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 3) {
                    let store = MyFragmentsStore.shared
                    if let boc = try? SMILES3D.build("CC(C)(C)OC=O"), let f = try? UserFragments.make(id: "user-demo-boc", name: "Boc group", from: boc, selection: []) {
                        let ald = boc.atoms.indices.first { i in boc.atoms[i].atomicNumber == 6 && boc.buildNeighbors(of: i).contains { boc.atoms[$0].atomicNumber == 8 } && boc.buildNeighbors(of: i).contains { boc.atoms[$0].atomicNumber == 1 } }
                        try? store.write(ald.flatMap { UserFragments.withAnchor(f, $0) } ?? f)
                    }
                    if let m = try? SMILES3D.build("CC"), let f = try? UserFragments.make(id: "user-demo-methyl", name: "Methyl (cut)", from: m, selection: [0, 2, 3, 4]) { try? store.write(f) }
                    if let b = FragmentLibrary.all.first(where: { $0.name == "Benzene" }) { store.pin(b.id) }   // test key (FRAGMENTS_DIR)
                    if AppEnv.isSet("FRAGMENT_REANCHOR") {
                        // After the sidebar has drawn: move the Boc group's attachment to a methyl carbon (checks the
                        // thumbnail redraws).
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            guard let f = store.saved.first(where: { $0.id == "user-demo-boc" }) else { return }
                            let me = UserFragments.anchorCandidates(f).first { i in f.molecule.atoms[i].atomicNumber == 6 && f.molecule.buildNeighbors(of: i).filter { f.molecule.atoms[$0].atomicNumber == 1 }.count == 3 }
                            if let me { try? store.setAnchor(f.id, me) }
                        }
                    }
                }
            }
            if AppEnv.isSet("OPEN_SETTINGS") {
                // The real Settings scene (glass chrome included), with each window's number on stderr for
                // `screencapture -l`.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    NSApp.activate(ignoringOtherApps: true)
                    if let app = NSApp.mainMenu?.items.first?.submenu,
                       let item = app.items.first(where: { $0.keyEquivalent == "," }) {
                        app.performActionForItem(at: app.index(of: item))
                    } else {
                        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        for w in NSApp.windows where w.isVisible { FileHandle.standardError.write("WINDOW \(w.windowNumber) \(w.title)\n".data(using: .utf8)!) }
                    }
                }
            }
            if AppEnv.isSet("DISPLAY_DEMO") {
                // The ⋯ display popover, for checking its switches.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 3) {
                    guard let ed = EditorRegistry.live.last else { return }
                    if AppEnv.isSet("LOOK_ALL") {
                        // Every effect on, for checking the sliders and how they render.
                        ed.renderOptions.depthCueing = true; ed.renderOptions.depthOfField = true
                        ed.renderOptions.outline = true; ed.renderOptions.shadows = true; ed.renderOptions.ambientOcclusion = true
                        if AppEnv.isSet("LOOK_EXTREME") {
                            ed.renderOptions.outlineColor = RGBA(1, 0.1, 0.1); ed.renderOptions.outlineWidth = 4
                            ed.renderOptions.depthBlurStrength = 1
                            ed.renderOptions.fogStrength = 1; ed.renderOptions.fogPosition = 0
                        }
                    }
                    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 330, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
                    w.title = "Display"
                    w.contentView = NSHostingView(rootView: DisplayPopover(editor: ed).preferredColorScheme(InterfaceStyle.current.colorScheme).tint(InterfaceStyle.current.tint))
                    w.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    settingsDemoWindow = w
                }
            }
            if AppEnv.isSet("SETTINGS_DEMO") {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 3) {
                    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540), styleMask: [.titled, .closable], backing: .buffered, defer: false)
                    w.title = "Settings"
                    w.contentView = NSHostingView(rootView: PreferencesView())
                    w.makeKeyAndOrderFront(nil)
                    settingsDemoWindow = w
                }
            }
            if let f = AppEnv.value("MEASURED_DEMO") {
                // A measured IR spectrum over the calculated one, or (MEASURED_DEMO=si) the supporting information sheet.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 2) {
                    guard let ed = EditorRegistry.live.last(where: { $0.result != nil }) else { return }
                    if f == "si" { ed.showSupportingInfo = true } else { ed.loadMeasuredSpectrum(URL(fileURLWithPath: f), kind: .ir) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { captureSheets(to: URL(fileURLWithPath: AppEnv.value("SNAPSHOT_DIR") ?? NSTemporaryDirectory())) }
            }
            if AppEnv.isSet("SKETCH_DEMO") {
                // The 2D editor: benzene, a grown side chain ending in a C=O, and an NH3+ group.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 3) {
                    guard let ed = EditorRegistry.live.last else { return }
                    ed.showDrawing = true
                    let m = ed.drawingModel
                    m.mode = .edit
                    let k = m.sketch
                    k.tool = .ring(6, aromatic: true); k.click(at: Vec2(-1.5, 0))
                    k.tool = .draw
                    let east = k.points.indices.max { k.points[$0].x < k.points[$1].x }!
                    k.click(at: k.points[east])                  // grow
                    k.click(at: k.points.last!)                  // grow again
                    let tip = k.points.count - 1
                    k.click(at: k.points[tip])                   // third chain atom
                    k.tool = .element(8); k.click(at: k.points.last!)   // → O
                    // C=O: click the last bond with the double-bond tool
                    k.tool = .bond(.double)
                    let b = k.molecule.bonds.last!
                    k.click(at: (k.points[b.a] + k.points[b.b]) / 2)
                    k.tool = .element(7); k.click(at: k.points[tip])     // middle carbon → N
                    k.tool = .charge(1); k.click(at: k.points[tip])
                    let ring = k.points.indices.filter { k.molecule.neighbors(of: $0).count == 2 }.min { k.points[$0].x < k.points[$1].x }!
                    k.tool = .draw; k.click(at: k.points[ring])
                    k.setLabel(k.points.count - 1, "R1")
                    FileHandle.standardError.write(Data("sketch SMILES: \(k.smiles ?? "nil")\n".utf8))
                }
            }
            if AppEnv.isSet("MODIFY_DEMO") {
                // Right-click ▸ Modify Angle (or, with MODIFY_DEMO=dihedral, Dihedral): open its Gauge row and drag the slider.
                DispatchQueue.main.asyncAfter(deadline: .now() + delay - 2) {
                    guard let ed = EditorRegistry.live.last, let b = ed.molecule.bonds.first,
                          let c = ed.molecule.neighbors(of: b.b).first(where: { $0 != b.a }) else { return }
                    // MODIFY_DEMO=dihedral extends the chain by one atom.
                    let m = ed.molecule
                    let quad: [Int]? = m.bonds.lazy.compactMap { bc -> [Int]? in
                        guard let a = m.neighbors(of: bc.a).first(where: { $0 != bc.b }),
                              let d = m.neighbors(of: bc.b).first(where: { $0 != bc.a && $0 != a }) else { return nil }
                        return [a, bc.a, bc.b, d]
                    }.first
                    if AppEnv.value("MODIFY_DEMO") == "dihedral", let q = quad {
                        ed.beginGauge(.dihedral, atoms: q)
                    } else {
                        ed.beginGauge(.angle, atoms: [b.a, b.b, c])
                    }
                    if let g = ed.gauge {
                        ed.dragGauge(to: GeometryModify.value(ed.molecule, g.atoms) + 15)
                        ed.commitGaugeDrag()
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { capture(to: url) }
        }
    }

    static func capture(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Inventory of every window, to tell real document windows from framework-internal ones.
        let inventory = NSApp.windows.enumerated().map { n, w in
            "\(n)\t\(type(of: w))\tvisible=\(w.isVisible)\tonScreen=\(w.isOnActiveSpace)\talpha=\(w.alphaValue)\tlevel=\(w.level.rawValue)\tframe=\(NSStringFromRect(w.frame))\ttitle=\(w.title)"
        }.joined(separator: "\n")
        try? (inventory + "\n").write(to: dir.appendingPathComponent("windows.txt"), atomically: true, encoding: .utf8)
        for (n, w) in NSApp.windows.enumerated() where w.isVisible {
            guard let rep = composite(w), let png = rep.representation(using: .png, properties: [:]) else { continue }
            try? png.write(to: dir.appendingPathComponent("window-\(n)-\(w.title.replacingOccurrences(of: "/", with: "-")).png"))
        }
        // VIBEVIEW_SNAPSHOT_SYSTEM=1: also the window exactly as the window server shows it (glass sidebars, vibrancy),
        // which redrawing views into an image can't reproduce. An app may capture its own windows without permission.
        if AppEnv.isSet("SNAPSHOT_SYSTEM") {
            // layout diagnostics: panel flags and where the 3-D views and split views sit
            var diag: [String] = []
            for ed in EditorRegistry.live {
                diag.append("editor showLibrary=\(ed.showLibrary) showInspector=\(ed.showInspector)")
                let v = ed.viewport.renderer.view
                diag.append("scnView frameInWindow=\(NSStringFromRect(v.convert(v.bounds, to: nil))) window=\(NSStringFromRect(v.window?.contentView?.bounds ?? .zero))")
            }
            for w in NSApp.windows where w.isVisible {
                for sv in allSubviews(w.contentView ?? NSView()) where sv is NSSplitView {
                    let sp = sv as! NSSplitView
                    diag.append("split vertical=\(sp.isVertical) frame=\(NSStringFromRect(sp.convert(sp.bounds, to: nil))) panes=\(sp.arrangedSubviews.map { NSStringFromRect($0.frame) + ($0.isHidden ? "(hidden)" : "") })")
                }
            }
            try? diag.joined(separator: "\n").write(to: dir.appendingPathComponent("layout.txt"), atomically: true, encoding: .utf8)
            for (n, w) in NSApp.windows.enumerated() where w.isVisible {
                guard let cg = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(w.windowNumber), [.boundsIgnoreFraming, .bestResolution]),
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
                try? png.write(to: dir.appendingPathComponent("system-\(n)-\(w.title.replacingOccurrences(of: "/", with: "-")).png"))
            }
        }
    }

    private static func allSubviews(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(allSubviews) }

    /// The whole window with its 3-D views filled in. `cacheDisplay` paints each SCNView's area as a flat
    /// placeholder colour, so every pixel there that still shows that colour is replaced by the scene's own
    /// snapshot, and pixels that differ (SwiftUI overlays such as the info card) are kept.
    static func composite(_ w: NSWindow) -> NSBitmapImageRep? {
        guard let root = w.contentView?.superview ?? w.contentView else { return nil }
        let b = root.bounds
        guard let rep = root.bitmapImageRepForCachingDisplay(in: b) else { return nil }
        root.cacheDisplay(in: b, to: rep)
        let scale = CGFloat(rep.pixelsWide) / max(b.width, 1)
        for v in allSubviews(root).compactMap({ $0 as? SCNView }) where !v.isHiddenOrHasHiddenAncestor {
            var r = v.convert(v.bounds, to: root)
            if !root.isFlipped { r.origin.y = b.height - r.maxY }      // bitmap rows run top-down
            let px = Int((r.minX * scale).rounded()), py = Int((r.minY * scale).rounded())
            let pw = Int((r.width * scale).rounded()), ph = Int((r.height * scale).rounded())
            guard pw > 8, ph > 8, let scene = bitmap(of: v.snapshot(), width: pw, height: ph) else { continue }
            func windowPixel(_ x: Int, _ y: Int) -> [Int] {
                var p = [Int](repeating: 0, count: 4); rep.getPixel(&p, atX: x, y: y); return p
            }
            // Placeholder colour: the most common value among a few interior samples.
            var counts: [[Int]: Int] = [:]
            for fx in stride(from: 0.1, through: 0.9, by: 0.2) {
                for fy in stride(from: 0.1, through: 0.9, by: 0.2) {
                    counts[windowPixel(px + Int(Double(pw) * fx), py + Int(Double(ph) * fy)), default: 0] += 1
                }
            }
            guard let key = counts.max(by: { $0.value < $1.value })?.key else { continue }
            var p = [Int](repeating: 0, count: 4), s = [Int](repeating: 0, count: 4)
            for y in 0..<ph where py + y < rep.pixelsHigh {
                for x in 0..<pw where px + x < rep.pixelsWide {
                    rep.getPixel(&p, atX: px + x, y: py + y)
                    guard abs(p[0] - key[0]) <= 2, abs(p[1] - key[1]) <= 2, abs(p[2] - key[2]) <= 2 else { continue }
                    scene.getPixel(&s, atX: x, y: y)
                    s[3] = 255
                    rep.setPixel(&s, atX: px + x, y: py + y)
                }
            }
        }
        return rep
    }

    /// `image` redrawn into an RGBA bitmap of exactly `width`×`height` pixels, in the window bitmap's layout.
    private static func bitmap(of image: NSImage, width: Int, height: Int) -> NSBitmapImageRep? {
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return out
    }
}

/// Scripted end-to-end exercise of the editor through the real renderer (clicks via `performClick`).
@MainActor
enum SelfTest {
    /// VIBEVIEW_LEAKTEST=<file>: opens the file, shows an orbital, closes the window, and reports whether its editor
    /// (with the wavefunction, grids and surfaces it holds) was freed. Written to `leaktest.txt` in the snapshot folder.
    static func leakTest(file: URL, dir: URL) {
        let before = Set(EditorRegistry.live.map(ObjectIdentifier.init))
        DocumentOpener.open(file)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            guard let ed = EditorRegistry.live.first(where: { !before.contains(ObjectIdentifier($0)) }) else {
                try? "FAIL the document did not open".write(to: dir.appendingPathComponent("leaktest.txt"), atomically: true, encoding: .utf8); return
            }
            if !AppEnv.isSet("LEAKTEST_PLAIN"), let homo = ed.result?.orbitals.filter({ $0.occupied }).map(\.index).max() {
                ed.activeOrbitalIndex = homo; ed.keepOrbital(homo)
            }
            weak var weakEd = ed
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                let doc = NSDocumentController.shared.documents.first { $0.windowControllers.contains { $0.window == weakEd?.viewport.renderer.view.window } }
                doc?.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + (AppEnv.value("LEAKTEST_WAIT").flatMap(Double.init) ?? 5)) {
                    let alive = weakEd != nil
                    let text = "editor freed after close: \(!alive)\nlive editors: \(EditorRegistry.live.count)\n"
                    try? text.write(to: dir.appendingPathComponent("leaktest.txt"), atomically: true, encoding: .utf8)
                }
            }
        }
    }

    static func run(dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var log: [String] = []
        func say(_ s: String) { log.append(s) }
        guard let ed = EditorRegistry.live.last else { say("FAIL no editor"); write(log, dir); return }
        let r = ed.viewport.renderer
        // Autosave of read-only documents (ReadOnlyAutosave): the document class, its type and what autosave would use.
        for d in NSDocumentController.shared.documents {
            let sel = #selector(getter: NSDocument.autosavingFileType)
            let overrides = class_getMethodImplementation(type(of: d), sel) != class_getMethodImplementation(NSDocument.self, sel)
            say("document \(String(describing: type(of: d))) type=\(d.fileType ?? "-") autosaving=\(d.autosavingFileType ?? "nil (off)") classOverrides=\(overrides)")
        }
        if !ed.molecule.atoms.isEmpty {   // a document was opened: exercise the results side instead
            say("loaded \(ed.molecule.formula) steps=\(ed.result?.steps.count ?? 0) modes=\(ed.result?.normalModes.count ?? 0) orbitals=\(ed.result?.orbitals.count ?? 0) excited=\(ed.result?.excitedStates.count ?? 0) wavefunction=\(ed.wavefunction != nil)")
            if let homo = ed.result?.orbitals.filter({ $0.occupied && $0.spin != .beta }).map(\.index).max() { ed.activeOrbitalIndex = homo }
            if let modes = ed.result?.normalModes, !modes.isEmpty { ed.activeModeIndex = modes.count - 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                say("orbital status: \(ed.orbitalStatus); surfaces=\(r.isosurfaces.count) vib playing=\(r.vibration.isPlaying)")
                var o = ImageExportOptions(); o.widthPoints = 640; o.heightPoints = 480
                try? r.exportImage(to: dir.appendingPathComponent("results-view.png"), options: o)
                WindowSnapshots.capture(to: dir); write(log, dir)
            }
            return
        }
        let c = CGPoint(x: r.view.bounds.midX, y: r.view.bounds.midY)
        ed.tool = .build; ed.payload = .element(6)
        r.performClick(at: c)
        say("place C: \(ed.molecule.formula) atoms=\(ed.molecule.atoms.count)")
        // grow: click on the carbon (atom 0) — find its screen point
        func screen(_ i: Int) -> CGPoint {
            let p = ed.molecule.atoms[i].position
            let v = r.view.projectPoint(SCNVector3(p.x, p.y, p.z))
            return CGPoint(x: v.x, y: v.y)
        }
        r.performClick(at: screen(0))
        say("click C with C (replace in place = no change): \(ed.molecule.formula)")
        ed.payload = .element(8)
        if let c2 = ed.molecule.atoms.indices.last(where: { ed.molecule.atoms[$0].atomicNumber == 6 }) { r.performClick(at: screen(c2)) }
        say("click C with O (replace C by O): \(ed.molecule.formula)")
        ed.payload = .fragment("phenyl")
        if let h = ed.molecule.atoms.indices.first(where: { ed.molecule.atoms[$0].atomicNumber == 1 }) { r.performClick(at: screen(h)) }
        say("attach phenyl on H: \(ed.molecule.formula)")
        // change element via inspector path + bond order cycle
        if let o = ed.molecule.atoms.indices.first(where: { ed.molecule.atoms[$0].atomicNumber == 8 }) {
            ed.apply("Change Element") { BuildOps.setElement(&$0, atom: o, to: 7) }
            say("O→N: \(ed.molecule.formula)")
        }
        ed.addHydrogens(); say("add H: \(ed.molecule.formula)")
        let n = ed.molecule.atoms.count
        ed.undo(); say("undo: atoms \(ed.molecule.atoms.count) (was \(n)), canRedo=\(ed.canRedo)")
        ed.redo(); say("redo: atoms \(ed.molecule.atoms.count)")
        // measure tool
        ed.tool = .measure; ed.measurePicks = []
        r.performClick(at: screen(0)); r.performClick(at: screen(1))
        say("measure picks \(ed.measurePicks) distance \(ed.measurePicks.count == 2 ? String(format: "%.3f", ed.molecule.distance(ed.measurePicks[0], ed.measurePicks[1])) : "-")")
        // Gauge row: a drag is one undo step, undo restores it and keeps the row, ✕ and leaving the tool close it
        if ed.measurePicks.count == 2 {
            let p = ed.measurePicks, start = ed.molecule, steps = ed.undoCount
            func d() -> String { String(format: "%.3f", GeometryModify.value(ed.molecule, p)) }
            say("gauge open=\(ed.gauge?.atoms == p) highlight=\(ed.gaugeHighlight.count) selection=\(ed.selection.count)")
            for v in [1.6, 1.8, 2.0] { ed.dragGauge(to: v) }
            ed.commitGaugeDrag()
            say("gauge drag: \(d()) (want 2.000), undo steps +\(ed.undoCount - steps) (want 1)")
            ed.undo()
            say("gauge undo: restored=\(ed.molecule == start) row open=\(ed.gauge != nil) picks=\(ed.measurePicks == p)")
            ed.dragGauge(to: 2.2); ed.undo()
            say("gauge undo mid-drag: restored=\(ed.molecule == start) dragging=\(ed.gauge?.drag != nil)")
            ed.tool = .rotate
            say("gauge leave tool: closed=\(ed.gauge == nil && ed.gaugeHighlight.isEmpty) monitors=\(ed.monitors.count)")
            ed.beginGauge(.distance, atoms: p.reversed())
            say("gauge reversed atoms: monitors=\(ed.monitors.count) (want 1) open=\(ed.gauge != nil) tool=\(ed.tool)")
            ed.monitors = []
            say("gauge cleared: closed=\(ed.gauge == nil) picks=\(ed.measurePicks.count)")
        }
        // select tool
        ed.tool = .select; r.performClick(at: screen(0)); say("select: \(ed.selection.sorted())")
        // Delete key in the focused 3-D view (synthesized Backspace through NSApp.sendEvent → event monitor)
        let before = ed.molecule.atoms.count
        if let h = ed.molecule.atoms.indices.last(where: { ed.molecule.atoms[$0].atomicNumber == 1 }) { ed.selection = [h] }
        r.view.window?.makeFirstResponder(r.view)
        if let w = r.view.window, let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                             windowNumber: w.windowNumber, context: nil, characters: "\u{7F}",
                                                             charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51) {
            NSApp.sendEvent(key)
        }
        say("delete key: atoms \(before) → \(ed.molecule.atoms.count), undo name \(ed.undoActionName ?? "-")")
        ed.undo(); say("undo delete: atoms \(ed.molecule.atoms.count)")
        // console delete
        let con = ed.console
        con.input = "select H"; con.submit()
        let nh = ed.selection.count
        con.input = "delete"; con.submit()
        say("console delete (\(nh) H selected): \(ed.molecule.formula); last line: \(con.lines.last?.text ?? "")")
        con.input = "undo"; con.submit(); say("console undo: \(ed.molecule.formula)")
        // context menu contents
        ed.selection = [0]
        say("context menu: " + ViewportContextMenu.make(editor: ed).items.map { $0.isSeparatorItem ? "|" : $0.title + ($0.isEnabled ? "" : "(off)") }.joined(separator: ", "))
        // paste over a hydrogen: a methoxy group from elsewhere, joined where it was cut
        do {
            var anisole = try SMILES3D.build("COc1ccccc1")
            anisole.title = ""
            let o = anisole.atoms.firstIndex { $0.atomicNumber == 8 }!
            let methyl = anisole.neighbors(of: o).first { anisole.neighbors(of: $0).count == 4 }!
            CopiedFragment.remember(anisole, selection: Set([o, methyl] + anisole.neighbors(of: methyl)))
            ed.selection = Set([ed.molecule.atoms.lastIndex { $0.atomicNumber == 1 } ?? 0])
            let was = ed.molecule.formula, ok = ed.pasteReplacing()
            say("paste over H: \(ok) \(was) → \(ed.molecule.formula) (want +C +O +2H), selected \(ed.selection.count); \(ed.statusMessage)")
            ed.undo(); say("undo paste over: \(ed.molecule.formula == was)")
            let c = ed.molecule.atoms.firstIndex { $0.atomicNumber == 6 } ?? 0
            say("paste over C: \(ed.pasteReplacing(atom: c)) (want false); \(ed.statusMessage)")
        } catch { say("FAIL paste over \(error)") }
        // labels in the 2D sketch
        do {
            let s = SketchModel()
            s.load(try Depictor.depict(smiles: "CCO"))
            s.setLabel(0, " R1 "); s.setLabel(2, "OTs")
            let b = s.build
            let shown: [String] = (b?.labels ?? [:]).keys.sorted().map { k in "\(k + 1)=\(b!.labels[k]!)" }
            say("sketch labels: \(b?.smiles ?? "-") \(shown) z=\(s.molecule.atoms.map(\.atomicNumber))")
            s.setLabel(2, ""); say("label removed: \(s.smiles ?? "-") (want the O back)")
            s.undo(); s.undo(); say("undo label: \(s.molecule.atoms.map { $0.pseudoLabel ?? "-" }), smiles \(s.smiles ?? "-")")
        } catch { say("FAIL sketch \(error)") }
        // the question of Ask me mode: Allow, Don't Allow, and withdrawn
        for (k, name) in ["allow", "refuse", "withdraw"].enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 12 + Double(k) * 1.5) {
                ed.showCalcSetup = false   // its sheet would come first
                guard let w = r.view.window else { return }
                let q = AgentQuestion(command: "save x.xyz", reason: "writes files", in: w) { a in
                    let u = dir.appendingPathComponent("selftest-ask.txt")
                    let old = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
                    try? (old + "\(name): \(a)\n").write(to: u, atomically: true, encoding: .utf8)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if k == 2 { q.withdraw(); return }
                    func all(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(all) }
                    let views: [NSView] = w.attachedSheet?.contentView.map(all) ?? []
                    let buttons = views.compactMap { $0 as? NSButton }
                    buttons.first { $0.title == (k == 0 ? "Allow" : "Don’t Allow") }?.performClick(nil)
                }
            }
        }
        // save + export
        do {
            let com = dir.appendingPathComponent("selftest.com")
            try IOBridge.write(ed.molecule, ext: "com").write(to: com)
            let back = try IOBridge.read(url: com)
            say("save/reload com: \(back.molecule.formula)")
            var o = ImageExportOptions(); o.widthPoints = 640; o.heightPoints = 480
            try r.exportImage(to: dir.appendingPathComponent("selftest-export.png"), options: o)
            say("export image: ok")
        } catch { say("FAIL io \(error)") }
        ed.tool = .rotate
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            ed.showCommandPalette = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                WindowSnapshots.capture(to: dir)
                ed.showCommandPalette = false
                ed.showCalcSetup = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    WindowSnapshots.captureSheets(to: dir)
                    write(log, dir)
                }
            }
        }
    }
    static func write(_ log: [String], _ dir: URL) {
        try? log.joined(separator: "\n").write(to: dir.appendingPathComponent("selftest.txt"), atomically: true, encoding: .utf8)
    }
}

extension WindowSnapshots {
    static func captureSheets(to dir: URL) {
        for (n, w) in NSApp.windows.enumerated() {
            guard let s = w.attachedSheet, let v = s.contentView else { continue }
            let b = v.bounds
            guard let rep = v.bitmapImageRepForCachingDisplay(in: b) else { continue }
            v.cacheDisplay(in: b, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("sheet-\(n).png"))
        }
    }
}
