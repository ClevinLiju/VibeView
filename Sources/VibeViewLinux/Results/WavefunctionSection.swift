import Foundation
import CGtk
import MolCore
import MolIO
import MolAnalysis

// "Wavefunction" section of the Summary tab: basis / electron counts, frontier orbitals, atomic charges
// (Mulliken, Löwdin, Becke; spin populations for open shells), Mayer / Wiberg bond orders and the dipole
// computed from the density matrix. The analysis runs off the main actor once per wavefunction and is kept per
// window, so switching tabs does not recompute it.

/// Cooperative cancellation flag shared with the background analysis.
final class AnalysisCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Per-window cache and runner of `WavefunctionAnalysis`.
@MainActor final class WavefunctionAnalysisStore {
    enum State {
        case idle
        case running(WavefunctionAnalysis.Stage?)
        case done(WavefunctionAnalysis)
        case failed(String)
    }

    private static var stores: [ObjectIdentifier: WavefunctionAnalysisStore] = [:]

    static func of(_ editor: EditorModel) -> WavefunctionAnalysisStore {
        stores = stores.filter { $0.value.editor != nil }
        let key = ObjectIdentifier(editor)
        if let s = stores[key] { return s }
        let s = WavefunctionAnalysisStore(editor)
        stores[key] = s
        return s
    }

    private weak var editor: EditorModel?
    private(set) var wavefunction: Wavefunction?
    private(set) var state: State = .idle { didSet { for l in listeners.values { l() } } }
    private var listeners: [Int: () -> Void] = [:]
    private var nextListener = 0
    private var cancel: AnalysisCancelFlag?
    private var token = 0

    private init(_ editor: EditorModel) { self.editor = editor }

    func listen(_ f: @escaping () -> Void) -> Int { nextListener += 1; listeners[nextListener] = f; return nextListener }
    func unlisten(_ id: Int) { listeners[id] = nil }

    /// Starts the analysis of `wf` unless it is already done or running for the same wavefunction.
    func ensure(_ wf: Wavefunction?, charge: Int?) {
        guard let wf else {
            cancel?.set(); cancel = nil; wavefunction = nil; state = .idle
            return
        }
        if let cur = wavefunction, cur == wf {
            if case .failed = state {} else { return }
        }
        cancel?.set()
        wavefunction = wf
        token += 1
        let my = token
        let flag = AnalysisCancelFlag()
        cancel = flag
        state = .running(nil)
        let opts = WavefunctionAnalysis.Options(molecularCharge: charge, numericalIntegration: true)
        // The store is main-actor isolated (Sendable); it lives as long as its window, so a strong capture is fine.
        let store = self
        Task.detached(priority: .userInitiated) {
            let a = WavefunctionAnalysis.compute(wf, options: opts, progress: { stage in
                Task { @MainActor in
                    guard store.token == my, case .running = store.state else { return }
                    store.state = .running(stage)
                }
            }, isCancelled: { flag.isSet })
            await MainActor.run {
                guard store.token == my else { return }
                store.cancel = nil
                if let a { store.state = .done(a) } else if !flag.isSet { store.state = .failed("The analysis did not finish.") }
            }
        }
    }
}

@MainActor final class WavefunctionSection {
    let root: Ptr
    private let editor: EditorModel
    private let result: CalculationResult?
    private let store: WavefunctionAnalysisStore
    private var observer: Int?
    private var listener: Int?
    private let body: Ptr
    private var scheme: WavefunctionAnalysis.ChargeScheme {
        get { WavefunctionAnalysis.ChargeScheme(rawValue: UserDefaults.standard.string(forKey: Self.schemeKey) ?? "") ?? .mulliken }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.schemeKey) }
    }
    static let schemeKey = "wavefunctionChargeScheme"
    /// The most recently built section (UI test hooks).
    static weak var current: WavefunctionSection?
    private var shownState = ""
    private var chargeTable: Ptr?

    init(editor: EditorModel, result: CalculationResult?) {
        self.editor = editor
        self.result = result
        store = WavefunctionAnalysisStore.of(editor)
        let title = Gtk.label("Wavefunction")
        W(title).css("vv-res-bold")
        body = Gtk.vbox(8)
        root = Gtk.vbox(8, [title, body])
        listener = store.listen { [weak self] in self?.render() }
        observer = editor.observe([.wavefunction, .molecule]) { [weak self] c in
            guard let self else { return }
            if c == .wavefunction { self.start() } else { self.updateButtons() }
        }
        start()
        Self.current = self
    }

    /// UI test hooks: "labels", "colour", "copy" or a scheme name.
    func testAction(_ name: String) {
        if let s = WavefunctionAnalysis.ChargeScheme(rawValue: name) { scheme = s; shownState = ""; render(); return }
        if name == "scroll", let sw = gtk_widget_get_ancestor(cast(root), gtk_scrolled_window_get_type()) {
            let adj = gtk_scrolled_window_get_vadjustment(OpaquePointer(sw))
            gtk_adjustment_set_value(adj, gtk_adjustment_get_upper(adj))
            return
        }
        guard case .done(let a) = store.state else { return }
        switch name {
        case "labels": showLabels(a)
        case "colour": colourAtoms(a)
        case "copy": copyCharges(a)
        default: break
        }
    }

    func teardown() {
        if let o = observer { editor.removeObserver(o) }
        if let l = listener { store.unlisten(l) }
        observer = nil; listener = nil
    }

    private func start() {
        store.ensure(editor.wavefunction, charge: editor.molecule.charge)
        render()
    }

    // MARK: Rendering

    private func render() {
        let key: String
        switch store.state {
        case .idle: key = "idle"
        case .running(let s): key = "run:\(s?.rawValue ?? "")"
        case .done: key = "done"
        case .failed(let m): key = "fail:\(m)"
        }
        guard key != shownState else { return }
        shownState = key
        Gtk.clear(body)
        chargeTable = nil
        W(root).visible(editor.wavefunction != nil)
        switch store.state {
        case .idle: break
        case .running(let stage):
            let sp = Gtk.spinner()
            Gtk.spin(sp, true)
            let l = ResL.caption("Analysing the wavefunction… \(stage.map { "(\($0.rawValue))" } ?? "")")
            Gtk.append(body, Gtk.hbox(8, [sp, l]))
        case .failed(let m):
            Gtk.append(body, ResL.caption(m))
        case .done(let a):
            build(a)
        }
    }

    private static func f(_ v: Double, _ d: Int = 4) -> String {
        var s = String(format: "%.\(d)f", v)
        if s.hasPrefix("-"), Double(s) == 0 { s.removeFirst() }
        return s.hasPrefix("-") ? "−" + s.dropFirst() : s
    }
    private static func signed(_ v: Double, _ d: Int = 4) -> String {
        var s = String(format: "%+.\(d)f", v)
        if Double(s) == 0 { s = "+" + s.dropFirst() }
        return s.hasPrefix("-") ? "−" + s.dropFirst() : s
    }
    static let eVPerHartree = 27.211386245988

    /// A small dim caption that wraps (so it never widens the panel).
    static func note(_ s: String) -> Ptr {
        let l = Gtk.label(s, xalign: 0, wrap: true)
        W(l).classes(["vv-res-caption", "vv-res-dim"])
        gtk_label_set_max_width_chars(cast(l), 44)
        return l
    }

    private func build(_ a: WavefunctionAnalysis) {
        let g = Gtk.grid(rowSpacing: 4, columnSpacing: 14)
        var row: Int32 = 0
        func add(_ k: String, _ v: String, tooltip: String? = nil) {
            let kl = Gtk.label(k, xalign: 1)
            W(kl).css("vv-res-dim").valign(GTK_ALIGN_START)
            let vl = Gtk.label(v, xalign: 0, wrap: true, selectable: true)
            W(vl).css("vv-res-num").hexpand().halign(GTK_ALIGN_START).tooltip(tooltip)
            Gtk.attach(g, kl, 0, row); Gtk.attach(g, vl, 1, row)
            row += 1
        }
        let kind = a.pureFunctions ? "spherical" : "Cartesian"
        add("Basis", "\(a.basisFunctionCount) functions (\(kind)), \(a.shellCount) shells, \(a.primitiveCount) primitives")
        var shell = a.isOpenShell ? "open shell" : "closed shell"
        if a.isOpenShell { shell += a.isUnrestricted ? " (unrestricted)" : " (restricted open)" }
        var el = "\(a.electronCount) (\(a.alphaElectrons) α, \(a.betaElectrons) β), \(shell)"
        if let s2 = a.spinContamination { el += String(format: ", ⟨S²⟩ = %.4f", s2) }
        add("Electrons", el)
        var check = "Tr(PS) = \(Self.f(a.electronsFromDensity, 5))"
        if let n = a.integratedElectrons { check += " · ∫ρ dV = \(Self.f(n, 4)) (Becke grid)" }
        add("Density check", check, tooltip: "Analytic electron count of the density matrix, and the density integrated numerically on an atom-centred grid. Both should equal the electron count.")
        let ecp = a.ecpCoreElectrons.reduce(0, +)
        if ecp > 0 { add("ECP", "\(ecp) core electrons replaced by pseudopotentials (charges use Z − core)") }
        for fr in a.frontier {
            let sfx = fr.label.isEmpty ? "" : " \(fr.label)"
            func e(_ v: Double?) -> String { v.map { "\(Self.f($0, 4)) Ha (\(Self.f($0 * Self.eVPerHartree, 2)) eV)" } ?? "–" }
            add("HOMO\(sfx)", e(fr.homo))
            add("LUMO\(sfx)", e(fr.lumo))
        }
        if let gap = a.gap { add("Gap", "\(Self.f(gap, 4)) Ha · \(Self.f(gap * Self.eVPerHartree, 2)) eV") }
        let d = a.dipoleDebye
        let mag = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
        var dip = "\(Self.f(mag, 4)) D  (x \(Self.f(d.x)), y \(Self.f(d.y)), z \(Self.f(d.z)))"
        if a.dipoleOrigin != .zero { dip += " about the centre of nuclear charge" }
        add("Dipole (wfn)", dip, tooltip: "Nuclear charges plus −Σ P_μν ⟨μ|r|ν⟩ with analytic dipole integrals over the basis.")
        if let fd = result?.dipole {
            let fm = (fd.x * fd.x + fd.y * fd.y + fd.z * fd.z).squareRoot()
            add("Dipole (file)", "\(Self.f(fm, 4)) D  (x \(Self.f(fd.x)), y \(Self.f(fd.y)), z \(Self.f(fd.z)))  Δ|μ| = \(Self.f(abs(fm - mag), 4)) D")
        }
        Gtk.append(body, g)

        // Charges, then bond orders (stacked: the panel is often narrow, and both tables are short and tall).
        let charges = chargesBox(a), bonds = bondsBox(a)
        W(charges).margins(top: 6)
        W(bonds).margins(top: 10)
        Gtk.append(body, charges)
        Gtk.append(body, bonds)
        updateButtons()
    }

    // MARK: Charges

    private var labelButton: Ptr?
    private var colourButton: Ptr?

    private func chargesBox(_ a: WavefunctionAnalysis) -> Ptr {
        let box = Gtk.vbox(6)
        let schemes = WavefunctionAnalysis.ChargeScheme.allCases.filter { a.charges[$0] != nil }
        let sel = schemes.firstIndex(of: scheme) ?? 0
        let picker = ResSegmented(schemes.map(\.title), selected: sel) { [weak self] i in
            guard let self else { return }
            self.scheme = schemes[i]
            self.fillCharges(a)
        }
        let title = Gtk.label("Atomic charges"); W(title).css("vv-res-bold")
        Gtk.append(box, Gtk.hbox(10, [title, picker.root]))
        let buttons = Gtk.hbox(6)
        let lb = Gtk.button("Show as Labels") { [weak self] in self?.showLabels(a) }
        let cb = Gtk.button("Colour Atoms by Charge") { [weak self] in self?.colourAtoms(a) }
        let cp = Gtk.button("Copy Table") { [weak self] in self?.copyCharges(a) }
        W(lb).tooltip("Store the charges on the atoms and label the atoms with them")
        W(cb).tooltip("Custom atom colours from the charges: red negative, white neutral, blue positive (undoable)")
        W(cp).tooltip("Copy all charge schemes as tab-separated text")
        labelButton = lb; colourButton = cb
        for b in [lb, cb, cp] { Gtk.append(buttons, b) }
        Gtk.append(box, buttons)
        let holder = Gtk.vbox(0)
        chargeTable = holder
        Gtk.append(box, holder)
        fillCharges(a)
        return box
    }

    private static let maxRows = 400

    private func fillCharges(_ a: WavefunctionAnalysis) {
        guard let holder = chargeTable else { return }
        Gtk.clear(holder)
        let s = WavefunctionAnalysis.ChargeScheme.allCases.contains(scheme) && a.charges[scheme] != nil ? scheme : .mulliken
        let q = a.charges[s] ?? []
        let spin = a.spinPopulations[s]
        let fileQ: [Double]? = s == .mulliken && result?.mullikenCharges.count == a.atomCount ? result?.mullikenCharges : nil
        let g = Gtk.grid(rowSpacing: 2, columnSpacing: 14)
        var cols = ["Atom", "Charge"]
        if spin != nil { cols.append("Spin") }
        if fileQ != nil { cols.append("File") }
        for (c, t) in cols.enumerated() { Gtk.attach(g, ResL.header(t, width: -1, xalign: c == 0 ? 0 : 1), Int32(c), 0) }
        for i in 0..<min(q.count, Self.maxRows) {
            var cells = ["\(Elements.symbol(a.atomicNumbers[i]))\(i + 1)", Self.signed(q[i])]
            if let spin { cells.append(Self.signed(spin[i])) }
            if let fileQ { cells.append(Self.signed(fileQ[i])) }
            for (c, t) in cells.enumerated() {
                let l = Gtk.label(t, xalign: c == 0 ? 0 : 1, selectable: false)
                W(l).css("vv-res-num")
                if c == 1 { W(l).css(q[i] < -0.05 ? "vv-res-red" : "vv-res-num") }
                Gtk.attach(g, l, Int32(c), Int32(i + 1))
            }
        }
        Gtk.append(holder, g)
        var notes: [String] = []
        if q.count > Self.maxRows { notes.append("First \(Self.maxRows) of \(q.count) atoms shown; Copy Table has all.") }
        notes.append("Σ = \(Self.signed(q.reduce(0, +)))" + (spin.map { " · Σ spin = \(Self.signed($0.reduce(0, +)))" } ?? ""))
        if s == .becke { notes.append("Becke: fuzzy-cell partition of the numerical density (size-adjusted cells).") }
        for n in notes { Gtk.append(holder, Self.note(n)) }
    }

    /// Molecule atom index for each wavefunction nucleus, nil when the structure does not correspond.
    private func atomMap(_ a: WavefunctionAnalysis) -> [Int]? {
        guard let wf = editor.wavefunction else { return nil }
        let atoms = editor.molecule.atoms
        guard atoms.count == a.atomCount else { return nil }
        let pos = wf.nuclearPositions.map { $0 * PhysConst.bohrToAngstrom }
        // Same order and elements: map by index (the orientation may differ, e.g. input vs standard orientation).
        if zip(atoms, a.atomicNumbers).allSatisfy({ $0.atomicNumber == $1 }) { return Array(0..<atoms.count) }
        // Otherwise match each nucleus to the nearest atom of the same element.
        var used = Set<Int>(), map: [Int] = []
        for (i, p) in pos.enumerated() {
            let best = atoms.indices.filter { !used.contains($0) && atoms[$0].atomicNumber == a.atomicNumbers[i] }
                .min { simd_dist(atoms[$0].position, p) < simd_dist(atoms[$1].position, p) }
            guard let b = best, simd_dist(atoms[b].position, p) < 0.05 else { return nil }
            used.insert(b); map.append(b)
        }
        return map
    }

    private func simd_dist(_ a: Vec3, _ b: Vec3) -> Double { let d = a - b; return (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot() }

    private func updateButtons() {
        guard case .done(let a) = store.state else { return }
        let ok = atomMap(a) != nil
        for b in [labelButton, colourButton].compactMap({ $0 }) {
            W(b).sensitive(ok)
            if !ok { W(b).tooltip("The structure no longer matches the wavefunction's atoms") }
        }
    }

    private func currentCharges(_ a: WavefunctionAnalysis) -> (WavefunctionAnalysis.ChargeScheme, [Double])? {
        if let q = a.charges[scheme] { return (scheme, q) }
        return a.charges[.mulliken].map { (.mulliken, $0) }
    }

    private func showLabels(_ a: WavefunctionAnalysis) {
        guard let map = atomMap(a), let (s, q) = currentCharges(a) else { return }
        editor.apply("Set \(s.title) Charges") { m in for (i, j) in map.enumerated() { m.atoms[j].charge = q[i] } }
        editor.renderOptions.labelMode = .charge
    }

    private func colourAtoms(_ a: WavefunctionAnalysis) {
        guard let map = atomMap(a), let (s, q) = currentCharges(a) else { return }
        let m = max(q.map(abs).max() ?? 0, 1e-6)
        editor.apply("Colour by \(s.title) Charge") { mol in
            for (i, j) in map.enumerated() {
                let c = ESPColorMap.color(q[i], range: -m...m)
                mol.atoms[j].customColor = SIMD3(Double(c.x), Double(c.y), Double(c.z))
            }
        }
    }

    private func copyCharges(_ a: WavefunctionAnalysis) {
        let schemes = WavefunctionAnalysis.ChargeScheme.allCases.filter { a.charges[$0] != nil }
        var head = ["Atom", "Element"] + schemes.map(\.title)
        let spinSchemes = schemes.filter { a.spinPopulations[$0] != nil }
        head += spinSchemes.map { "\($0.title) spin" }
        var lines = [head.joined(separator: "\t")]
        for i in 0..<a.atomCount {
            var r = ["\(i + 1)", Elements.symbol(a.atomicNumbers[i])]
            r += schemes.map { String(format: "%.6f", a.charges[$0]![i]) }
            r += spinSchemes.map { String(format: "%.6f", a.spinPopulations[$0]![i]) }
            lines.append(r.joined(separator: "\t"))
        }
        Clipboard.setText(root, lines.joined(separator: "\n") + "\n")
        editor.statusMessage = "Copied \(a.atomCount) atomic charges"
    }

    // MARK: Bond orders

    private func bondPairs(_ a: WavefunctionAnalysis) -> [(Int, Int)] {
        var set = Set(a.bondedPairs(threshold: 0.1).map { "\($0.0)-\($0.1)" })
        var pairs = a.bondedPairs(threshold: 0.1)
        if let map = atomMap(a) {
            var inv = [Int: Int]()
            for (i, j) in map.enumerated() { inv[j] = i }
            for b in editor.molecule.bonds {
                guard let x = inv[b.a], let y = inv[b.b] else { continue }
                let (p, q) = (min(x, y), max(x, y))
                if set.insert("\(p)-\(q)").inserted { pairs.append((p, q)) }
            }
        }
        return pairs.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
    }

    private func bondsBox(_ a: WavefunctionAnalysis) -> Ptr {
        let box = Gtk.vbox(6)
        let title = Gtk.label("Bond orders"); W(title).css("vv-res-bold")
        let pairs = bondPairs(a)
        let wf = editor.wavefunction
        func dist(_ i: Int, _ j: Int) -> Double? {
            guard let wf, wf.nuclearPositions.indices.contains(max(i, j)) else { return nil }
            return simd_dist(wf.nuclearPositions[i], wf.nuclearPositions[j]) * PhysConst.bohrToAngstrom
        }
        let hasW = !a.wibergBondOrders.isEmpty
        let copy = Gtk.button("Copy Table") { [weak self] in
            guard let self else { return }
            var lines = ["Atom A\tAtom B\tDistance/Å\tMayer" + (hasW ? "\tWiberg (Löwdin)" : "")]
            for (i, j) in pairs {
                var r = ["\(Elements.symbol(a.atomicNumbers[i]))\(i + 1)", "\(Elements.symbol(a.atomicNumbers[j]))\(j + 1)",
                         dist(i, j).map { String(format: "%.4f", $0) } ?? "", String(format: "%.4f", a.bondOrder(i, j))]
                if hasW { r.append(String(format: "%.4f", a.bondOrder(i, j, wiberg: true))) }
                lines.append(r.joined(separator: "\t"))
            }
            Clipboard.setText(self.root, lines.joined(separator: "\n") + "\n")
            self.editor.statusMessage = "Copied \(pairs.count) bond orders"
        }
        Gtk.append(box, Gtk.hbox(10, [title, copy]))
        let g = Gtk.grid(rowSpacing: 2, columnSpacing: 14)
        var cols = ["Bond", "Å", "Mayer"]
        if hasW { cols.append("Wiberg (Löwdin)") }
        for (c, t) in cols.enumerated() { Gtk.attach(g, ResL.header(t, width: -1, xalign: c == 0 ? 0 : 1), Int32(c), 0) }
        for (r, (i, j)) in pairs.prefix(Self.maxRows).enumerated() {
            var cells = ["\(Elements.symbol(a.atomicNumbers[i]))\(i + 1)–\(Elements.symbol(a.atomicNumbers[j]))\(j + 1)",
                         dist(i, j).map { String(format: "%.3f", $0) } ?? "–", Self.f(a.bondOrder(i, j), 3)]
            if hasW { cells.append(Self.f(a.bondOrder(i, j, wiberg: true), 3)) }
            for (c, t) in cells.enumerated() {
                let l = Gtk.label(t, xalign: c == 0 ? 0 : 1)
                W(l).css("vv-res-num")
                Gtk.attach(g, l, Int32(c), Int32(r + 1))
            }
        }
        Gtk.append(box, g)
        Gtk.append(box, Self.note(pairs.isEmpty ? "No bonds with Mayer order ≥ 0.1." : "Bonds of the structure and pairs with Mayer order ≥ 0.1."))
        return box
    }
}
