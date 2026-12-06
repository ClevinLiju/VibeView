import Foundation
import simd
import MolCore
import MolBuild
import MolAnalysis
import SceneKit
@testable import MolRender

// Bond drawing reuses the rings it found while only atom positions change (MD playback), and finds them again
// when the bonds change.
extension Checks {
    static let renderTopology: [Check] = [
        Check("render.isosurface.solidWritesDepth") {
            // Solid lobes are drawn at 95 % opacity but must still depth-sort; transparent ones don't write depth.
            var mesh = IsoSurfaceMesh(vertices: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], normals: [], indices: [0, 1, 2])
            mesh.sign = .positive
            var s = Isosurface(id: "t", meshes: [mesh]); s.opacity = 0.95; s.mode = .solid
            let solid = try MainActor.assumeIsolated { try IsosurfaceNodeBuilder.build(s).childNodes.first.orThrowTopo() }
            try expect(solid.geometry?.firstMaterial?.writesToDepthBuffer == true, "solid lobes write depth")
            s.mode = .transparent
            let clear = try MainActor.assumeIsolated { try IsosurfaceNodeBuilder.build(s).childNodes.first.orThrowTopo() }
            try expect(clear.geometry?.firstMaterial?.writesToDepthBuffer == false, "transparent lobes don't")
        },
        Check("render.bonds.ringCacheFollowsTopology") {
            var m = try SMILES3D.build("c1ccccc1")   // benzene: double bonds drawn offset into the ring
            var o = RenderOptions(); o.style = .ballAndStick; o.showBondOrders = true
            let colors = m.atoms.map { _ in RGBA(0.5, 0.5, 0.5) }
            let a = BondGeometry.segments(molecule: m, options: o, colors: colors)
            // Moving atoms (same bonds): the same rings, so segments follow the atoms exactly.
            let shift = Vec3(3, -2, 1)
            var moved = m
            for i in moved.atoms.indices { moved.atoms[i].position += shift }
            let b = BondGeometry.segments(molecule: moved, options: o, colors: colors)
            try expect(a.count == b.count && a.count > m.bonds.count, "double bonds drawn: \(a.count) segments for \(m.bonds.count) bonds")
            for (x, y) in zip(a, b) { try expect(simd_length((y.start - x.start) - shift) < 1e-9, "segment moved with the atoms") }
            try expect(TopologyCache.shared.topology(moved).rings.count == 1)
            // Breaking the ring (different bonds): the cache must not keep the old ring.
            let cc = try m.bonds.firstIndex { m.atoms[$0.a].atomicNumber == 6 && m.atoms[$0.b].atomicNumber == 6 }.orThrowTopo()
            m.bonds.remove(at: cc)
            try expect(TopologyCache.shared.topology(m).rings.isEmpty, "ring gone after a bond is removed")
        },
    ]
}

private extension Optional {
    func orThrowTopo() throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing value") }
        return v
    }
}
