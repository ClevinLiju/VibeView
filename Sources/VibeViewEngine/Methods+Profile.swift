import Foundation
import MolCore
import MolIO
import MolSIMD

// Relaxed scan / IRC energy profiles (macOS 6dae04d Results/TrajectoryView.swift ReactionProfileView): the energy along
// the scanned coordinate or the signed IRC path coordinate, with each point's geometry when the output (or the ORCA
// `<job>_IRC_Full_trj.xyz` companion) gives it. The Trajectory tab (renderer results.js) plots it and shows the
// geometry of the clicked point.
//
//   doc.profile            {docId} -> {kind: scan|irc, coordinateLabel, points: [{coordinate, energy, relativeKcal,
//                                      hasGeometry}], peakIndex, barriers: {forward, reverse}?, hasGeometry}
//                                      (null when the result has no profile of at least two points)
//   doc.profileCoordinates {docId} -> {count, atomCounts, positionsB64, sameTopology} as doc.frameCoordinates, for the
//                                      points (only when every point has a geometry with the document's atoms)
//   doc.profileMolecule    {docId, index} -> molecule at that point, bonds perceived from its geometry

extension Engine {
    static func reactionProfile(_ d: EngineDocument) -> ReactionProfile? {
        guard let p = d.result?.extras?.profile, p.points.count > 1 else { return nil }
        return p
    }

    /// Every point has a geometry with the document's atoms (the player then only moves atoms).
    static func profileHasGeometry(_ p: ReactionProfile, _ d: EngineDocument) -> Bool {
        let n = d.molecule.atoms.count
        return n > 0 && p.points.allSatisfy { $0.geometry?.atoms.count == n }
    }

    func docProfile(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        guard let prof = Engine.reactionProfile(d) else { return .null }
        let rel = prof.relativeKcal
        let has = Engine.profileHasGeometry(prof, d)
        let pts: [JSON] = prof.points.enumerated().map { k, q in
            obj(["coordinate": q.coordinate, "energy": q.energy, "relativeKcal": rel[k], "hasGeometry": q.geometry != nil])
        }
        let b = prof.barriers
        return obj(["kind": prof.kind.rawValue, "coordinateLabel": prof.coordinateLabel, "points": JSON.array(pts),
                    "peakIndex": prof.peakIndex, "hasGeometry": has,
                    "barriers": b.map { obj(["forward": $0.forward, "reverse": $0.reverse]) } ?? JSON.null])
    }

    /// The points' geometries with their own bonds (the companion trajectory carries the opened structure's bonds;
    /// an IRC breaks and makes bonds, so they are perceived again per point).
    static func profileFrames(_ prof: ReactionProfile) -> [Molecule] {
        prof.points.map { q in
            guard var g = q.geometry else { return Molecule() }
            g.bonds = []
            return g
        }
    }

    /// Like doc.frameCoordinates, for the profile points: `{count, atomCounts, positionsB64, sameTopology}` (the
    /// Trajectory tab's player runs on either).
    func docProfileCoordinates(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        guard let prof = Engine.reactionProfile(d) else { throw RPCError.notFound("this result has no scan or IRC profile") }
        guard Engine.profileHasGeometry(prof, d) else { throw RPCError.notFound("the profile points have no geometries") }
        let frames = Engine.profileFrames(prof)
        return try await Offload.run(AsyncCapture(frames)) { input, _ -> JSON? in
            let frames = input.value
            var xyz = [Float](), counts: [Int] = [], same: [Bool] = []
            var prev: Set<Int64>? = nil
            for f in frames {
                for a in f.atoms { xyz.append(Float(a.position.x)); xyz.append(Float(a.position.y)); xyz.append(Float(a.position.z)) }
                counts.append(f.atoms.count)
                let bonds = Set(Preparation.prepared(f, perceiveOrders: false).bonds.map(Preparation.pairKey))
                same.append(prev == bonds)
                prev = bonds
            }
            return obj(["count": frames.count, "atomCounts": counts, "positionsB64": Binary.float32(xyz), "sameTopology": same])
        }
    }

    func docProfileMolecule(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let k = try p.int("index")
        guard let prof = Engine.reactionProfile(d), prof.points.indices.contains(k), prof.points[k].geometry != nil else {
            throw RPCError.notFound("no geometry for profile point \(k)")
        }
        var m = Engine.profileFrames(prof)[k]
        m.charge = d.molecule.charge; m.multiplicity = d.molecule.multiplicity
        return JSONShapes.molecule(Preparation.prepared(m))
    }
}
