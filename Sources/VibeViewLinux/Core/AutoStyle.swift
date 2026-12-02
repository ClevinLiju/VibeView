import Foundation
import MolCore
import MolRender
import MolAnalysis

/// Style: Auto (0.5.2, VibeViewApp/Interaction/ViewActions.swift): cartoon for proteins, the default style for
/// everything else, until the user picks a style. View ▸ Style ▸ Auto (win.style-auto) turns it back on.
extension EditorModel {
    func setAutoStyle() {
        styleIsAuto = true
        applyAutoStyle()
    }

    /// The style Auto picks for the current structure.
    var autoStyle: RenderStyle {
        if molecule.atoms.count >= 60, ProteinAnalysis.looksLikeProtein(molecule) { return .cartoon }
        let d = EditorModel.defaultRenderOptions().style
        return d == .cartoon ? .ballAndStick : d
    }

    func applyAutoStyle() {
        guard styleIsAuto else { return }
        let want = autoStyle
        if renderOptions.style != want { renderOptions.style = want }
    }
}
