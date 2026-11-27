import Foundation
import CGtk
import CGtkShim
import CCairo

// Small GTK / cairo helpers used by the results panel (charts, tables, segmented pickers, color buttons).

@MainActor enum ResultsStyle {
    private static var installed = false
    /// Installs the results panel's CSS once.
    static func install() {
        guard !installed else { return }
        installed = true
        vv_load_css("""
        .vv-res-caption { font-size: smaller; }
        .vv-res-header { font-size: smaller; font-weight: bold; opacity: 0.65; }
        .vv-res-mono { font-family: monospace; font-feature-settings: "tnum"; }
        .vv-res-num { font-feature-settings: "tnum"; }
        .vv-res-dim { opacity: 0.6; }
        .vv-res-bold { font-weight: bold; }
        .vv-res-red { color: #d03a30; }
        .vv-res-orange { color: #e07d10; }
        .vv-res-green { color: #2a9d4a; }
        .vv-res-badge-ok { color: #2a9d4a; background: alpha(#2a9d4a, 0.12); border-radius: 999px; padding: 1px 8px; font-size: smaller; font-weight: 500; }
        .vv-res-badge-warn { color: #e07d10; background: alpha(#e07d10, 0.12); border-radius: 999px; padding: 1px 8px; font-size: smaller; font-weight: 500; }
        .vv-res-table row { padding: 1px 4px; min-height: 0; }
        .vv-res-zrow-sel { background: alpha(#3584e4, 0.22); }
        .vv-res-zrow-hover { background: alpha(#3584e4, 0.10); }
        .vv-res-cell { min-height: 0; padding: 0 4px; }
        .vv-res-edited { border: 1px solid alpha(#e07d10, 0.7); }
        """)
    }
}

extension W {
    /// Adds several CSS classes.
    @discardableResult func classes(_ cs: [String]) -> W { for c in cs { css(c) }; return self }
}

/// Label helpers with the panel's styles.
@MainActor enum ResL {
    static func caption(_ s: String, dim: Bool = true, xalign: Float = 0) -> Ptr {
        let l = Gtk.label(s, xalign: xalign)
        W(l).css("vv-res-caption")
        if dim { W(l).css("vv-res-dim") }
        return l
    }
    /// A fixed-width table cell label.
    static func cell(_ s: String, width: Int32, xalign: Float = 0, classes: [String] = []) -> Ptr {
        let l = Gtk.label(s, xalign: xalign)
        W(l).size(width, -1).classes(["vv-res-num"] + classes)
        gtk_label_set_ellipsize(cast(l), PANGO_ELLIPSIZE_END)
        gtk_label_set_width_chars(cast(l), 1)
        return l
    }
    static func header(_ s: String, width: Int32, xalign: Float = 0) -> Ptr {
        let l = Gtk.label(s, xalign: xalign)
        W(l).size(width, -1).css("vv-res-header")
        return l
    }
    static func terminationBadge(_ normal: Bool) -> Ptr {
        let l = Gtk.label(normal ? "✓ Normal termination" : "⚠ Not terminated normally")
        W(l).css(normal ? "vv-res-badge-ok" : "vv-res-badge-warn").valign(GTK_ALIGN_CENTER).halign(GTK_ALIGN_START)
        return l
    }
}

/// A row of linked toggle buttons acting as a segmented picker.
@MainActor final class ResSegmented {
    let root: Ptr
    private(set) var buttons: [Ptr] = []
    private var syncing = false
    var selected: Int { didSet { sync() } }

    init(_ items: [String], selected: Int = 0, _ changed: @escaping (Int) -> Void) {
        self.selected = selected
        root = Gtk.hbox(0)
        W(root).css("linked")
        for (i, t) in items.enumerated() {
            let b = raw(gtk_toggle_button_new_with_label(t))!
            if let first = buttons.first { gtk_toggle_button_set_group(cast(b), cast(first)) }
            gtk_toggle_button_set_active(cast(b), i == selected ? 1 : 0)
            Signal.void(b, "toggled") { [weak self] in
                guard let self, !self.syncing, gtk_toggle_button_get_active(cast(b)) != 0 else { return }
                self.syncing = true
                self.selected = i
                self.syncing = false
                changed(i)
            }
            buttons.append(b)
            Gtk.append(root, b)
        }
    }
    private func sync() {
        guard buttons.indices.contains(selected) else { return }
        let was = syncing
        syncing = true
        if gtk_toggle_button_get_active(cast(buttons[selected])) == 0 { gtk_toggle_button_set_active(cast(buttons[selected]), 1) }
        syncing = was
    }
}

/// A list of rows with aligned columns (GtkListBox in a scrolled window, with a header row above).
@MainActor final class ResRowTable {
    let root: Ptr
    let list: Ptr
    let scroller: Ptr
    private var syncing = false
    var onSelect: ((Int?) -> Void)?
    var rowCount = 0

    init(columns: [(String, Int32, Float)]) {
        ResultsStyle.install()
        let header = Gtk.hbox(4)
        W(header).margins(top: 4, bottom: 3, start: 10, end: 10)
        for c in columns { Gtk.append(header, ResL.header(c.0, width: c.1, xalign: c.2)) }
        list = Gtk.listBox()
        W(list).css("vv-res-table")
        scroller = Gtk.scrolled(list, hpolicy: GTK_POLICY_AUTOMATIC)
        W(scroller).vexpand().hexpand()
        root = Gtk.vbox(0, [header, Gtk.separator(), scroller])
        W(root).hexpand().vexpand()
        Signal.pointer(list, "row-selected") { [weak self] row in
            guard let self, !self.syncing else { return }
            let i = row.map { Gtk.listRowIndex($0) }
            self.onSelect?(i.flatMap { $0 >= 0 ? $0 : nil })
        }
    }

    /// Adds one row of cells.
    @discardableResult
    func add(_ cells: [Ptr]) -> Ptr {
        let h = Gtk.hbox(4, cells)
        W(h).margins(top: 1, bottom: 1, start: 4, end: 4)
        Gtk.listAppend(list, h)
        rowCount += 1
        return h
    }

    func clear() { syncing = true; Gtk.listClear(list); rowCount = 0; syncing = false }

    /// Selects a row without calling `onSelect`; scrolls it into view.
    func select(_ i: Int?, scroll: Bool = true) {
        syncing = true
        defer { syncing = false }
        let current = raw(gtk_list_box_get_selected_row(cast(list))).map { Gtk.listRowIndex($0) }
        if current == i { return }
        Gtk.listSelect(list, i)
        if scroll, let i { scrollTo(i) }
    }

    /// Scrolls row `i` to the middle of the view (after layout).
    func scrollTo(_ i: Int, center: Bool = false) {
        MainLoop.after(center ? 0.15 : 0.02) { [weak self] in
            guard let self, let row = Gtk.listRow(self.list, i) else { return }
            var b = graphene_rect_t()
            guard gtk_widget_compute_bounds(cast(row), cast(self.list), &b) != 0 else { return }
            let adj = gtk_scrolled_window_get_vadjustment(cast(self.scroller))
            let page = gtk_adjustment_get_page_size(adj), v = gtk_adjustment_get_value(adj)
            let top = Double(b.origin.y), bottom = top + Double(b.size.height)
            if center { gtk_adjustment_set_value(adj, top - (page - Double(b.size.height)) / 2) }
            else if top < v { gtk_adjustment_set_value(adj, top) }
            else if bottom > v + page { gtk_adjustment_set_value(adj, bottom - page) }
        }
    }
}

// MARK: - Theme colors for cairo charts

struct ChartRGB { var r: Double, g: Double, b: Double, a: Double = 1
    func alpha(_ x: Double) -> ChartRGB { ChartRGB(r: r, g: g, b: b, a: a * x) }
}

@MainActor enum ChartColors {
    /// The widget's foreground color (follows the light / dark theme).
    static func foreground(_ widget: Ptr) -> ChartRGB {
        var c = GdkRGBA()
        gtk_widget_get_color(cast(widget), &c)
        return ChartRGB(r: Double(c.red), g: Double(c.green), b: Double(c.blue), a: Double(c.alpha))
    }
    static func isDark(_ widget: Ptr) -> Bool {
        let f = foreground(widget)
        return (f.r + f.g + f.b) / 3 > 0.5
    }
    static func accent(_ widget: Ptr) -> ChartRGB { isDark(widget) ? ChartRGB(r: 0.47, g: 0.68, b: 0.98) : ChartRGB(r: 0.16, g: 0.45, b: 0.86) }
    static let orange = ChartRGB(r: 0.95, g: 0.52, b: 0.10)
}

// MARK: - Cairo drawing

/// Thin wrapper over a cairo context.
struct ChartCanvas {
    let cr: OpaquePointer

    func color(_ c: ChartRGB) { cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a) }
    func width(_ w: Double) { cairo_set_line_width(cr, w) }
    func dash(_ d: [Double]) { d.withUnsafeBufferPointer { cairo_set_dash(cr, $0.baseAddress, Int32(d.count), 0) } }
    func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) { cairo_move_to(cr, x0, y0); cairo_line_to(cr, x1, y1); cairo_stroke(cr) }
    func polyline(_ pts: [(Double, Double)]) {
        guard let f = pts.first else { return }
        cairo_move_to(cr, f.0, f.1)
        for p in pts.dropFirst() { cairo_line_to(cr, p.0, p.1) }
        cairo_stroke(cr)
    }
    func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, fill: Bool = true) {
        cairo_rectangle(cr, x, y, w, h); if fill { cairo_fill(cr) } else { cairo_stroke(cr) }
    }
    func circle(_ x: Double, _ y: Double, _ r: Double) { cairo_new_sub_path(cr); cairo_arc(cr, x, y, r, 0, 2 * .pi); cairo_fill(cr) }
    func font(_ size: Double, bold: Bool = false) {
        cairo_select_font_face(cr, "Sans", CAIRO_FONT_SLANT_NORMAL, bold ? CAIRO_FONT_WEIGHT_BOLD : CAIRO_FONT_WEIGHT_NORMAL)
        cairo_set_font_size(cr, size)
    }
    func textWidth(_ s: String) -> Double { var e = cairo_text_extents_t(); cairo_text_extents(cr, s, &e); return e.x_advance }
    /// Draws text; `ax`/`ay` are anchors in 0...1 (0 = left/top, 0.5 = centre, 1 = right/bottom).
    func text(_ s: String, _ x: Double, _ y: Double, ax: Double = 0, ay: Double = 0.5) {
        var fe = cairo_font_extents_t(); cairo_font_extents(cr, &fe)
        let w = textWidth(s)
        let h = fe.ascent
        cairo_move_to(cr, x - w * ax, y - h * ay + fe.ascent)
        cairo_show_text(cr, s)
    }
    func save() { cairo_save(cr) }
    func restore() { cairo_restore(cr) }
    func clip(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { cairo_rectangle(cr, x, y, w, h); cairo_clip(cr) }
    func rotate(_ a: Double) { cairo_rotate(cr, a) }
    func translate(_ x: Double, _ y: Double) { cairo_translate(cr, x, y) }
}

/// Linear axis mapping and "nice" tick values.
struct ChartAxis {
    var lo: Double, hi: Double
    /// Pixel range (p0 maps lo, p1 maps hi; p1 < p0 for a y axis growing upwards).
    var p0: Double, p1: Double
    func map(_ v: Double) -> Double { hi == lo ? p0 : p0 + (v - lo) / (hi - lo) * (p1 - p0) }
    func value(_ p: Double) -> Double { p1 == p0 ? lo : lo + (p - p0) / (p1 - p0) * (hi - lo) }

    static func niceStep(_ span: Double, count: Double = 5) -> Double {
        guard span > 0, span.isFinite else { return 1 }
        let raw = span / count, p10 = pow(10, floor(log10(raw))), f = raw / p10
        return (f < 1.5 ? 1 : f < 3 ? 2 : f < 7 ? 5 : 10) * p10
    }
    func ticks(step: Double? = nil, count: Double = 5) -> [Double] {
        let a = min(lo, hi), b = max(lo, hi)
        let s = step ?? ChartAxis.niceStep(b - a, count: count)
        guard s > 0 else { return [] }
        var out: [Double] = []
        var v = (a / s).rounded(.up) * s
        while v <= b + s * 1e-9 && out.count < 200 { out.append(abs(v) < s * 1e-9 ? 0 : v); v += s }
        return out
    }
    static func label(_ v: Double, step: Double) -> String {
        if step >= 1 { return String(format: "%.0f", v) }
        let d = max(0, Int(-floor(log10(step))))
        return String(format: "%.\(d)f", v)
    }
}

/// A standard 2-D chart frame: grid, ticks, axis labels.
struct ChartFrame {
    var x: ChartAxis, y: ChartAxis
    var plotX: Double, plotY: Double, plotW: Double, plotH: Double

    static let margins = (left: 52.0, right: 12.0, top: 8.0, bottom: 34.0)

    init(width: Double, height: Double, xLo: Double, xHi: Double, yLo: Double, yHi: Double) {
        let m = ChartFrame.margins
        plotX = m.left; plotY = m.top
        plotW = max(10, width - m.left - m.right); plotH = max(10, height - m.top - m.bottom)
        x = ChartAxis(lo: xLo, hi: xHi, p0: plotX, p1: plotX + plotW)
        y = ChartAxis(lo: yLo, hi: yHi, p0: plotY + plotH, p1: plotY)
    }

    func contains(_ px: Double, _ py: Double) -> Bool { px >= plotX - 4 && px <= plotX + plotW + 4 && py >= plotY - 4 && py <= plotY + plotH + 4 }

    func drawAxes(_ c: ChartCanvas, fg: ChartRGB, xLabel: String, yLabel: String, xStep: Double? = nil,
                  xTickLabel: ((Double) -> String)? = nil) {
        c.save()
        c.font(10)
        c.width(0.5)
        c.dash([])
        let xs = x.ticks(step: xStep, count: max(2, plotW / 80))
        let xstep = xStep ?? ChartAxis.niceStep(abs(x.hi - x.lo), count: max(2, plotW / 80))
        for v in xs {
            let px = x.map(v)
            c.color(fg.alpha(0.12)); c.line(px, plotY, px, plotY + plotH)
            c.color(fg.alpha(0.45)); c.line(px, plotY + plotH, px, plotY + plotH + 4)
            c.color(fg.alpha(0.7)); c.text(xTickLabel?(v) ?? ChartAxis.label(v, step: xstep), px, plotY + plotH + 6, ax: 0.5, ay: 0)
        }
        let ystep = ChartAxis.niceStep(abs(y.hi - y.lo), count: max(2, plotH / 30))
        for v in y.ticks(step: ystep) {
            let py = y.map(v)
            c.color(fg.alpha(0.12)); c.line(plotX, py, plotX + plotW, py)
            c.color(fg.alpha(0.7)); c.text(ChartAxis.label(v, step: ystep), plotX - 5, py, ax: 1, ay: 0.5)
        }
        c.color(fg.alpha(0.4)); c.width(1)
        c.rect(plotX, plotY, plotW, plotH, fill: false)
        c.color(fg.alpha(0.75))
        c.text(xLabel, plotX + plotW / 2, plotY + plotH + 20, ax: 0.5, ay: 0)
        c.save()
        c.translate(11, plotY + plotH / 2)
        c.rotate(-.pi / 2)
        c.text(yLabel, 0, 0, ax: 0.5, ay: 0.5)
        c.restore()
        c.restore()
    }
}

// MARK: - Input on drawing areas

@MainActor enum ResInput {
    /// Click (press) handler: (n_press, x, y).
    static func onClick(_ w: Ptr, _ f: @escaping (Int32, Double, Double) -> Void) {
        let g = raw(gtk_gesture_click_new())!
        Signal.press(g, "pressed", f)
        W(w).addController(g)
    }
    /// Drag: begin (x, y) and update (dx, dy from the start), end.
    static func onDrag(_ w: Ptr, begin: @escaping (Double, Double) -> Void, update: @escaping (Double, Double) -> Void,
                       end: (() -> Void)? = nil) {
        let g = raw(gtk_gesture_drag_new())!
        Signal.xy(g, "drag-begin", begin)
        Signal.xy(g, "drag-update", update)
        if let end { Signal.xy(g, "drag-end") { _, _ in end() } }
        W(w).addController(g)
    }
    static func onMotion(_ w: Ptr, _ f: @escaping (Double, Double) -> Void, leave: (() -> Void)? = nil) {
        let m = raw(gtk_event_controller_motion_new())!
        Signal.xy(m, "motion", f)
        if let leave { Signal.void(m, "leave", leave) }
        W(w).addController(m)
    }
    static func onEnterLeave(_ w: Ptr, enter: @escaping () -> Void, leave: @escaping () -> Void) {
        let m = raw(gtk_event_controller_motion_new())!
        Signal.xy(m, "enter") { _, _ in enter() }
        Signal.void(m, "leave", leave)
        W(w).addController(m)
    }
    /// Vertical scroll (dy); return true to consume.
    static func onScroll(_ w: Ptr, _ f: @escaping (Double, Double) -> Bool) {
        let s = raw(gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_VERTICAL))!
        Signal.xyBool(s, "scroll", f)
        W(w).addController(s)
    }
}

// MARK: - Color button (GtkColorDialogButton)

@MainActor enum ResColorButton {
    static func make(_ c: (Double, Double, Double), tooltip: String, _ changed: @escaping (Double, Double, Double) -> Void) -> Ptr {
        let dialog = gtk_color_dialog_new()
        gtk_color_dialog_set_with_alpha(dialog, 0)
        let b = raw(gtk_color_dialog_button_new(dialog))!
        set(b, c)
        W(b).tooltip(tooltip)
        Signal.pointer(b, "notify::rgba") { _ in
            guard let p = gtk_color_dialog_button_get_rgba(cast(b)) else { return }
            changed(Double(p.pointee.red), Double(p.pointee.green), Double(p.pointee.blue))
        }
        return b
    }
    static func set(_ b: Ptr, _ c: (Double, Double, Double)) {
        if let p = gtk_color_dialog_button_get_rgba(cast(b)),
           abs(Double(p.pointee.red) - c.0) < 1e-4, abs(Double(p.pointee.green) - c.1) < 1e-4, abs(Double(p.pointee.blue) - c.2) < 1e-4 { return }
        var rgba = GdkRGBA(red: Float(c.0), green: Float(c.1), blue: Float(c.2), alpha: 1)
        gtk_color_dialog_button_set_rgba(cast(b), &rgba)
    }
}

/// Parses a number typed by the user (accepts a decimal comma).
func resParseNumber(_ s: String) -> Double? {
    Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
}
