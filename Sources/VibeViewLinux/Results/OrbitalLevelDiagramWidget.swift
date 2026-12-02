import Foundation
import CGtk
import CCairo
import MolAnalysis

/// Orbital energy-level diagram (GTK port of the Windows 0.5.1 diagram): energy axis in eV with major / minor
/// ticks, one column per spin set, degenerate levels side by side, occupied / virtual colours, electron arrows
/// (α ↑, β ↓, both in a restricted column), HOMO/LUMO labels and the gap, a hover card, the selected orbital
/// highlighted and an overview strip of every level on the right.
/// Wheel scrolls the energy window, Ctrl+wheel zooms around the pointer, dragging pans, the overview strip jumps,
/// double-click recentres on the HOMO–LUMO gap. Keys (diagram focused): ↑/↓ next orbital, PgUp/PgDn five at a
/// time, H / L HOMO / LUMO, + / − zoom, 0 recentre.
@MainActor final class OrbitalLevelDiagramWidget {
    let root: Ptr
    /// Toolbar row above the diagram (callers may append buttons).
    let header: Ptr
    private var area: Ptr!
    let diagram: OrbitalLevelDiagram
    /// 1-based orbital index shown in the viewport (nil: none).
    var selected: Int? { didSet { if selected != oldValue { selectionChanged() } } }
    var selectedSpin: OrbitalLevelDiagram.Column.Spin? { didSet { if selectedSpin != oldValue { W(area).queueDraw() } } }
    private let onPick: (Int, OrbitalLevelDiagram.Column.Spin) -> Void

    /// Displayed [lo, hi] in eV, the window the animation moves towards, and the gap-centred home window.
    private var window: ClosedRange<Double>?
    private var target: ClosedRange<Double>?
    private var home: ClosedRange<Double>?
    private var animating = false
    private var full: ClosedRange<Double>?

    private var mouse: CGPoint?
    private var hover: Hit?
    private var drag: (y0: Double, w0: ClosedRange<Double>, moved: Bool, mini: Bool)?
    private var dragOrigin = CGPoint.zero
    private var hits: [Hit] = []

    struct Hit { var x0: Double, x1: Double, y: Double; var orbital: Int; var column: OrbitalLevelDiagram.Column; var level: OrbitalLevelDiagram.Level }

    struct Layout {
        var w: Double, h: Double, L: Double, T: Double, B: Double, R: Double, miniX: Double, miniW: Double
        var pw: Double { max(10, w - L - R) }
        var ph: Double { max(10, h - T - B) }
    }

    init(diagram: OrbitalLevelDiagram, onPick: @escaping (Int, OrbitalLevelDiagram.Column.Spin) -> Void) {
        self.diagram = diagram
        self.onPick = onPick
        root = Gtk.vbox(4)
        let head = Gtk.hbox(4)
        header = head
        let t = Gtk.label("Energy levels"); W(t).css("vv-res-header").hexpand()
        Gtk.append(head, t)
        func b(_ title: String, icon: String?, _ tip: String, _ f: @escaping () -> Void) {
            let x = Gtk.button(title, icon: icon, flat: true, f)
            W(x).tooltip(tip).css("vv-res-caption")
            Gtk.append(head, x)
        }
        b("", icon: "zoom-in-symbolic", "Zoom in (Ctrl+wheel, +)") { [weak self] in self?.zoom(0.7) }
        b("", icon: "zoom-out-symbolic", "Zoom out (Ctrl+wheel, −)") { [weak self] in self?.zoom(1 / 0.7) }
        b("Gap", icon: nil, "Centre the view on the HOMO–LUMO gap (0, or double-click the diagram)") { [weak self] in self?.resetView() }
        b("All", icon: nil, "Every level") { [weak self] in
            guard let self, let f = self.full else { return }
            let pad = max(0.5, (f.upperBound - f.lowerBound) * 0.03)
            self.setWindow((f.lowerBound - pad)...(f.upperBound + pad))
        }
        Gtk.append(root, head)
        var a: Ptr!
        a = Gtk.drawingArea { [weak self] cr, w, h in
            guard let self else { return }
            self.draw(ChartCanvas(cr: cr), Double(w), Double(h), widget: a)
        }
        area = a
        W(a).vexpand().hexpand()
        gtk_widget_set_focusable(cast(a), 1)
        Gtk.append(root, a)

        let e = diagram.columns.flatMap { $0.levels.map(\.energyEV) }
        if let lo = e.min(), let hi = e.max() { full = lo...hi }
        resetView(animate: false)
        installInput(a)
    }

    // MARK: Window

    private var frontier: (homo: Double?, lumo: Double?) {
        (diagram.columns.compactMap { $0.homo?.energyEV }.max(), diagram.columns.compactMap { $0.lumo?.energyEV }.min())
    }

    /// Default view: centred on the HOMO–LUMO gap, showing a few levels on either side.
    func resetView(animate: Bool = true) {
        guard let f = full else { window = nil; W(area).queueDraw(); return }
        let w: ClosedRange<Double>
        if let h = frontier.homo, let l = frontier.lumo {
            let gap = max(0.2, l - h), c = (h + l) / 2
            let half = gap / 2 + max(3.5, gap * 0.5)
            w = (c - half)...(c + half)
        } else {
            let pad = max(1, (f.upperBound - f.lowerBound) * 0.05)
            w = (f.lowerBound - pad)...(f.upperBound + pad)
        }
        home = w
        setWindow(w, animate: animate && window != nil)
    }

    private var limits: (lo: Double, hi: Double) {
        let span = full.map { $0.upperBound - $0.lowerBound } ?? 10
        let pad = max(2, span * 0.08)
        var lo = (full?.lowerBound ?? -10) - pad, hi = (full?.upperBound ?? 0) + pad
        if let h = home { lo = min(lo, h.lowerBound); hi = max(hi, h.upperBound) }
        return (lo, hi)
    }

    private func clamp(_ w: ClosedRange<Double>) -> ClosedRange<Double> {
        let (lo, hi) = limits
        let r = max(0.25, min(hi - lo, w.upperBound - w.lowerBound))
        let c = (w.lowerBound + w.upperBound) / 2
        var a = c - r / 2, b = c + r / 2
        if a < lo { b += lo - a; a = lo }
        if b > hi { a -= b - hi; b = hi }
        return a...b
    }

    /// Moves the window, smoothly when `animate`.
    private func setWindow(_ w: ClosedRange<Double>, animate: Bool = true) {
        let t = clamp(w)
        guard animate, window != nil else { window = t; target = nil; W(area).queueDraw(); return }
        target = t
        guard !animating else { return }
        animating = true
        MainLoop.every(1.0 / 60) { [weak self] in
            guard let self, let tg = self.target, let cur = self.window else { self?.animating = false; return false }
            let k = 0.28, eps = (tg.upperBound - tg.lowerBound) * 0.002
            let na = cur.lowerBound + (tg.lowerBound - cur.lowerBound) * k
            let nb = cur.upperBound + (tg.upperBound - cur.upperBound) * k
            if abs(na - tg.lowerBound) < eps && abs(nb - tg.upperBound) < eps {
                self.window = tg; self.target = nil; self.animating = false
                W(self.area).queueDraw()
                return false
            }
            self.window = min(na, nb)...max(na, nb)
            W(self.area).queueDraw()
            return true
        }
    }

    func zoom(_ f: Double) {
        guard let w = target ?? window else { return }
        let c = (w.lowerBound + w.upperBound) / 2, r = (w.upperBound - w.lowerBound) / 2 * f
        setWindow((c - r)...(c + r))
    }

    private func centerAt(_ e: Double, animate: Bool = true) {
        guard let w = target ?? window else { return }
        let r = (w.upperBound - w.lowerBound) / 2
        setWindow((e - r)...(e + r), animate: animate)
    }

    /// Scrolls (smoothly) so that energy `e` sits inside the window, away from the edges.
    func ensureVisible(_ e: Double) {
        guard let w = target ?? window else { return }
        let span = w.upperBound - w.lowerBound, m = span * 0.12
        if e < w.lowerBound + m { setWindow((e - m)...(e - m + span)) }
        else if e > w.upperBound - m { setWindow((e + m - span)...(e + m)) }
    }

    private func selectionChanged() {
        if let s = selected, let lv = selectedLevels.first { _ = s; ensureVisible(lv.energyEV) }
        W(area).queueDraw()
    }

    private var selectedLevels: [OrbitalLevelDiagram.Level] {
        diagram.columns.flatMap { c in c.levels.filter { isSelected(c, $0, orbital: nil) } }
    }

    private func isSelected(_ c: OrbitalLevelDiagram.Column, _ lv: OrbitalLevelDiagram.Level, orbital: Int?) -> Bool {
        guard let s = selected else { return false }
        if let sp = selectedSpin, c.spin != .restricted, c.spin != sp { return false }
        if let o = orbital { return o == s }
        return lv.orbitalIndices.contains(s - 1)
    }

    // MARK: Geometry

    private func layout(_ w: Double, _ h: Double) -> Layout {
        let miniW = 8.0
        return Layout(w: w, h: h, L: 50, T: diagram.columns.count > 1 ? 24 : 14, B: 10, R: miniW + 14, miniX: w - miniW - 6, miniW: miniW)
    }
    private var currentLayout: Layout { layout(Double(W(area).width), Double(W(area).height)) }
    private func eToY(_ e: Double, _ l: Layout, _ win: ClosedRange<Double>) -> Double {
        l.T + (1 - (e - win.lowerBound) / (win.upperBound - win.lowerBound)) * l.ph
    }
    private func yToE(_ y: Double, _ l: Layout, _ win: ClosedRange<Double>) -> Double {
        win.lowerBound + (1 - (y - l.T) / l.ph) * (win.upperBound - win.lowerBound)
    }
    private func miniToE(_ y: Double, _ l: Layout) -> Double {
        let (a, b) = limits
        return a + (1 - (y - l.T) / l.ph) * (b - a)
    }
    private func hitAt(_ p: CGPoint) -> Hit? {
        var best: Hit?, bd = 7.0
        for h in hits where p.x >= h.x0 - 3 && p.x <= h.x1 + 3 {
            let d = abs(p.y - h.y)
            if d < bd { bd = d; best = h }
        }
        return best
    }

    // MARK: Input

    private func installInput(_ a: Ptr) {
        ResInput.onDrag(a, begin: { [weak self] x, y in
            guard let self, let w = self.window else { return }
            gtk_widget_grab_focus(cast(a))
            let l = self.currentLayout
            self.dragOrigin = CGPoint(x: x, y: y)
            let mini = x >= l.miniX - 3
            self.drag = (y, w, false, mini)
            if mini { self.centerAt(self.miniToE(y, l), animate: false) }
        }, update: { [weak self] dx, dy in
            guard let self, var d = self.drag else { return }
            let l = self.currentLayout
            let y = d.y0 + dy
            if d.mini { self.centerAt(self.miniToE(y, l), animate: false); return }
            if !d.moved && abs(dy) < 4 && abs(dx) < 4 { return }
            d.moved = true
            self.drag = d
            let de = (dy / l.ph) * (d.w0.upperBound - d.w0.lowerBound)
            self.setWindow((d.w0.lowerBound + de)...(d.w0.upperBound + de), animate: false)
        }, end: { [weak self] in
            guard let self, let d = self.drag else { return }
            self.drag = nil
            if !d.moved && !d.mini, let h = self.hitAt(self.dragOrigin) { self.onPick(h.orbital, h.column.spin) }
        })
        ResInput.onClick(a) { [weak self] n, _, _ in if n == 2 { self?.resetView() } }
        // Scroll: plain wheel pans, Ctrl+wheel zooms around the pointer.
        let sc = raw(gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL))!
        Signal.xyBool(sc, "scroll") { [weak self] _, dy in
            guard let self, let base = self.target ?? self.window else { return false }
            let l = self.currentLayout
            let state = gtk_event_controller_get_current_event_state(cast(sc))
            if state.rawValue & GDK_CONTROL_MASK.rawValue != 0 {
                let f = exp(max(-0.5, min(0.5, dy * 0.15)))
                let y = self.mouse?.y ?? (l.T + l.ph / 2)
                let at = min(max(self.yToE(y, l, base), base.lowerBound), base.upperBound)
                self.setWindow((at - (at - base.lowerBound) * f)...(at + (base.upperBound - at) * f))
            } else {
                let de = -dy * 0.12 * (base.upperBound - base.lowerBound)   // wheel down = lower energies
                self.setWindow((base.lowerBound + de)...(base.upperBound + de))
            }
            return true
        }
        W(a).addController(sc)
        ResInput.onMotion(a, { [weak self] x, y in
            guard let self else { return }
            self.mouse = CGPoint(x: x, y: y)
            let h = self.drag == nil ? self.hitAt(CGPoint(x: x, y: y)) : nil
            let name = h != nil ? "pointer" : x >= self.currentLayout.miniX - 3 ? "ns-resize" : "grab"
            gtk_widget_set_cursor_from_name(cast(a), name)
            if h?.orbital != self.hover?.orbital || h?.column.spin != self.hover?.column.spin || h == nil { self.hover = h; W(a).queueDraw() }
        }, leave: { [weak self] in
            self?.mouse = nil; self?.hover = nil; W(a).queueDraw()
        })
        let key = raw(gtk_event_controller_key_new())!
        Signal.key(key, "key-pressed") { [weak self] kv, _, _ in self?.handleKey(kv) ?? false }
        W(a).addController(key)
    }

    private func handleKey(_ kv: UInt32) -> Bool {
        switch Int32(kv) {
        case GDK_KEY_plus, GDK_KEY_equal, GDK_KEY_KP_Add: zoom(0.7)
        case GDK_KEY_minus, GDK_KEY_KP_Subtract: zoom(1 / 0.7)
        case GDK_KEY_0, GDK_KEY_KP_0: resetView()
        case GDK_KEY_h, GDK_KEY_H: pickFrontier(homo: true)
        case GDK_KEY_l, GDK_KEY_L: pickFrontier(homo: false)
        case GDK_KEY_Up: step(1)
        case GDK_KEY_Down: step(-1)
        case GDK_KEY_Page_Up: step(5)
        case GDK_KEY_Page_Down: step(-5)
        default: return false
        }
        return true
    }

    /// Column the keyboard moves in: the selected spin, else the first.
    private var keyColumn: OrbitalLevelDiagram.Column? {
        diagram.columns.first { selectedSpin == nil || $0.spin == .restricted || $0.spin == selectedSpin } ?? diagram.columns.first
    }

    private func pickFrontier(homo: Bool) {
        guard let c = keyColumn, let lv = homo ? c.homo : c.lumo, let o = lv.orbitalIndices.first else { return }
        onPick(o + 1, c.spin)
    }

    private func step(_ n: Int) {
        guard let c = keyColumn else { return }
        let order = c.levels.flatMap(\.orbitalIndices)   // ascending energy
        guard !order.isEmpty else { return }
        let cur = selected.flatMap { s in order.firstIndex(of: s - 1) } ?? (c.homo?.orbitalIndices.first.flatMap { order.firstIndex(of: $0) } ?? 0)
        let next = min(max(cur + (selected == nil ? 0 : n), 0), order.count - 1)
        onPick(order[next] + 1, c.spin)
    }

    // MARK: Drawing

    private func draw(_ c: ChartCanvas, _ w: Double, _ h: Double, widget: Ptr) {
        let fg = ChartColors.foreground(widget), accent = ChartColors.accent(widget)
        let dark = ChartColors.isDark(widget)
        let virt = dark ? ChartRGB(r: 0.98, g: 0.45, b: 0.42) : ChartRGB(r: 0.80, g: 0.20, b: 0.18)
        let cr = c.cr
        hits = []
        guard !diagram.columns.isEmpty, let win = window else {
            c.font(12); c.color(fg.alpha(0.5)); c.text("No orbitals", w / 2, h / 2, ax: 0.5); return
        }
        let l = layout(w, h)
        let e0 = win.lowerBound, e1 = win.upperBound
        func Y(_ e: Double) -> Double { eToY(e, l, win) }
        func snap(_ v: Double) -> Double { v.rounded(.down) + 0.5 }

        // ---- energy axis: major ticks, labels and faint grid lines; minor ticks ----
        let major = ChartAxis.niceStep(e1 - e0, count: max(3, (l.ph / 42).rounded(.down)))
        let lead = (major / pow(10, floor(log10(major)))).rounded()
        let minor = major / (lead == 2 ? 4 : 5)
        let digits = max(0, -Int(floor(log10(major) + 1e-9)))
        c.width(1)
        c.color(fg.alpha(0.12))
        var e = (e0 / major).rounded(.up) * major
        while e <= e1 + 1e-9 { let y = snap(Y(e)); c.line(l.L, y, l.L + l.pw, y); e += major }
        c.color(fg.alpha(0.45))
        c.line(snap(l.L), l.T, snap(l.L), l.T + l.ph)
        e = (e0 / minor).rounded(.up) * minor
        while e <= e1 + 1e-9 {
            let isMajor = abs(e / major - (e / major).rounded()) < 1e-6
            let y = snap(Y(e)); c.line(l.L - (isMajor ? 5 : 3), y, l.L, y)
            e += minor
        }
        c.font(10.5); c.color(fg.alpha(0.7))
        e = (e0 / major).rounded(.up) * major
        while e <= e1 + 1e-9 {
            let y = Y(e)
            if y >= l.T + 5 && y <= l.T + l.ph - 4 {
                let v = abs(e) < major * 1e-6 ? 0 : e
                c.text(String(format: "%.\(digits)f", v), l.L - 7, y, ax: 1, ay: 0.5)
            }
            e += major
        }
        c.save()
        cairo_translate(cr, 12, l.T + l.ph / 2); cairo_rotate(cr, -.pi / 2)
        c.color(fg.alpha(0.5)); c.text("Energy (eV)", 0, 0, ax: 0.5, ay: 0.5)
        c.restore()

        // ---- columns ----
        let nCol = diagram.columns.count
        let colW = l.pw / Double(nCol)
        c.save(); c.clip(l.L + 1, l.T - 2, l.pw + 4, l.ph + 4)
        struct Label { var lv: OrbitalLevelDiagram.Level; var y: Double; var x: Double; var maxX: Double; var show: Bool; var room: Double; var color: ChartRGB; var sel: Bool }
        var labels: [Label] = []
        for (ci, col) in diagram.columns.enumerated() {
            let cx0 = l.L + Double(ci) * colW
            let inner = colW - 16
            let labelW: Double = inner > 150 ? 62 : inner > 100 ? 52 : 0
            let gapW: Double = inner > 90 ? 22 : 0
            // Lines stay a readable length in a wide panel: the group (lines, gap arrow, labels) is centred.
            let maxDeg = Double(max(1, col.levels.map(\.degeneracy).max() ?? 1))
            let avail = colW - 16 - labelW - gapW
            let lineW = min(avail, max(170, maxDeg * 90))
            let x0 = cx0 + 10 + max(0, (avail - lineW) / 2), x1 = x0 + lineW
            let span = e1 - e0
            let levels = col.levels.filter { $0.energyEV >= e0 - span * 0.02 && $0.energyEV <= e1 + span * 0.02 }
            if nCol > 1 {
                c.font(11, bold: true); c.color(fg.alpha(0.7))
                c.text(col.spin == .alpha ? "α" : col.spin == .beta ? "β" : "", (x0 + x1) / 2, l.T - 12, ax: 0.5, ay: 0.5)
            }
            let ys = levels.map { Y($0.energyEV) }
            for (k, lv) in levels.enumerated() {
                let yRaw = ys[k], y = snap(yRaw)
                // vertical room to the neighbouring levels (for arrows and labels)
                let above = k + 1 < ys.count ? yRaw - ys[k + 1] : 99, below = k > 0 ? ys[k - 1] - yRaw : 99
                let room = min(above, below)
                let occ = lv.isOccupied
                let color = occ ? accent : virt
                let n = Double(lv.degeneracy)
                let gap = n > 1 ? 6.0 : 0
                let segW = max(6, (lineW - gap * (n - 1)) / n)
                var anySel = false
                for (j, oi) in lv.orbitalIndices.enumerated() {
                    let a = x0 + Double(j) * (segW + gap)
                    let sel = isSelected(col, lv, orbital: oi + 1)
                    let hov = hover.map { $0.orbital == oi + 1 && $0.column.spin == col.spin } ?? false
                    anySel = anySel || sel
                    if sel || hov {
                        c.color(accent.alpha(sel ? 0.22 : 0.10))
                        roundRect(cr, a - 3, y - 7, segW + 6, 14, 3); cairo_fill(cr)
                    }
                    c.color(sel ? accent : color.alpha(occ ? 1 : 0.9))
                    c.width(sel ? 3 : 2)
                    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
                    c.line(a, y, a + segW, y)
                    cairo_set_line_cap(cr, CAIRO_LINE_CAP_BUTT)
                    // electrons: α up, β down (both in a restricted column)
                    let ah = min(15, room * 0.9)
                    if occ && ah >= 7 && segW >= 10 {
                        let mid = a + segW / 2
                        let ups = col.spin == .beta ? 0 : 1
                        let downs = col.spin == .beta ? 1 : col.spin == .alpha ? 0 : (lv.occupation > 1.5 ? 1 : 0)
                        let both = ups == 1 && downs == 1
                        c.color(fg); c.width(1.3)
                        if ups == 1 { arrow(cr, both ? mid - 4 : mid, yRaw, ah, up: true) }
                        if downs == 1 { arrow(cr, both ? mid + 4 : mid, yRaw, ah, up: false) }
                    }
                    hits.append(Hit(x0: a, x1: a + segW, y: yRaw, orbital: oi + 1, column: col, level: lv))
                }
                labels.append(Label(lv: lv, y: yRaw, x: x1 + gapW + 8, maxX: min(cx0 + colW - 4, x1 + gapW + labelW + 22),
                                    show: labelW > 0, room: room, color: color, sel: anySel))
            }
            // HOMO–LUMO gap: dashed double arrow beside the levels with its value
            if let hm = col.homo, let lm = col.lumo, gapW > 0 {
                let yh = Y(hm.energyEV), yl = Y(lm.energyEV)
                let gx = snap(x1 + 12)
                if yh - yl > 16 {
                    c.color(fg.alpha(0.5)); c.width(1); c.dash([3, 3])
                    c.line(gx, yl + 4, gx, yh - 4); c.dash([])
                    head(cr, gx, yl + 2, dir: -1); head(cr, gx, yh - 2, dir: 1)
                    let txt = String(format: "%.2f eV", lm.energyEV - hm.energyEV)
                    c.font(10.5, bold: true)
                    let tw = c.textWidth(txt), mid = (yh + yl) / 2
                    let tx = min(gx + 6, min(cx0 + colW - 6, x1 + gapW + labelW + 22) - tw)
                    c.color(dark ? ChartRGB(r: 0.12, g: 0.12, b: 0.14, a: 0.85) : ChartRGB(r: 1, g: 1, b: 1, a: 0.85))
                    c.rect(tx - 2, mid - 8, tw + 4, 16)
                    c.color(fg.alpha(0.8)); c.text(txt, tx, mid, ax: 0, ay: 0.5)
                    if labelW == 0 && yh - yl > 34 { c.font(9.5); c.color(fg.alpha(0.5)); c.text("gap", tx, mid + 12, ax: 0, ay: 0.5) }
                }
            }
        }
        // level labels: HOMO/LUMO always, the others where there is room
        var placed: [Label] = []
        func put(_ L: Label, bold: Bool) {
            guard L.y >= l.T + 5, L.y <= l.T + l.ph - 4 else { return }
            if placed.contains(where: { $0.x == L.x && abs($0.y - L.y) < 12 }) { return }
            c.font(bold ? 11 : 10.5, bold: bold)
            c.color(bold ? L.color : L.sel ? fg : fg.alpha(0.5))
            let txt = ascii(L.lv.label)
            let tw = c.textWidth(txt)
            c.text(txt, min(L.x, L.maxX - tw), L.y, ax: 0, ay: 0.5)
            placed.append(L)
        }
        for L in labels where L.lv.isHOMO || L.lv.isLUMO {
            if L.show { put(L, bold: true) } else {
                c.font(10, bold: true); c.color(L.color)
                c.text(L.lv.isHOMO ? "HOMO" : "LUMO", L.maxX, L.y - 3, ax: 1, ay: 1)
            }
        }
        for L in labels where L.show && !(L.lv.isHOMO || L.lv.isLUMO) && (L.room >= 12 || L.sel) { put(L, bold: false) }
        c.restore()

        // ---- overview strip: every level, the visible window as a box ----
        let (ma, mb) = limits
        func my(_ e: Double) -> Double { l.T + (1 - (e - ma) / (mb - ma)) * l.ph }
        c.color(fg.alpha(0.10)); c.rect(l.miniX, l.T, l.miniW, l.ph)
        c.width(1)
        for col in diagram.columns { for lv in col.levels {
            c.color((lv.isOccupied ? accent : virt).alpha(0.8))
            let y = snap(my(lv.energyEV)); c.line(l.miniX + 1, y, l.miniX + l.miniW - 1, y)
        } }
        let wy0 = my(e1), wy1 = my(e0)
        c.color(accent.alpha(0.18)); c.rect(l.miniX - 2, wy0, l.miniW + 4, max(3, wy1 - wy0))
        c.color(fg.alpha(0.7)); c.rect(snap(l.miniX - 2), snap(wy0), (l.miniW + 3).rounded(), max(3, (wy1 - wy0).rounded()), fill: false)
        // off-screen selection hint: a small triangle at the top / bottom edge
        for lv in selectedLevels {
            c.color(fg.alpha(0.7))
            if lv.energyEV > e1 { tri(cr, l.L + l.pw / 2, l.T + 2, dir: -1) }
            else if lv.energyEV < e0 { tri(cr, l.L + l.pw / 2, l.T + l.ph - 2, dir: 1) }
        }

        // ---- hover card ----
        if let hv = hover, let m = mouse {
            let lv = hv.level
            let spin = hv.column.spin == .alpha ? " α" : hv.column.spin == .beta ? " β" : ""
            let occText = lv.isOccupied ? String(format: "occupied, %g e", (lv.occupation * 1000).rounded() / 1000) : "virtual"
            let lines: [(String, Bool)] = [
                ("\(lv.label.isEmpty ? "Orbital" : ascii(lv.label)) · #\(hv.orbital)\(spin)", true),
                (String(format: "%.3f eV  (%.5f Eh)", lv.energyEV, lv.energy), false),
                (occText + (lv.degeneracy > 1 ? " · \(lv.degeneracy)-fold degenerate" : ""), false),
            ]
            var tw = 0.0
            for (t, b) in lines { c.font(11, bold: b); tw = max(tw, c.textWidth(t)) }
            tw += 16
            let th = Double(lines.count) * 15 + 8
            var bx = m.x + 14, by = m.y + 12
            if bx + tw > w - 2 { bx = max(2, m.x - tw - 10) }
            if by + th > h - 2 { by = max(2, m.y - th - 8) }
            c.color(dark ? ChartRGB(r: 0.20, g: 0.20, b: 0.23) : ChartRGB(r: 1, g: 1, b: 1))
            roundRect(cr, bx, by, tw, th, 5); cairo_fill(cr)
            c.color(fg.alpha(0.2)); c.width(1)
            roundRect(cr, snap(bx), snap(by), tw.rounded(), th.rounded(), 5); cairo_stroke(cr)
            for (i, (t, b)) in lines.enumerated() {
                c.font(11, bold: b); c.color(b ? fg : fg.alpha(0.75))
                c.text(t, bx + 8, by + 5 + Double(i) * 15, ax: 0, ay: 0)
            }
        }
    }
}

/// Cairo's toy text API has no glyph fallback: keep drawn text to characters every Sans font has.
private func ascii(_ s: String) -> String { s.replacingOccurrences(of: "−", with: "-") }

private func arrow(_ cr: OpaquePointer, _ x: Double, _ y: Double, _ len: Double, up: Bool) {
    let top = y - len / 2, bot = y + len / 2
    cairo_move_to(cr, x, up ? bot : top); cairo_line_to(cr, x, up ? top + 2 : bot - 2); cairo_stroke(cr)
    let tip = up ? top : bot, s: Double = up ? 1 : -1
    cairo_move_to(cr, x, tip); cairo_line_to(cr, x - 2.6, tip + s * 4.2); cairo_line_to(cr, x + 2.6, tip + s * 4.2)
    cairo_close_path(cr); cairo_fill(cr)
}

/// dir -1: pointing up.
private func head(_ cr: OpaquePointer, _ x: Double, _ y: Double, dir: Double) {
    cairo_move_to(cr, x, y); cairo_line_to(cr, x - 3, y - dir * 5); cairo_line_to(cr, x + 3, y - dir * 5)
    cairo_close_path(cr); cairo_fill(cr)
}

private func tri(_ cr: OpaquePointer, _ x: Double, _ y: Double, dir: Double) {
    cairo_move_to(cr, x, y); cairo_line_to(cr, x - 5, y - dir * 6); cairo_line_to(cr, x + 5, y - dir * 6)
    cairo_close_path(cr); cairo_fill(cr)
}

private func roundRect(_ cr: OpaquePointer, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) {
    cairo_new_sub_path(cr)
    cairo_arc(cr, x + w - r, y + r, r, -.pi / 2, 0)
    cairo_arc(cr, x + w - r, y + h - r, r, 0, .pi / 2)
    cairo_arc(cr, x + r, y + h - r, r, .pi / 2, .pi)
    cairo_arc(cr, x + r, y + r, r, .pi, 3 * .pi / 2)
    cairo_close_path(cr)
}
