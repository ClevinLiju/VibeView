import Foundation
import CGtk
import MolCore

// Linux port of VibeViewApp/Results/ResultsPanel.swift + ResultsTabs.swift: tabs over a loaded calculation result.

enum ResultsTab: String, CaseIterable, Identifiable {
    case trajectory, vibrations, orbitals, uvvis, nmr, zmatrix, summary
    var id: String { rawValue }
    var title: String {
        switch self {
        case .trajectory: "Trajectory"; case .vibrations: "Vibrations"; case .orbitals: "Orbitals"
        case .uvvis: "UV-Vis"; case .nmr: "NMR"; case .zmatrix: "Z-Matrix"; case .summary: "Summary"
        }
    }
    static func available(for r: CalculationResult) -> [ResultsTab] {
        var t: [ResultsTab] = []
        if r.steps.count > 1 || r.energies.count > 1 { t.append(.trajectory) }
        if !r.normalModes.isEmpty { t.append(.vibrations) }
        if !r.orbitals.isEmpty { t.append(.orbitals) }
        if !r.excitedStates.isEmpty { t.append(.uvvis) }
        if r.nmr?.shieldings.isEmpty == false { t.append(.nmr) }
        t.append(.zmatrix)
        t.append(.summary)
        return t
    }
    /// Tabs for a document: the result's tabs, or just the Z-matrix for a structure without results.
    static func available(result r: CalculationResult?, atomCount: Int) -> [ResultsTab] {
        if let r { return available(for: r).filter { $0 != .zmatrix || atomCount > 0 } }
        return atomCount > 0 ? [.zmatrix] : []
    }
}

/// One tab's content. `teardown` removes observers and stops timers when the tab is replaced.
@MainActor protocol ResultsTabContent: AnyObject {
    var root: Ptr { get }
    func teardown()
}

/// Tabs over a loaded calculation result. Only tabs with data are shown.
@MainActor final class ResultsPanel {
    let root: Ptr
    private let editor: EditorModel
    private weak var window: MainWindow?
    private let tabBar: Ptr
    private let content: Ptr
    private let separator: Ptr
    private var picker: ResSegmented?
    private var shownTabs: [ResultsTab] = []
    private var shownTab: ResultsTab?
    private var view: ResultsTabContent?
    private var placeholder: Ptr?

    init(editor: EditorModel, window: MainWindow) {
        ResultsStyle.install()
        self.editor = editor
        self.window = window
        tabBar = Gtk.hbox(0)
        W(tabBar).margins(top: 6, bottom: 6, start: 10, end: 10).halign(GTK_ALIGN_CENTER)
        separator = Gtk.separator()
        content = Gtk.vbox(0)
        W(content).vexpand().hexpand()
        root = Gtk.vbox(0, [tabBar, separator, content])
        W(root).size(-1, 200)
        editor.observe([.result]) { [weak self] _ in self?.refresh(force: true) }
        editor.observe([.molecule, .resultsTab]) { [weak self] _ in self?.refresh(force: false) }
        refresh(force: true)
    }

    private func refresh(force: Bool) {
        let tabs = ResultsTab.available(result: editor.result, atomCount: editor.molecule.atoms.count)
        if tabs != shownTabs {
            shownTabs = tabs
            Gtk.clear(tabBar)
            picker = nil
            if !tabs.isEmpty {
                let p = ResSegmented(tabs.map(\.title), selected: 0) { [weak self] i in
                    guard let self, self.shownTabs.indices.contains(i) else { return }
                    self.editor.resultsTab = self.shownTabs[i]
                }
                picker = p
                Gtk.append(tabBar, p.root)
            }
            W(tabBar).visible(!tabs.isEmpty)
            W(separator).visible(!tabs.isEmpty)
        }
        guard !tabs.isEmpty else {
            show(nil)
            return
        }
        let current = tabs.contains(editor.resultsTab) ? editor.resultsTab : tabs[0]
        picker?.selected = tabs.firstIndex(of: current) ?? 0
        if force || current != shownTab || view == nil { show(current) }
    }

    private func show(_ tab: ResultsTab?) {
        view?.teardown()
        view = nil
        Gtk.clear(content)
        shownTab = tab
        guard let tab else {
            let l = Gtk.label("No results loaded. Open an output file or run a job.", xalign: 0.5, wrap: true)
            W(l).css("vv-res-dim").vexpand().hexpand().valign(GTK_ALIGN_CENTER).margin(12)
            Gtk.append(content, l)
            return
        }
        let v: ResultsTabContent?
        if tab == .zmatrix {
            v = ZMatrixView(editor: editor)
        } else if let r = editor.result {
            switch tab {
            case .trajectory: v = TrajectoryView(editor: editor, result: r)
            case .vibrations: v = VibrationsView(editor: editor, result: r)
            case .orbitals: v = OrbitalsView(editor: editor, result: r)
            case .uvvis: v = UVVisView(result: r)
            case .nmr: v = NMRView(editor: editor, result: r)
            case .zmatrix, .summary: v = SummaryView(result: r, editor: editor)
            }
        } else { v = nil }
        view = v
        if let v { W(v.root).vexpand().hexpand(); Gtk.append(content, v.root) }
    }
}

// MARK: - Summary

/// Always-present overview of a result.
@MainActor final class SummaryView: ResultsTabContent {
    let root: Ptr
    private var wavefunction: WavefunctionSection?

    init(result: CalculationResult, editor: EditorModel? = nil) {
        let g = Gtk.grid(rowSpacing: 6, columnSpacing: 14)
        W(g).margin(12)
        var row: Int32 = 0
        func add(_ k: String, _ v: Ptr) {
            let kl = Gtk.label(k, xalign: 1)
            W(kl).css("vv-res-dim").valign(GTK_ALIGN_START)
            Gtk.attach(g, kl, 0, row)
            W(v).hexpand().halign(GTK_ALIGN_START)
            Gtk.attach(g, v, 1, row)
            row += 1
        }
        func add(_ k: String, _ v: String) {
            let l = Gtk.label(v, xalign: 0, wrap: true, selectable: true)
            W(l).css("vv-res-num")
            add(k, l)
        }
        let setup = CalculationInfoRows(result: result).rows
        if !setup.isEmpty {
            for r in setup { add(r.0, r.1) }
            Gtk.attach(g, Gtk.separator(), 0, row, 2); row += 1
        }
        add(result.program == "orca" ? "Keywords" : "Route", result.routeSection.isEmpty ? "–" : result.routeSection)
        add("Termination", ResL.terminationBadge(result.normalTermination))
        if let e = result.energies.last {
            add("Final energy", String(format: "%.8f Ha", e))
            add("", String(format: "%.2f kcal/mol", e * SpectrumMath.hartreeToKcal))
        }
        if let d = result.dipole {
            add("Dipole", String(format: "%.3f D", (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()))
        }
        add("Steps", "\(max(result.steps.count, result.energies.count))")
        add("Normal modes", "\(result.normalModes.count)")
        add("Orbitals", "\(result.orbitals.count)")
        add("Excited states", "\(result.excitedStates.count)")
        if let n = result.nmr, !n.shieldings.isEmpty {
            add("NMR", "\(n.shieldings.count) shieldings" + (n.couplings.isEmpty ? "" : ", \(n.couplings.count) J couplings"))
        }
        // Wavefunction analysis beside the overview (the panel is wide and short).
        let col = Gtk.hbox(0, [g])
        W(g).valign(GTK_ALIGN_START)
        if let editor {
            let w = WavefunctionSection(editor: editor, result: result)
            wavefunction = w
            let sep = Gtk.separator(true)
            W(sep).margins(top: 12, bottom: 12)
            Gtk.append(col, sep)
            W(w.root).valign(GTK_ALIGN_START).margins(top: 12, bottom: 12, start: 12, end: 12)
            Gtk.append(col, w.root)
            W(sep).visible(editor.wavefunction != nil)
        }
        // No horizontal scrolling, so the wavefunction tables wrap below each other in a narrow panel.
        root = editor == nil ? Gtk.scrolled(col) : Gtk.scrolled(col, hpolicy: GTK_POLICY_NEVER)
    }

    func teardown() { wavefunction?.teardown() }
}

// MARK: - Calculation setup rows

/// Labelled rows describing how a calculation was set up, shared by the viewport card and the
/// Summary tab. Rows the output did not state are omitted.
struct CalculationInfoRows {
    let result: CalculationResult

    init(result: CalculationResult) { self.result = result }

    var info: CalculationInfo? { result.extras?.info }

    var rows: [(String, String)] {
        guard let i = info else { return [] }
        var r: [(String, String)] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { r.append((k, v)) } }
        add("Program", programLabel)
        add("Job", i.jobTypes.isEmpty ? nil : i.jobTypes.joined(separator: " → "))
        add("Method", methodLabel(i))
        add("Basis set", i.methodFamily == "Composite" ? "built into \(i.method ?? "method")" : i.basisSet)
        add("Auxiliary basis", i.auxiliaryBasis)
        add("Dispersion", i.dispersion)
        add("Solvation", i.solvationLabel)
        add("Reference", i.reference)
        if let c = i.charge, let m = i.multiplicity { add("Charge / mult.", "\(c) / \(m) (\(Self.spinName(m)))") }
        add("Electrons", i.electrons.map(String.init))
        add("Basis functions", i.basisFunctions.map(String.init))
        add("Approximations", i.approximations.isEmpty ? nil : i.approximations.joined(separator: ", "))
        add("Grid", i.integrationGrid)
        add("Resources", resourcesLabel(i))
        add("Wall time", i.wallTimeSeconds.map(Self.duration))
        return r
    }

    var programLabel: String? {
        guard let p = result.extras?.program else { return nil }
        let name = ["orca": "ORCA", "gaussian": "Gaussian", "qchem": "Q-Chem", "xtb": "xtb"][p] ?? p
        return [name, result.extras?.programVersion].compactMap { $0 }.joined(separator: " ")
    }

    /// One line for the collapsed card: "B3LYP/def2-SVP · SMD (water) · ORCA 6.1.1".
    var headline: String? {
        guard let i = info else { return nil }
        var parts: [String] = []
        if let lot = i.levelOfTheory { parts.append(lot) }
        if i.solvationModel != nil { parts.append(i.solvationLabel) }
        if let p = programLabel { parts.append(p) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func methodLabel(_ i: CalculationInfo) -> String? {
        guard let m = i.method else { return nil }
        var s = m
        if i.methodFamily == "DFT", let x = i.exchangeFunctional {
            let parts = [x, i.correlationFunctional].compactMap { $0 }.joined(separator: " + ")
            s += " (\(parts)"
            if let h = i.exactExchange { s += String(format: ", %.0f%% HF exchange", h * 100) }
            s += ")"
        } else if let fam = i.methodFamily, fam != "HF", fam.lowercased() != m.lowercased() {
            s += " (\(fam))"
        }
        return s
    }

    private func resourcesLabel(_ i: CalculationInfo) -> String? {
        var parts: [String] = []
        if let c = i.cores { parts.append(c == 1 ? "1 core" : "\(c) cores") }
        if let m = i.memoryPerCoreMB { parts.append("\(m) MB/core") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func spinName(_ m: Int) -> String {
        let names = ["singlet", "doublet", "triplet", "quartet", "quintet", "sextet"]
        return names.indices.contains(m - 1) ? names[m - 1] : "2S+1 = \(m)"
    }

    static func duration(_ s: Double) -> String {
        if s < 60 { return String(format: "%.1f s", s) }
        let t = Int(s.rounded())
        let (h, m, sec) = (t / 3600, (t % 3600) / 60, t % 60)
        return h > 0 ? "\(h) h \(m) min" : "\(m) min \(sec) s"
    }
}
