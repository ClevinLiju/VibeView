import Foundation
import MolCore
import MolBuild

// Right-click Modify Bond / Angle / Dihedral (GaussView style; MolBuild/GeometryModify.swift).
//
//   geometry.modifyPreview {docId, atoms:[2–4], moving?, value?}
//       → {kind, value (current), moving:[atoms that move], target?, positions?:[x0,y0,z0,…]}
//     Read-only: `positions` is the whole structure with the coordinate set to `value` (live preview); the
//     document is not changed.
//   geometry.chain {docId, atoms} → {chain: [ordered atoms] | null}   (a bonded selection in chain order)
//   edit.apply op {type: "modifyGeometry", atoms, value, moving?}      (OK: one undo step, Methods+Doc.swift)
//
// `moving`: "smaller" (default: whichever end is smaller), "last" (the last atom's side), "first", "both".

enum ModifyOps {
    static func moving(_ op: Params) throws -> GeometryModify.Moving {
        guard let s = op.optString("moving") else { return .smaller }
        guard let m = GeometryModify.Moving(rawValue: s) else {
            throw RPCError.badRequest("moving must be smaller, last, first or both (got '\(s)')")
        }
        return m
    }

    static func checked(_ op: Params, in m: Molecule) throws -> [Int] {
        let a = try op.ints("atoms")
        guard (2...4).contains(a.count) else { throw RPCError.badRequest("modify needs 2, 3 or 4 atoms") }
        try checkAtoms(a, in: m)
        guard Set(a).count == a.count else { throw RPCError.badRequest("modify needs distinct atoms") }
        return a
    }

    static func validate(_ v: Double, count: Int) throws {
        guard v.isFinite else { throw RPCError.badRequest("value must be a number") }
        switch count {
        case 2: guard v > 0.3 else { throw RPCError.badRequest("distance must be above 0.3 Å") }
        case 3: guard v > 0, v < 180 else { throw RPCError.badRequest("angle must be between 0° and 180°") }
        default: break
        }
    }

    static func kind(_ n: Int) -> String { n == 2 ? "distance" : n == 3 ? "angle" : "dihedral" }
    static func undoName(_ n: Int) -> String { n == 2 ? "Modify Bond" : n == 3 ? "Modify Angle" : "Modify Dihedral" }

    /// edit.apply {type: "modifyGeometry"}.
    static func apply(_ op: Params, to m0: Molecule) throws -> (String, Molecule) {
        var m = m0
        let a = try checked(op, in: m)
        let v = try op.double("value")
        try validate(v, count: a.count)
        GeometryModify.set(&m, a, to: v, moving: try moving(op))
        return (undoName(a.count), m)
    }
}

extension Engine {
    func geometryModifyPreview(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let m0 = d.molecule
        let a = try ModifyOps.checked(p, in: m0)
        let mv = try ModifyOps.moving(p)
        var o: [String: JSON] = [
            "kind": .string(ModifyOps.kind(a.count)),
            "value": .number(GeometryModify.value(m0, a)),
            "moving": GeometryModify.movingAtoms(m0, a, moving: mv).sorted().json,
        ]
        if let v = p.optDouble("value") {
            try ModifyOps.validate(v, count: a.count)
            var m = m0
            GeometryModify.set(&m, a, to: v, moving: mv)
            var flat: [JSON] = []
            flat.reserveCapacity(m.atoms.count * 3)
            for at in m.atoms { flat += [.number(at.position.x), .number(at.position.y), .number(at.position.z)] }
            o["positions"] = .array(flat)
            o["target"] = .number(GeometryModify.value(m, a))
        }
        return .object(o)
    }

    func geometryChain(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let a = try p.ints("atoms")
        try checkAtoms(a, in: d.molecule)
        guard let c = GeometryModify.chain(Set(a), in: d.molecule) else { return ["chain": .null] }
        return ["chain": c.json]
    }
}
