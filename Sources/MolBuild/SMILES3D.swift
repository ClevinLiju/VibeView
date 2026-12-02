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
        let d = Depictor.depict(m, formalCharges: parsed.formalCharges)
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
        return Cleanup.minimize(m, maxSteps: maxSteps, gradientTolerance: 5e-3).molecule
    }

    /// Deterministic small z offset that breaks planarity so rings can pucker.
    static func zOffset(_ i: Int) -> Double { 0.35 * sin(Double(i) * 2.399 + 0.7) }
}
