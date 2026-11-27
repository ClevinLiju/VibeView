import Foundation
import CGtk
import CGtkShim

// GTK counterparts of VibeViewApp/Calc/CalcFields.swift (ChoiceField, GroupedChoiceField, OptionalCountField)
// plus small form-layout helpers shared by the calculation sheets.

/// Two-column form: bold section titles, label | control rows.
@MainActor
final class FormGrid {
    let widget: Ptr
    private var row: Int32 = 0

    init() {
        widget = Gtk.grid(rowSpacing: 8, columnSpacing: 12)
        W(widget).hexpand()
    }

    func section(_ title: String) {
        let l = Gtk.markup("<b>\(esc(title))</b>")
        W(l).margins(top: row == 0 ? 0 : 12, bottom: 0, start: 0, end: 0)
        Gtk.attach(widget, l, 0, row, 2, 1)
        row += 1
    }

    /// A labelled control. `label` nil spans the full width.
    func add(_ label: String?, _ control: Ptr, tooltip: String? = nil) {
        if let label {
            let l = Gtk.label(label, css: "dim-label")
            W(l).valign(GTK_ALIGN_CENTER).margins(top: 0, bottom: 0, start: 12, end: 0)
            gtk_label_set_xalign(cast(l), 0)
            Gtk.attach(widget, l, 0, row, 1, 1)
            W(control).hexpand()
            Gtk.attach(widget, control, 1, row, 1, 1)
            if let tooltip { W(l).tooltip(tooltip); W(control).tooltip(tooltip) }
        } else {
            W(control).margins(top: 0, bottom: 0, start: 12, end: 0)
            Gtk.attach(widget, control, 0, row, 2, 1)
            if let tooltip { W(control).tooltip(tooltip) }
        }
        row += 1
    }

    /// Read-only value in the control column.
    func info(_ label: String, _ text: String) {
        add(label, Gtk.label(text, css: "dim-label"))
    }
}

/// A preset picker with section headers and a trailing "Custom…" entry that reveals a text field.
/// (GroupedChoiceField / ChoiceField on macOS.)
@MainActor
final class GroupedPicker {
    struct Option: Hashable { var value: String; var label: String }
    let widget: Ptr
    private let button: Ptr
    private let buttonLabel: Ptr
    private let entry: Ptr
    private let groups: [(title: String, options: [Option])]
    private var forceCustom = false
    private(set) var value: String
    private let title: String
    var onChange: ((String) -> Void)?
    private var entryHandler: UInt = 0

    init(title: String, groups: [(title: String, options: [Option])], value: String, onChange: ((String) -> Void)? = nil) {
        self.title = title
        self.groups = groups
        self.value = value
        self.onChange = onChange
        buttonLabel = Gtk.label("")
        Gtk.ellipsize(buttonLabel)
        W(buttonLabel).hexpand()
        let content = Gtk.hbox(6, [buttonLabel, Gtk.image("pan-down-symbolic")])
        button = raw(gtk_menu_button_new())!
        gtk_menu_button_set_child(cast(button), cast(content))
        W(button).hexpand()
        entry = Gtk.entry(placeholder: "\(title) keyword")
        W(entry).css("monospace")
        widget = Gtk.vbox(4, [button, entry])
        W(widget).hexpand()
        entryHandler = Signal.void(entry, "changed") { [weak self] in
            guard let self else { return }
            let t = Gtk.text(self.entry)
            guard t != self.value else { return }
            self.value = t
            self.onChange?(t)
            Gtk.setLabel(self.buttonLabel, "Custom\u{2026}")
        }
        buildPopover()
        sync()
    }

    convenience init(title: String, options: [String], value: String, onChange: ((String) -> Void)? = nil) {
        self.init(title: title, groups: [("", options.map { Option(value: $0, label: $0) })], value: value, onChange: onChange)
    }

    private var allValues: [String] { groups.flatMap(\.options).map(\.value) }
    private var isCustom: Bool { forceCustom || !allValues.contains(value) }

    private func display(_ o: Option) -> String { o.label == o.value ? o.label : "\(o.label)  (\(o.value))" }

    private func sync() {
        if isCustom {
            Gtk.setLabel(buttonLabel, "Custom\u{2026}")
        } else if let o = groups.flatMap(\.options).first(where: { $0.value == value }) {
            Gtk.setLabel(buttonLabel, display(o))
        }
        W(entry).visible(isCustom)
        if Gtk.text(entry) != value {
            Signal.block(entry, entryHandler); Gtk.setText(entry, value); Signal.unblock(entry, entryHandler)
        }
    }

    private func buildPopover() {
        let list = Gtk.listBox()
        var rowValues: [String?] = []   // nil = header, "\0custom" = custom
        for g in groups {
            if !g.title.isEmpty {
                let h = Gtk.markup("<small><b>\(esc(g.title))</b></small>")
                W(h).margins(top: 6, bottom: 2, start: 6, end: 6).css("dim-label")
                Gtk.listAppend(list, h)
                if let r = Gtk.listRow(list, rowValues.count) {
                    gtk_list_box_row_set_activatable(cast(r), 0); gtk_list_box_row_set_selectable(cast(r), 0)
                }
                rowValues.append(nil)
            }
            for o in g.options {
                let l = Gtk.label(display(o))
                W(l).margins(top: 3, bottom: 3, start: g.title.isEmpty ? 6 : 14, end: 6)
                Gtk.listAppend(list, l)
                rowValues.append(o.value)
            }
        }
        Gtk.listAppend(list, Gtk.separator())
        if let r = Gtk.listRow(list, rowValues.count) { gtk_list_box_row_set_activatable(cast(r), 0); gtk_list_box_row_set_selectable(cast(r), 0) }
        rowValues.append(nil)
        let custom = Gtk.label("Custom\u{2026}")
        W(custom).margins(top: 3, bottom: 3, start: 6, end: 6)
        Gtk.listAppend(list, custom)
        rowValues.append("\u{0}custom")

        let search = Gtk.searchEntry(placeholder: "Filter") { q in
            let ql = q.lowercased()
            for (i, v) in rowValues.enumerated() {
                guard let r = Gtk.listRow(list, i) else { continue }
                if ql.isEmpty { W(r).visible(true); continue }
                guard let v, v != "\u{0}custom" else { W(r).visible(false); continue }
                let label = (self.groups.flatMap(\.options).first { $0.value == v }).map { self.display($0) } ?? v
                W(r).visible(label.lowercased().contains(ql))
            }
        }
        let scroll = Gtk.scrolled(list, hpolicy: GTK_POLICY_NEVER)
        gtk_scrolled_window_set_propagate_natural_height(cast(scroll), 1)
        gtk_scrolled_window_set_max_content_height(cast(scroll), 420)
        gtk_scrolled_window_set_min_content_width(cast(scroll), 280)
        let box = Gtk.vbox(4, [search, scroll])
        let pop = Gtk.popover(box)
        gtk_menu_button_set_popover(cast(button), cast(pop))
        Signal.pointer(list, "row-activated") { [weak self] row in
            guard let self else { return }
            let i = Gtk.listRowIndex(row)
            guard rowValues.indices.contains(i), let v = rowValues[i] else { return }
            Gtk.popdown(pop)
            if v == "\u{0}custom" {
                self.forceCustom = true
                self.sync()
                W(self.entry).grabFocus()
            } else {
                self.forceCustom = false
                let changed = v != self.value
                self.value = v
                self.sync()
                if changed { self.onChange?(v) }
            }
        }
        Signal.void(pop, "show") { Gtk.setText(search, ""); W(search).grabFocus() }
    }

    /// Groups in first-appearance order.
    static func grouped<T>(_ items: [T], group: (T) -> String, option: (T) -> Option?) -> [(title: String, options: [Option])] {
        var out: [(title: String, options: [Option])] = []
        for it in items {
            guard let o = option(it) else { continue }
            let g = group(it)
            if let k = out.firstIndex(where: { $0.title == g }) { out[k].options.append(o) } else { out.append((g, [o])) }
        }
        return out
    }
}

@MainActor enum CalcUI {
    private static var cssInstalled = false
    /// Styles used by the calculation sheets and job windows (installed once per display).
    static func installCSS() {
        guard !cssInstalled else { return }
        cssInstalled = true
        vv_load_css("""
        frame.vv-edited-frame { border: 1px solid alpha(#e66100, 0.75); }
        .vv-thumb { background-color: white; border-radius: 6px; }
        """)
    }

    /// Optional positive integer entry: blank means "use the program default" (OptionalCountField).
    static func optionalCount(_ value: Int?, prompt: String = "default", _ changed: @escaping (Int?) -> Void) -> Ptr {
        let e = Gtk.entry(value.map(String.init) ?? "", placeholder: prompt)
        gtk_entry_set_alignment(cast(e), 1)
        gtk_entry_set_input_purpose(cast(e), GTK_INPUT_PURPOSE_DIGITS)
        Gtk.onChanged(e) { t in
            let digits = t.filter(\.isNumber)
            if let n = Int(digits), n > 0 { changed(min(n, 100_000)) } else { changed(nil) }
        }
        return e
    }

    /// Integer spin button.
    static func intSpin(_ value: Int, _ lo: Int, _ hi: Int, step: Int = 1, _ changed: @escaping (Int) -> Void) -> Ptr {
        let s = Gtk.spin(Double(value), Double(lo), Double(hi), step: Double(step)) { changed(Int($0.rounded())) }
        W(s).hexpand(false).halign(GTK_ALIGN_START)
        return s
    }

    /// Dropdown over `items` titles; reports the chosen index.
    static func picker<T: Equatable>(_ items: [T], title: (T) -> String, selected: T, _ changed: @escaping (T) -> Void) -> Ptr {
        let d = Gtk.dropdown(items.map(title), selected: items.firstIndex(of: selected) ?? 0) { i in
            if items.indices.contains(i) { changed(items[i]) }
        }
        W(d).halign(GTK_ALIGN_START)
        return d
    }

    /// A coloured, wrapping notice line ("⚠ text").
    static func notice(_ text: String, color: String, symbol: String = "\u{26A0}") -> Ptr {
        let l = Gtk.markup("<span foreground='\(color)'>\(symbol) \(esc(text))</span>", wrap: true)
        return l
    }

    /// Link-style flat button.
    static func link(_ title: String, _ action: @escaping () -> Void) -> Ptr {
        let b = Gtk.button(title, flat: true, action)
        W(b).halign(GTK_ALIGN_START)
        return b
    }
}
