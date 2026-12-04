import Foundation
import MolCore

/// Periodic structures (crystal CIF, VASP POSCAR, extended XYZ): supercells, wrapping and the drawn cell.
extension EditorModel {
    var hasCell: Bool { molecule.cell != nil }

    /// Repeats the cell `na × nb × nc` times (one undo step) and refits the view.
    func makeSupercell(_ na: Int, _ nb: Int, _ nc: Int) {
        guard hasCell, na >= 1, nb >= 1, nc >= 1, na * nb * nc > 1 else { return }
        var m = molecule.supercell(na, nb, nc)
        m.bonds = []
        m = IOBridge.prepared(m)
        frameIndex = nil
        replaceMolecule(m, actionName: "Supercell \(na)×\(nb)×\(nc)")
        fitView()
        statusMessage = "Supercell \(na)×\(nb)×\(nc): \(m.atoms.count) atoms"
    }

    /// Moves atoms that stick out of the cell back inside it (bonds are perceived again).
    func wrapIntoCell() {
        guard hasCell else { return }
        var m = molecule.wrappedIntoCell()
        m.bonds = []
        m = IOBridge.prepared(m)
        replaceMolecule(m, actionName: "Wrap into Cell")
    }

    func toggleUnitCell() { renderOptions.showUnitCell.toggle() }
}
