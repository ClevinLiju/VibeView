import Foundation
import CGtk
import MolCore
import MolAnalysis
import MolRender
import CCairo

/// Orbitals tab: HOMO / LUMO / Hide, alpha/beta switch, isovalue, surface look, the energy-level diagram and the
/// orbital list. Linux port of VibeViewApp/Results/OrbitalsView.swift.
@MainActor final class OrbitalsView: ResultsTabContent {
    let root: Ptr
    private let editor: EditorModel
    private let result: CalculationResult
    private var observers: [Int] = []

    private var spin: OrbitalInfo.Spin = .alpha
    private var spinPicker: ResSegmented?
    private var table: ResRowTable!
    private var diagram: OrbitalLevelDiagramWidget!
    private var look: OrbitalLookControls!
    private var gapLabel: Ptr!
    private var homoButton: Ptr!, lumoButton: Ptr!, hideButton: Ptr!
    private var isoScale: Ptr!, isoLabel: Ptr!
    private var statusLabel: Ptr!
    private var syncing = false
    private var shownCache: [OrbitalInfo] = []
    private var densitySection: DensitySurfaceSection!
    private var dos: DensityOfStatesWidget!
    private var viewPicker: ResSegmented!
    static let dosKey = "vibeview.orbitals.showDOS"

    private var unrestricted: Bool { result.orbitals.contains { $0.spin == .beta } }

    /// Orbitals of the shown spin set, highest energy first.
    private func computeShown() -> [OrbitalInfo] {
        let list = unrestricted ? result.orbitals.filter { $0.spin == spin } : result.orbitals
        return list.sorted { $0.index > $1.index }
    }
    private var homo: OrbitalInfo? { shownCache.filter(\.occupied).max { $0.index < $1.index } }
    private var lumo: OrbitalInfo? { shownCache.filter { !$0.occupied }.min { $0.index < $1.index } }

    private func label(_ o: OrbitalInfo) -> String {
        guard let h = homo else { return "#\(o.index)" }
        let d = o.index - h.index
        if d == 0 { return "HOMO" }
        if d < 0 { return "HOMO\(d)" }
        return d == 1 ? "LUMO" : "LUMO+\(d - 1)"
    }

    init(editor: EditorModel, result: CalculationResult) {
        self.editor = editor
        self.result = result
        let left = Gtk.vbox(8)
        W(left).margin(10)
        let tableBox = Gtk.vbox(0)
        // Controls scroll when the panel is short instead of squeezing; the diagram has its own pane.
        let leftScroll = Gtk.scrolled(left, hpolicy: GTK_POLICY_NEVER)
        W(leftScroll).size(260, -1)
        let diagPane = Gtk.vbox(4)
        W(diagPane).margin(6)
        let right = Gtk.paned(false, diagPane, tableBox, position: 380, resizeStart: true, resizeEnd: true)
        root = Gtk.paned(false, leftScroll, right, position: 290, resizeStart: false, resizeEnd: true)

        if unrestricted {
            let p = ResSegmented(["Alpha", "Beta"], selected: 0) { [weak self] i in self?.setSpin(i == 1 ? .beta : .alpha) }
            W(p.root).halign(GTK_ALIGN_FILL)
            for b in p.buttons { W(b).hexpand() }
            spinPicker = p
            Gtk.append(left, p.root)
        }
        gapLabel = Gtk.label("")
        W(gapLabel).css("vv-res-bold").css("vv-res-num")
        Gtk.append(left, gapLabel)

        let buttons = Gtk.hbox(6)
        homoButton = Gtk.button("HOMO") { [weak self] in if let h = self?.homo { self?.editor.activeOrbitalIndex = h.index } }
        lumoButton = Gtk.button("LUMO") { [weak self] in if let l = self?.lumo { self?.editor.activeOrbitalIndex = l.index } }
        hideButton = Gtk.button("Hide") { [weak self] in self?.editor.activeOrbitalIndex = nil }
        for b in [homoButton!, lumoButton!, hideButton!] { Gtk.append(buttons, b) }
        Gtk.append(left, buttons)

        let iso = Gtk.hbox(6)
        Gtk.append(iso, ResL.caption("Isovalue"))
        isoScale = Gtk.scale(Self.isoToSlider(editor.orbitalIsovalue), 0, 1, step: 0.01) { [weak self] v in
            guard let self, !self.syncing else { return }
            self.editor.orbitalIsovalue = 0.005 * pow(20, v)
        }
        Gtk.append(iso, isoScale)
        isoLabel = ResL.caption("", dim: false, xalign: 1)
        W(isoLabel).size(44, -1).css("vv-res-num")
        Gtk.append(iso, isoLabel)
        Gtk.append(left, iso)

        look = OrbitalLookControls(editor: editor)
        Gtk.append(left, look.root)

        densitySection = DensitySurfaceSection(editor: editor)
        Gtk.append(left, densitySection.root)

        statusLabel = ResL.caption("")
        gtk_label_set_wrap(cast(statusLabel), 1)
        Gtk.append(left, statusLabel)

        diagram = OrbitalLevelDiagramWidget(diagram: OrbitalLevelDiagram(orbitals: result.orbitals)) { [weak self] idx, colSpin in
            guard let self else { return }
            if colSpin == .beta { self.setSpin(.beta) } else if colSpin == .alpha { self.setSpin(.alpha) }
            self.editor.activeOrbitalIndex = idx
        }
        W(diagram.root).vexpand().hexpand().size(220, 160)
        // Levels | DOS: the energy-level diagram or the density of states in the same pane (remembered).
        let switchRow = Gtk.hbox(6)
        viewPicker = ResSegmented(["Levels", "DOS"], selected: UserDefaults.standard.bool(forKey: Self.dosKey) ? 1 : 0) { [weak self] i in
            UserDefaults.standard.set(i == 1, forKey: Self.dosKey)
            self?.applyPaneMode()
        }
        for b in viewPicker.buttons { W(b).css("vv-res-caption") }
        W(viewPicker.root).tooltip("Energy-level diagram or density of states")
        Gtk.append(switchRow, viewPicker.root)
        let grow = Gtk.hbox(0); W(grow).hexpand()
        Gtk.append(switchRow, grow)
        Gtk.append(diagPane, switchRow)
        Gtk.append(diagPane, diagram.root)
        dos = DensityOfStatesWidget(orbitals: result.orbitals) { [weak editor] in
            (editor?.fileURL?.deletingLastPathComponent(), editor?.exportBaseName ?? "orbitals")
        }
        W(dos.root).vexpand().hexpand().size(220, 160)
        Gtk.append(diagPane, dos.root)
        // Wide: hide the side panels and enlarge the Results panel while this tab is shown (remembered).
        wideButton = Gtk.button("Wide") { [weak self] in
            guard let self else { return }
            self.setWide(!UserDefaults.standard.bool(forKey: Self.wideKey))
        }
        gtk_button_set_has_frame(cast(wideButton), 0)
        W(wideButton).css("vv-res-caption")
        Gtk.append(switchRow, wideButton)

        table = ResRowTable(columns: Self.cols)
        table.onSelect = { [weak self] i in
            guard let self, let i, self.shownCache.indices.contains(i) else { return }
            self.editor.activeOrbitalIndex = self.shownCache[i].index
        }
        W(table.root).size(260, -1)
        Gtk.append(tableBox, table.root)

        rebuildList()
        applyPaneMode()
        MainLoop.idle { [weak self] in self?.applyWide() }
        observers.append(editor.observe([.orbital]) { [weak self] _ in self?.sync() })
        observers.append(editor.observe([.status]) { [weak self] _ in self?.syncStatus() })
        observers.append(editor.observe([.surfaces, .wavefunction]) { [weak self] _ in self?.densitySection.sync() })
        sync()
        syncStatus()
        if let l = lumo, let k = shownCache.firstIndex(where: { $0.index == l.index }) { table.scrollTo(k, center: true) }
    }

    func teardown() {
        densitySection.teardown()
        for o in observers { editor.removeObserver(o) }
        observers = []
        OrbitalsView.onWide?(false)
    }

    static let wideKey = "vibeview.orbitals.wide"
    /// Set by the main window: true hides the side panels and makes the Results panel taller, false restores them.
    static var onWide: ((Bool) -> Void)?
    private var wideButton: Ptr!

    /// Shows the level diagram or the density of states.
    func applyPaneMode() {
        let showDOS = viewPicker.selected == 1
        W(diagram.root).visible(!showDOS)
        W(dos.root).visible(showDOS)
    }

    /// Selects Levels (false) or DOS (true); used by the UI test hooks.
    func showDOS(_ on: Bool) { viewPicker.selected = on ? 1 : 0; UserDefaults.standard.set(on, forKey: Self.dosKey); applyPaneMode() }

    private func setWide(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.wideKey)
        applyWide()
    }

    private func applyWide() {
        let on = UserDefaults.standard.bool(forKey: Self.wideKey)
        Gtk.setButtonLabel(wideButton, on ? "Normal width" : "Wide")
        W(wideButton).tooltip(on ? "Back to the normal layout" : "Wide: hide the side panels and enlarge the orbitals area (remembered)")
        Self.onWide?(on)
    }

    static func isoToSlider(_ v: Double) -> Double { log(max(v, 0.005) / 0.005) / log(20) }

    private func setSpin(_ s: OrbitalInfo.Spin) {
        guard s != spin else { return }
        spin = s
        spinPicker?.selected = s == .beta ? 1 : 0
        rebuildList()
        sync()
    }

    private static let cols: [(String, Int32, Float)] = [("", 12, 0.5), ("Orbital", 72, 0), ("#", 44, 0), ("Energy (eV)", 88, 1), ("(Ha)", 80, 1)]

    private func rebuildList() {
        shownCache = computeShown()
        table.clear()
        let h = homo?.index, l = lumo?.index
        let c = Self.cols
        for o in shownCache {
            let dot = ResL.cell(o.occupied ? "●" : "○", width: c[0].1, xalign: 0.5, classes: o.occupied ? [] : ["vv-res-dim"])
            let name = ResL.cell(label(o), width: c[1].1, classes: o.index == h || o.index == l ? ["vv-res-bold"] : [])
            table.add([dot, name,
                       ResL.cell("#\(o.index)", width: c[2].1, classes: ["vv-res-dim"]),
                       ResL.cell(String(format: "%.3f eV", o.energy * SpectrumMath.hartreeToEV), width: c[3].1, xalign: 1),
                       ResL.cell(String(format: "%.4f Ha", o.energy), width: c[4].1, xalign: 1, classes: ["vv-res-dim"])])
        }
        if let h = homo, let lm = lumo {
            Gtk.setLabel(gapLabel, String(format: "↕ HOMO–LUMO gap  %.3f eV", (lm.energy - h.energy) * SpectrumMath.hartreeToEV))
            W(gapLabel).visible(true)
        } else { W(gapLabel).visible(false) }
        W(homoButton).sensitive(homo != nil)
        W(lumoButton).sensitive(lumo != nil)
    }

    private func sync() {
        syncing = true
        let a = editor.activeOrbitalIndex
        table.select(a.flatMap { idx in shownCache.firstIndex { $0.index == idx } })
        Gtk.setScale(isoScale, Self.isoToSlider(editor.orbitalIsovalue))
        syncing = false
        Gtk.setLabel(isoLabel, String(format: "%.3f", editor.orbitalIsovalue))
        W(hideButton).sensitive(a != nil)
        diagram.selected = a
        // No wavefunction: explain once per file why surfaces cannot be drawn and what to do.
        if a != nil, editor.wavefunction == nil {
            let rootWin = gtk_widget_get_root(cast(root)).map { UnsafeMutableRawPointer($0) }
            MainLoop.idle { [weak self] in
                guard let self else { return }
                OrbitalDiagnostics.presentIfNeeded(self.editor, window: rootWin.map { Ptr($0) })
            }
        }
        diagram.selectedSpin = unrestricted ? (spin == .beta ? .beta : .alpha) : nil
        look.sync()
    }

    private func syncStatus() {
        Gtk.setLabel(statusLabel, editor.orbitalStatus)
        W(statusLabel).visible(!editor.orbitalStatus.isEmpty)
    }
}

// MARK: - Orbital look controls

/// Orbital appearance controls: render mode, grid quality, colors (occupied / virtual), Reset.
@MainActor final class OrbitalLookControls {
    let root: Ptr
    private let editor: EditorModel
    private var mode: ResSegmented!
    private var quality: Ptr!
    private var qualityLabel: Ptr!
    private var colors: [(WritableKeyPath<OrbitalLook, RGBA>, Ptr)] = []
    private var syncing = false

    init(editor: EditorModel) {
        self.editor = editor
        root = Gtk.vbox(6)
        let modes = OrbitalLook.modes
        let mrow = Gtk.hbox(6)
        let ml = ResL.caption("Mode"); W(ml).size(52, -1)
        Gtk.append(mrow, ml)
        mode = ResSegmented(modes.map(\.title), selected: modes.firstIndex(of: editor.orbitalLook.mode) ?? 1) { [weak self] i in
            guard let self, !self.syncing else { return }
            self.editor.orbitalLook.mode = modes[i]
        }
        for b in mode.buttons { W(b).hexpand(); W(b).css("vv-res-caption") }
        W(mode.root).hexpand()
        Gtk.append(mrow, mode.root)
        Gtk.append(root, mrow)

        let qrow = Gtk.hbox(6)
        W(qrow).tooltip("Grid spacing used to compute the orbital: finer grids give smoother surfaces but take longer")
        let ql = ResL.caption("Quality"); W(ql).size(52, -1)
        Gtk.append(qrow, ql)
        let qs = OrbitalGridQuality.allCases
        quality = Gtk.scale(Double(qs.firstIndex(of: editor.orbitalLook.quality) ?? 1), 0, Double(qs.count - 1), step: 1) { [weak self] v in
            guard let self, !self.syncing else { return }
            let q = qs[max(0, min(qs.count - 1, Int(v.rounded())))]
            if q != self.editor.orbitalLook.quality { self.editor.orbitalLook.quality = q }
        }
        gtk_range_set_round_digits(cast(quality), 0)
        Gtk.append(qrow, quality)
        qualityLabel = ResL.caption("", dim: false, xalign: 1)
        W(qualityLabel).size(96, -1).css("vv-res-num")
        Gtk.append(qrow, qualityLabel)
        Gtk.append(root, qrow)

        let crow = Gtk.hbox(10)
        func pair(_ title: String, _ kp: WritableKeyPath<OrbitalLook, OrbitalColorScheme>) -> Ptr {
            let b = Gtk.hbox(3)
            Gtk.append(b, ResL.caption(title))
            for (sign, sub, name) in [("+", \OrbitalColorScheme.positive, "positive"), ("−", \OrbitalColorScheme.negative, "negative")] {
                let full = kp.appending(path: sub)
                let c = editor.orbitalLook[keyPath: full]
                let btn = ResColorButton.make((c.r, c.g, c.b), tooltip: "\(title) orbitals, \(name) lobe (\(sign))") { [weak self] r, g, bl in
                    guard let self, !self.syncing else { return }
                    let old = self.editor.orbitalLook[keyPath: full]
                    if abs(old.r - r) < 1e-4 && abs(old.g - g) < 1e-4 && abs(old.b - bl) < 1e-4 { return }
                    self.editor.orbitalLook[keyPath: full] = RGBA(r, g, bl, old.a)
                }
                colors.append((full, btn))
                Gtk.append(b, btn)
            }
            return b
        }
        Gtk.append(crow, pair("Occupied", \.occupied))
        Gtk.append(crow, pair("Virtual", \.virtual))
        let spacer = Gtk.hbox(0); W(spacer).hexpand()
        Gtk.append(crow, spacer)
        let reset = Gtk.button("Reset") { [weak self] in
            guard let self else { return }
            let q = self.editor.orbitalLook.quality, m = self.editor.orbitalLook.mode
            var l = OrbitalLook(); l.quality = q; l.mode = m
            self.editor.orbitalLook = l
        }
        W(reset).tooltip("Back to red/blue (occupied) and green/yellow (virtual)")
        Gtk.append(crow, reset)
        Gtk.append(root, crow)
        sync()
    }

    func sync() {
        syncing = true
        let l = editor.orbitalLook
        mode.selected = OrbitalLook.modes.firstIndex(of: l.mode == .mesh ? .wireframe : l.mode) ?? 1
        Gtk.setScale(quality, Double(OrbitalGridQuality.allCases.firstIndex(of: l.quality) ?? 1))
        Gtk.setLabel(qualityLabel, "\(l.quality.title) · \(String(format: "%.2f", l.quality.spacing)) Å")
        for (kp, b) in colors { let c = l[keyPath: kp]; ResColorButton.set(b, (c.r, c.g, c.b)) }
        syncing = false
    }
}

private func cairoLineCap(_ c: ChartCanvas, round: Bool) {
    cairo_set_line_cap(c.cr, round ? CAIRO_LINE_CAP_ROUND : CAIRO_LINE_CAP_BUTT)
}
