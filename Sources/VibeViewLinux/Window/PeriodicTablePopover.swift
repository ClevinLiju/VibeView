// All 118 elements in the 18-column layout, with the f-block rows below a small gap.
// Linux port of VibeViewApp/Window/PeriodicTablePopover.swift.
import Foundation
import CGtk
import MolCore
import MolBuild

@MainActor
enum PeriodicTablePopover {
    static let cell: Int32 = 34

    @discardableResult
    static func present(editor: EditorModel, anchor: Ptr, position: GtkPositionType = GTK_POS_BOTTOM, initialElement: Int? = nil) -> Ptr {
        let box = Gtk.vbox(8)
        W(box).margin(12)
        let status = Gtk.label("Click an element to sketch with it", css: "vv-caption")
        W(status).hexpand().halign(GTK_ALIGN_END)
        Gtk.append(box, Gtk.hbox(8, [Gtk.label("Element", css: "vv-heading"), status]))

        let grid = Gtk.grid(rowSpacing: 2, columnSpacing: 2)
        gtk_grid_set_row_homogeneous(cast(grid), 0)
        Gtk.append(box, grid)
        let groupHolder = Gtk.vbox(8)
        W(groupHolder).visible(false)
        Gtk.append(box, groupHolder)

        var pop: Ptr!
        var chosen: Int? = initialElement
        var buttons: [Int: Ptr] = [:]
        let defaultStatus = { chosen == nil ? "Click an element to sketch with it" : "Pick the atom or a group below" }

        func showGroups(_ z: Int) {
            Gtk.clear(groupHolder)
            Gtk.append(groupHolder, Gtk.separator())
            Gtk.append(groupHolder, ElementGroupPicker.make(editor: editor, z: z) { Gtk.popdown(pop) })
            W(groupHolder).visible(true)
            for (k, b) in buttons { W(b).css("selected", k == z || editor.payload == .element(k)) }
            Gtk.setLabel(status, defaultStatus())
        }

        for z in 1...118 {
            guard let p = ElementInfo.gridPosition(z) else { continue }
            // Pastel category tiles (as in the Windows and macOS apps): dark symbol, atomic number in the corner.
            let v = Gtk.vbox(0, [Gtk.label("\(z)", xalign: 0.08, css: "z"), Gtk.label(ElementInfo.symbol(z), xalign: 0.5, css: "sym")])
            W(v).valign(GTK_ALIGN_CENTER)
            let b = raw(gtk_button_new())!
            gtk_button_set_child(cast(b), cast(v))
            W(b).css("vv-ptable-cell").css("vv-cat-\(ElementInfo.category(z).rawValue)").css("light-bg")
                .size(cell - 2, cell - 2).tooltip("\(ElementInfo.name(z)) (\(ElementInfo.symbol(z)), Z = \(z))")
                .css("selected", editor.payload == .element(z) || chosen == z)
            Signal.void(b, "clicked") {
                editor.payload = .element(z); editor.tool = .build
                if ElementGroupPicker.hasGroups(z) { chosen = z; showGroups(z) } else { Gtk.popdown(pop) }
            }
            let motion = raw(gtk_event_controller_motion_new())!
            Signal.xy(motion, "enter") { _, _ in Gtk.setLabel(status, "\(ElementInfo.name(z)) · Z \(z)") }
            Signal.void(motion, "leave") { Gtk.setLabel(status, defaultStatus()) }
            W(b).addController(motion)
            // Main body rows 0…6, then a thin gap row (7), then lanthanides (8) and actinides (9).
            Gtk.attach(grid, b, Int32(p.col), Int32(p.row))
            buttons[z] = b
        }
        let gap = Gtk.label("")
        W(gap).size(-1, 8)
        Gtk.attach(grid, gap, 0, 7)
        for (row, text) in [(8, "57–70"), (9, "89–102")] {
            let l = Gtk.label(text, xalign: 1, css: "vv-caption")
            Gtk.attach(grid, l, 0, Int32(row), 2)
        }
        if let z = chosen, ElementGroupPicker.hasGroups(z) { showGroups(z) }
        pop = Gtk.transientPopover(box, parent: anchor, position: position)
        return pop
    }
}
