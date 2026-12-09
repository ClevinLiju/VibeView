import Foundation
import MolSIMD
import MolCore
import MolBuild
import MolCommand

// Tool cards in the inspector (macOS 53e0e84, e4fc030, 2296c41; MolBuild/Manipulate.swift). The Shift card moves or
// rotates by exact amounts, Pick grows the selection by one bond or selects by atom spec.
//
//   edit.apply op {type: "manipulate", atoms?, translate?:[x,y,z], rotate?:[x°,y°,z°],
//                  centre?: "origin"|"selection"|"atom", atom?}                       → "Move Atoms" (one undo step)
//       atoms nil/empty = everything. Rotation about the fixed X axis, then Y, then Z, through the centre, then the
//       translation. "selection" = centroid of the moving atoms; "atom" with an index outside the structure falls
//       back to that centroid. Moving everything carries the periodic cell along.
//   edit.apply op {type: "alignPrincipalAxes"}                                       → "Align to Principal Axes"
//   edit.apply op {type: "centerAtOrigin"}                                           → "Centre at Origin" (centroid to 0)
//   selection.grow {docId, atoms} → {atoms}            the atoms plus every atom bonded to them
//   selection.fragments {docId, atoms} → {atoms}       the whole molecules the atoms belong to
//   selection.parse {docId, spec, selection?} → {atoms}   console atom spec ("1-5, 8", "C,O", …); readable errors

enum ManipulateOps {
    static func vector(_ op: Params, _ k: String) throws -> Vec3 {
        guard op.has(k) else { return .zero }
        let v = try op.vec3(k)
        guard v.x.isFinite, v.y.isFinite, v.z.isFinite else { throw RPCError.badRequest("'\(k)' must be finite numbers") }
        return v
    }

    /// edit.apply {type: "manipulate"}.
    static func apply(_ op: Params, to m0: Molecule) throws -> (String, Molecule) {
        var m = m0
        // Out-of-range indices are ignored (the structure may have changed since the card read it).
        let req = Set(try op.optInts("atoms") ?? []).filter { m.atoms.indices.contains($0) }
        let atoms: Set<Int>? = req.isEmpty ? nil : req
        let moving = atoms.map { Array($0) } ?? Array(m.atoms.indices)
        let centroid = moving.isEmpty ? Vec3.zero : moving.map { m.atoms[$0].position }.reduce(.zero, +) / Double(moving.count)
        let centre: Vec3
        switch op.optString("centre") ?? "selection" {
        case "origin": centre = .zero
        case "atom":
            if let a = op.optInt("atom"), m.atoms.indices.contains(a) { centre = m.atoms[a].position } else { centre = centroid }
        case "selection", "centre", "center": centre = centroid
        case let s: throw RPCError.badRequest("centre must be origin, selection or atom (got '\(s)')")
        }
        Manipulate.apply(&m, atoms: atoms, translate: try vector(op, "translate"), rotateDegrees: try vector(op, "rotate"), about: centre)
        return ("Move Atoms", m)
    }

    static func centerAtOrigin(_ m0: Molecule) -> (String, Molecule) {
        var m = m0
        guard !m.atoms.isEmpty else { return ("Centre at Origin", m) }
        Manipulate.apply(&m, atoms: nil, translate: -m.centroid, rotateDegrees: .zero, about: .zero)
        return ("Centre at Origin", m)
    }

    static func alignPrincipalAxes(_ m0: Molecule) -> (String, Molecule) {
        var m = m0
        Manipulate.alignToPrincipalAxes(&m)
        return ("Align to Principal Axes", m)
    }
}

extension Engine {
    func selectionGrow(_ p: Params) async throws -> JSON {
        let m = try await store.get(try p.docId()).molecule
        let sel = Set(try p.ints("atoms").filter { m.atoms.indices.contains($0) })
        return obj(["atoms": Manipulate.grow(sel, in: m).sorted().json])
    }

    func selectionFragments(_ p: Params) async throws -> JSON {
        let m = try await store.get(try p.docId()).molecule
        var out = Set<Int>()
        for i in try p.ints("atoms") where m.atoms.indices.contains(i) && !out.contains(i) { out.formUnion(m.fragment(containing: i)) }
        return obj(["atoms": out.sorted().json])
    }

    func selectionParse(_ p: Params) async throws -> JSON {
        let m = try await store.get(try p.docId()).molecule
        let spec = try p.string("spec")
        let sel = Set(try p.optInts("selection") ?? []).filter { m.atoms.indices.contains($0) }
        do {
            let atoms = try AtomSpec.parse(spec).evaluateChecked(in: m, selection: sel)
            return obj(["atoms": atoms.sorted().json])
        } catch {
            throw RPCError.badRequest(error.localizedDescription)
        }
    }
}
