import Foundation
import SceneKit
import simd
import MolCore
import MolAnalysis

extension CartoonLayerBuilder {
    /// Node named "vibeview.cartoon" with one child per continuous segment; empty when nothing is drawable.
    public static func build(protein p: ProteinStructure, molecule m: Molecule, options: RenderOptions,
                             materials: MaterialLibrary, stats: inout Stats) -> SCNNode {
        let t0 = CFAbsoluteTimeGetCurrent()
        let layer = SCNNode(); layer.name = NodeName.cartoon
        stats = Stats()
        guard p.atomCount == m.atoms.count, !p.isEmpty else { return layer }
        let total = p.segments.reduce(0) { $0 + ($1.count >= 2 ? $1.count : 0) }
        guard total > 0 else { return layer }
        let samplesPerResidue = total > 6000 ? 4 : total > 2000 ? 6 : 10
        let ringSize = total > 6000 ? 10 : 16
        let colors = residueColors(p, options: options)
        let P = m.atoms.map(\.position)
        var cosA = [Double](), sinA = [Double]()
        for k in 0..<ringSize { let a = Double(k) / Double(ringSize) * 2 * .pi; cosA.append(cos(a)); sinA.append(sin(a)) }

        for (si, seg) in p.segments.enumerated() where seg.count >= 2 {
            let mesh = segmentMesh(p, seg: seg, positions: P, colors: colors, S: samplesPerResidue, cosA: cosA, sinA: sinA)
            guard !mesh.verts.isEmpty else { continue }
            var groups = MergedGeometry.Groups()
            for (c, tris) in mesh.triangles {
                let g = groups.index(for: c)
                groups.indices[g] = tris
            }
            let node = MergedGeometry.assemble("cartoon:segment:\(si)", verts: mesh.verts, normals: mesh.normals, groups: groups, materials: materials)
            layer.addChildNode(node)
            stats.segments += 1
            stats.residues += seg.count
            stats.vertices += mesh.verts.count
            stats.triangles += mesh.triangles.reduce(0) { $0 + $1.1.count / 3 }
        }
        stats.seconds = CFAbsoluteTimeGetCurrent() - t0
        return layer
    }
}
