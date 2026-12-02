import Foundation
import simd
import MolCore

// The 2D editor's shared model (MolCore/Sketch2D.swift), used by the macOS SketchModel and the Linux editor.

extension Checks {
    private static func canonical(_ smi: String) throws -> String {
        SMILES.write(try SMILES.parse(smi, addHydrogens: true).molecule)
    }

    /// Same constitution (formula and bond count; Kekulé and aromatic SMILES write differently).
    private static func same(_ a: String, _ b: String) throws -> Bool {
        let x = try SMILES.parse(a, addHydrogens: true), y = try SMILES.parse(b, addHydrogens: true)
        return x.molecule.formula == y.molecule.formula && x.molecule.bonds.count == y.molecule.bonds.count
            && x.formalCharges.reduce(0, +) == y.formalCharges.reduce(0, +)
    }

    static let sketch: [Check] = [
        Check("sketch.click places carbons and grows a zig-zag chain") {
            var s = Sketch2D()
            s.click(at: .zero)
            try expect(s.molecule.atoms.count == 1 && s.smiles == SMILES.write(try SMILES.parse("C").molecule))
            s.click(at: .zero)            // grow from atom 0
            s.click(at: s.points[1])      // grow from atom 1
            try expect(s.molecule.atoms.count == 3 && s.molecule.bonds.count == 2)
            for b in s.molecule.bonds { try expectClose(simd_distance(s.points[b.a], s.points[b.b]), 1, tol: 1e-9) }
            let v1 = s.points[0] - s.points[1], v2 = s.points[2] - s.points[1]
            try expectClose(acos(simd_dot(v1, v2)), 2 * .pi / 3, tol: 1e-6)
            try expect(s.smiles.map { try canonical($0) } == (try canonical("CCC")), "propane: \(s.smiles ?? "nil")")
        },
        Check("sketch.benzene, fused ring and bond order cycle") {
            var s = Sketch2D()
            s.tool = .ring(6, aromatic: true)
            s.click(at: Vec2(0, 0))
            try expect(s.molecule.atoms.count == 6 && s.molecule.bonds.count == 6)
            try expect(s.molecule.bonds.filter { $0.order == .double }.count == 3)
            try expect(try canonical(s.smiles!) == (try canonical("c1ccccc1")) || (try canonical(s.smiles!)) == (try canonical("C1=CC=CC=C1")),
                       "benzene: \(s.smiles!)")
            // fused ring on a bond: naphthalene skeleton (10 atoms, 11 bonds)
            let b = s.molecule.bonds[0]
            s.click(at: (s.points[b.a] + s.points[b.b]) / 2)
            try expect(s.molecule.atoms.count == 10 && s.molecule.bonds.count == 11, "fused: \(s.molecule.atoms.count) atoms \(s.molecule.bonds.count) bonds")
            // draw tool on a bond cycles single → double → triple → single
            var t = Sketch2D()
            t.click(at: .zero); t.click(at: .zero)
            let mid = (t.points[0] + t.points[1]) / 2
            t.click(at: mid); try expect(t.molecule.bonds[0].order == .double)
            t.click(at: mid); try expect(t.molecule.bonds[0].order == .triple)
            t.click(at: mid); try expect(t.molecule.bonds[0].order == .single)
        },
        Check("sketch.elements, charges, erase, undo and redo") {
            var s = Sketch2D()
            s.click(at: .zero); s.click(at: .zero)            // ethane
            s.tool = .element(7)
            s.click(at: s.points[1])                         // C → N
            try expect(s.molecule.atoms[1].atomicNumber == 7)
            s.tool = .charge(1)
            s.click(at: s.points[1])
            try expect(s.charges[1] == 1)
            try expect(try canonical(s.smiles!) == (try canonical("C[NH3+]")), "methylammonium: \(s.smiles!)")
            s.tool = .erase
            s.click(at: s.points[0])
            try expect(s.molecule.atoms.count == 1 && s.molecule.bonds.isEmpty && s.molecule.atoms[0].id == 0)
            s.undo()
            try expect(s.molecule.atoms.count == 2 && s.canRedo)
            s.redo()
            try expect(s.molecule.atoms.count == 1)
            s.clear()
            try expect(s.isEmpty && s.smiles == nil && s.canUndo)
        },
        Check("sketch.drag snaps to 30° and one bond; chain tool draws a zig-zag") {
            var s = Sketch2D()
            s.drag(from: .zero, to: Vec2(2.0, 0.3))
            try expect(s.molecule.atoms.count == 2)
            try expectClose(simd_distance(s.points[0], s.points[1]), 1, tol: 1e-9)
            try expectClose(s.points[1].y, 0, tol: 1e-9)
            var c = Sketch2D()
            c.tool = .chain
            c.previewChain(from: .zero, to: Vec2(4.3, 0))
            try expect(c.chainPreview.count == 6, "preview \(c.chainPreview.count)")
            c.drag(from: .zero, to: Vec2(4.3, 0))
            try expect(c.chainPreview.isEmpty && c.molecule.atoms.count == 6 && c.molecule.bonds.count == 5)
            try expect(try canonical(c.smiles!) == (try canonical("CCCCCC")))
        },
        Check("sketch.load a depiction keeps the structure; clean re-lays it out") {
            for smi in ["CC(=O)Nc1ccc(O)cc1", "Cn1cnc2c1c(=O)n(C)c(=O)n2C", "[NH3+]CC(=O)[O-]"] {
                var s = Sketch2D()
                s.load(try Depictor.depict(smiles: smi))
                try expect(try same(s.smiles!, smi), "\(smi) → \(s.smiles!)")
                let c = s.points.reduce(Vec2.zero, +) / Double(s.points.count)
                try expect(simd_length(c) < 1e-9, "centred")
                s.clean()
                try expect(try same(s.smiles!, smi))
                for b in s.molecule.bonds {
                    let l = simd_distance(s.points[b.a], s.points[b.b])
                    try expect(l > 0.55 && l < 1.6, "\(smi) bond length \(l) after clean")
                }
            }
        },
    ]
}
