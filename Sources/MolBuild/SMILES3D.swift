import Foundation
import simd
import MolCore

/// A 3D structure from a SMILES string, offline: the 2D depiction (hydrogens added) is lifted off the plane with a
/// small deterministic z offset and relaxed with the UFF cleanup. Good enough to start from; optimise with xtb for
/// real work. Atom order follows the SMILES (hydrogens after their heavy atoms' order, as the parser adds them).
public enum SMILES3D {
    public static func build(_ smiles: String, maxSteps: Int = 2000) throws -> Molecule {
        let parsed = try SMILES.parse(smiles, addHydrogens: true)
        var m = parsed.molecule
        m.title = smiles
        let d = Depictor.depict(m, formalCharges: parsed.formalCharges, stereo: parsed.stereo)
        let L = 1.45
        // Heavy atoms from the drawing.
        var placed = [Bool](repeating: false, count: m.atoms.count)
        for (k, src) in d.sourceIndex.enumerated() {
            let p = d.points[k]
            m.atoms[src].position = Vec3(p.x * L, p.y * L, zOffset(src))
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
                let z = (h % 2 == 0 ? 0.6 : -0.6)
                m.atoms[h].position = m.atoms[i].position + Vec3(dir.x * 1.0, dir.y * 1.0, z)
                placed[h] = true
            }
        }
        for i in m.atoms.indices where !placed[i] { m.atoms[i].position = Vec3(Double(i), 0, zOffset(i)) }
        guard m.atoms.count > 1 else { return m }
        let spec = parsed.stereo
        // Tetrahedral centres: lift one substituent (a hydrogen if there is one) above or below so the start has
        // the right handedness; the cleanup keeps it.
        var lifted: [Int: Int] = [:]
        for t in spec.tetrahedral {
            let c = t.center
            let pick = t.neighbors.first { m.atoms[$0].atomicNumber == 1 }
                ?? t.neighbors.first { adj[$0].count == 1 } ?? t.neighbors[t.neighbors.count - 1]
            lifted[c] = pick
            for dz in [0.9, -0.9] {
                m.atoms[pick].position.z = m.atoms[c].position.z + dz
                if Stereo.anticlockwise(t.neighbors.map { m.atoms[$0].position }) == t.anticlockwise { break }
            }
        }
        var out = Cleanup.minimize(m, maxSteps: maxSteps, gradientTolerance: 5e-3).molecule
        // Fix any centre that came out inverted: mirror the lifted substituent through its neighbours' plane, re-relax.
        for _ in 0..<3 {
            let bad = Stereo.violations(out, spec).tetra
            if bad.isEmpty { break }
            for t in bad {
                guard let n = lifted[t.center] else { continue }
                let others = t.neighbors.filter { $0 != n }.map { out.atoms[$0].position }
                let normal = simd_normalize(simd_cross(others[1] - others[0], others[2] - others[0]))
                let p = out.atoms[n].position
                out.atoms[n].position = p - 2 * simd_dot(p - others[0], normal) * normal
            }
            out = Cleanup.minimize(out, maxSteps: maxSteps, gradientTolerance: 5e-3).molecule
        }
        return out
    }

    /// Deterministic small z offset that breaks planarity so rings can pucker.
    static func zOffset(_ i: Int) -> Double { 0.35 * sin(Double(i) * 2.399 + 0.7) }
}
