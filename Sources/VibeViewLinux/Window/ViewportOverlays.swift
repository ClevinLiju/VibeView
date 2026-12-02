// Widgets floating over the 3-D view: calculation info card, frame indicator, Gauge / Link panels, empty-canvas hint.
// Linux port of the overlays in VibeViewApp/Bridges/ViewportBridge.swift (MoleculeViewport),
// Results/CalculationInfoView.swift (CalculationInfoCard) and Interaction/MeasurePanel.swift.
import Foundation
import CGtk
import MolCore
import MolBuild
import MolRender

@MainActor
final class ViewportOverlays {
    private(set) var widgets: [Ptr] = []
    private weak var editor: EditorModel?
    private weak var window: MainWindow?

    // Top-left: calculation card + frame pill
    private let topLeft: Ptr
    private let card: Ptr
    private let cardHeadline: Ptr
    private let cardCompanions: Ptr
    private let cardRows: Ptr
    private let cardExpand: Ptr
    private let framePill: Ptr
    private let frameLabel: Ptr
    // Top-right: measure / link panels
    private let topRight: Ptr
    private let measure: MeasurePanel
    private let link: LinkPanel
    private let modify: ModifyPanel
    // Center: empty hint
    private let hint: Ptr

    static let visibleKey = "viewport.calcInfo.visible"
    static let expandedKey = "viewport.calcInfo.expanded"
    private var cardVisible: Bool {
        get { UserDefaults.standard.object(forKey: Self.visibleKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.visibleKey) }
    }
    private var cardExpanded: Bool {
        get { UserDefaults.standard.bool(forKey: Self.expandedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.expandedKey) }
    }

    init(editor: EditorModel, window: MainWindow) {
        self.editor = editor
        self.window = window

        // Calculation info card
        cardHeadline = Gtk.label("")
        gtk_label_set_ellipsize(cast(cardHeadline), PANGO_ELLIPSIZE_MIDDLE)
        gtk_label_set_max_width_chars(cast(cardHeadline), 60)
        W(cardHeadline).hexpand()
        cardExpand = Gtk.button("", icon: "pan-down-symbolic", flat: true) { }
        let close = Gtk.button("", icon: "window-close-symbolic", flat: true) { }
        W(close).tooltip("Hide (View ▸ Calculation Info to show again)")
        let head = Gtk.hbox(6, [Gtk.image("applications-science-symbolic", pixelSize: 16), cardHeadline, cardExpand, close])
        cardCompanions = Gtk.label("", wrap: true, css: "vv-caption")
        cardRows = Gtk.grid(rowSpacing: 3, columnSpacing: 10)
        card = Gtk.vbox(6, [head, cardCompanions, cardRows])
        W(card).css("vv-card").halign(GTK_ALIGN_START)
        gtk_widget_set_size_request(cast(card), -1, -1)

        frameLabel = Gtk.label("")
        framePill = Gtk.hbox(6, [Gtk.image("video-x-generic-symbolic", pixelSize: 14), frameLabel])
        W(framePill).css("vv-pill").halign(GTK_ALIGN_START)

        topLeft = Gtk.vbox(8, [card, framePill])
        W(topLeft).halign(GTK_ALIGN_START).valign(GTK_ALIGN_START).margin(10)

        measure = MeasurePanel(editor: editor)
        link = LinkPanel(editor: editor)
        modify = ModifyPanel(editor: editor)
        topRight = Gtk.vbox(0, [modify.root, measure.root, link.root])
        W(topRight).halign(GTK_ALIGN_END).valign(GTK_ALIGN_START).margin(10)

        // Empty canvas hint
        let icon = Gtk.image("applications-science-symbolic", pixelSize: 44)
        W(icon).css("dim-label")
        let title = Gtk.markup("<span size='large' weight='500'>Start a structure</span>", xalign: 0.5)
        let body = Gtk.label("Pick the Sketch tool (Ctrl+4) and click to place atoms, press Ctrl+K to search fragments,\nor drop a structure file here.",
                             xalign: 0.5, css: "vv-caption")
        gtk_label_set_justify(cast(body), GTK_JUSTIFY_CENTER)
        let carbon = Gtk.button("Sketch Carbon") { [weak editor] in editor?.payload = .element(6); editor?.tool = .build }
        let benzene = Gtk.button("Benzene Ring") { [weak editor] in editor?.payload = .fragment("benzene"); editor?.tool = .build }
        let buttons = Gtk.hbox(8, [carbon, benzene])
        W(buttons).halign(GTK_ALIGN_CENTER)
        hint = Gtk.vbox(10, [icon, title, body, buttons])
        W(hint).css("vv-hint").halign(GTK_ALIGN_CENTER).valign(GTK_ALIGN_CENTER)

        widgets = [topLeft, topRight, hint]

        Signal.void(cardExpand, "clicked") { [weak self] in
            guard let self else { return }
            self.cardExpanded.toggle(); self.refresh()
        }
        Signal.void(close, "clicked") { [weak self] in
            guard let self else { return }
            self.cardVisible = false; self.refresh(); self.window?.actions.refresh()
        }
        editor.observe([.molecule, .result, .frame, .companions]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    func refresh() {
        guard let e = editor else { return }
        // Card
        var showCard = false
        if let r = e.result, cardVisible {
            let model = CalculationInfoRows(result: r)
            if let h = model.headline {
                showCard = true
                Gtk.setLabel(cardHeadline, h)
                W(cardHeadline).tooltip(h)
                if let c = e.companionSummary { Gtk.setLabel(cardCompanions, "⧉ " + c) }
                W(cardCompanions).visible(e.companionSummary != nil)
                let expanded = cardExpanded
                gtk_button_set_icon_name(cast(cardExpand), expanded ? "pan-up-symbolic" : "pan-down-symbolic")
                W(cardExpand).tooltip(expanded ? "Hide calculation details" : "Show calculation details")
                while let c = gtk_widget_get_first_child(cast(cardRows)) { gtk_grid_remove(cast(cardRows), c) }
                if expanded {
                    for (i, row) in model.rows.enumerated() {
                        let k = Gtk.label(row.0, xalign: 1, css: "vv-caption")
                        let v = Gtk.label(row.1, wrap: true, selectable: true)
                        W(v).css("caption")
                        gtk_label_set_max_width_chars(cast(v), 44)
                        Gtk.attach(cardRows, k, 0, Int32(i)); Gtk.attach(cardRows, v, 1, Int32(i))
                    }
                }
                W(cardRows).visible(expanded && !model.rows.isEmpty)
            }
        }
        W(card).visible(showCard)
        // Frame pill
        if let f = e.frameIndex, let n = e.result?.steps.count, n > 1 {
            Gtk.setLabel(frameLabel, "Frame \(f + 1) of \(n)")
            W(framePill).visible(true)
        } else { W(framePill).visible(false) }
        W(hint).visible(e.molecule.atoms.isEmpty && e.result == nil)
    }
}

/// A row of linked toggle buttons acting as a segmented control.
@MainActor
final class Segmented {
    let root: Ptr
    private var buttons: [Ptr] = []
    private var updating = false
    init(_ titles: [String], selected: Int, _ changed: @escaping (Int) -> Void) {
        root = Gtk.hbox(0)
        W(root).css("linked")
        var group: Ptr?
        for (i, t) in titles.enumerated() {
            let b = Gtk.toggle(t, active: i == selected) { [weak self] on in
                guard let self, on, !self.updating else { return }
                changed(i)
            }
            W(b).hexpand()
            if let g = group { gtk_toggle_button_set_group(cast(b), cast(g)) } else { group = b }
            buttons.append(b)
            Gtk.append(root, b)
        }
    }
    func select(_ i: Int) {
        updating = true
        for (k, b) in buttons.enumerated() where Gtk.isToggled(b) != (k == i) { Gtk.setToggle(b, k == i) }
        updating = false
    }
}

// MARK: - Gauge panel

/// Choose distance / angle / dihedral, click 2–4 atoms, and the result is kept as a monitor. Every monitor's value
/// can be typed in; the edit moves the smaller of the two sides.
@MainActor
final class MeasurePanel {
    let root: Ptr
    private weak var editor: EditorModel?
    private let mode: Segmented
    private let clear: Ptr
    private let prompt: Ptr
    private let list: Ptr
    private let divider: Ptr
    private var rowsFor: [Monitor] = []
    private var valueFields: [(Monitor, Ptr)] = []

    init(editor: EditorModel) {
        self.editor = editor
        clear = Gtk.button("Clear All") { [weak editor] in editor?.monitors = []; editor?.measurePicks = [] }
        W(clear).css("flat")
        let title = Gtk.hbox(6, [Gtk.image("view-continuous-symbolic"), Gtk.label("Gauge", css: "vv-heading")])
        W(title).hexpand()
        let head = Gtk.hbox(6, [title, clear])
        mode = Segmented(MeasureMode.allCases.map(\.title), selected: MeasureMode.allCases.firstIndex(of: editor.measureMode) ?? 0) { [weak editor] i in
            editor?.measureMode = MeasureMode.allCases[i]
            editor?.measurePicks = []
        }
        prompt = Gtk.label("", css: "vv-caption")
        divider = Gtk.separator()
        list = Gtk.vbox(4)
        root = Gtk.vbox(8, [head, mode.root, prompt, divider, list])
        W(root).css("vv-card").size(290, -1)
        editor.observe([.tool, .measure, .monitors, .molecule, .frame, .modify]) { [weak self] c in self?.refresh(c) }
        refresh(.monitors)
    }

    private func refresh(_ change: EditorChange) {
        guard let e = editor else { return }
        let show = e.modify == nil && (e.tool == .measure || !e.monitors.isEmpty)
        W(root).visible(show)
        guard show else { return }
        mode.select(MeasureMode.allCases.firstIndex(of: e.measureMode) ?? 0)
        W(clear).sensitive(!(e.monitors.isEmpty && e.measurePicks.isEmpty))
        if e.tool == .measure {
            let need = e.measureMode.atomCount
            let have = e.measurePicks.count % (need + 1)
            Gtk.setLabel(prompt, have == 0 || have == need ? "Click \(need) atoms." : "\(have) of \(need) atoms picked…")
            W(prompt).visible(true)
        } else { W(prompt).visible(false) }
        W(divider).visible(!e.monitors.isEmpty)
        if rowsFor != e.monitors || !valueFields.contains(where: { hasFocusWithin($0.1) }) {
            rebuild(e)
        }
    }

    private func label(_ e: EditorModel, _ mon: Monitor) -> String {
        mon.atoms.filter { e.molecule.atoms.indices.contains($0) }
            .map { "\(ElementInfo.symbol(e.molecule.atoms[$0].atomicNumber))\($0 + 1)" }.joined(separator: "–")
    }

    private func value(_ e: EditorModel, _ mon: Monitor) -> (Double, String)? {
        let m = e.displayedMolecule
        guard mon.atoms.allSatisfy({ m.atoms.indices.contains($0) }) else { return nil }
        switch mon {
        case .distance(let a, let b): return (GeometryEdit.distance(m, a, b), "Å")
        case .angle(let a, let b, let c): return (GeometryEdit.angle(m, a, b, c), "°")
        case .dihedral(let a, let b, let c, let d): return (GeometryEdit.dihedral(m, a, b, c, d), "°")
        }
    }

    private func rebuild(_ e: EditorModel) {
        Gtk.clear(list)
        valueFields = []
        rowsFor = e.monitors
        for (idx, mon) in e.monitors.enumerated() {
            guard let (v, unit) = value(e, mon) else { continue }
            let name = Gtk.label(label(e, mon))
            W(name).css("monospace").hexpand()
            Gtk.ellipsize(name)
            let text = String(format: unit == "Å" ? "%.3f" : "%.1f", v)
            let field = Gtk.entry(text)
            gtk_editable_set_width_chars(cast(field), 7)
            gtk_entry_set_alignment(cast(field), 1)
            W(field).tooltip("Type a new value and press Return; the smaller side of the structure moves.")
            Signal.void(field, "activate") { [weak e] in
                guard let e else { return }
                let s = Gtk.text(field).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                if let nv = Double(s) { e.setMonitor(mon, to: nv) }
                MainLoop.idle { [weak self] in if let self, let e = self.editor { self.rebuild(e) } }
            }
            let unitL = Gtk.label(unit)
            W(unitL).size(14, -1)
            let remove = Gtk.button("", icon: "window-close-symbolic", flat: true) { [weak e] in
                guard let e, e.monitors.indices.contains(idx) else { return }
                e.monitors.remove(at: idx)
            }
            W(remove).tooltip("Remove this monitor").css("circular")
            Gtk.append(list, Gtk.hbox(6, [name, field, unitL, remove]))
            valueFields.append((mon, field))
        }
    }
}

extension EditorModel {
    /// Change a measured value, moving the smaller side (MolBuild `GeometryEdit.set*MovingSmaller`).
    func setMonitor(_ mon: Monitor, to v: Double) {
        guard mon.atoms.allSatisfy({ molecule.atoms.indices.contains($0) }) else { return }
        switch mon {
        case .distance(let a, let b):
            guard v > 0.3 else { statusMessage = "Distance must be above 0.3 Å"; return }
            apply("Set Distance") { GeometryEdit.setDistanceMovingSmaller(&$0, a, b, to: v) }
        case .angle(let a, let b, let c):
            guard v > 0, v < 180 else { statusMessage = "Angle must be between 0° and 180°"; return }
            apply("Set Angle") { GeometryEdit.setAngleMovingSmaller(&$0, a, b, c, to: v) }
        case .dihedral(let a, let b, let c, let d):
            apply("Set Dihedral") { GeometryEdit.setDihedralMovingSmaller(&$0, a, b, c, d, to: v) }
        }
    }
}

// MARK: - Link panel

/// Link tool panel: bond order for new bonds and a reminder of the gestures.
@MainActor
final class LinkPanel {
    let root: Ptr
    private weak var editor: EditorModel?
    private let order: Segmented
    private let text: Ptr
    private static let orders: [BondOrder] = [.single, .double, .triple]

    init(editor: EditorModel) {
        self.editor = editor
        let title = Gtk.hbox(6, [Gtk.image("insert-link-symbolic"), Gtk.label("Link", css: "vv-heading")])
        order = Segmented(["Single", "Double", "Triple"], selected: Self.orders.firstIndex(of: editor.bondOrder) ?? 0) { [weak editor] i in
            editor?.bondOrder = Self.orders[i]
        }
        text = Gtk.label("", wrap: true, css: "vv-caption")
        gtk_label_set_max_width_chars(cast(text), 34)
        root = Gtk.vbox(8, [title, order.root, text])
        W(root).css("vv-card").size(260, -1)
        editor.observe([.tool, .bondPick, .monitors, .modify]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        guard let e = editor else { return }
        let show = e.modify == nil && e.tool == .bond && !(e.tool == .measure || !e.monitors.isEmpty)
        W(root).visible(show)
        guard show else { return }
        order.select(Self.orders.firstIndex(of: e.bondOrder) ?? 0)
        Gtk.setLabel(text, e.bondPick.map { "Atom \($0 + 1) picked: click the second atom." }
                     ?? "Click two atoms to bond them, even across fragments. Click a bond to set its order; Alt-click a bond to delete it.")
    }
}
