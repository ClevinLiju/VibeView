import SwiftUI
import AppKit
import MolBuild
import MolRender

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
                case .calculations: CalcPrefs()
                case .xtb: XTBPrefs()
                case .programs: ProgramsPrefs()
                case .agents: AgentPrefs()
                }
            }
            .navigationTitle(section.title)
        }
        .frame(width: 780, height: 540)
    }
}

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, viewer, proteins, calculations, xtb, programs, agents
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"; case .viewer: "Viewer"; case .proteins: "Proteins"; case .calculations: "Calculations"
        case .xtb: "xtb"; case .programs: "Programs"; case .agents: "AI Agents"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"; case .viewer: "cube"; case .proteins: "scribble.variable"; case .calculations: "function"
        case .xtb: "bolt"; case .programs: "terminal"; case .agents: "sparkles"
        }
    }
    /// Words that find this section in the search box.
    var keywords: [String] {
        switch self {
        case .general: ["interface", "graphite", "theme", "dark", "background", "colour", "color", "appearance", "sidebar", "tint", "inspector", "restore", "reopen", "windows", "crash", "recover"]
        case .viewer: ["style", "ball", "stick", "labels", "material", "ambient", "occlusion", "depth", "default"]
        case .proteins: ["cartoon", "chain", "water", "focus", "residue", "pdb", "secondary"]
        case .calculations: ["method", "basis", "processors", "memory", "gaussian", "orca"]
        case .xtb: ["xtb", "output", "folder", "log", "delete", "gfn"]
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
            Section("Windows") {
                Toggle("Reopen windows when VibeView starts", isOn: $reopenWindows)
                Caption("Windows open at quit come back, with their view and any unsaved changes. After a crash VibeView always offers to restore them.")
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
                Caption("Changing the style, material or effects in a window also updates these defaults.")
            }
        }
        .formStyle(.grouped)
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
                }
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
    @AppStorage(AppSettings.defaultMethodKey) private var method = "B3LYP"
    @AppStorage(AppSettings.defaultBasisKey) private var basis = "6-31G(d)"
    @AppStorage(AppSettings.processorsKey) private var procs = 4
    @AppStorage(AppSettings.memoryKey) private var memory = "4GB"
    var body: some View {
        Form {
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

private struct XTBPrefs: View {
    @AppStorage(XTBOutputOptions.folderKey) private var folder = ""
    @AppStorage(XTBOutputOptions.deleteLogsKey) private var deleteLogs = false
    var body: some View {
        Form {
            Section("Output") {
                LabeledContent("Save runs in") {
                    HStack {
                        Text(folder.isEmpty ? "Next to the document (or ~/Documents/VibeView Calculations)" : folder)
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
                Caption("xtb.out and the optimized geometry are kept; failed runs keep everything.")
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
                Circle().fill(found != nil ? Color.green : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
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
