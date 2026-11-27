// Bottom status bar: tool, formula, counts, mass, charge, companions, selection, busy / status message.
// Linux port of VibeViewApp/Window/StatusBar.swift.
import Foundation
import CGtk
import MolCore

@MainActor
final class StatusBar {
    let root: Ptr
    private weak var editor: EditorModel?
    private let toolIcon: Ptr, tool: Ptr, formula: Ptr, counts: Ptr, mass: Ptr, charge: Ptr, companions: Ptr, selection: Ptr
    private let spinner: Ptr, message: Ptr

    init(editor: EditorModel) {
        self.editor = editor
        toolIcon = Gtk.image(editor.tool.icon, pixelSize: 14)
        tool = Gtk.label("")
        formula = Gtk.label("")
        W(formula).css("monospace")
        counts = Gtk.label(""); mass = Gtk.label(""); charge = Gtk.label("")
        companions = Gtk.label("")
        Gtk.ellipsize(companions)
        gtk_label_set_max_width_chars(cast(companions), 40)
        selection = Gtk.label("", css: "accent")
        spinner = Gtk.spinner()
        message = Gtk.label("", xalign: 1)
        Gtk.ellipsize(message)
        W(message).hexpand()
        let left = Gtk.hbox(4, [toolIcon, tool])
        root = Gtk.hbox(14, [left, formula, counts, mass, charge, companions, selection, spinner, message])
        W(root).css("vv-statusbar")
        editor.observe([.molecule, .frame, .result, .tool, .selection, .status, .busy, .companions]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        guard let e = editor else { return }
        let m = e.displayedMolecule
        gtk_image_set_from_icon_name(cast(toolIcon), e.tool.icon)
        Gtk.setLabel(tool, e.tool.title)
        let has = !m.atoms.isEmpty
        for w in [formula, counts, mass, charge] { W(w).visible(has) }
        if has {
            Gtk.setLabel(formula, hillFormula(m))
            Gtk.setLabel(counts, "\(m.atoms.count) atoms · \(m.bonds.count) bonds")
            Gtk.setLabel(mass, String(format: "%.2f g/mol", m.molecularWeight))
            Gtk.setLabel(charge, "charge \(m.charge) · mult. \(m.multiplicity)")
        }
        if let c = e.companionSummary {
            Gtk.setLabel(companions, "⧉ " + c)
            W(companions).visible(true)
                .tooltip(e.companions.map { "\($0.fileName): \($0.used ? "used" : "not used") — \($0.note)" }.joined(separator: "\n"))
        } else { W(companions).visible(false) }
        W(selection).visible(!e.selection.isEmpty)
        Gtk.setLabel(selection, "\(e.selection.count) selected")
        if let busy = e.busyMessage {
            W(spinner).visible(true); Gtk.spin(spinner, true)
            Gtk.setLabel(message, busy)
        } else {
            W(spinner).visible(false); Gtk.spin(spinner, false)
            Gtk.setLabel(message, e.statusMessage)
        }
        W(message).tooltip(e.busyMessage ?? (e.statusMessage.isEmpty ? nil : e.statusMessage))
    }
}
