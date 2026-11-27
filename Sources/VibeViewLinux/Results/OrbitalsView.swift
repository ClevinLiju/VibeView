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
        W(left).margin(10).size(260, -1)
        let tableBox = Gtk.vbox(0)
        root = Gtk.paned(false, left, tableBox, position: 340, resizeStart: false, resizeEnd: true)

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

        statusLabel = ResL.caption("")
        gtk_label_set_wrap(cast(statusLabel), 1)
        Gtk.append(left, statusLabel)

        diagram = OrbitalLevelDiagramWidget(diagram: OrbitalLevelDiagram(orbitals: result.orbitals)) { [weak self] idx, colSpin in
            guard let self else { return }
            if colSpin == .beta { self.setSpin(.beta) } else if colSpin == .alpha { self.setSpin(.alpha) }
            self.editor.activeOrbitalIndex = idx
        }
        W(diagram.root).vexpand().size(-1, 180)
        Gtk.append(left, diagram.root)

        table = ResRowTable(columns: Self.cols)
        table.onSelect = { [weak self] i in
            guard let self, let i, self.shownCache.indices.contains(i) else { return }
            self.editor.activeOrbitalIndex = self.shownCache[i].index
        }
        W(table.root).size(260, -1)
        Gtk.append(tableBox, table.root)

        rebuildList()
        observers.append(editor.observe([.orbital]) { [weak self] _ in self?.sync() })
        observers.append(editor.observe([.status]) { [weak self] _ in self?.syncStatus() })
        sync()
        syncStatus()
        if let l = lumo, let k = shownCache.firstIndex(where: { $0.index == l.index }) { table.scrollTo(k, center: true) }
    }

    func teardown() {
        for o in observers { editor.removeObserver(o) }
        observers = []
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

// MARK: - Energy level diagram

/// Orbital energy-level diagram: one column per spin set (restricted, or alpha + beta), degenerate levels side
/// by side, occupied levels solid with electrons, virtual levels dashed, HOMO/LUMO labelled and the gap annotated.
/// Click a level to show its orbital; scroll or +/− zoom, drag pans, "Frontier" / "All" reset the window.
@MainActor final class OrbitalLevelDiagramWidget {
    let root: Ptr
    private var area: Ptr!
    let diagram: OrbitalLevelDiagram
    var selected: Int? { didSet { if selected != oldValue { W(area).queueDraw() } } }
    var selectedSpin: OrbitalLevelDiagram.Column.Spin? { didSet { if selectedSpin != oldValue { W(area).queueDraw() } } }
    private let onPick: (Int, OrbitalLevelDiagram.Column.Spin) -> Void

    private var window: ClosedRange<Double>? { didSet { W(area).queueDraw() } }
    private var dragStart: ClosedRange<Double>?
    private var dragOrigin = (0.0, 0.0)
    private var dragMoved = false

    private let left = 40.0, top = 10.0, bottom = 18.0

    init(diagram: OrbitalLevelDiagram, onPick: @escaping (Int, OrbitalLevelDiagram.Column.Spin) -> Void) {
        self.diagram = diagram
        self.onPick = onPick
        root = Gtk.vbox(4)
        let head = Gtk.hbox(4)
        let t = Gtk.label("Energy levels"); W(t).css("vv-res-header").hexpand()
        Gtk.append(head, t)
        func b(_ title: String, icon: String?, _ tip: String, _ f: @escaping () -> Void) {
            let x = Gtk.button(title, icon: icon, flat: true, f)
            W(x).tooltip(tip).css("vv-res-caption")
            Gtk.append(head, x)
        }
        b("", icon: "zoom-in-symbolic", "Zoom in") { [weak self] in self?.zoom(0.7) }
        b("", icon: "zoom-out-symbolic", "Zoom out") { [weak self] in self?.zoom(1 / 0.7) }
        b("Frontier", icon: nil, "HOMO/LUMO region") { [weak self] in self?.window = nil }
        b("All", icon: nil, "Every level") { [weak self] in guard let self else { return }; self.window = Self.fullWindow(self.diagram) }
        Gtk.append(root, head)
        var a: Ptr!
        a = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            self.draw(ChartCanvas(cr: cr), CGSize(width: Double(w), height: Double(h)), widget: a)
        }
        area = a
        W(a).vexpand().hexpand()
        Gtk.append(root, a)

        ResInput.onDrag(a, begin: { [weak self] x, y in
            guard let self else { return }
            self.dragOrigin = (x, y); self.dragMoved = false; self.dragStart = self.win
        }, update: { [weak self] dx, dy in
            guard let self, let w0 = self.dragStart else { return }
            if !self.dragMoved && abs(dx) + abs(dy) < 4 { return }
            self.dragMoved = true
            let per = (w0.upperBound - w0.lowerBound) / max(1, Double(W(a).height) - self.top - self.bottom)
            let d = dy * per
            self.window = (w0.lowerBound + d)...(w0.upperBound + d)
        }, end: { [weak self] in
            guard let self else { return }
            if !self.dragMoved {
                let p = CGPoint(x: self.dragOrigin.0, y: self.dragOrigin.1)
                if let h = self.hit(at: p) { self.onPick(h.orbital, h.spin) }
            }
            self.dragStart = nil
        })
        ResInput.onScroll(a) { [weak self] _, dy in
            self?.zoom(dy > 0 ? 1 / 0.85 : 0.85)
            return true
        }
        ResInput.onMotion(a, { [weak self] x, y in
            guard let self else { return }
            W(a).tooltip(self.hoverText(CGPoint(x: x, y: y)))
        }, leave: { W(a).tooltip(nil) })
    }

    /// HOMO-centred window: 2.2 gaps below HOMO to 2.2 gaps above LUMO.
    static func frontierWindow(_ d: OrbitalLevelDiagram) -> ClosedRange<Double> {
        let h = d.columns.compactMap { $0.homo?.energyEV }.max(), l = d.columns.compactMap { $0.lumo?.energyEV }.min()
        if let h, let l {
            let gap = max(1, l - h)
            return (h - gap * 2.2)...(l + gap * 2.2)
        }
        return fullWindow(d)
    }
    static func fullWindow(_ d: OrbitalLevelDiagram) -> ClosedRange<Double> {
        let e = d.columns.flatMap { $0.levels.map(\.energyEV) }
        guard let lo = e.min(), let hi = e.max() else { return -10...5 }
        let pad = max(0.5, (hi - lo) * 0.03)
        return (lo - pad)...(hi + pad)
    }

    private var win: ClosedRange<Double> { window ?? Self.frontierWindow(diagram) }

    struct Hit { var rect: CGRect; var orbital: Int; var spin: OrbitalLevelDiagram.Column.Spin; var level: OrbitalLevelDiagram.Level }

    private var size: CGSize { CGSize(width: Double(W(area).width), height: Double(W(area).height)) }

    /// Level segments laid out in `size` for the current window.
    func layout(_ size: CGSize) -> [Hit] {
        let w = win
        let plotH = Double(size.height) - top - bottom
        func y(_ e: Double) -> Double { top + (1 - (e - w.lowerBound) / (w.upperBound - w.lowerBound)) * plotH }
        let cols = diagram.columns
        guard !cols.isEmpty else { return [] }
        let colW = (Double(size.width) - left - 8) / Double(cols.count)
        var hits: [Hit] = []
        for (ci, c) in cols.enumerated() {
            let x0 = left + Double(ci) * colW + 12, x1 = x0 + max(20, colW - 84)
            for lv in c.levels where w.contains(lv.energyEV) {
                let n = lv.orbitalIndices.count
                let gapX = 5.0
                let segW = max(6, (x1 - x0 - Double(n - 1) * gapX) / Double(n))
                for (k, oi) in lv.orbitalIndices.enumerated() {
                    let a = x0 + Double(k) * (segW + gapX)
                    hits.append(Hit(rect: CGRect(x: a, y: y(lv.energyEV) - 4, width: segW, height: 8), orbital: oi + 1, spin: c.spin, level: lv))
                }
            }
        }
        return hits
    }

    private func hit(at p: CGPoint) -> Hit? {
        layout(size).first { $0.rect.insetBy(dx: -2, dy: -3).contains(p) }
    }

    private func zoom(_ f: Double) {
        let w = win, c = (w.lowerBound + w.upperBound) / 2, r = (w.upperBound - w.lowerBound) / 2 * f
        guard r > 1e-3, r < 1e5 else { return }
        window = (c - r)...(c + r)
    }

    private func hoverText(_ p: CGPoint) -> String? {
        guard let h = hit(at: p) else { return nil }
        let lv = h.level
        return String(format: "%@ #%d  %.3f eV (%.5f Eh)  occupation %g", lv.label.isEmpty ? "orbital" : lv.label, h.orbital,
                      lv.energyEV, lv.energy, lv.occupation)
    }

    private func isSelected(_ h: Hit) -> Bool {
        guard let s = selected, h.orbital == s else { return false }
        return selectedSpin == nil || selectedSpin == h.spin || h.spin == .restricted
    }

    private func draw(_ c: ChartCanvas, _ size: CGSize, widget: Ptr) {
        let fg = ChartColors.foreground(widget), accent = ChartColors.accent(widget)
        let hits = layout(size)
        let w = win
        let width = Double(size.width), height = Double(size.height)
        let plotH = height - top - bottom
        func y(_ e: Double) -> Double { top + (1 - (e - w.lowerBound) / (w.upperBound - w.lowerBound)) * plotH }
        // ChartAxis and grid.
        c.font(9)
        let step = ChartAxis.niceStep(w.upperBound - w.lowerBound, count: 6)
        var e = (w.lowerBound / step).rounded(.up) * step
        c.width(0.5)
        while e <= w.upperBound {
            let py = y(e)
            c.color(fg.alpha(0.18)); c.line(left, py, width, py)
            c.color(fg.alpha(0.6)); c.text(String(format: step < 1 ? "%.1f" : "%.0f", e), left - 5, py, ax: 1, ay: 0.5)
            e += step
        }
        c.color(fg.alpha(0.6)); c.text("eV", 4, top, ax: 0, ay: 0)
        let cols = diagram.columns
        let colW = (width - left - 8) / Double(max(1, cols.count))
        if cols.count > 1 {
            c.font(11, bold: true)
            for (ci, col) in cols.enumerated() {
                c.text(col.spin == .alpha ? "α" : col.spin == .beta ? "β" : "", left + Double(ci) * colW + colW / 2 - 20, height - 2, ax: 0.5, ay: 1)
            }
        }
        // Levels.
        for h in hits {
            let lv = h.level, sel = isSelected(h)
            let py = Double(h.rect.midY)
            c.color(sel ? accent : (lv.isOccupied ? fg : fg.alpha(0.55)))
            c.width(sel ? 3 : 1.6)
            cairoLineCap(c, round: true)
            c.dash(lv.isOccupied || sel ? [] : [4, 2.5])
            c.line(Double(h.rect.minX), py, Double(h.rect.maxX), py)
            c.dash([])
            if lv.isOccupied {
                let electrons = h.spin == .restricted ? Int(lv.occupation.rounded()) : 1
                let mid = Double(h.rect.midX)
                c.color(accent)
                for k in 0..<min(2, max(1, electrons)) {
                    let dx: Double = electrons > 1 ? (k == 0 ? -4 : 4) : 0
                    c.circle(mid + dx, py - 5, 2)
                }
            }
        }
        // HOMO/LUMO labels (once per level) and the gap.
        c.font(9, bold: true)
        var labelled = Set<String>()
        for h in hits where (h.level.isHOMO || h.level.isLUMO) {
            let key = "\(h.spin.rawValue)\(h.level.id)"
            guard labelled.insert(key).inserted else { continue }
            let right = hits.filter { $0.spin == h.spin && $0.level.id == h.level.id }.map { Double($0.rect.maxX) }.max() ?? Double(h.rect.maxX)
            c.color(fg.alpha(0.6))
            c.text(h.level.isHOMO ? "HOMO" : "LUMO", right + 4, Double(h.rect.midY), ax: 0, ay: 0.5)
        }
        for (ci, col) in cols.enumerated() {
            guard let hm = col.homo, let lm = col.lumo, let gap = col.homoLumoGapEV else { continue }
            let x = left + Double(ci) * colW + colW - 22
            let y0 = y(hm.energyEV), y1 = y(lm.energyEV)
            guard y0.isFinite, y1.isFinite else { continue }
            let yc0 = min(max(y0, top), top + plotH), yc1 = min(max(y1, top), top + plotH)
            c.color(ChartColors.orange); c.width(1.2)
            c.line(x, yc0, x, yc1)
            for (yy, dir) in [(yc1, 1.0), (yc0, -1.0)] {
                c.polyline([(x - 3, yy + 4 * dir), (x, yy), (x + 3, yy + 4 * dir)])
            }
            c.font(9, bold: true)
            c.text(String(format: "%.2f eV", gap), x - 4, (yc0 + yc1) / 2, ax: 1, ay: 0.5)
        }
    }
}

private func cairoLineCap(_ c: ChartCanvas, round: Bool) {
    cairo_set_line_cap(c.cr, round ? CAIRO_LINE_CAP_ROUND : CAIRO_LINE_CAP_BUTT)
}
