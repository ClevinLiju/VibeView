import Foundation
import MolSIMD
import MolCore

/// A 3D structure from a SMILES string, offline: the 2D depiction (hydrogens added) is lifted off the plane with a
/// small deterministic z offset and relaxed with the UFF cleanup. Good enough to start from; optimise with xtb for
/// real work. Atom order follows the SMILES (hydrogens after their heavy atoms' order, as the parser adds them).
public enum SMILES3D {
    public static func build(_ smiles: String, maxSteps: Int = 2000) throws -> Molecule {
        let parsed = try SMILES.parse(smiles, addHydrogens: true)
        let spec = Stereo.meaningful(parsed.stereo, in: parsed.molecule)
        // Windows: when a centre still comes out inverted, two of its substituents change places. Where rings hold them (the
        // relaxation can fall into the other ring fusion), start again from other out-of-plane offsets.
        var wrong = 0
        for k in 0..<16 {
            var m = build(parsed, smiles: smiles, maxSteps: maxSteps, phase: 0.7 + 1.6 * Double(k), height: k < 4 ? 0.35 : 1.4)
            for t in Stereo.violations(m, spec).tetra { if let r = try? InvertCenter.invert(m, center: t.center) { m = r.molecule } }
            let v = Stereo.violations(m, spec)
            if v.tetra.isEmpty && v.doubleBonds.isEmpty { return m }
            wrong = v.tetra.first?.center ?? v.doubleBonds[0].a
        }
        throw SMILESError.configuration(atom: wrong)
    }

    static func build(_ parsed: SMILESParseResult, smiles: String, maxSteps: Int, phase: Double, height: Double = 0.35) -> Molecule {
        var m = parsed.molecule
        m.title = smiles
        let d = Depictor.depict(m, formalCharges: parsed.formalCharges, stereo: parsed.stereo)
        let L = 1.45
        // Heavy atoms from the drawing.
        var placed = [Bool](repeating: false, count: m.atoms.count)
        for (k, src) in d.sourceIndex.enumerated() {
            let p = d.points[k]
            m.atoms[src].position = Vec3(p.x * L, p.y * L, zOffset(src, phase) * height / 0.35)
            placed[src] = true
        }
        // Hydrogens fanned around their parent in the drawing plane.
        let adj = m.adjacency()
        for i in m.atoms.indices where placed[i] {
            let hs = adj[i].filter { !placed[$0] && m.atoms[$0].atomicNumber == 1 }
            guard !hs.isEmpty else { continue }
            let heavy = adj[i].filter { placed[$0] }
            let p2 = Vec2(m.atoms[i].position.x, m.atoms[i].position.y)
            let dirs = Depiction.freeDirectionsPublic(at: p2, neighbours: heavy.map { Vec2(m.atoms[$0].position.x, m.atoms[$0].position.y) }, count: hs.count)
            for (h, dir) in zip(hs, dirs) {
                // alternate above/below the plane so CH2/CH3 hydrogens start out of plane
                // (not the two of water: opposite each other they would stay on a line)
                let z = (h % 2 == 0 || heavy.isEmpty && hs.count == 2 ? 0.6 : -0.6)
                m.atoms[h].position = m.atoms[i].position + Vec3(dir.x * 1.0, dir.y * 1.0, z)
                placed[h] = true
            }
        }
        for i in m.atoms.indices where !placed[i] { m.atoms[i].position = Vec3(Double(i), 0, zOffset(i, phase)) }
        guard m.atoms.count > 1 else { return m }
        let spec = parsed.stereo
        // Tetrahedral centres: lift one substituent (a hydrogen if there is one) above or below so the start has
        // the right handedness; the cleanup keeps it.
        var lifted: [Int: Int] = [:]
        let ringBonds = Set(spec.tetrahedral.isEmpty ? [] : m.smallestSetOfSmallestRings().flatMap { r in r.indices.map { Set([r[$0], r[($0 + 1) % r.count]]) } })
        for t in spec.tetrahedral {
            let c = t.center
            let atoms = t.neighbors.filter { $0 != c }   // (the centre stands for a lone pair)
            let pick = atoms.first { m.atoms[$0].atomicNumber == 1 } ?? atoms.first { adj[$0].count == 1 }
                // (a ring atom would take the neighbouring centres along: steroid C13)
                ?? atoms.last { !ringBonds.contains([c, $0]) } ?? atoms[atoms.count - 1]
            lifted[c] = pick
            for dz in [0.9, -0.9] {
                m.atoms[pick].position.z = m.atoms[c].position.z + dz
                if Stereo.anticlockwise(t.neighbors.map { m.atoms[$0].position }) == t.anticlockwise { break }
            }
        }
        var out = Cleanup.minimize(m, maxSteps: maxSteps, gradientTolerance: 5e-3).molecule
        // Fix any centre that came out inverted: mirror the lifted substituent through its neighbours' plane, re-relax.
        // Windows: fused-ring centres (steroids) can resist mirroring one substituent; later rounds mirror the centre
        // itself through the plane of three neighbours (each choice in turn), which also flips the ring fusion.
        func settleCentres() {
            for round in 0..<8 {
                let bad = Stereo.violations(out, spec).tetra
                if bad.isEmpty { break }
                for t in bad {
                    guard let n = lifted[t.center] else { continue }
                    if round < 2 {
                        let others = t.neighbors.filter { $0 != n }.map { out.atoms[$0].position }
                        let normal = simd_normalize(simd_cross(others[1] - others[0], others[2] - others[0]))
                        let p = out.atoms[n].position
                        out.atoms[n].position = p - 2 * simd_dot(p - others[0], normal) * normal
                    } else {
                        let skip = t.neighbors.contains(t.center) ? t.center : t.neighbors[(round - 2) % t.neighbors.count]
                        let others = t.neighbors.filter { $0 != skip }.map { out.atoms[$0].position }
                        let normal = simd_normalize(simd_cross(others[1] - others[0], others[2] - others[0]))
                        let p = out.atoms[t.center].position
                        out.atoms[t.center].position = p - 2 * simd_dot(p - others[0], normal) * normal
                    }
                }
                out = Cleanup.minimize(out, maxSteps: maxSteps, gradientTolerance: 5e-3).molecule
            }
        }
        settleCentres()
        // A large ring can turn a double bond over as it folds up: one end is turned back and the ring relaxed again, then the other.
        for round in 0..<4 {
            let bad = Stereo.violations(out, spec).doubleBonds
            if bad.isEmpty { break }
            for d in bad { if round % 2 == 0 { turnEnd(d.a, of: d.b, in: &out, adj) } else { turnEnd(d.b, of: d.a, in: &out, adj) } }
            out = Cleanup.minimize(out, maxSteps: maxSteps, gradientTolerance: 5e-3).molecule
            settleCentres()
        }
        return out
    }

    /// Turns the end x of the double bond x=y by 180° about its axis, so that its substituents change places. All that hangs on
    /// them goes along. Where a ring goes on, only its first atom does, and the relaxation closes the gap.
    static func turnEnd(_ x: Int, of y: Int, in m: inout Molecule, _ adj: [[Int]]) {
        /// What hangs on s, seen from its neighbour p; nil when that leads back to the double bond.
        func beyond(_ s: Int, from p: Int) -> Set<Int>? {
            var seen: Set<Int> = [p, s], next = [s]
            while let i = next.popLast() {
                for j in adj[i] where seen.insert(j).inserted {
                    if j == y { return nil }
                    next.append(j)
                }
            }
            seen.remove(p)
            return seen
        }
        var moved = Set<Int>()
        for s in adj[x] where s != y {
            if let all = beyond(s, from: x) { moved.formUnion(all); continue }
            moved.insert(s)
            for t in adj[s] where t != x { if let all = beyond(t, from: s) { moved.formUnion(all) } }
        }
        let o = m.atoms[x].position, axis = m.atoms[y].position - o
        guard simd_length(axis) > 0.1 else { return }
        let n = simd_normalize(axis)
        for i in moved { let w = m.atoms[i].position - o; m.atoms[i].position = o + 2 * simd_dot(w, n) * n - w }
    }

    /// Deterministic small z offset that breaks planarity so rings can pucker.
    static func zOffset(_ i: Int, _ phase: Double = 0.7) -> Double { 0.35 * sin(Double(i) * 2.399 + phase) }
}
