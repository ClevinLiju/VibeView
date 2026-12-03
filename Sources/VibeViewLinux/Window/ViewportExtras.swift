// 0.5.2 widgets over the 3-D view: the focused-residue pill (bottom left) and the XYZ axis gizmo (bottom right).
// Linux port of the focus label and AxisGizmoView overlays in VibeViewApp/Bridges/ViewportBridge.swift.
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
    private let gizmo: Ptr
    private var shownOrientation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    static let gizmoSize: Int32 = 58

    init(editor: EditorModel) {
        self.editor = editor
        let renderer = editor.viewport.renderer

        focusText = Gtk.label("")
        let close = Gtk.button("", icon: "window-close-symbolic", flat: true) { [weak editor] in
            guard let editor else { return }
            editor.viewport.clearFocus()
            editor.fitView()
        }
        W(close).tooltip("Leave focus (or click empty space)")
        focusPill = Gtk.hbox(6, [Gtk.image("find-location-symbolic", pixelSize: 14), focusText, close])
        W(focusPill).css("vv-pill").halign(GTK_ALIGN_START).valign(GTK_ALIGN_END).margin(12).visible(false)

        gizmo = Gtk.drawingArea { cr, w, h in
            ViewportExtras.drawGizmo(cr, width: Double(w), height: Double(h), orientation: renderer.camera.orientation)
        }
        W(gizmo).size(Self.gizmoSize, Self.gizmoSize).halign(GTK_ALIGN_END).valign(GTK_ALIGN_END).margin(10)
        gtk_widget_set_can_target(cast(gizmo), 0)
        widgets = [focusPill, gizmo]

        // Redraw the gizmo whenever the view redraws with a turned camera.
        let previous = renderer.onNeedsDisplay
        renderer.onNeedsDisplay = { [weak self] in
            previous?()
            self?.cameraMaybeTurned()
        }
        editor.observe([.focus]) { [weak self] _ in self?.refresh() }
        editor.observe([.molecule, .renderOptions]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func refresh() {
        guard let e = editor else { return }
        if let f = e.focusLabel { Gtk.setLabel(focusText, f) }
        W(focusPill).visible(e.focusLabel != nil)
        W(gizmo).visible(!e.molecule.atoms.isEmpty)
        // Keep clear of the scale bar drawn in the bottom-right corner.
        gtk_widget_set_margin_bottom(cast(gizmo), e.renderOptions.showScaleBar ? 34 : 10)
    }

    private func cameraMaybeTurned() {
        guard let q = editor?.viewport.renderer.camera.orientation else { return }
        if simd_length(q.vector - shownOrientation.vector) > 1e-4 {
            shownOrientation = q
            gtk_widget_queue_draw(cast(gizmo))
        }
    }

    /// Screen directions of the world X, Y and Z axes (x right, y up) and their depth (positive = toward the viewer).
    static func gizmoAxes(_ q: simd_quatd) -> [(dir: SIMD2<Double>, depth: Double)] {
        let inv = q.inverse
        return [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)].map { w in
            let v = inv.act(w)
            return (SIMD2(v.x, v.y), v.z)
        }
    }

    /// Small XYZ triad (X red, Y green, Z blue), drawn back to front; axes pointing away are faded.
    static func drawGizmo(_ cr: OpaquePointer, width: Double, height: Double, orientation q: simd_quatd) {
        let c = (x: width / 2, y: height / 2)
        let L = min(width, height) / 2 - 9
        let colors = [RGBA(0.93, 0.30, 0.30), RGBA(0.36, 0.78, 0.40), RGBA(0.35, 0.55, 0.98)]
        let names = ["X", "Y", "Z"]
        let axes = gizmoAxes(q)
        cairo_select_font_face(cr, "Sans", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD)
        cairo_set_font_size(cr, 10)
        for k in [0, 1, 2].sorted(by: { axes[$0].depth < axes[$1].depth }) {
            let d = axes[k].dir
            let faded = axes[k].depth < -0.2
            let col = colors[k]
            cairo_set_source_rgba(cr, col.r, col.g, col.b, faded ? 0.45 : 1)
            cairo_set_line_width(cr, 2)
            cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
            cairo_move_to(cr, c.x, c.y)
            cairo_line_to(cr, c.x + d.x * L, c.y - d.y * L)
            cairo_stroke(cr)
            var ext = cairo_text_extents_t()
            cairo_text_extents(cr, names[k], &ext)
            let lx = c.x + d.x * (L + 7), ly = c.y - d.y * (L + 7)
            cairo_set_source_rgba(cr, col.r, col.g, col.b, faded ? 0.5 : 1)
            cairo_move_to(cr, lx - ext.width / 2 - ext.x_bearing, ly + ext.height / 2)
            cairo_show_text(cr, names[k])
        }
    }
}
