import SwiftUI
import AppKit
import MolCore
import MolRender
import MolAnalysis
import MolIO

final class VibeViewAppDelegate: NSObject, NSApplicationDelegate {
    /// Files named on the command line of a bare binary launch (`VibeView job.log`).
    private let argumentFiles: [URL] = LaunchFiles.fromArguments(CommandLine.arguments)
    /// Set once any document request arrives (Finder, `open -a`, argv) before the launch settles.
    private var receivedFileRequest = false
    private var launchSettled = false

    override init() {
        // AppKit would also treat command-line file arguments as open requests (without showing a window
        // reliably); with two concurrent opens a slow file can appear twice. We open argv files ourselves.
        // Launching with files shows exactly those files: no windows restored from an earlier run (File ▸ Open
        // Recent and sessions cover that).
        // NSShowAppCentricOpenPanelInsteadOfUntitledFile: when linked against newer SDKs, AppKit opens an Open panel
        // at launch instead of an untitled document; VibeView starts on a blank structure.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO", "ApplePersistenceIgnoreState": "YES",
                                                  "NSQuitAlwaysKeepsWindows": false,
                                                  "NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if !argumentFiles.isEmpty { receivedFileRequest = true }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { PerfProbe.log("didFinishLaunching"); BackgroundOpening.install(); ReadOnlyAutosave.install() }
        if IconRenderer.runIfRequested() { return }
        NSApp.activate(ignoringOtherApps: true)
        AgentSettings.endSession()
        AgentServer.shared.sync()
        MainActor.assumeIsolated { JobAlerts.shared.install() }
        // Give Finder / `open` requests a moment to arrive, then reopen the last run's windows (or offer recovery).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                WindowRestore.start(openedFiles: self?.receivedFileRequest ?? false)
                CrashReporting.checkAtLaunch()   // after the restore question, which is modal
                // A few seconds later, so the windows are up first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MainActor.assumeIsolated { UpdateChecker.checkAtLaunch() } }
            }
        }
        // Inputs written outside the Calculation Setup sheet (Convert To, `convert`, Save As .com) use what was last
        // chosen there, so every way of writing an input gives the same file.
        CalcSetup.rememberedDefaults = { s in CalcSetupSheet.applyStored(&s, defaults: .standard) }
        Task { @MainActor in
            GalleryJobs.registerGallery()
            WindowSnapshots.scheduleIfRequested()
            GalleryJobs.runXTBSelfTestIfRequested()
            GalleryJobs.runORCASelfTestIfRequested()
        }
        for u in argumentFiles {
            Task { @MainActor in
                if u.pathExtension.lowercased() == "vibeview" { SessionStore.open(u) } else { DocumentOpener.open(u) }
            }
        }
        // SwiftUI's DocumentGroup creates a blank document at launch before the files of an `open -a` / Finder /
        // command-line launch arrive (and doesn't route those through this delegate). Remember the blank documents
        // that exist during launch; as soon as a file-backed document appears, close them if still blank and unedited.
        // Big files can take a while to load, so watch for up to 30 s.
        var launchBlank = Set<ObjectIdentifier>()
        func sweep(_ t: Double, elapsed: Double) {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                let now = elapsed + t
                let docs = NSDocumentController.shared.documents
                if now <= 1.5 { for d in docs where d.fileURL == nil { launchBlank.insert(ObjectIdentifier(d)) } }
                if docs.contains(where: { $0.fileURL != nil }) {
                    for d in docs where launchBlank.contains(ObjectIdentifier(d)) && d.fileURL == nil && !d.isDocumentEdited {
                        debugLog("closing blank launch document \(d.displayName ?? "?")")
                        d.close()
                    }
                    if now > 1.5 { self?.launchSettled = true; return }
                }
                if now < 30 { sweep(0.25, elapsed: now) } else { self?.launchSettled = true }
            }
        }
        sweep(0.1, elapsed: 0)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { QuitGuard.shouldTerminate() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { WindowRestore.applicationWillTerminate() }
        AgentServer.shared.stop()
        AgentSettings.endSession()
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { !receivedFileRequest }

    func application(_ application: NSApplication, open urls: [URL]) {
        // Folders (dropped on the Dock icon, or `open -a VibeView dir`) join the Files sidebar.
        let folders = urls.filter { DropKind.classify($0) == .folder }
        if !folders.isEmpty {
            Task { @MainActor in DropRouter.addFolders(folders, editor: nil) }
        }
        let urls = urls.filter { DropKind.classify($0) != .folder }
        guard !urls.isEmpty else { return }
        if !launchSettled { receivedFileRequest = true }
        for u in urls where !argumentFiles.contains(where: { $0.standardizedFileURL == u.standardizedFileURL }) || launchSettled {
            Task { @MainActor in
                DropRouter.open([u])
            }
        }
    }
}

/// Launch-time document bookkeeping: argv parsing and removal of the spare "Untitled" window.
enum LaunchFiles {
    static func fromArguments(_ argv: [String]) -> [URL] {
        var out: [URL] = []
        var skipNext = false
        for a in argv.dropFirst() {
            if skipNext { skipNext = false; continue }
            if a.hasPrefix("-") { skipNext = a.hasPrefix("-NS") || a.hasPrefix("-Apple"); continue }   // `-NSFoo YES`
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: a, isDirectory: &isDir), !isDir.boolValue {
                out.append(URL(fileURLWithPath: a).standardizedFileURL)
            }
        }
        return out
    }

    /// Returns true once a real (file-backed) document exists, i.e. the sweep is finished.
    @discardableResult
    @MainActor static func closeBlankUntitledDocuments() -> Bool {
        let docs = NSDocumentController.shared.documents
        guard docs.contains(where: { $0.fileURL != nil }) else { return false }
        for d in docs where d.fileURL == nil && !d.isDocumentEdited {
            debugLog("closing blank launch document \(d.displayName ?? "?")")
            d.close()
        }
        return true
    }
}

@main
struct VibeViewMain: App {
    @NSApplicationDelegateAdaptor(VibeViewAppDelegate.self) private var delegate

    var body: some Scene {
        DocumentGroup(newDocument: MoleculeDocument()) { file in
            MainWindowView(document: file.$document, fileURL: file.fileURL)
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1280, height: 820)
        .commands { VibeViewCommands() }

        Window("Job Queue", id: "job-queue") { JobQueueView() }
            .defaultSize(width: 900, height: 560)
            .keyboardShortcut("j", modifiers: [.command, .option])

        WindowGroup("Collection", id: "collection", for: URL.self) { $url in CollectionView(url: url) }
            .defaultSize(width: 1180, height: 760)

        Window("Energy Diagram", id: "energy-diagram") { EnergyDiagramView() }
            .defaultSize(width: 1080, height: 640)
            .keyboardShortcut("e", modifiers: [.command, .option])

        Window("Keyboard Shortcuts", id: "shortcuts") { ShortcutsView() }
            .defaultSize(width: 760, height: 620)

        Settings { PreferencesView() }
    }
}

struct VibeViewCommands: Commands {
    // FocusedObject (not FocusedValue): the menus must re-evaluate when the editor changes (undo state, atoms…),
    // not only when another window gains focus — otherwise Edit ▸ Undo stays disabled after the first edit.
    @FocusedObject private var editor: EditorModel?
    @AppStorage("viewport.calcInfo.visible") private var showCalcInfo = true
    @Environment(\.openWindow) private var openWindow

    private var hasAtoms: Bool { !(editor?.molecule.atoms.isEmpty ?? true) }

    private func openCollection() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose molecule collections (SDF, SMILES or CSV with a SMILES column)"
        guard panel.runModal() == .OK else { return }
        for u in panel.urls { openWindow(id: "collection", value: u) }
    }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(AppInfo.name)") { AboutPanel.show() }
        }
        CommandGroup(after: .newItem) {
            Button("Find Molecule by Name…") { editor?.showPubChem = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(editor == nil)
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button("Open Collection…") { openCollection() }
                .help("Browse an SDF, SMILES or CSV file as a grid of 2D structures with search and substructure filter")
            Button("Add Layer…") { editor?.chooseLayerFiles() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button("Load MD Trajectory…") { editor?.chooseTrajectoryFile() }
                .help("Play an XTC, TRR, DCD or AMBER trajectory on the open structure (same atoms)")
                .disabled(!hasAtoms)
            Button("Save Session…") { if let e = editor { SessionStore.save(e) } }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(editor == nil)
            Button("Open Session…") { SessionStore.openPanel() }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Menu("Export") {
                Button("Structure…") { editor?.exportStructureDialog() }
                    .disabled(!hasAtoms)
                Button("Image…") { editor?.exportImage() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(editor == nil)
                Button("Animation (GIF / MP4)…") { editor?.exportAnimationDialog() }
                    .disabled(!hasAtoms)
                Button("Table (CSV)…") { editor?.exportTableDialog() }
                    .disabled(editor?.result == nil)
                Button("Supporting Information…") { editor?.showSupportingInfo = true }
                    .disabled(editor?.result == nil)
            }
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo" + (editor?.undoActionName.map { " " + $0 } ?? "")) { editor?.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!(editor?.canUndo ?? false))
            Button("Redo" + (editor?.redoActionName.map { " " + $0 } ?? "")) { editor?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!(editor?.canRedo ?? false))
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy Structure (XYZ)") { editor?.copyStructure() }
                .disabled(!hasAtoms)
            Button("Copy SMILES") { editor?.copySMILES() }
                .disabled(!hasAtoms)
            Button("Paste Structure") { editor?.pasteStructure() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(editor == nil)
            Button("Paste Over Selected Atom") { editor?.pasteReplacing() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(editor?.selection.count != 1)
            Button("Copy Image") { editor?.copyImage() }
                .keyboardShortcut("c", modifiers: [.command, .shift, .option])
                .disabled(editor == nil)
            Divider()
            Button("Select All Atoms") { editor?.selectAll() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(!hasAtoms)
            Button("Invert Selection") { editor?.invertSelection() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(!hasAtoms)
            Button("Delete Selected Atoms") { editor?.deleteSelection() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(editor?.selection.isEmpty ?? true)
        }
        CommandGroup(before: .toolbar) {
            Button("Command Palette…") { editor?.showCommandPalette.toggle() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(editor == nil)
            Divider()
            Menu("Style") {
                ForEach(RenderStyle.allCases, id: \.self) { s in
                    Toggle(s.title, isOn: Binding(get: { editor?.renderOptions.style == s }, set: { _ in editor?.setStyle(s) }))
                        .keyboardShortcut(s.shortcut, modifiers: [.command, .control])
                }
                Divider()
                Picker("Cartoon Colours", selection: Binding(get: { editor?.renderOptions.cartoonColoring ?? .auto },
                                                             set: { editor?.renderOptions.cartoonColoring = $0 })) {
                    Text("Auto (by chain for 2+ chains)").tag(CartoonColoring.auto)
                    Text("By Chain").tag(CartoonColoring.chain)
                    Text("By Secondary Structure").tag(CartoonColoring.secondaryStructure)
                    Text("By B Factor").tag(CartoonColoring.bFactor)
                    Text("By Confidence (pLDDT)").tag(CartoonColoring.confidence)
                }
                Toggle("Cartoon Hides Water", isOn: Binding(get: { editor?.renderOptions.cartoonHidesWater ?? true },
                                                            set: { on in editor?.renderOptions.cartoonHidesWater = on }))
            }
            Menu("Labels") {
                ForEach(LabelMode.menuCases, id: \.self) { l in
                    Toggle(l.title, isOn: Binding(get: { editor?.renderOptions.labelMode == l }, set: { _ in editor?.setLabels(l) }))
                }
            }
            Menu("Material") {
                ForEach(MaterialPreset.allCases, id: \.self) { m in
                    Toggle(m.rawValue.capitalized, isOn: Binding(get: { editor?.renderOptions.material == m }, set: { _ in editor?.setMaterial(m) }))
                }
            }
            Toggle("Show Hydrogens", isOn: Binding(get: { editor?.renderOptions.showHydrogens ?? true }, set: { _ in editor?.toggleHydrogens() }))
                .keyboardShortcut("h", modifiers: [.command, .control])
            Menu("Charges") {
                Toggle("Colour by Charge", isOn: Binding(get: { editor?.colorsByCharge ?? false }, set: { _ in editor?.toggleChargeColors() }))
                let schemes = editor?.chargeSchemes ?? []
                if !schemes.isEmpty {
                    Divider()
                    ForEach(schemes, id: \.self) { s in
                        Toggle(s, isOn: Binding(get: { editor?.activeChargeScheme == s }, set: { _ in editor?.showCharges(s) }))
                    }
                }
            }
            Menu("Molecular Surface") {
                ForEach(MolecularSurfaceKind.allCases, id: \.self) { k in
                    Toggle(k.title, isOn: Binding(get: { editor?.molSurface?.kind == k }, set: { on in on ? editor?.showSurface(k) : editor?.hideSurface() }))
                }
                Divider()
                ForEach(SurfaceColouring.allCases) { c in
                    Toggle("Colour by \(c.title)", isOn: Binding(get: { editor?.molSurface?.colouring == c }, set: { _ in
                        if editor?.molSurface == nil { editor?.showSurface(ResultDefaults.surface.kind) }
                        editor?.molSurface?.colouring = c
                    }))
                    .disabled(c == .charge && (editor?.activeCharges.isEmpty ?? true))
                }
                Divider()
                Button("Hide Surface") { editor?.hideSurface() }.disabled(editor?.molSurface == nil)
            }
            .disabled(editor == nil)
            Toggle("Ambient Occlusion", isOn: Binding(get: { editor?.renderOptions.ambientOcclusion ?? false }, set: { _ in editor?.toggleAmbientOcclusion() }))
            Toggle("Depth Cueing", isOn: Binding(get: { editor?.renderOptions.depthCueing ?? false }, set: { _ in editor?.toggleDepthCue() }))
            Toggle("Orthographic Projection", isOn: Binding(get: { editor?.renderOptions.projection == .orthographic }, set: { _ in editor?.toggleProjection() }))
            Toggle("Calculation Info", isOn: $showCalcInfo)
            Divider()
            Button("Fit to Window") { editor?.fitView() }
                .keyboardShortcut("0", modifiers: .command)
            Menu("Look Along") {
                Button("Front") { editor?.standardView(.front) }
                Button("Back") { editor?.standardView(.back) }
                Button("Left") { editor?.standardView(.left) }
                Button("Right") { editor?.standardView(.right) }
                Button("Top") { editor?.standardView(.top) }
                Button("Bottom") { editor?.standardView(.bottom) }
                Divider()
                Button("X Axis") { editor?.standardView(.alongX) }
                Button("Y Axis") { editor?.standardView(.alongY) }
                Button("Z Axis") { editor?.standardView(.alongZ) }
            }
            Divider()
            Button((editor?.showLibrary ?? true) ? "Hide Library" : "Show Library") { editor?.showLibrary.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .option])
            Button((editor?.showInspector ?? true) ? "Hide Inspector" : "Show Inspector") { editor?.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button((editor?.showConsole ?? false) ? "Hide Command Line" : "Show Command Line") { editor?.showConsole.toggle() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Button((editor?.showResults ?? true) ? "Hide Results" : "Show Results") { editor?.showResults.toggle() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(editor?.result == nil)
            Button("Show Coordinates") { editor?.showCoordinates(.xyz) }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(!hasAtoms)
            Button((editor?.showDrawing ?? false) ? "Hide 2D Drawing" : "Show 2D Drawing & SMILES") { editor?.showDrawing.toggle() }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(editor == nil)
            Button((editor?.showSequence ?? false) ? "Hide Sequence" : "Show Sequence") { editor?.showSequence.toggle() }
                .disabled(!hasAtoms)
            Button("Ligand Diagram…") { if let editor { LigandDiagramWindow.show(editor) } }
                .disabled(!hasAtoms)
            Button((editor?.showLayers ?? false) ? "Hide Layers" : "Show Layers") { editor?.showLayers.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(editor == nil)
            Divider()
        }
        CommandMenu("Structure") {
            ForEach(EditorTool.allCases) { t in
                Toggle(t.title + " Tool", isOn: Binding(get: { editor?.tool == t }, set: { _ in editor?.tool = t }))
                    .keyboardShortcut(KeyEquivalent(Character("\(t.shortcutDigit)")), modifiers: .command)
            }
            Divider()
            Button("Add Hydrogens") { editor?.addHydrogens() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(!hasAtoms)
            Button("Remove Hydrogens") { editor?.removeHydrogens() }
                .keyboardShortcut("h", modifiers: [.command, .option, .shift])
                .disabled(!hasAtoms)
            Button(XTBAvailability.isInstalled ? "Optimise with xtb" : "Optimise with xtb (not installed)") { editor?.optimizeWithXTB() }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(!hasAtoms)
                .help(XTBAvailability.help("Optimise the structure with GFN2-xTB"))
            Toggle("Auto-Optimise (UFF)", isOn: Binding(get: { editor?.autoOptimize ?? false }, set: { editor?.autoOptimize = $0 }))
                .disabled(editor == nil)
            Divider()
            Button("Invert Through Centre") { editor?.invertStructure() }.disabled(!hasAtoms)
            Button("Mirror Through XY Plane") { editor?.mirrorStructure() }.disabled(!hasAtoms)
            Button("Centre at Origin") { editor?.centerAtOrigin() }.disabled(!hasAtoms)
            Button("Rebuild Bonds") { editor?.rebuildBonds() }.disabled(!hasAtoms)
            Divider()
            Menu("Periodic Cell") {
                Toggle("Show Unit Cell", isOn: Binding(get: { editor?.renderOptions.showUnitCell ?? true }, set: { _ in editor?.toggleUnitCell() }))
                Divider()
                Button("Supercell 2×2×2") { editor?.makeSupercell(2, 2, 2) }
                Button("Supercell 3×3×3") { editor?.makeSupercell(3, 3, 3) }
                Button("Supercell 2×2×1") { editor?.makeSupercell(2, 2, 1) }
                Button("Wrap Atoms into Cell") { editor?.wrapIntoCell() }
            }
            .disabled(!(editor?.hasCell ?? false))
            Divider()
            Button("From Z-Matrix\u{2026}") { editor?.showFromZMatrix = true }.disabled(editor == nil)
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Task { await UpdateChecker.check(manual: true) } }
        }
        CommandGroup(before: .help) {
            Button("Keyboard Shortcuts") { openWindow(id: "shortcuts") }
                .keyboardShortcut("/", modifiers: .command)
            Button("Report a Problem…") { CrashReporting.reportProblem() }
            Divider()
        }
        CommandMenu("Calculate") {
            Button("New Calculation…") { editor?.showCalcSetup = true }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!hasAtoms)
            Button("Conformer Search (GOAT)…") { editor?.showConformerSearch() }
                .disabled(!hasAtoms)
            Divider()
            Button(XTBAvailability.isInstalled ? "Optimise with xtb" : "Optimise with xtb (not installed)") { editor?.optimizeWithXTB() }
                .disabled(!hasAtoms)
                .help(XTBAvailability.help("Optimise the structure with GFN2-xTB"))
            Button("xtb Settings…") { editor?.showXTBSettings = true }
                .help(XTBAvailability.help("GFN level, optimisation level, solvent, charge and threads for xtb runs"))
                .keyboardShortcut("x", modifiers: [.command, .option])
                .disabled(editor == nil)
            Divider()
            Button("Show Job Queue") { openWindow(id: "job-queue") }
            Button("Energy Diagram…") { openWindow(id: "energy-diagram") }
        }
    }
}

extension RenderStyle {
    var title: String {
        switch self { case .ballAndStick: "Ball and Stick"; case .tube: "Tubes"; case .wireframe: "Wireframe"; case .spaceFilling: "Space Filling"; case .cartoon: "Cartoon" }
    }
    var symbol: String {
        switch self { case .ballAndStick: "circle.hexagongrid"; case .tube: "line.3.horizontal"; case .wireframe: "skew"; case .spaceFilling: "circle.grid.3x3.fill"; case .cartoon: "scribble.variable" }
    }
    var shortcut: KeyEquivalent {
        switch self { case .ballAndStick: "1"; case .tube: "2"; case .wireframe: "3"; case .spaceFilling: "4"; case .cartoon: "5" }
    }
}

extension LabelMode {
    static let menuCases: [LabelMode] = [.none, .element, .index, .elementIndex, .charge]
    var title: String {
        switch self {
        case .none: "None"; case .element: "Element"; case .index: "Atom Number"; case .elementIndex: "Element + Number"
        case .charge: "Partial Charge"; case .custom: "Custom"
        }
    }
}
