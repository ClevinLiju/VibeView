import Foundation
import MolCore

// `cell [show|hide|wrap]` and `supercell <n> | <na> <nb> <nc>` (macOS 412ed36 FeatureCommands.swift): periodic
// structures read from a crystal CIF, a VASP POSCAR/CONTCAR or an extended XYZ (Molecule.cell, UnitCell.swift).
// Contexts that draw the cell adopt `UnitCellCommandHost`; without it `cell show|hide` is refused.

public protocol UnitCellCommandHost: AnyObject {
    /// `cell show|hide`: draw the unit cell box or not.
    func setUnitCellVisible(_ visible: Bool)
}

public enum CrystalEdits {
    /// The structure repeated `na × nb × nc` times, with bonds perceived again (no bond orders: crystals).
    public static func supercell(_ m: Molecule, _ na: Int, _ nb: Int, _ nc: Int) -> Molecule {
        rebonded(m.supercell(na, nb, nc))
    }

    /// Atoms moved into the cell (fractional coordinates in [0, 1)), bonds perceived again.
    public static func wrapped(_ m: Molecule) -> Molecule { rebonded(m.wrappedIntoCell()) }

    static func rebonded(_ m: Molecule) -> Molecule {
        var m = m
        m.bonds = []
        m.renumberAtomIDs()
        if m.atoms.count > 1 && m.atoms.count < 200_000 { m.perceiveBonds() }
        return m
    }

    /// "a 5.430  b 5.430  c 5.430 Å · α 90.0  β 90.0  γ 90.0°\nvolume 160.103 Å³ · density 2.329 g/cm³"
    public static func describe(_ m: Molecule) -> String? {
        guard let c = m.cell else { return nil }
        var s = c.summary + String(format: "\nvolume %.3f Å³", c.volume)
        if let d = m.cellDensity { s += String(format: " · density %.3f g/cm³", d) }
        return s
    }

    /// Largest structure `supercell` builds.
    public static let maxAtoms = 200_000
}

extension CommandRegistry {
    static let cellCommand = CommandDefinition(
        name: "cell", aliases: ["unitcell"], usage: "cell [show|hide|wrap]",
        summary: "Print the periodic cell (lengths, angles, volume, density), show or hide it, or wrap atoms into it."
    ) { inv in
        let m = inv.context.molecule
        guard let c = m.cell else { throw CommandError("this structure has no periodic cell (open a CIF, POSCAR or extended XYZ)") }
        switch inv.arguments.first?.lowercased() {
        case "show"?, "on"?:
            guard let host = inv.context as? UnitCellCommandHost else { throw CommandError("the cell can't be drawn here") }
            host.setUnitCellVisible(true)
            return CommandOutput("cell shown")
        case "hide"?, "off"?:
            guard let host = inv.context as? UnitCellCommandHost else { throw CommandError("the cell can't be drawn here") }
            host.setUnitCellVisible(false)
            return CommandOutput("cell hidden")
        case "wrap"?:
            inv.context.setMolecule(CrystalEdits.wrapped(m), actionName: "Wrap into Cell")
            return CommandOutput("atoms wrapped into the cell")
        case nil:
            let lines = (CrystalEdits.describe(m) ?? "").split(separator: "\n").map { CommandMessage(.info, String($0)) }
            return CommandOutput(lines, value: .number(c.volume, unit: "Å³"))
        case let x?:
            throw CommandError("cell: unknown option '\(x)' (show, hide or wrap)")
        }
    }

    static let supercellCommand = CommandDefinition(
        name: "supercell", aliases: [], usage: "supercell <n> | <na> <nb> <nc>",
        summary: "Repeat the periodic cell, e.g. supercell 2 or supercell 3 3 1."
    ) { inv in
        let m = inv.context.molecule
        guard m.cell != nil else { throw CommandError("this structure has no periodic cell") }
        let n = inv.arguments.compactMap { Int($0) }
        guard n.count == inv.arguments.count, n.count == 1 || n.count == 3, n.allSatisfy({ (1...20).contains($0) }) else {
            throw CommandError("usage: supercell 2  or  supercell 2 2 1 (1 to 20 along each axis)")
        }
        let (a, b, c) = n.count == 1 ? (n[0], n[0], n[0]) : (n[0], n[1], n[2])
        guard a * b * c > 1 else { return CommandOutput("supercell 1×1×1: nothing to do") }
        guard m.atoms.count * a * b * c <= CrystalEdits.maxAtoms else { throw CommandError("that would be more than 200,000 atoms") }
        let s = CrystalEdits.supercell(m, a, b, c)
        inv.context.setMolecule(s, actionName: "Supercell \(a)×\(b)×\(c)")
        inv.context.fitView()
        return CommandOutput("supercell \(a)×\(b)×\(c): \(s.atoms.count) atoms", value: .number(Double(s.atoms.count), unit: "atoms"))
    }
}
