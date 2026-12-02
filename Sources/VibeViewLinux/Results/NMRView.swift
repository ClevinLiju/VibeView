import Foundation
import CGtk
import CCairo
import MolCore
import MolIO
import MolAnalysis

/// NMR tab: chemical shifts from computed shieldings (δ = σ_ref − σ), per nucleus. Reference picker (computed
/// tables per level, generic values, a typed σ_ref, or the mean σ of a reference calculation loaded from a file),
/// equivalent-nuclei averaging, Lorentzian lines (FWHM in ppm or Hz), first-order multiplets from J couplings,
/// a zoomable spectrum (wheel zooms around the pointer, drag pans, double-click resets; ppm decreases to the right)
/// and the shift table. Clicking a peak or a row selects the nuclei in the 3D view. Linux only for now; the
/// science lives in MolAnalysis/NMRShifts.swift.
@MainActor final class NMRView: ResultsTabContent {
    let root: Ptr
    private let editor: EditorModel
    private let result: CalculationResult
    private let nmr: NMRData
    private var observer: Int?
    /// The view on screen (UI test hooks).
    static weak var current: NMRView?

    // settings (persisted)
    static let fwhmKey = "vibeview.nmr.fwhm", unitKey = "vibeview.nmr.fwhmUnit", eqKey = "vibeview.nmr.equivalence"
    static let mhzKey = "vibeview.nmr.mhz", multKey = "vibeview.nmr.multiplets"
    private var fwhm: Double = { let v = UserDefaults.standard.double(forKey: NMRView.fwhmKey); return v > 0 ? v : 2 }()
    private var fwhmInHz: Bool = UserDefaults.standard.object(forKey: NMRView.unitKey) as? Bool ?? true
    private var equivalence: NMREquivalence = NMREquivalence(rawValue: UserDefaults.standard.string(forKey: NMRView.eqKey) ?? "") ?? .topological
    private var protonMHz: Double = { let v = UserDefaults.standard.double(forKey: NMRView.mhzKey); return v > 0 ? v : 400 }()
    private var multiplets: Bool = UserDefaults.standard.object(forKey: NMRView.multKey) as? Bool ?? true

    // reference
    /// Reference sets loaded from files during this session (shared by every NMR tab).
    private static var loadedReferences: [NMRReferenceSet] = []
    private var referenceSets: [NMRReferenceSet] { NMRReferenceSet.builtIn + Self.loadedReferences }
    private var referenceIndex = 0
    /// Values typed by the user, per element; they override the chosen set.
    private var customReference: [Int: Double] = [:]

    private let elements: [Int]
    private var element: Int
    private var table: NMRShiftTable!
    private var lines: [NMRLine] = []
    private var selectedSignal: Int?

    // chart state
    private var window: ClosedRange<Double>?
    private var home: ClosedRange<Double> = 0...10
    private var mouse: (x: Double, y: Double)?
    private var drag: (x0: Double, w0: ClosedRange<Double>)?

    // widgets
    private var chart: Ptr!
    private var nucleusPicker: ResSegmented?
    private var rowTable: ResRowTable!
    private var rowEntries: [Int] = []          // row -> index into table.entries
    private var refDropdownBox: Ptr!
    private var refDropdown: Ptr?
    private var refEntry: Ptr!
    private var refNote: Ptr!
    private var fwhmEntry: Ptr!
    private var mhzEntry: Ptr?
    private var levelLabel: Ptr!
    private var syncing = false

    init(editor: EditorModel, result: CalculationResult) {
        self.editor = editor
        self.result = result
        self.nmr = result.nmr ?? NMRData()
        let present = nmr.elements
        let order = [1, 6, 19, 15, 7, 14, 9]
        elements = present.sorted { a, b in
            let ia = order.firstIndex(of: a) ?? 100 + a, ib = order.firstIndex(of: b) ?? 100 + b
            return ia < ib
        }
        element = elements.first ?? 1
        let best = NMRReferenceSet.bestMatch(levelOfTheory: nmr.levelOfTheory)
        let left = Gtk.vbox(6)
        W(left).margin(10).size(420, -1)
        let tableBox = Gtk.vbox(0)
        root = Gtk.paned(false, left, tableBox, position: 640, resizeStart: true, resizeEnd: true)
        referenceIndex = referenceSets.firstIndex { $0.id == best.id } ?? 0
        Gtk.append(left, controls())
        chart = makeChart()
        Gtk.append(left, chart)
        rowTable = ResRowTable(columns: Self.cols)
        rowTable.onSelect = { [weak self] r in self?.rowSelected(r) }
        W(rowTable.root).size(300, -1)
        Gtk.append(tableBox, tableActions())
        Gtk.append(tableBox, rowTable.root)
        observer = editor.observe([.selection]) { [weak self] _ in self?.selectionChanged() }
        Self.current = self
        recompute(resetWindow: true)
    }

    func teardown() {
        if let o = observer { editor.removeObserver(o) }
        observer = nil
        if Self.current === self { Self.current = nil }
    }

    // MARK: Derived data

    private var molecule: Molecule? { result.steps.last }

    /// σ_ref per element: the chosen set with the user's typed values on top.
    private var referenceValues: [Int: Double] {
        var v = referenceSets.indices.contains(referenceIndex) ? referenceSets[referenceIndex].values : [:]
        for (z, x) in customReference { v[z] = x }
        return v
    }

    private var isotope: NMRIsotope { NMRIsotope.forElement(element) }
    private var nucleusMHz: Double { isotope.frequencyMHz(protonMHz: protonMHz) }
    private var hasCouplings: Bool { !nmr.couplings.isEmpty }
    /// Line width in ppm for the current nucleus.
    private var fwhmPPM: Double {
        if fwhmInHz { return nucleusMHz > 0 ? fwhm / nucleusMHz : fwhm / protonMHz }
        return fwhm
    }

    private func recompute(resetWindow: Bool) {
        table = NMRShiftTable(shieldings: nmr.shieldings, molecule: molecule, reference: referenceValues, equivalence: equivalence)
        lines = NMRSpectrum.lines(table, element: element, couplings: multiplets ? nmr.couplings : [], protonMHz: protonMHz)
        home = NMRSpectrum.defaultRange(element: element, lines: lines)
        if resetWindow || window == nil { window = home }
        if let s = selectedSignal, !table.signals.indices.contains(s) || table.signals[s].element != element { selectedSignal = nil }
        rebuildTable()
        syncReferenceWidgets()
        selectionChanged()
        W(chart).queueDraw()
    }

    // MARK: Controls

    private func controls() -> Ptr {
        let v = Gtk.vbox(5)
        // Row 1: nucleus and reference
        let row1 = Gtk.hbox(8)
        if elements.count > 1 {
            nucleusPicker = ResSegmented(elements.map { NMRIsotope.forElement($0).label }, selected: 0) { [weak self] i in
                guard let self, self.elements.indices.contains(i) else { return }
                self.element = self.elements[i]
                self.selectedSignal = nil
                self.recompute(resetWindow: true)
            }
            Gtk.append(row1, nucleusPicker!.root)
        } else {
            let l = Gtk.label(NMRIsotope.forElement(element).label + " NMR"); W(l).css("vv-res-bold")
            Gtk.append(row1, l)
        }
        Gtk.append(row1, ResL.caption("Reference"))
        refDropdownBox = Gtk.hbox(0)
        Gtk.append(row1, refDropdownBox)
        rebuildReferenceDropdown()
        Gtk.append(row1, ResL.caption("σ_ref"))
        refEntry = Gtk.entry("")
        gtk_editable_set_width_chars(cast(refEntry), 7)
        W(refEntry).css("vv-res-num").tooltip("Reference shielding (ppm) for this nucleus; type a value and press Enter to override the chosen set")
        Signal.void(refEntry, "activate") { [weak self] in self?.commitReferenceEntry() }
        Gtk.append(row1, refEntry)
        let load = Gtk.button("Load Reference…", flat: true) { [weak self] in self?.loadReference() }
        W(load).css("vv-res-caption").tooltip("Open the output of the reference compound (e.g. TMS) computed at the same level: its mean shielding per element becomes σ_ref")
        Gtk.append(row1, load)
        Gtk.append(v, row1)

        // Row 2: width, equivalence, multiplets
        let row2 = Gtk.hbox(8)
        Gtk.append(row2, ResL.caption("FWHM"))
        fwhmEntry = Gtk.entry(Self.format(fwhm))
        gtk_editable_set_width_chars(cast(fwhmEntry), 5)
        W(fwhmEntry).css("vv-res-num").tooltip("Lorentzian full width at half maximum")
        Signal.void(fwhmEntry, "activate") { [weak self] in self?.commitFWHM() }
        Gtk.append(row2, fwhmEntry)
        let unit = ResSegmented(["Hz", "ppm"], selected: fwhmInHz ? 0 : 1) { [weak self] i in
            guard let self else { return }
            // keep the visible width when switching units
            let ppm = self.fwhmPPM
            self.fwhmInHz = i == 0
            let mhz = self.nucleusMHz > 0 ? self.nucleusMHz : self.protonMHz
            self.fwhm = self.fwhmInHz ? ppm * mhz : ppm
            Gtk.setText(self.fwhmEntry, Self.format(self.fwhm))
            self.saveSettings()
            W(self.chart).queueDraw()
        }
        for b in unit.buttons { W(b).css("vv-res-caption") }
        Gtk.append(row2, unit.root)
        let eqCases = NMREquivalence.allCases
        let eq = Gtk.dropdown(eqCases.map(\.title), selected: eqCases.firstIndex(of: equivalence) ?? 2) { _ in }
        W(eq).tooltip("Average equivalent nuclei into one signal: none, freely rotating methyl groups, or all topologically equivalent atoms (also merges diastereotopic protons)")
        Signal.pointer(eq, "notify::selected") { [weak self] _ in
            guard let self else { return }
            let i = Gtk.dropdownSelected(eq)
            guard eqCases.indices.contains(i), eqCases[i] != self.equivalence else { return }
            self.equivalence = eqCases[i]
            self.saveSettings()
            self.recompute(resetWindow: false)
        }
        Gtk.append(row2, ResL.caption("Average"))
        Gtk.append(row2, eq)
        if hasCouplings {
            let mc = Gtk.check("Multiplets", active: multiplets) { [weak self] on in
                guard let self else { return }
                self.multiplets = on
                self.saveSettings()
                self.recompute(resetWindow: false)
            }
            W(mc).css("vv-res-caption").tooltip("First-order splitting by the computed J couplings (n equivalent neighbours → n+1 lines). ¹³C and other rare nuclei stay singlets (¹H-decoupled, natural abundance)")
            Gtk.append(row2, mc)
        }
        let mhz = Gtk.entry(String(format: "%.0f", protonMHz))
        gtk_editable_set_width_chars(cast(mhz), 4)
        W(mhz).css("vv-res-num").tooltip("Spectrometer ¹H frequency (MHz): converts J and widths in Hz to ppm")
        Signal.void(mhz, "activate") { [weak self] in
            guard let self else { return }
            if let v = resParseNumber(Gtk.text(mhz)), v >= 20, v <= 2000 { self.protonMHz = v; self.saveSettings(); self.recompute(resetWindow: false) }
            Gtk.setText(mhz, String(format: "%.0f", self.protonMHz))
        }
        mhzEntry = mhz
        Gtk.append(row2, mhz)
        Gtk.append(row2, ResL.caption("MHz"))
        Gtk.append(v, row2)

        levelLabel = ResL.caption("", xalign: 0)
        Gtk.ellipsize(levelLabel)
        refNote = levelLabel
        Gtk.append(v, levelLabel)
        return v
    }

    private func tableActions() -> Ptr {
        let row = Gtk.hbox(6)
        W(row).margins(top: 6, bottom: 4, start: 8, end: 8)
        let labels = Gtk.button("Show δ as Labels", flat: true) { [weak self] in self?.showLabels() }
        W(labels).css("vv-res-caption").tooltip("Label every nucleus with its chemical shift in the 3D view (Labels ▸ Custom)")
        W(labels).sensitive(atomsMatch)
        Gtk.append(row, labels)
        let sp = Gtk.hbox(0); W(sp).hexpand()
        Gtk.append(row, sp)
        let copy = Gtk.button("Copy Table", flat: true) { [weak self] in
            guard let self else { return }
            Clipboard.setText(self.root, self.table.tsv())
            self.editor.statusMessage = "Copied the NMR shift table"
        }
        W(copy).css("vv-res-caption").tooltip("Copy every nucleus (atom, element, σ, δ, signal δ, equivalent atoms) as tab-separated text")
        Gtk.append(row, copy)
        let csv = Gtk.button("CSV…", flat: true) { [weak self] in self?.exportCSV() }
        W(csv).css("vv-res-caption").tooltip("Export the shift table and the current spectrum as CSV")
        Gtk.append(row, csv)
        return row
    }

    private static func format(_ v: Double) -> String {
        v >= 100 ? String(format: "%.0f", v) : v >= 1 ? String(format: "%.2f", v) : String(format: "%.4f", v)
    }

    private func saveSettings() {
        let d = UserDefaults.standard
        d.set(fwhm, forKey: Self.fwhmKey); d.set(fwhmInHz, forKey: Self.unitKey); d.set(equivalence.rawValue, forKey: Self.eqKey)
        d.set(protonMHz, forKey: Self.mhzKey); d.set(multiplets, forKey: Self.multKey)
    }

    private func commitFWHM() {
        if let v = resParseNumber(Gtk.text(fwhmEntry)), v > 0, v < (fwhmInHz ? 5000 : 50) { fwhm = v; saveSettings(); W(chart).queueDraw() }
        Gtk.setText(fwhmEntry, Self.format(fwhm))
    }

    private func rebuildReferenceDropdown() {
        Gtk.clear(refDropdownBox)
        let sets = referenceSets
        let dd = Gtk.dropdown(sets.map(\.title), selected: referenceIndex) { _ in }
        Signal.pointer(dd, "notify::selected") { [weak self] _ in
            guard let self, !self.syncing else { return }
            let i = Gtk.dropdownSelected(dd)
            guard sets.indices.contains(i) else { return }
            self.referenceIndex = i
            self.customReference = [:]
            self.recompute(resetWindow: true)
        }
        refDropdown = dd
        Gtk.append(refDropdownBox, dd)
    }

    private func syncReferenceWidgets() {
        syncing = true
        defer { syncing = false }
        if let dd = refDropdown { Gtk.setDropdown(dd, referenceIndex) }
        let v = referenceValues[element]
        Gtk.setText(refEntry, v.map { String(format: "%.3f", $0) } ?? "")
        let set = referenceSets.indices.contains(referenceIndex) ? referenceSets[referenceIndex] : nil
        if let d = refDropdown { W(d).tooltip(set?.note ?? "") }
        var parts: [String] = []
        if let lot = nmr.levelOfTheory { parts.append("Shieldings: \(lot)\(nmr.method.map { " (\($0))" } ?? "")") }
        let iso = isotope
        if let v {
            let custom = customReference[element] != nil
            parts.append("δ = σ_ref − σ, σ_ref(\(iso.label)\(iso.referenceCompound.isEmpty ? "" : ", " + iso.referenceCompound)) = \(String(format: "%.3f", v)) ppm\(custom ? " (typed)" : "")")
        } else {
            parts.append("No reference for \(iso.label): type σ_ref or load a reference calculation")
        }
        if multiplets && hasCouplings && iso.abundance >= 0.5 { parts.append(String(format: "J at %.0f MHz", protonMHz)) }
        Gtk.setLabel(refNote, parts.joined(separator: " · "))
        W(refNote).tooltip(set?.note ?? "")
    }

    private func commitReferenceEntry() {
        let t = Gtk.text(refEntry).trimmingCharacters(in: .whitespaces)
        if t.isEmpty { customReference[element] = nil }
        else if let v = resParseNumber(t), v.isFinite { customReference[element] = v }
        recompute(resetWindow: false)
    }

    private func loadReference() {
        let win = gtk_widget_get_root(cast(root)).map { Ptr($0) }
        Dialogs.open(window: win, title: "Load NMR Reference", folder: editor.fileURL?.deletingLastPathComponent(),
                     patterns: ["*.out", "*.log", "*.OUT", "*.LOG"], filterName: "Calculation outputs") { [weak self] url in
            guard let self, let url else { return }
            do {
                let f = try MolecularFileLoader.load(url: url)
                guard let n = f.result?.nmr, !n.shieldings.isEmpty else {
                    Dialogs.alert(window: win, "No NMR shieldings in \(url.lastPathComponent)",
                                  detail: "Run an NMR job on the reference compound (e.g. TMS) at the same level of theory.")
                    return
                }
                var set = NMRReferenceSet.fromCalculation(n, title: url.deletingPathExtension().lastPathComponent)
                if let lot = n.levelOfTheory { set.title += " (\(lot))" }
                if let mine = self.nmr.levelOfTheory, let theirs = n.levelOfTheory,
                   mine.caseInsensitiveCompare(theirs) != .orderedSame {
                    set.note += " Warning: computed at \(theirs), the shieldings at \(mine)."
                    self.editor.statusMessage = "Reference level (\(theirs)) differs from the shieldings (\(mine))"
                }
                Self.loadedReferences.removeAll { $0.id == set.id }
                Self.loadedReferences.append(set)
                self.referenceIndex = self.referenceSets.firstIndex { $0.id == set.id } ?? 0
                self.customReference = [:]
                self.rebuildReferenceDropdown()
                self.recompute(resetWindow: true)
            } catch {
                Dialogs.error(window: win, "Could not read \(url.lastPathComponent)", error)
            }
        }
    }

    // MARK: Table

    private static let cols: [(String, Int32, Float)] = [("Atom", 50, 0), ("σ (ppm)", 70, 1), ("Δσ", 56, 1), ("δ (ppm)", 64, 1),
                                                          ("Signal δ", 64, 1), ("nH", 30, 1), ("Equivalent atoms", 130, 0)]

    private func rebuildTable() {
        rowTable.clear()
        rowEntries = []
        let aniso = Dictionary(nmr.shieldings.map { ($0.atomIndex, $0.anisotropy) }, uniquingKeysWith: { _, b in b })
        let sym = Elements.symbol(element)
        for (k, e) in table.entries.enumerated() where e.element == element {
            let s = table.signals[e.signal]
            let c = Self.cols
            let eq = s.atoms.count > 1 ? s.atoms.map { "\(sym)\($0 + 1)" }.joined(separator: ", ") : "–"
            rowTable.add([ResL.cell("\(sym)\(e.atomIndex + 1)", width: c[0].1),
                          ResL.cell(String(format: "%.3f", e.sigma), width: c[1].1, xalign: 1),
                          ResL.cell((aniso[e.atomIndex] ?? nil).map { String(format: "%.2f", $0) } ?? "–", width: c[2].1, xalign: 1, classes: ["vv-res-dim"]),
                          ResL.cell(e.delta.map { String(format: "%.2f", $0) } ?? "–", width: c[3].1, xalign: 1, classes: ["vv-res-bold"]),
                          ResL.cell(s.delta.map { String(format: "%.2f", $0) } ?? "–", width: c[4].1, xalign: 1),
                          ResL.cell("\(s.count)", width: c[5].1, xalign: 1, classes: ["vv-res-dim"]),
                          ResL.cell(eq, width: c[6].1, classes: ["vv-res-dim"])])
            rowEntries.append(k)
        }
    }

    private func rowSelected(_ r: Int?) {
        guard let r, rowEntries.indices.contains(r) else { return }
        let e = table.entries[rowEntries[r]]
        selectSignal(e.signal)
    }

    private func selectSignal(_ s: Int?) {
        selectedSignal = s
        if let s, atomsMatch { editor.selection = Set(table.signals[s].atoms) }
        syncTableSelection()
        W(chart).queueDraw()
    }

    /// The editor's atoms are the result's final geometry (same count and elements): selection and labels map 1:1.
    private var atomsMatch: Bool {
        let m = editor.molecule
        return nmr.shieldings.allSatisfy { m.atoms.indices.contains($0.atomIndex) && m.atoms[$0.atomIndex].atomicNumber == $0.element }
    }

    private func selectionChanged() {
        let sel = editor.selection
        if sel.isEmpty { selectedSignal = nil }
        else if let s = table.signals.indices.first(where: { table.signals[$0].element == element && Set(table.signals[$0].atoms) == sel })
                    ?? table.signals.indices.first(where: { table.signals[$0].element == element && sel.count == 1 && table.signals[$0].atoms.contains(sel.first!) }) {
            selectedSignal = s
        } else { selectedSignal = nil }
        syncTableSelection()
        W(chart).queueDraw()
    }

    private func syncTableSelection() {
        guard let s = selectedSignal else { rowTable.select(nil, scroll: false); return }
        let sel = editor.selection
        let row = rowEntries.firstIndex { sel.contains(table.entries[$0].atomIndex) && table.entries[$0].signal == s }
            ?? rowEntries.firstIndex { table.entries[$0].signal == s }
        rowTable.select(row)
    }

    // MARK: Labels / export

    private func showLabels() {
        guard atomsMatch else { return }
        let deltas: [Int: Double] = Dictionary(table.entries.compactMap { e in
            (equivalence == .none ? e.delta : table.signals[e.signal].delta).map { (e.atomIndex, $0) }
        }, uniquingKeysWith: { a, _ in a })
        guard !deltas.isEmpty else { editor.statusMessage = "No chemical shifts to show: no reference shielding"; return }
        editor.apply("Show NMR Shifts as Labels") { m in
            for i in m.atoms.indices { m.atoms[i].label = deltas[i].map { String(format: "%.2f", $0) } }
        }
        editor.renderOptions.labelMode = .custom
    }

    private func exportCSV() {
        var text = "# NMR shifts" + (nmr.levelOfTheory.map { " (\($0))" } ?? "") + "\n"
        text += table.tsv(separator: ",")
        text += "\n# \(isotope.label) spectrum, FWHM \(String(format: "%.4f", fwhmPPM)) ppm\nshift_ppm,intensity\n"
        let pts = NMRSpectrum.curve(lines, fwhm: fwhmPPM, range: home, count: max(2000, min(40_000, Int((home.upperBound - home.lowerBound) / max(fwhmPPM / 8, 1e-5)))))
        for p in pts { text += String(format: "%.5f,%.6g\n", p.x, p.y) }
        let base = editor.exportBaseName
        let win = gtk_widget_get_root(cast(root)).map { Ptr($0) }
        Dialogs.save(window: win, title: "Export NMR", folder: editor.fileURL?.deletingLastPathComponent(),
                     name: base + "-nmr-\(isotope.label.filter { $0.isLetter }).csv") { url in
            guard var url else { return }
            if url.pathExtension.isEmpty { url.appendPathExtension("csv") }
            do { try text.write(to: url, atomically: true, encoding: .utf8) }
            catch { Dialogs.alert(window: win, "Could not export the NMR data", detail: error.localizedDescription) }
        }
    }

    // MARK: Chart

    private func frame(_ w: Double, _ h: Double, _ win: ClosedRange<Double>, yHi: Double) -> ChartFrame {
        // reversed x: high δ on the left
        ChartFrame(width: w, height: h, xLo: win.upperBound, xHi: win.lowerBound, yLo: 0, yHi: yHi)
    }

    private func clamp(_ w: ClosedRange<Double>) -> ClosedRange<Double> {
        let a0 = home.lowerBound - (home.upperBound - home.lowerBound), b0 = home.upperBound + (home.upperBound - home.lowerBound)
        let span = max(fwhmPPM * 4, 1e-3, min(b0 - a0, w.upperBound - w.lowerBound))
        var a = (w.lowerBound + w.upperBound) / 2 - span / 2, b = a + span
        if a < a0 { b += a0 - a; a = a0 }
        if b > b0 { a -= b - b0; b = b0 }
        return a...b
    }

    private func makeChart() -> Ptr {
        var area: Ptr!
        area = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            self.draw(ChartCanvas(cr: cr), Double(w), Double(h), widget: area)
        }
        W(area).vexpand().hexpand().size(-1, 140)
        ResInput.onDrag(area, begin: { [weak self] x, _ in
            guard let self, let w = self.window else { return }
            self.drag = (x, w)
        }, update: { [weak self] dx, _ in
            guard let self, let d = self.drag else { return }
            guard abs(dx) > 2 else { return }
            let f = self.frame(Double(W(area).width), Double(W(area).height), d.w0, yHi: 1)
            let dd = dx / max(1, f.plotW) * (d.w0.upperBound - d.w0.lowerBound)     // reversed axis: drag right = higher δ
            self.window = self.clamp((d.w0.lowerBound + dd)...(d.w0.upperBound + dd))
            W(area).queueDraw()
        }, end: { [weak self] in self?.drag = nil })
        ResInput.onClick(area) { [weak self] n, x, y in
            guard let self, let win = self.window else { return }
            if n == 2 { self.window = self.home; W(area).queueDraw(); return }
            let f = self.frame(Double(W(area).width), Double(W(area).height), win, yHi: 1)
            guard f.contains(x, y) else { return }
            self.selectSignal(self.hitSignal(x, f))
        }
        ResInput.onScroll(area) { [weak self] _, dy in
            guard let self, let base = self.window else { return false }
            let k = exp(max(-0.5, min(0.5, dy * 0.15)))
            let f = self.frame(Double(W(area).width), Double(W(area).height), base, yHi: 1)
            let at = min(max(self.mouse.map { f.x.value($0.x) } ?? (base.lowerBound + base.upperBound) / 2, base.lowerBound), base.upperBound)
            self.window = self.clamp((at - (at - base.lowerBound) * k)...(at + (base.upperBound - at) * k))
            W(area).queueDraw()
            return true
        }
        ResInput.onMotion(area, { [weak self] x, y in self?.mouse = (x, y); W(area).queueDraw() },
                          leave: { [weak self] in self?.mouse = nil; W(area).queueDraw() })
        return area
    }

    /// Signal whose nearest line is within 8 px of the pointer.
    private func hitSignal(_ x: Double, _ f: ChartFrame) -> Int? {
        guard let best = lines.min(by: { abs(f.x.map($0.delta) - x) < abs(f.x.map($1.delta) - x) }) else { return nil }
        return abs(f.x.map(best.delta) - x) <= 8 ? best.signal : nil
    }

    private func draw(_ c: ChartCanvas, _ w: Double, _ h: Double, widget: Ptr) {
        let fg = ChartColors.foreground(widget), accent = ChartColors.accent(widget)
        let dark = ChartColors.isDark(widget)
        guard let win = window else { return }
        if lines.isEmpty {
            c.font(12); c.color(fg.alpha(0.5))
            let msg = referenceValues[element] == nil ? "No reference shielding for \(isotope.label): type σ_ref or load a reference" : "No \(isotope.label) nuclei"
            c.text(msg, w / 2, h / 2, ax: 0.5)
            return
        }
        let probe = frame(w, h, win, yHi: 1)
        // grid: uniform points plus every line centre in the window, so narrow lines keep their true height
        let n = max(400, min(8000, Int(probe.plotW * 2)))
        var curve = NMRSpectrum.curve(lines, fwhm: fwhmPPM, range: win, count: n)
        let inside = lines.filter { win.contains($0.delta) }
        if !inside.isEmpty {
            let centers = inside.map { l -> SpectrumPoint in
                var y = 0.0
                let g = max(fwhmPPM, 1e-6) / 2
                for o in lines { let d = l.delta - o.delta; y += o.intensity * g * g / (d * d + g * g) }
                return SpectrumPoint(x: l.delta, y: y)
            }
            curve = (curve + centers).sorted { $0.x < $1.x }
        }
        let maxStick = inside.map(\.intensity).max() ?? lines.map(\.intensity).max() ?? 1
        let yHi = max(curve.map(\.y).max() ?? 0, maxStick, 1e-6) * 1.15
        let f = frame(w, h, win, yHi: yHi)
        f.drawAxes(c, fg: fg, xLabel: "δ (ppm)  ·  \(isotope.label)", yLabel: "Intensity (nuclei)")
        c.save()
        c.clip(f.plotX, f.plotY, f.plotW, f.plotH)
        // sticks
        for l in inside where l.signal != selectedSignal {
            c.color(fg.alpha(0.45)); c.width(1.2)
            let x = f.x.map(l.delta).rounded(.down) + 0.5
            c.line(x, f.y.map(0), x, f.y.map(l.intensity))
        }
        // broadened curve
        c.color(accent); c.width(1.3)
        c.polyline(curve.map { (f.x.map($0.x), f.y.map($0.y)) })
        // selected signal
        for l in inside where l.signal == selectedSignal {
            c.color(ChartColors.orange); c.width(3)
            let x = f.x.map(l.delta)
            c.line(x, f.y.map(0), x, f.y.map(l.intensity))
        }
        // integration labels (nuclei count) above each signal
        c.font(9.5, bold: true)
        var placed: [Double] = []
        for s in Set(inside.map(\.signal)).sorted() {
            let ls = inside.filter { $0.signal == s }
            let mid = ls.map(\.delta).reduce(0, +) / Double(ls.count)
            let x = f.x.map(mid)
            guard !placed.contains(where: { abs($0 - x) < 22 }) else { continue }
            placed.append(x)
            let top = curve.filter { abs($0.x - mid) <= max(fwhmPPM * 2, ls.map(\.delta).max()! - ls.map(\.delta).min()! + fwhmPPM) }.map(\.y).max() ?? ls.map(\.intensity).max()!
            c.color((s == selectedSignal ? ChartColors.orange : fg).alpha(0.75))
            let sym = Elements.symbol(element)
            c.text("\(table.signals[s].count)\(element == 1 ? "H" : sym)", x, max(f.plotY + 8, f.y.map(top) - 9), ax: 0.5, ay: 0.5)
        }
        // pointer readout
        if let m = mouse, drag == nil, m.x >= f.plotX, m.x <= f.plotX + f.plotW {
            let d = f.x.value(m.x)
            c.color(fg.alpha(0.3)); c.width(1)
            let px = m.x.rounded(.down) + 0.5
            c.line(px, f.plotY, px, f.plotY + f.plotH)
            var txt = String(format: "δ %.3f ppm", d)
            if let s = hitSignal(m.x, f) {
                let sig = table.signals[s]
                let atoms = sig.atoms.map { "\(Elements.symbol(sig.element))\($0 + 1)" }.joined(separator: ", ")
                txt += String(format: "  ·  signal %.2f ppm (σ %.2f), %d nuclei: ", sig.delta ?? 0, sig.sigma, sig.count) + atoms
            }
            c.font(10.5)
            let tw = c.textWidth(txt)
            let bx = min(max(f.plotX + 4, m.x + 8), f.plotX + f.plotW - tw - 10)
            c.color(dark ? ChartRGB(r: 0.16, g: 0.16, b: 0.18, a: 0.9) : ChartRGB(r: 1, g: 1, b: 1, a: 0.9))
            c.rect(bx - 4, f.plotY + 4, tw + 8, 18)
            c.color(fg.alpha(0.85)); c.text(txt, bx, f.plotY + 13, ax: 0, ay: 0.5)
        }
        c.restore()
    }

    // MARK: UI test hooks

    /// `nmr:<arg>`: a nucleus label ("13C", "1H"), "multiplets:on|off", "eq:none|methyl|topological",
    /// "labels", "select" (first signal), "zoom:<lo>:<hi>".
    func uiTest(_ arg: String) {
        let parts = arg.split(separator: ":").map(String.init)
        switch parts.first ?? "" {
        case "multiplets": multiplets = parts.count > 1 && parts[1] == "on"; recompute(resetWindow: false)
        case "eq": if parts.count > 1, let e = NMREquivalence(rawValue: parts[1]) { equivalence = e; recompute(resetWindow: false) }
        case "labels": showLabels()
        case "select": selectSignal(table.signals(element: element).first)
        case "zoom": if parts.count > 2, let a = Double(parts[1]), let b = Double(parts[2]) { window = min(a, b)...max(a, b); W(chart).queueDraw() }
        default:
            if let z = elements.first(where: { NMRIsotope.forElement($0).label.filter(\.isLetter) == arg.filter(\.isLetter) }) {
                element = z; selectedSignal = nil
                nucleusPicker?.selected = elements.firstIndex(of: z) ?? 0
                recompute(resetWindow: true)
            }
        }
    }
}
