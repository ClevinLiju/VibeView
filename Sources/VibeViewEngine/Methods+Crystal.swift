import Foundation
import MolCore
import MolIO
import MolCommand
import MolSIMD

// Periodic structures (macOS 412ed36): crystal CIF, VASP POSCAR/CONTCAR and extended XYZ give a Molecule with a
// `cell` (MolCore UnitCell.swift). The molecule JSON carries it (`cell`, below); the renderer draws the box
// (windows/renderer/src/unit-cell.js) and the inspector's Unit Cell section calls these methods:
//   crystal.supercell {docId, n: [na, nb, nc]}  → {summary, molecule}   one undo step "Supercell a×b×c"
//   crystal.wrap      {docId}                   → {summary, molecule}   one undo step "Wrap into Cell"
// Console: `cell [show|hide|wrap]`, `supercell n | na nb nc` (MolCommand CrystalCommand.swift); `cell show|hide`
// reaches the front end as the view change `unitCell: true|false`.

enum CrystalJSON {
    /// `{origin, a, b, c, lengths, angles, volume, density}` (Å, degrees, Å³, g/cm³), or null without a cell.
    static func cell(_ m: Molecule) -> JSON {
        guard let c = m.cell else { return .null }
        return obj([
            "origin": JSONShapes.vec3(c.origin), "a": JSONShapes.vec3(c.a), "b": JSONShapes.vec3(c.b), "c": JSONShapes.vec3(c.c),
            "lengths": JSONShapes.vec3(c.lengths), "angles": JSONShapes.vec3(c.angles), "volume": c.volume,
            "density": m.cellDensity.map { JSON.number($0) } ?? JSON.null,
        ])
    }

    /// Export dialog note for the periodic formats (null for the others).
    static func exportNote(_ f: MoleculeFileFormat, _ m: Molecule) -> JSON {
        let own = formatNote(f, m)
        guard let d = DisorderJSON.exportNote(m) else { return own }
        return .string(own.stringValue.map { "\($0); \(d)" } ?? d)
    }

    private static func formatNote(_ f: MoleculeFileFormat, _ m: Molecule) -> JSON {
        switch f {
        case .crystalCIF:
            return .string(m.cell == nil ? "no cell: the molecule is written in a box 10 Å larger than it" : "space group P1: every atom is its own site")
        case .poscar:
            return .string(m.cell == nil ? "no cell: the molecule is written in a box 10 Å larger than it" : "VASP 5, direct coordinates, atoms grouped by element")
        case .xyz where m.cell != nil:
            return .string("extended XYZ: the cell is written as Lattice=\"…\" in the comment line")
        default: return .null
        }
    }

    /// Reads `{a, b, c[, origin]}` (three-number arrays) or `{lengths, angles}` back; null/absent gives nil.
    static func cell(from j: JSON?) throws -> UnitCell? {
        guard let j, let o = j.objectValue else { return nil }
        let origin = try o["origin"].map { try JSONShapes.vec3($0, name: "cell.origin") } ?? .zero
        let cell: UnitCell
        if let a = o["a"], let b = o["b"], let c = o["c"] {
            cell = UnitCell(origin: origin, a: try JSONShapes.vec3(a, name: "cell.a"), b: try JSONShapes.vec3(b, name: "cell.b"),
                            c: try JSONShapes.vec3(c, name: "cell.c"))
        } else if let l = o["lengths"], let g = o["angles"] {
            let lv = try JSONShapes.vec3(l, name: "cell.lengths"), gv = try JSONShapes.vec3(g, name: "cell.angles")
            cell = UnitCell(a: lv.x, b: lv.y, c: lv.z, alpha: gv.x, beta: gv.y, gamma: gv.z, origin: origin)
        } else {
            throw RPCError.badRequest("cell needs a, b and c vectors (or lengths and angles)")
        }
        guard cell.volume > 1e-6, cell.volume.isFinite else { throw RPCError.badRequest("the cell has no volume") }
        return cell
    }
}

extension Engine {
    func crystalSupercell(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let n = try p.ints("n")
        guard n.count == 3, n.allSatisfy({ (1...20).contains($0) }) else {
            throw RPCError.badRequest("n must be three repeat counts from 1 to 20")
        }
        let snapshot = try await store.get(id)
        let m = snapshot.molecule
        guard m.cell != nil else { throw RPCError.badRequest("this structure has no periodic cell") }
        guard n[0] * n[1] * n[2] > 1 else { return ["summary": snapshot.summary(), "molecule": JSONShapes.molecule(m)] }
        guard m.atoms.count * n[0] * n[1] * n[2] <= CrystalEdits.maxAtoms else {
            throw RPCError.badRequest("that would be more than 200,000 atoms")
        }
        let s = try await Offload.run(AsyncCapture((m, n))) { input, _ -> Molecule? in
            CrystalEdits.supercell(input.value.0, input.value.1[0], input.value.1[1], input.value.1[2])
        }
        try Task.checkCancellation()
        let d = try await store.commit(id, name: "Supercell \(n[0])×\(n[1])×\(n[2])", molecule: s)
        return ["summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule)]
    }

    func crystalWrap(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let snapshot = try await store.get(id)
        guard snapshot.molecule.cell != nil else { throw RPCError.badRequest("this structure has no periodic cell") }
        let w = CrystalEdits.wrapped(snapshot.molecule)
        let d = try await store.commit(id, name: "Wrap into Cell", molecule: w)
        return ["summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule)]
    }
}

extension EngineCommandContext: UnitCellCommandHost {
    /// `cell show|hide`: view change `unitCell: true|false` (Methods+Command.swift).
    func setUnitCellVisible(_ visible: Bool) { unitCellVisible = visible }
}
