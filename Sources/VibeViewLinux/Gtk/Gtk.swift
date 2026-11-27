import Foundation
import CGtk
import CGtkShim

// A thin Swift layer over the GTK 4 C API: pointer casts, closure-based signals and small widget helpers.
// Widgets are referenced by raw pointers; GTK owns them (a parent holds its children), and every Swift closure
// is attached to its GObject with a destroy-notify, so no Swift object has to outlive the widget.

typealias Ptr = UnsafeMutableRawPointer

// MARK: - Pointer casts (the overload is chosen from the C parameter type: typed pointer or opaque pointer)

@inline(__always) func cast<T>(_ p: Ptr?) -> UnsafeMutablePointer<T>? { p?.assumingMemoryBound(to: T.self) }
@inline(__always) func cast(_ p: Ptr?) -> OpaquePointer? { p.map { OpaquePointer($0) } }
@inline(__always) func raw<T>(_ p: UnsafeMutablePointer<T>?) -> Ptr? { p.map { Ptr($0) } }
@inline(__always) func raw(_ p: OpaquePointer?) -> Ptr? { p.map { Ptr($0) } }

// MARK: - Closure boxes and signal thunks

final class Box<T> { let f: T; init(_ f: T) { self.f = f } }

private let releaseBox: GClosureNotify = { data, _ in
    guard let data else { return }
    Unmanaged<AnyObject>.fromOpaque(data).release()
}
private let destroyBox: GDestroyNotify = { data in
    guard let data else { return }
    Unmanaged<AnyObject>.fromOpaque(data).release()
}

@discardableResult
private func connectRaw<T>(_ obj: Ptr, _ signal: String, _ box: Box<T>, _ thunk: GCallback) -> UInt {
    let data = Unmanaged.passRetained(box as AnyObject).toOpaque()
    return UInt(vv_signal_connect(obj, signal, thunk, data, releaseBox))
}
@inline(__always) private func unbox<T>(_ d: Ptr?) -> T { Unmanaged<Box<T>>.fromOpaque(d!).takeUnretainedValue().f }

enum Signal {
    /// (instance, data) -> void : clicked, toggled, activate, changed, value-changed, realize, unrealize, leave, …
    @discardableResult
    static func void(_ obj: Ptr, _ name: String, _ f: @escaping () -> Void) -> UInt {
        let t: @convention(c) (Ptr?, Ptr?) -> Void = { _, d in (unbox(d) as () -> Void)() }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (instance, data) -> gboolean : close-request, …
    @discardableResult
    static func bool(_ obj: Ptr, _ name: String, _ f: @escaping () -> Bool) -> UInt {
        let t: @convention(c) (Ptr?, Ptr?) -> gboolean = { _, d in (unbox(d) as () -> Bool)() ? 1 : 0 }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (instance, pointer, data) -> void : notify::prop (GParamSpec*), row-activated (row), activate (GVariant*), …
    @discardableResult
    static func pointer(_ obj: Ptr, _ name: String, _ f: @escaping (Ptr?) -> Void) -> UInt {
        let t: @convention(c) (Ptr?, Ptr?, Ptr?) -> Void = { _, p, d in (unbox(d) as (Ptr?) -> Void)(p) }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (instance, pointer, data) -> gboolean : GLArea render (GdkGLContext*)
    @discardableResult
    static func pointerBool(_ obj: Ptr, _ name: String, _ f: @escaping (Ptr?) -> Bool) -> UInt {
        let t: @convention(c) (Ptr?, Ptr?, Ptr?) -> gboolean = { _, p, d in (unbox(d) as (Ptr?) -> Bool)(p) ? 1 : 0 }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (instance, int, int, data) : GLArea resize
    @discardableResult
    static func intInt(_ obj: Ptr, _ name: String, _ f: @escaping (Int32, Int32) -> Void) -> UInt {
        let t: @convention(c) (Ptr?, Int32, Int32, Ptr?) -> Void = { _, a, b, d in (unbox(d) as (Int32, Int32) -> Void)(a, b) }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (gesture, int n_press, double x, double y, data) : GestureClick pressed / released
    @discardableResult
    static func press(_ obj: Ptr, _ name: String, _ f: @escaping (Int32, Double, Double) -> Void) -> UInt {
        let t: @convention(c) (Ptr?, Int32, Double, Double, Ptr?) -> Void = { _, n, x, y, d in (unbox(d) as (Int32, Double, Double) -> Void)(n, x, y) }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (instance, double, double, data) : motion, drag-begin/update/end
    @discardableResult
    static func xy(_ obj: Ptr, _ name: String, _ f: @escaping (Double, Double) -> Void) -> UInt {
        let t: @convention(c) (Ptr?, Double, Double, Ptr?) -> Void = { _, x, y, d in (unbox(d) as (Double, Double) -> Void)(x, y) }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (instance, double, double, data) -> gboolean : scroll
    @discardableResult
    static func xyBool(_ obj: Ptr, _ name: String, _ f: @escaping (Double, Double) -> Bool) -> UInt {
        let t: @convention(c) (Ptr?, Double, Double, Ptr?) -> gboolean = { _, x, y, d in (unbox(d) as (Double, Double) -> Bool)(x, y) ? 1 : 0 }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (instance, double, data) : GestureZoom scale-changed
    @discardableResult
    static func double(_ obj: Ptr, _ name: String, _ f: @escaping (Double) -> Void) -> UInt {
        let t: @convention(c) (Ptr?, Double, Ptr?) -> Void = { _, v, d in (unbox(d) as (Double) -> Void)(v) }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (key controller, keyval, keycode, state, data) -> gboolean : key-pressed
    @discardableResult
    static func key(_ obj: Ptr, _ name: String, _ f: @escaping (UInt32, UInt32, UInt32) -> Bool) -> UInt {
        let t: @convention(c) (Ptr?, UInt32, UInt32, UInt32, Ptr?) -> gboolean = { _, kv, kc, st, d in
            (unbox(d) as (UInt32, UInt32, UInt32) -> Bool)(kv, kc, st) ? 1 : 0
        }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    /// (drop target, const GValue*, x, y, data) -> gboolean : drop
    @discardableResult
    static func drop(_ obj: Ptr, _ name: String, _ f: @escaping (Ptr?, Double, Double) -> Bool) -> UInt {
        let t: @convention(c) (Ptr?, Ptr?, Double, Double, Ptr?) -> gboolean = { _, v, x, y, d in
            (unbox(d) as (Ptr?, Double, Double) -> Bool)(v, x, y) ? 1 : 0
        }
        return connectRaw(obj, name, Box(f), unsafeBitCast(t, to: GCallback.self))
    }
    static func block(_ obj: Ptr, _ id: UInt) { g_signal_handler_block(obj, gulong(id)) }
    static func unblock(_ obj: Ptr, _ id: UInt) { g_signal_handler_unblock(obj, gulong(id)) }
}

// MARK: - Main loop helpers

enum MainLoop {
    /// Run `f` after `seconds` on the GTK main loop.
    static func after(_ seconds: Double, _ f: @escaping () -> Void) {
        let t: @convention(c) (Ptr?) -> gboolean = { d in (unbox(d) as () -> Void)(); return 0 }
        let data = Unmanaged.passRetained(Box(f) as AnyObject).toOpaque()
        g_timeout_add_full(G_PRIORITY_DEFAULT, guint(max(0, seconds * 1000)), t, data, destroyBox)
    }
    /// Repeating timer; return false from `f` to stop.
    static func every(_ seconds: Double, _ f: @escaping () -> Bool) {
        let t: @convention(c) (Ptr?) -> gboolean = { d in (unbox(d) as () -> Bool)() ? 1 : 0 }
        let data = Unmanaged.passRetained(Box(f) as AnyObject).toOpaque()
        g_timeout_add_full(G_PRIORITY_DEFAULT, guint(max(1, seconds * 1000)), t, data, destroyBox)
    }
    static func idle(_ f: @escaping () -> Void) {
        let t: @convention(c) (Ptr?) -> gboolean = { d in (unbox(d) as () -> Void)(); return 0 }
        let data = Unmanaged.passRetained(Box(f) as AnyObject).toOpaque()
        g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, t, data, destroyBox)
    }
    /// Frame-clock tick on `widget` while `f` returns true (`f` gets the frame time in seconds).
    static func tick(_ widget: Ptr, _ f: @escaping (Double) -> Bool) {
        let t: @convention(c) (UnsafeMutablePointer<GtkWidget>?, OpaquePointer?, Ptr?) -> gboolean = { _, clock, d in
            let us = gdk_frame_clock_get_frame_time(clock)
            return (unbox(d) as (Double) -> Bool)(Double(us) / 1e6) ? 1 : 0
        }
        let data = Unmanaged.passRetained(Box(f) as AnyObject).toOpaque()
        gtk_widget_add_tick_callback(cast(widget), t, data, destroyBox)
    }
}

// MARK: - Widgets

/// Common widget operations on a raw GtkWidget pointer.
struct W {
    let p: Ptr
    init(_ p: Ptr) { self.p = p }
    init?(_ p: Ptr?) { guard let p else { return nil }; self.p = p }

    var w: UnsafeMutablePointer<GtkWidget>? { cast(p) }

    @discardableResult func margin(_ m: Int32) -> W { gtk_widget_set_margin_start(w, m); gtk_widget_set_margin_end(w, m); gtk_widget_set_margin_top(w, m); gtk_widget_set_margin_bottom(w, m); return self }
    @discardableResult func margins(top: Int32 = 0, bottom: Int32 = 0, start: Int32 = 0, end: Int32 = 0) -> W {
        gtk_widget_set_margin_top(w, top); gtk_widget_set_margin_bottom(w, bottom); gtk_widget_set_margin_start(w, start); gtk_widget_set_margin_end(w, end); return self
    }
    @discardableResult func hexpand(_ v: Bool = true) -> W { gtk_widget_set_hexpand(w, v ? 1 : 0); return self }
    @discardableResult func vexpand(_ v: Bool = true) -> W { gtk_widget_set_vexpand(w, v ? 1 : 0); return self }
    @discardableResult func halign(_ a: GtkAlign) -> W { gtk_widget_set_halign(w, a); return self }
    @discardableResult func valign(_ a: GtkAlign) -> W { gtk_widget_set_valign(w, a); return self }
    @discardableResult func size(_ width: Int32, _ height: Int32) -> W { gtk_widget_set_size_request(w, width, height); return self }
    @discardableResult func tooltip(_ t: String?) -> W { gtk_widget_set_tooltip_text(w, t); return self }
    @discardableResult func css(_ c: String) -> W { gtk_widget_add_css_class(w, c); return self }
    @discardableResult func uncss(_ c: String) -> W { gtk_widget_remove_css_class(w, c); return self }
    @discardableResult func sensitive(_ v: Bool) -> W { gtk_widget_set_sensitive(w, v ? 1 : 0); return self }
    @discardableResult func visible(_ v: Bool) -> W { gtk_widget_set_visible(w, v ? 1 : 0); return self }
    @discardableResult func focusable(_ v: Bool) -> W { gtk_widget_set_focusable(w, v ? 1 : 0); return self }
    var isVisible: Bool { gtk_widget_get_visible(w) != 0 }
    var width: Int32 { gtk_widget_get_width(w) }
    var height: Int32 { gtk_widget_get_height(w) }
    func grabFocus() { _ = gtk_widget_grab_focus(w) }
    func queueDraw() { gtk_widget_queue_draw(w) }
    func addController(_ c: Ptr) { gtk_widget_add_controller(w, cast(c)) }
    var root: Ptr? { raw(gtk_widget_get_root(w)) }
    var nativeWindow: UnsafeMutablePointer<GtkWindow>? { cast(root) }
    var scaleFactor: Int32 { gtk_widget_get_scale_factor(w) }
    func setCursor(_ name: String?) { gtk_widget_set_cursor_from_name(w, name) }
    /// Adds or removes a CSS class.
    @discardableResult func css(_ c: String, _ on: Bool) -> W { if on { gtk_widget_add_css_class(w, c) } else { gtk_widget_remove_css_class(w, c) }; return self }
    func hasCSS(_ c: String) -> Bool { gtk_widget_has_css_class(w, c) != 0 }
}

enum Gtk {
    // Containers
    static func box(_ vertical: Bool, spacing: Int32 = 6, _ children: [Ptr?] = []) -> Ptr {
        let b = raw(gtk_box_new(vertical ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL, spacing))!
        for c in children { if let c { append(b, c) } }
        return b
    }
    static func vbox(_ spacing: Int32 = 6, _ children: [Ptr?] = []) -> Ptr { box(true, spacing: spacing, children) }
    static func hbox(_ spacing: Int32 = 6, _ children: [Ptr?] = []) -> Ptr { box(false, spacing: spacing, children) }
    static func append(_ box: Ptr, _ child: Ptr) { gtk_box_append(cast(box), cast(child)) }
    static func prepend(_ box: Ptr, _ child: Ptr) { gtk_box_prepend(cast(box), cast(child)) }
    static func remove(_ box: Ptr, _ child: Ptr) { gtk_box_remove(cast(box), cast(child)) }
    /// Removes every child of a GtkBox.
    static func clear(_ box: Ptr) {
        while let c = gtk_widget_get_first_child(cast(box)) { gtk_box_remove(cast(box), c) }
    }
    static func grid(rowSpacing: UInt32 = 6, columnSpacing: UInt32 = 8) -> Ptr {
        let g = raw(gtk_grid_new())!
        gtk_grid_set_row_spacing(cast(g), rowSpacing); gtk_grid_set_column_spacing(cast(g), columnSpacing)
        return g
    }
    static func attach(_ grid: Ptr, _ child: Ptr, _ col: Int32, _ row: Int32, _ w: Int32 = 1, _ h: Int32 = 1) {
        gtk_grid_attach(cast(grid), cast(child), col, row, w, h)
    }
    static func scrolled(_ child: Ptr, hpolicy: GtkPolicyType = GTK_POLICY_AUTOMATIC, vpolicy: GtkPolicyType = GTK_POLICY_AUTOMATIC) -> Ptr {
        let s = raw(gtk_scrolled_window_new())!
        gtk_scrolled_window_set_child(cast(s), cast(child))
        gtk_scrolled_window_set_policy(cast(s), hpolicy, vpolicy)
        return s
    }
    static func paned(_ vertical: Bool, _ a: Ptr?, _ b: Ptr?, position: Int32? = nil, resizeStart: Bool = true, resizeEnd: Bool = true) -> Ptr {
        let p = raw(gtk_paned_new(vertical ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL))!
        if let a { gtk_paned_set_start_child(cast(p), cast(a)) }
        if let b { gtk_paned_set_end_child(cast(p), cast(b)) }
        gtk_paned_set_resize_start_child(cast(p), resizeStart ? 1 : 0)
        gtk_paned_set_resize_end_child(cast(p), resizeEnd ? 1 : 0)
        gtk_paned_set_shrink_start_child(cast(p), 0)
        gtk_paned_set_shrink_end_child(cast(p), 0)
        if let position { gtk_paned_set_position(cast(p), position) }
        return p
    }
    static func frame(_ title: String?, _ child: Ptr) -> Ptr {
        let f = raw(gtk_frame_new(title))!
        gtk_frame_set_child(cast(f), cast(child))
        return f
    }
    static func overlay(_ main: Ptr, _ overlays: [Ptr] = []) -> Ptr {
        let o = raw(gtk_overlay_new())!
        gtk_overlay_set_child(cast(o), cast(main))
        for c in overlays { gtk_overlay_add_overlay(cast(o), cast(c)) }
        return o
    }
    static func separator(_ vertical: Bool = false) -> Ptr {
        raw(gtk_separator_new(vertical ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL))!
    }
    static func notebook() -> Ptr { raw(gtk_notebook_new())! }
    @discardableResult
    static func addPage(_ nb: Ptr, _ child: Ptr, _ title: String) -> Int32 {
        gtk_notebook_append_page(cast(nb), cast(child), gtk_label_new(title))
    }

    // Leaves
    static func label(_ text: String, xalign: Float = 0, wrap: Bool = false, selectable: Bool = false, css: String? = nil) -> Ptr {
        let l = raw(gtk_label_new(text))!
        gtk_label_set_xalign(cast(l), xalign)
        if wrap { gtk_label_set_wrap(cast(l), 1); gtk_label_set_wrap_mode(cast(l), PANGO_WRAP_WORD_CHAR) }
        if selectable { gtk_label_set_selectable(cast(l), 1) }
        if let css { W(l).css(css) }
        return l
    }
    static func markup(_ m: String, xalign: Float = 0, wrap: Bool = false) -> Ptr {
        let l = raw(gtk_label_new(nil))!
        gtk_label_set_markup(cast(l), m)
        gtk_label_set_xalign(cast(l), xalign)
        if wrap { gtk_label_set_wrap(cast(l), 1) }
        return l
    }
    static func setLabel(_ l: Ptr, _ text: String) { gtk_label_set_text(cast(l), text) }
    static func setMarkup(_ l: Ptr, _ m: String) { gtk_label_set_markup(cast(l), m) }
    static func ellipsize(_ l: Ptr, _ mode: PangoEllipsizeMode = PANGO_ELLIPSIZE_END) { gtk_label_set_ellipsize(cast(l), mode) }

    static func button(_ title: String, icon: String? = nil, flat: Bool = false, _ action: @escaping () -> Void) -> Ptr {
        let b: Ptr
        if let icon, title.isEmpty { b = raw(gtk_button_new_from_icon_name(icon))! }
        else if let icon {
            b = raw(gtk_button_new())!
            let content = raw(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6))!
            gtk_box_append(cast(content), gtk_image_new_from_icon_name(icon))
            gtk_box_append(cast(content), gtk_label_new(title))
            gtk_button_set_child(cast(b), cast(content))
        } else { b = raw(gtk_button_new_with_label(title))! }
        if flat { gtk_button_set_has_frame(cast(b), 0) }
        Signal.void(b, "clicked", action)
        return b
    }
    static func setButtonLabel(_ b: Ptr, _ t: String) { gtk_button_set_label(cast(b), t) }

    static func toggle(_ title: String, icon: String? = nil, active: Bool = false, _ changed: @escaping (Bool) -> Void) -> Ptr {
        let b = raw(title.isEmpty ? gtk_toggle_button_new() : gtk_toggle_button_new_with_label(title))!
        if let icon { gtk_button_set_icon_name(cast(b), icon) }
        gtk_toggle_button_set_active(cast(b), active ? 1 : 0)
        Signal.void(b, "toggled") { changed(gtk_toggle_button_get_active(cast(b)) != 0) }
        return b
    }
    static func setToggle(_ b: Ptr, _ on: Bool) { gtk_toggle_button_set_active(cast(b), on ? 1 : 0) }
    static func isToggled(_ b: Ptr) -> Bool { gtk_toggle_button_get_active(cast(b)) != 0 }

    static func check(_ title: String, active: Bool = false, _ changed: @escaping (Bool) -> Void) -> Ptr {
        let c = raw(gtk_check_button_new_with_label(title))!
        gtk_check_button_set_active(cast(c), active ? 1 : 0)
        Signal.void(c, "toggled") { changed(gtk_check_button_get_active(cast(c)) != 0) }
        return c
    }
    static func setCheck(_ c: Ptr, _ on: Bool) { gtk_check_button_set_active(cast(c), on ? 1 : 0) }
    static func isChecked(_ c: Ptr) -> Bool { gtk_check_button_get_active(cast(c)) != 0 }

    static func entry(_ text: String = "", placeholder: String? = nil, activate: ((String) -> Void)? = nil) -> Ptr {
        let e = raw(gtk_entry_new())!
        setText(e, text)
        if let placeholder { gtk_entry_set_placeholder_text(cast(e), placeholder) }
        if let activate { Signal.void(e, "activate") { activate(Gtk.text(e)) } }
        return e
    }
    static func searchEntry(placeholder: String, changed: @escaping (String) -> Void) -> Ptr {
        let e = raw(gtk_search_entry_new())!
        gtk_search_entry_set_placeholder_text(cast(e), placeholder)
        Signal.void(e, "search-changed") { changed(Gtk.text(e)) }
        return e
    }
    /// Text of a GtkEditable (entry, search entry, spin button).
    static func text(_ e: Ptr) -> String { String(cString: gtk_editable_get_text(cast(e))) }
    static func setText(_ e: Ptr, _ t: String) { gtk_editable_set_text(cast(e), t) }
    static func onChanged(_ e: Ptr, _ f: @escaping (String) -> Void) { Signal.void(e, "changed") { f(Gtk.text(e)) } }

    static func spin(_ value: Double, _ lo: Double, _ hi: Double, step: Double = 1, digits: UInt32 = 0, _ changed: @escaping (Double) -> Void) -> Ptr {
        let s = raw(gtk_spin_button_new_with_range(lo, hi, step))!
        gtk_spin_button_set_digits(cast(s), digits)
        gtk_spin_button_set_value(cast(s), value)
        Signal.void(s, "value-changed") { changed(gtk_spin_button_get_value(cast(s))) }
        return s
    }
    static func setSpin(_ s: Ptr, _ v: Double) { gtk_spin_button_set_value(cast(s), v) }

    static func scale(_ value: Double, _ lo: Double, _ hi: Double, step: Double = 0.01, _ changed: @escaping (Double) -> Void) -> Ptr {
        let s = raw(gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL, lo, hi, step))!
        gtk_scale_set_draw_value(cast(s), 0)
        gtk_range_set_value(cast(s), value)
        Signal.void(s, "value-changed") { changed(gtk_range_get_value(cast(s))) }
        W(s).hexpand()
        return s
    }
    static func setScale(_ s: Ptr, _ v: Double) { gtk_range_set_value(cast(s), v) }

    static func dropdown(_ items: [String], selected: Int = 0, _ changed: @escaping (Int) -> Void) -> Ptr {
        let d = withCStrings(items) { raw(vv_dropdown_new($0))! }
        gtk_drop_down_set_selected(cast(d), guint(max(0, selected)))
        Signal.pointer(d, "notify::selected") { _ in changed(Int(gtk_drop_down_get_selected(cast(d)))) }
        return d
    }
    static func setDropdown(_ d: Ptr, _ i: Int) { gtk_drop_down_set_selected(cast(d), guint(max(0, i))) }
    static func dropdownSelected(_ d: Ptr) -> Int { Int(gtk_drop_down_get_selected(cast(d))) }

    static func image(_ icon: String, pixelSize: Int32 = 16) -> Ptr {
        let i = raw(gtk_image_new_from_icon_name(icon))!
        gtk_image_set_pixel_size(cast(i), pixelSize)
        return i
    }

    static func spinner() -> Ptr { raw(gtk_spinner_new())! }
    static func spin(_ s: Ptr, _ on: Bool) { if on { gtk_spinner_start(cast(s)) } else { gtk_spinner_stop(cast(s)) } }

    static func textView(monospace: Bool = true, editable: Bool = true, wrap: Bool = false) -> Ptr {
        let t = raw(gtk_text_view_new())!
        gtk_text_view_set_monospace(cast(t), monospace ? 1 : 0)
        gtk_text_view_set_editable(cast(t), editable ? 1 : 0)
        gtk_text_view_set_wrap_mode(cast(t), wrap ? GTK_WRAP_WORD_CHAR : GTK_WRAP_NONE)
        gtk_text_view_set_left_margin(cast(t), 6); gtk_text_view_set_top_margin(cast(t), 6)
        return t
    }
    static func buffer(_ tv: Ptr) -> UnsafeMutablePointer<GtkTextBuffer>? { gtk_text_view_get_buffer(cast(tv)) }
    static func textViewText(_ tv: Ptr) -> String {
        var s = GtkTextIter(), e = GtkTextIter()
        let b = buffer(tv)
        gtk_text_buffer_get_bounds(b, &s, &e)
        let c = gtk_text_buffer_get_text(b, &s, &e, 0)
        defer { g_free(c) }
        return c.map { String(cString: $0) } ?? ""
    }
    static func setTextViewText(_ tv: Ptr, _ text: String) { gtk_text_buffer_set_text(buffer(tv), text, -1) }

    static func drawingArea(_ draw: @escaping (OpaquePointer, Int32, Int32) -> Void) -> Ptr {
        let a = raw(gtk_drawing_area_new())!
        let t: @convention(c) (UnsafeMutablePointer<GtkDrawingArea>?, OpaquePointer?, Int32, Int32, Ptr?) -> Void = { _, cr, w, h, d in
            guard let cr else { return }
            (unbox(d) as (OpaquePointer, Int32, Int32) -> Void)(cr, w, h)
        }
        let data = Unmanaged.passRetained(Box(draw) as AnyObject).toOpaque()
        gtk_drawing_area_set_draw_func(cast(a), t, data, destroyBox)
        return a
    }

    static func listBox(selection: GtkSelectionMode = GTK_SELECTION_SINGLE) -> Ptr {
        let l = raw(gtk_list_box_new())!
        gtk_list_box_set_selection_mode(cast(l), selection)
        return l
    }
    static func listAppend(_ l: Ptr, _ child: Ptr) { gtk_list_box_append(cast(l), cast(child)) }
    static func listClear(_ l: Ptr) { gtk_list_box_remove_all(cast(l)) }
    static func listRowIndex(_ row: Ptr?) -> Int { row.map { Int(gtk_list_box_row_get_index(cast($0))) } ?? -1 }
    static func listSelect(_ l: Ptr, _ index: Int?) {
        if let i = index, let row = gtk_list_box_get_row_at_index(cast(l), Int32(i)) { gtk_list_box_select_row(cast(l), row) }
        else { gtk_list_box_unselect_all(cast(l)) }
    }
    static func listRow(_ l: Ptr, _ index: Int) -> Ptr? { raw(gtk_list_box_get_row_at_index(cast(l), Int32(index))) }

    static func popover(_ child: Ptr, parent: Ptr? = nil) -> Ptr {
        let p = raw(gtk_popover_new())!
        gtk_popover_set_child(cast(p), cast(child))
        if let parent { gtk_widget_set_parent(cast(p), cast(parent)) }
        return p
    }
    /// A popover attached to `parent` that unparents itself (and is freed) once closed.
    @discardableResult
    static func transientPopover(_ child: Ptr, parent: Ptr, position: GtkPositionType = GTK_POS_BOTTOM, show: Bool = true) -> Ptr {
        let p = popover(child, parent: parent)
        gtk_popover_set_position(cast(p), position)
        Signal.void(p, "closed") { MainLoop.idle { gtk_widget_unparent(cast(p)) } }
        if show { popup(p) }
        return p
    }
    static func popup(_ p: Ptr) { gtk_popover_popup(cast(p)) }
    static func popdown(_ p: Ptr) { gtk_popover_popdown(cast(p)) }
    static func menuButton(_ title: String?, icon: String? = nil, popover: Ptr? = nil, menu: OpaquePointer? = nil) -> Ptr {
        let b = raw(gtk_menu_button_new())!
        if let icon { gtk_menu_button_set_icon_name(cast(b), icon) }
        if let title { gtk_menu_button_set_label(cast(b), title) }
        if let popover { gtk_menu_button_set_popover(cast(b), cast(popover)) }
        if let menu { gtk_menu_button_set_menu_model(cast(b), UnsafeMutablePointer<GMenuModel>(menu)) }
        return b
    }
}

/// Calls `body` with a NULL-terminated C string array.
func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
    var ptrs: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    ptrs.append(nil)
    defer { for p in ptrs { free(p) } }
    return ptrs.withUnsafeBufferPointer { buf in
        buf.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buf.count) { body($0) }
    }
}

/// Escape text for Pango markup.
func esc(_ s: String) -> String {
    var o = ""
    for c in s {
        switch c { case "&": o += "&amp;"; case "<": o += "&lt;"; case ">": o += "&gt;"; case "\"": o += "&quot;"; default: o.append(c) }
    }
    return o
}
