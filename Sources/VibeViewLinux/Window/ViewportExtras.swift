// Widget over the 3-D view: the focused-residue pill (bottom left), as in VibeViewApp/Bridges/ViewportBridge.swift.
// (The 0.5.2 corner XYZ gizmo was removed in 0.5.4; the renderer's own axes are on by default instead.)
import Foundation
import CGtk
import CCairo
import MolCore
import MolRender
import simd

@MainActor
final class ViewportExtras {
    private(set) var widgets: [Ptr] = []
    private weak var editor: EditorModel?
    private let focusPill: Ptr
    private let focusText: Ptr

    init(editor: EditorModel) {
        self.editor = editor

        focusText = Gtk.label("")
        let close = Gtk.button("", icon: "window-close-symbolic", flat: true) { [weak editor] in
            guard let editor else { return }
            editor.viewport.clearFocus()
            editor.fitView()
        }
        W(close).tooltip("Leave focus (or click empty space)")
        focusPill = Gtk.hbox(6, [Gtk.image("find-location-symbolic", pixelSize: 14), focusText, close])
        W(focusPill).css("vv-pill").halign(GTK_ALIGN_START).valign(GTK_ALIGN_END).margin(12).visible(false)

        widgets = [focusPill]

        editor.observe([.focus]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        guard let e = editor else { return }
        if let f = e.focusLabel { Gtk.setLabel(focusText, f) }
        W(focusPill).visible(e.focusLabel != nil)
    }
}
