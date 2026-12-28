import MolIO
import MolCompute
import SwiftUI
import AppKit
import MolBuild
import MolRender
import MolAnalysis
import enum MolCompute.OrcaVersion
import enum MolCompute.SURFFRelax

/// Settings: a sidebar of sections with grouped rows, searchable.
struct PreferencesView: View {
    @State private var section: SettingsSection = SettingsSection(rawValue: AppEnv.value("SETTINGS_SECTION") ?? "") ?? .general
    @State private var query = ""

    private var visible: [SettingsSection] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? SettingsSection.allCases : SettingsSection.allCases.filter { $0.matches(q) }
    }

    var body: some View {
        NavigationSplitView {
            List(visible, selection: $section) { s in
                Label(s.title, systemImage: s.symbol).tag(s)
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Search settings")
            .onChange(of: query) { _, _ in if let f = visible.first, !visible.contains(section) { section = f } }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Group {
                switch section {
                case .general: GeneralPrefs()
                case .viewer: ViewerPrefs()
                case .proteins: ProteinPrefs()
                case .results: ResultsPrefs()
                case .calculations: CalcPrefs()
                case .xtb: XTBPrefs()
                case .autoOptimize: AutoOptimizePrefs()
                case .programs: ProgramsPrefs()
                case .agents: AgentPrefs()
                }
            }
            .navigationTitle(section.title)
        }
        .frame(width: 780, height: 540)
        .background(SettingsWindowStyle())
    }
}

/// SwiftUI gives the Settings window the "preference" toolbar style (toolbar as a row under the title). With a
/// NavigationSplitView that leaves macOS 26's floating sidebar starting under the traffic lights and an empty band
/// over the content. The unified style puts the lights inside the sidebar, as in other split-view windows.
private struct SettingsWindowStyle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window else { return }
            w.toolbarStyle = .unified
        }
    }
}

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, viewer, proteins, results, calculations, xtb, autoOptimize, programs, agents
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"; case .viewer: "Viewer"; case .proteins: "Proteins"; case .results: "Results"; case .calculations: "Calculations"
        case .xtb: "xtb"; case .autoOptimize: "Auto-Optimise"; case .programs: "Programs"; case .agents: "AI Agents"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"; case .viewer: "cube"; case .proteins: "scribble.variable"; case .results: "circle.hexagongrid"; case .calculations: "function"
        case .xtb: "bolt"; case .autoOptimize: "wand.and.stars"; case .programs: "terminal"; case .agents: "sparkles"
        }
    }
    /// Words that find this section in the search box.
    var keywords: [String] {
        switch self {
        case .general: ["interface", "graphite", "theme", "dark", "background", "colour", "color", "appearance", "sidebar", "tint", "inspector", "restore", "reopen", "windows", "crash", "recover", "accessibility", "blind", "contrast", "privacy", "offline", "online", "confidential", "internet"]
        case .viewer: ["style", "ball", "stick", "labels", "material", "ambient", "occlusion", "depth", "default"]
        case .proteins: ["cartoon", "chain", "water", "focus", "residue", "pdb", "secondary"]
        case .results: ["orbital", "isovalue", "density", "spin", "excited", "nto", "surface", "probe", "hydrophobicity", "trajectory", "md", "playback", "quality", "grid", "default"]
        case .calculations: ["method", "basis", "processors", "memory", "gaussian", "orca", "notification", "notify", "live"]
        case .xtb: ["xtb", "output", "folder", "log", "delete", "gfn"]
        case .autoOptimize: ["surff", "uff", "force field", "auto", "optimise", "optimize", "relax", "orca", "folder", "delete", "converged", "cycles", "iterations", "maxiter", "convergence", "l-opt", "optimiser", "optimizer"]
        case .programs: ["path", "executable", "gaussian", "orca", "qchem", "scratch", "molden", "formchk"]
        case .agents: ["mcp", "claude", "gemini", "codex", "ai", "agent", "socket"]
        }
    }
    func matches(_ q: String) -> Bool { title.lowercased().contains(q) || keywords.contains { $0.contains(q) } }
}

private func prefsColor(hex: String) -> NSColor {
    var h = hex.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("#") { h.removeFirst() }
    guard h.count == 6, let v = UInt32(h, radix: 16) else { return NSColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1) }
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

private func prefsHex(_ c: NSColor) -> String {
    let s = c.usingColorSpace(.sRGB) ?? c
    return String(format: "#%02X%02X%02X", Int((s.redComponent * 255).rounded()), Int((s.greenComponent * 255).rounded()), Int((s.blueComponent * 255).rounded()))
}

/// A row caption under a control.
private struct Caption: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

private struct GeneralPrefs: View {
    @AppStorage(InterfaceStyle.key) private var interface = InterfaceStyle.classic.rawValue
    @AppStorage(AppSettings.backgroundColorKey) private var bgHex = ""
    @AppStorage(SidebarTint.key) private var sidebarHex = SidebarTint.defaultHex
    @AppStorage(WindowRestore.reopenKey) private var reopenWindows = true
    @AppStorage(CrashReporting.offerKey) private var offerCrashReports = true
    @AppStorage(UpdateChecker.enabledKey) private var checkUpdates = true
    @AppStorage(OnlineAccess.neverKey) private var neverOnline = false
    @AppStorage(StatusColour.key) private var colourSafe = false

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Interface", selection: $interface) {
                    ForEach(InterfaceStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Caption("Graphite: a flat dark workspace with card panels and 2D drawings on white paper.")
                LabeledContent("Sidebar colour") {
                    HStack {
                        ColorPicker("", selection: Binding(
                            get: { let c = SidebarTint.resolve(sidebarHex); return Color(red: c.r, green: c.g, blue: c.b) },
                            set: { sidebarHex = prefsHex(NSColor($0)) }), supportsOpacity: false).labelsHidden()
                        Text(SidebarTint.hex(SidebarTint.resolve(sidebarHex))).foregroundStyle(.secondary).font(.caption)
                        if SidebarTint.resolve(sidebarHex) != SidebarTint.defaultColor { Button("Reset") { sidebarHex = SidebarTint.defaultHex } }
                    }
                }
                .disabled(interface == InterfaceStyle.graphite.rawValue)
                Caption(interface == InterfaceStyle.graphite.rawValue
                        ? "Graphite keeps its sidebars neutral; the sidebar colour applies to Classic."
                        : "Tints the library sidebar and the inspector, strongest at the top. Pick grey for neutral sidebars.")
                LabeledContent("Background for new windows") {
                    HStack {
                        ColorPicker("", selection: Binding(
                            get: { Color(nsColor: prefsColor(hex: bgHex.isEmpty ? "#1E2126" : bgHex)) },
                            set: { bgHex = prefsHex(NSColor($0)) }), supportsOpacity: false).labelsHidden()
                        Text(bgHex.isEmpty ? "follows the theme" : bgHex).foregroundStyle(.secondary).font(.caption)
                        if !bgHex.isEmpty { Button("Use Theme") { bgHex = "" } }
                    }
                }
                Caption("Each window can also have its own background: Inspector ▸ Display ▸ Background.")
            }
            Section("Accessibility") {
                Toggle("Colour-blind-safe colours", isOn: $colourSafe).onChange(of: colourSafe) { _, on in StatusColour.apply(on) }
                Caption("Cartoons, chains and B factors use palettes that stay apart with colour blindness, and passed/failed marks are blue and orange. Applies to open windows too. Panels follow macOS's Increase Contrast.")
            }
            Section("Privacy") {
                Toggle("Never go online", isOn: $neverOnline)
                Caption("Refuses database lookups, structure names and the update check, whoever asks, AI agents included. Nothing about your structures leaves this Mac through VibeView.")
            }
            Section("Windows") {
                Toggle("Reopen windows when VibeView starts", isOn: $reopenWindows)
                Caption("Windows open at quit come back, with their view and any unsaved changes. After a crash VibeView always offers to restore them.")
            }
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $checkUpdates).disabled(neverOnline)
                Caption("Once a day at launch VibeView asks GitHub whether a newer version is out (nothing about you or your Mac is sent). VibeView ▸ Check for Updates… checks now.")
            }
            Section("Crashes") {
                Toggle("Offer to report crashes on GitHub", isOn: $offerCrashReports)
                Caption("After VibeView quits unexpectedly, the next launch offers to open a GitHub issue with the version, macOS and where it crashed filled in. Nothing is sent until you submit it. Help ▸ Report a Problem… works any time.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct ViewerPrefs: View {
    @AppStorage(ViewKeys.style) private var style = RenderStyle.ballAndStick.rawValue
    @AppStorage(ViewKeys.material) private var material = MaterialPreset.glossy.rawValue
    @AppStorage(ViewKeys.ambientOcclusion) private var ao = true
    @AppStorage(ViewKeys.showAxes) private var axes = true
    @AppStorage(ViewKeys.depthCue) private var depthCue = false
    @AppStorage(AppSettings.showLabelsKey) private var labels = false
    @AppStorage(ViewKeys.atomImpostors) private var impostors = true
    /// The stored look itself (AppStorage follows writes from windows), so a toggle here changes only its field.
    @AppStorage(ViewKeys.look) private var lookData = Data()
    private var look: LookSettings { (try? JSONDecoder().decode(LookSettings.self, from: lookData)) ?? .default }
    private func setLook(_ change: (inout LookSettings) -> Void) {
        var l = look; change(&l)
        if let d = try? JSONEncoder().encode(l) { lookData = d }
    }

    var body: some View {
        Form {
            Section("New windows") {
                Picker("Style", selection: $style) {
                    ForEach(RenderStyle.allCases.filter { $0 != .cartoon }, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Material", selection: $material) {
                    ForEach(MaterialPreset.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                }
                Toggle("Atom labels", isOn: $labels)
                Toggle("Ambient occlusion", isOn: $ao)
                Toggle("Axes in the corner", isOn: $axes)
                Toggle("Depth cueing", isOn: $depthCue)
                Toggle("Shadows", isOn: Binding(get: { look.shadows }, set: { v in setLook { $0.shadows = v } }))
                Toggle("Outline", isOn: Binding(get: { look.outline }, set: { v in setLook { $0.outline = v } }))
                HStack {
                    Caption("Changing the style, material or effects in a window also updates these defaults. Sizes and effect strengths are set in a window's ⋯ Display.")
                    Spacer()
                    Button("Reset Look") { setLook { $0 = .default } }.disabled(look == .default)
                        .help("Sizes, effect strengths, shadows, outline and depth blur back to their defaults")
                }
            }
            Section("Large structures") {
                Toggle("Fast sphere drawing", isOn: $impostors)
                    .onChange(of: impostors) { _, on in for e in EditorRegistry.live { e.renderOptions.atomImpostors = on } }
                Caption("Above 1,200 atoms, atoms are drawn by the GPU as exact spheres: round at any zoom and much lighter than meshed spheres. Where atoms overlap closely (space filling, zoomed right in) the seams can look slightly faceted; turn this off to use meshed spheres instead. Applies to open windows too.")
            }
        }
        .formStyle(.grouped)
    }
}

/// Defaults for orbitals, densities, molecular surfaces and MD playback. Changes reach open windows too, except
/// values a window has already been given (its current isovalue, its surface).
private struct ResultsPrefs: View {
    @State private var look = OrbitalLook.load()
    @AppStorage(ResultDefaults.orbitalIsoKey) private var orbitalIso = 0.03
    @AppStorage(ResultDefaults.totalIsoKey) private var totalIso = 0.02
    @AppStorage(ResultDefaults.spinIsoKey) private var spinIso = 0.004
    @AppStorage(ResultDefaults.espIsoKey) private var espIso = 0.002
    @AppStorage(ResultDefaults.excitedIsoKey) private var excitedIso = 0.002
    @AppStorage(ResultDefaults.ntoIsoKey) private var ntoIso = 0.04
    @AppStorage(ResultDefaults.mdWholeKey) private var mdWhole = true
    @AppStorage(ResultDefaults.mdAlignKey) private var mdAlign = false
    @AppStorage(ResultDefaults.mdSpeedKey) private var mdSpeed = 15.0
    @AppStorage(ResultDefaults.mdVSyncKey) private var mdVSync = true
    @AppStorage(ResultDefaults.mdBudgetKey) private var mdBudget = 1024
    @State private var surface = ResultDefaults.surface

    var body: some View {
        Form {
            Section("Orbitals") {
                IsoRow(title: "Isovalue", value: $orbitalIso, lo: 0.005, hi: 0.1)
                Picker("Look", selection: $look.mode) { ForEach(OrbitalLook.modes, id: \.self) { Text($0.title).tag($0) } }
                Picker("Grid quality", selection: $look.quality) {
                    ForEach(OrbitalGridQuality.allCases, id: \.self) { q in Text("\(q.title) · \(String(format: "%.2f", q.spacing)) Å").tag(q) }
                }
                colours("Occupied", \.occupied)
                colours("Virtual", \.virtual)
                LabeledContent("Glass colours") {
                    HStack {
                        ColorPicker("Occupied", selection: Binding(get: { look.glassOccupied.color }, set: { look.glassOccupied = RGBA($0) }), supportsOpacity: false)
                        ColorPicker("Virtual", selection: Binding(get: { look.glassVirtual.color }, set: { look.glassVirtual = RGBA($0) }), supportsOpacity: false)
                    }
                }
                LabeledContent("Glass opacity") {
                    HStack {
                        Slider(value: $look.glassOpacity, in: OrbitalLook.glassOpacityRange).frame(width: 160)
                        SliderValueField(value: $look.glassOpacity, format: "%.0f", range: OrbitalLook.glassOpacityRange, scale: 100, suffix: "%", width: 52)
                    }
                }
                .help("How see-through glass lobes are away from their rims (the rims stay nearly opaque). Lower shows more of the structure and of other orbitals inside.")
                Caption("Used by new windows; a window's own look and quality controls change these too. Finer grids give smoother surfaces but take longer.")
            }
            Section("Densities") {
                IsoRow(title: "Electron density", value: $totalIso, lo: 0.0005, hi: 0.1)
                IsoRow(title: "Spin density", value: $spinIso, lo: 0.0002, hi: 0.05)
                IsoRow(title: "ESP-mapped density", value: $espIso, lo: 0.0002, hi: 0.05)
                IsoRow(title: "Difference, hole and electron", value: $excitedIso, lo: 0.0002, hi: 0.05)
                IsoRow(title: "Natural transition orbitals", value: $ntoIso, lo: 0.005, hi: 0.1)
                Caption("The isovalue a density starts at when it is first shown (a.u.).")
            }
            Section("Molecular surface") {
                Picker("Type", selection: $surface.kind) { ForEach(MolecularSurfaceKind.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("Colour", selection: $surface.colouring) { ForEach(SurfaceColouring.allCases) { Text($0.title).tag($0) } }
                Picker("Look", selection: $surface.mode) {
                    Text("Solid").tag(SurfaceDisplayMode.solid); Text("Transparent").tag(SurfaceDisplayMode.transparent)
                    Text("Mesh").tag(SurfaceDisplayMode.wireframe); Text("Dots").tag(SurfaceDisplayMode.points)
                }
                if surface.mode == .transparent {
                    LabeledContent("Opacity") { HStack { Slider(value: $surface.opacity, in: 0.15...0.9).frame(width: 160)
                        SliderValueField(value: $surface.opacity, format: "%.0f", range: 0.15...0.9, scale: 100, suffix: "%", width: 52) } }
                }
                LabeledContent("Probe radius") {
                    HStack {
                        Slider(value: $surface.probe, in: 0.5...3, step: 0.1).frame(width: 160)
                        SliderValueField(value: $surface.probe, format: "%.1f", range: 0.5...3, suffix: "Å", width: 56)
                    }
                }
                Caption("How a surface first appears. 1.4 Å is a water molecule; the probe only matters for the solvent excluded and accessible types. Electrostatic colouring falls back to element colours when the file has no charges.")
            }
            Section("MD trajectories") {
                Toggle("Keep molecules whole", isOn: $mdWhole)
                Toggle("Remove drift (superpose on the first frame)", isOn: $mdAlign)
                Picker("Playback speed", selection: $mdSpeed) { ForEach([5.0, 15.0, 30.0, 60.0, 120.0, 240.0], id: \.self) { Text("\(Int($0)) frames/s").tag($0) } }
                Toggle("Sync playback to the display (V-Sync)", isOn: $mdVSync)
                Picker("Memory for frames", selection: $mdBudget) {
                    Text("512 MB").tag(512); Text("1 GB").tag(1024); Text("2 GB").tag(2048); Text("4 GB").tag(4096); Text("8 GB").tag(8192)
                    Text("No limit (every frame)").tag(0)
                }
                Caption("A trajectory bigger than this keeps every 2nd, 3rd… frame. The frames kept are exact, nothing is compressed; you lose time resolution, not accuracy. Each frame takes 12 bytes per atom: 1,000 frames of 50,000 atoms is 600 MB. With no limit, a huge file can use all your memory.")
            }
            Section {
                Button("Restore Defaults") {
                    ResultDefaults.reset()
                    look = OrbitalLook(); surface = MolSurfaceSettings()
                    orbitalIso = 0.03; totalIso = 0.02; spinIso = 0.004; espIso = 0.002; excitedIso = 0.002; ntoIso = 0.04
                    mdWhole = true; mdAlign = false; mdSpeed = 15; mdVSync = true; mdBudget = 1024
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: look) { _, l in
            l.save()
            for e in EditorRegistry.live where e.orbitalLook != l { e.orbitalLook = l }
        }
        .onChange(of: surface) { _, s in ResultDefaults.surface = s }
        .onAppear { look = OrbitalLook.load(); surface = ResultDefaults.surface }
    }

    private func colours(_ title: String, _ kp: WritableKeyPath<OrbitalLook, OrbitalColorScheme>) -> some View {
        LabeledContent("\(title) colours") {
            HStack(spacing: 6) {
                ColorPicker("+", selection: Binding(get: { look[keyPath: kp].positive.color }, set: { look[keyPath: kp].positive = RGBA($0) }), supportsOpacity: false)
                    .labelsHidden().help("Positive lobe")
                ColorPicker("−", selection: Binding(get: { look[keyPath: kp].negative.color }, set: { look[keyPath: kp].negative = RGBA($0) }), supportsOpacity: false)
                    .labelsHidden().help("Negative lobe")
            }
        }
    }
}

/// A log-scaled isovalue slider with its value.
private struct IsoRow: View {
    let title: String
    @Binding var value: Double
    let lo: Double, hi: Double
    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { log(max(value, lo) / lo) / log(hi / lo) }, set: { value = lo * pow(hi / lo, $0) }), in: 0...1)
                    .frame(width: 160)
                SliderValueField(value: $value, format: value < 0.01 ? "%.4f" : "%.3f", range: lo * 0.1...hi * 5, width: 60)
            }
        }
    }
}

private struct ProteinPrefs: View {
    @AppStorage(ViewKeys.cartoonColoring) private var coloring = CartoonColoring.auto.rawValue
    @AppStorage(ViewKeys.cartoonHidesWater) private var hideWater = false
    @AppStorage(ViewKeys.clickToFocus) private var clickToFocus = true

    var body: some View {
        Form {
            Section("Cartoon") {
                Picker("Colours", selection: $coloring) {
                    Text("Auto (by chain for 2+ chains)").tag(CartoonColoring.auto.rawValue)
                    Text("By chain").tag(CartoonColoring.chain.rawValue)
                    Text("By secondary structure").tag(CartoonColoring.secondaryStructure.rawValue)
                    Text("By B factor").tag(CartoonColoring.bFactor.rawValue)
                    Text("By confidence (pLDDT)").tag(CartoonColoring.confidence.rawValue)
                }
                Caption("Auto shows predicted models (AlphaFold, ESMFold) by confidence. Structures without B factors fall back to Auto.")
                Toggle("Show water as small spheres", isOn: Binding(get: { !hideWater }, set: { hideWater = !$0 }))
            }
            Section("Interaction") {
                Toggle("Click a residue, ligand or water to focus it", isOn: $clickToFocus)
                Caption("Zooms in, shows the surrounding residues as atoms and draws polar contacts as dashed lines. Click empty space to leave.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct CalcPrefs: View {
    @AppStorage(CalcFolders.rootKey) private var calcFolder = ""
    @AppStorage(AppSettings.defaultMethodKey) private var method = "B3LYP"
    @AppStorage(AppSettings.defaultBasisKey) private var basis = "6-31G(d)"
    @AppStorage(AppSettings.processorsKey) private var procs = 4
    @AppStorage(AppSettings.memoryKey) private var memory = "4GB"
    @AppStorage(LiveRun.enabledKey) private var liveView = true
    @AppStorage(JobAlerts.notifyKey) private var notify = true
    var body: some View {
        Form {
            Section("Calculations folder") {
                LabeledContent("Save calculations in") {
                    HStack {
                        Text(calcFolder.isEmpty ? CalcFolders.display(CalcFolders.defaultRoot) : calcFolder)
                            .lineLimit(1).truncationMode(.head).foregroundStyle(calcFolder.isEmpty ? .secondary : .primary)
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
                            panel.prompt = "Use Folder"
                            if panel.runModal() == .OK, let u = panel.url { calcFolder = u.path }
                        }
                        Button("Show") {
                            try? FileManager.default.createDirectory(at: CalcFolders.root, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(CalcFolders.root)
                        }
                        if !calcFolder.isEmpty { Button("Use Default") { calcFolder = "" } }
                    }
                }
                Caption("Every job (Gaussian, ORCA, Q-Chem, xtb) gets its own folder here, named like aspirin-orca-20261209-143012; SURFF runs go to surff_runs. Names use _ instead of spaces.")
            }
            Section("While a calculation runs") {
                Toggle("Show optimisations live in the window they were started from", isOn: $liveView)
                Toggle("Notify me when a calculation ends", isOn: $notify)
                Caption("Notifications come for calculations longer than 10 seconds that end while VibeView is in the background.")
            }
            Section("Defaults for new calculations") {
                TextField("Method", text: $method)
                TextField("Basis set", text: $basis)
                Stepper("Processors: \(procs)", value: $procs, in: 1...256)
                TextField("Memory", text: $memory)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AutoOptimizePrefs: View {
    @AppStorage(AutoOptimizeEngine.key) private var engine = AutoOptimizeEngine.surff.rawValue
    @AppStorage(SURFFOutputOptions.folderKey) private var folder = ""
    @AppStorage(SURFFOutputOptions.deleteConvergedKey) private var deleteConverged = true
    @AppStorage(SURFFOutputOptions.optimizerKey) private var optimizer = SURFFRelax.Optimizer.lopt.rawValue
    @AppStorage(SURFFOutputOptions.convergenceKey) private var convergence = SURFFRelax.Convergence.normal.rawValue
    @AppStorage(SURFFOutputOptions.maxIterationsKey) private var maxIterations = SURFFRelax.Options.defaultMaxIterations
    @State private var orcaVersion: String? = nil
    @State private var checked = false
    var body: some View {
        Form {
            Section("Force field") {
                Picker("Relax with", selection: $engine) {
                    ForEach(AutoOptimizeEngine.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if checked {
                    if let v = orcaVersion, (OrcaVersion.major(v) ?? 0) >= 7 {
                        Caption("ORCA \(v) found: SURFF (Simple, Universal and Robust Force Field) is used. Every element, polarisable charges, hydrogen and halogen bonds; about 0.15 s per small molecule.")
                    } else {
                        Caption(orcaVersion.map { "ORCA \($0) found; SURFF needs ORCA 7 or later, so UFF is used." } ?? "ORCA was not found; UFF is used. Set ORCA's location under Programs.")
                    }
                }
            }
            Section("SURFF Optimiser") {
                Picker("Optimiser", selection: $optimizer) {
                    Text("L-Opt (Cartesian L-BFGS, quick)").tag(SURFFRelax.Optimizer.lopt.rawValue)
                    Text("Opt (internal coordinates, thorough)").tag(SURFFRelax.Optimizer.opt.rawValue)
                }
                Picker("Convergence", selection: $convergence) {
                    Text("Loose").tag(SURFFRelax.Convergence.loose.rawValue)
                    Text("Normal").tag(SURFFRelax.Convergence.normal.rawValue)
                    Text("Tight").tag(SURFFRelax.Convergence.tight.rawValue)
                }
                LabeledContent("Maximum cycles") {
                    HStack {
                        TextField("", value: $maxIterations, format: .number)
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 70)
                        Stepper("", value: $maxIterations, in: SURFFOutputOptions.maxIterationsRange, step: 100).labelsHidden()
                        if maxIterations != SURFFRelax.Options.defaultMaxIterations {
                            Button("Use Default") { maxIterations = SURFFRelax.Options.defaultMaxIterations }
                        }
                    }
                }
                Caption(maxIterations <= 0
                        ? "0 leaves ORCA's own limit of 3 cycles per atom, which L-Opt often runs out of before converging."
                        : "L-Opt cycles take a couple of milliseconds, but a 50-atom structure can need 500 or more. Opt needs fewer cycles, each much slower (seconds rather than a fraction of one). Tight may not converge with L-Opt.")
            }
            Section("SURFF Runs") {
                LabeledContent("Save runs in") {
                    HStack {
                        Text(folder.isEmpty ? CalcFolders.display(SURFFOutputOptions.defaultFolder) : folder)
                            .lineLimit(1).truncationMode(.head).foregroundStyle(folder.isEmpty ? .secondary : .primary)
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
                            panel.prompt = "Use Folder"
                            if panel.runModal() == .OK, let u = panel.url { folder = u.path }
                        }
                        Button("Show") { 
                            try? FileManager.default.createDirectory(at: SURFFOutputOptions.folder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(SURFFOutputOptions.folder)
                        }
                        if !folder.isEmpty { Button("Use Default") { folder = "" } }
                    }
                }
                Toggle("Delete runs that converge", isOn: $deleteConverged)
                Caption("Each edit is one ORCA run (input, output, .surff.tmp topology, trajectory). Runs that fail or don't converge are always kept so you can look at them.")
            }
        }
        .formStyle(.grouped)
        .task {
            if let o = ProgramLocator.locate(.orca) { orcaVersion = await OrcaVersion.detect(orca: o) }
            checked = true
        }
    }
}

private struct XTBPrefs: View {
    @AppStorage(XTBOutputOptions.folderKey) private var folder = ""
    @AppStorage(XTBOutputOptions.deleteLogsKey) private var deleteLogs = false
    var body: some View {
        Form {
            Section("Output") {
                LabeledContent("Save runs in") {
                    HStack {
                        Text(folder.isEmpty ? "The calculations folder (\(CalcFolders.display(CalcFolders.root)))" : folder)
                            .lineLimit(1).truncationMode(.head).foregroundStyle(folder.isEmpty ? .secondary : .primary)
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
                            panel.prompt = "Use Folder"
                            if panel.runModal() == .OK, let u = panel.url { folder = u.path }
                        }
                        if !folder.isEmpty { Button("Use Default") { folder = "" } }
                    }
                }
                Toggle("Delete .log files after a successful run", isOn: $deleteLogs)
                Caption("xtb.out and the optimised geometry are kept; failed runs keep everything.")
            }
            Section("Program") { ProgramRow(program: .xtb) }
        }
        .formStyle(.grouped)
    }
}

private struct ProgramRow: View {
    let program: QCProgram
    @AppStorage private var path: String
    @State private var found: URL?

    init(program: QCProgram) {
        self.program = program
        _path = AppStorage(wrappedValue: "", ProgramLocator.settingKey(program))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(program.title).frame(width: 64, alignment: .leading).font(.headline)
                TextField("Executable path (blank = auto-detect)", text: $path)
                    .textFieldStyle(.roundedBorder)
                Button("Choose\u{2026}") { choose() }
                Button("Detect") { detect() }
            }
            HStack(spacing: 6) {
                Circle().fill(found != nil ? StatusColour.good : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                Text(found?.path ?? "Not found").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .padding(.leading, 70)
        }
        .onAppear { refresh() }
        .onChange(of: path) { _, _ in refresh() }
    }

    private func refresh() {
        found = ProgramLocator.locate(program, settingsPath: path)
        Task { @MainActor in JobQueue.shared.refreshAvailability() }
    }

    private func detect() {
        if let u = ProgramLocator.locate(program, settingsPath: "") { path = u.path } else { path = ""; found = nil }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Choose the \(program.title) executable"
        if panel.runModal() == .OK, let u = panel.url { path = u.path }
    }
}

private struct ProgramsPrefs: View {
    @AppStorage(AppSettings.scratchDirKey) private var scratch = ""
    @AppStorage(AppSettings.orcaAutoMoldenKey) private var orcaMolden = true
    @AppStorage(AppSettings.gaussianAutoFormchkKey) private var gaussianFormchk = true

    var body: some View {
        Form {
          Section("Executables") {
            ForEach(QCProgram.allCases) { ProgramRow(program: $0) }
          }
          Section("After jobs") {
            HStack {
                Text("Gaussian scratch").frame(width: 100, alignment: .leading)
                TextField("Scratch directory (optional)", text: $scratch).textFieldStyle(.roundedBorder)
                Button("Choose\u{2026}") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let u = panel.url { scratch = u.path }
                }
            }
            Toggle("After ORCA jobs, convert orbitals to Molden (orca_2mkl) so they can be shown", isOn: $orcaMolden)
                .help("Runs “orca_2mkl <job> -molden” in the job folder when a .gbw was written; orca_2mkl is taken from the ORCA folder.")
            Toggle("After Gaussian jobs and when opening a Gaussian log, convert the .chk with formchk so orbitals can be shown", isOn: $gaussianFormchk)
                .help("Runs “formchk <name>.chk <name>.fchk” in the file's folder when no up-to-date .fchk exists; a newer .fchk is never overwritten. formchk is taken from GAUSS_EXEDIR, the Gaussian folder or PATH.")
            Text("Detect looks in your settings, environment variables, PATH and the usual install folders.")
                .font(.caption).foregroundStyle(.secondary)
          }
        }
        .formStyle(.grouped)
    }
}
