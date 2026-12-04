import Foundation
import simd
import MolCore
import MolIO
@testable import MolAnalysis

// Molecular surfaces (vdW / solvent accessible / solvent excluded) and their colouring helpers.

extension Checks {
    static let analysisMolSurface: [Check] = [
        Check("analysis.molsurface.sphere") {
            // One atom: vdW and SE surfaces are its sphere, the SA surface is the probe-grown sphere.
            let r = 1.7
            for kind in MolecularSurfaceKind.allCases {
                let res = try MolecularSurface.compute(positions: [.zero], radii: [r], kind: kind, spacing: 0.15).need("\(kind)")
                let R = kind == .sas ? r + 1.4 : r
                let area = 4 * Double.pi * R * R, vol = 4.0 / 3 * Double.pi * R * R * R
                print(String(format: "    %@: area %.2f (%.2f), volume %.2f (%.2f), %d triangles", kind.rawValue, res.area, area, res.volume, vol, res.mesh.indices.count / 3))
                try expect(abs(res.area - area) / area < 0.03, "\(kind) area \(res.area) vs \(area)")
                try expect(abs(res.volume - vol) / vol < 0.03, "\(kind) volume \(res.volume) vs \(vol)")
                try expect(MarchingCubes.isClosedManifold(res.mesh), "\(kind) closed")
                // Every vertex lies on the sphere (within a grid step) and normals point outward.
                for (k, v) in res.mesh.vertices.enumerated() where k % 37 == 0 {
                    try expect(abs(Double(simd_length(v)) - R) < 0.15, "\(kind) vertex radius \(simd_length(v))")
                    if k < res.mesh.normals.count { try expect(simd_dot(res.mesh.normals[k], simd_normalize(v)) > 0.5, "\(kind) outward normal") }
                }
                try expect(res.nearestAtom.allSatisfy { $0 == 0 }, "nearest atom")
            }
        },
        Check("analysis.molsurface.sesFillsCrevices") {
            // Two touching spheres: the SE surface bridges the groove between them (more volume, less area than vdW)
            // and stays inside the SA surface; the probe can't fit, so the waist is filled.
            let pos = [Vec3(-1.3, 0, 0), Vec3(1.3, 0, 0)], radii = [1.6, 1.6]
            let vdw = try MolecularSurface.compute(positions: pos, radii: radii, kind: .vdw, spacing: 0.15).need("vdw")
            let ses = try MolecularSurface.compute(positions: pos, radii: radii, kind: .ses, spacing: 0.15).need("ses")
            let sas = try MolecularSurface.compute(positions: pos, radii: radii, kind: .sas, spacing: 0.15).need("sas")
            print(String(format: "    vdW %.1f Å² / %.1f Å³, SES %.1f Å² / %.1f Å³, SAS %.1f Å² / %.1f Å³", vdw.area, vdw.volume, ses.area, ses.volume, sas.area, sas.volume))
            try expect(ses.volume > vdw.volume * 1.02 && ses.volume < sas.volume, "volumes")
            try expect(ses.area < vdw.area, "SES smooths the groove")
            // Exact waist radius of the SE surface: the probe (radius p) touches both spheres; its centre sits at
            // height y0 = sqrt((r+p)² − d²) above the axis, so the surface on the axis plane is at y0 − p.
            let p = 1.4, y0 = ((radii[0] + p) * (radii[0] + p) - 1.3 * 1.3).squareRoot()
            let waist = y0 - p
            let ring = ses.mesh.vertices.filter { abs($0.x) < 0.08 }.map { Double(($0.y * $0.y + $0.z * $0.z).squareRoot()) }
            let meanWaist = ring.reduce(0, +) / Double(max(1, ring.count))
            print(String(format: "    SES waist %.3f Å (exact %.3f), vdW waist %.3f", meanWaist, waist, (radii[0] * radii[0] - 1.3 * 1.3).squareRoot()))
            try expect(!ring.isEmpty && abs(meanWaist - waist) < 0.1, "SES waist \(meanWaist) vs \(waist)")
            try expect(MarchingCubes.isClosedManifold(ses.mesh), "closed")
            // Nearest atom splits the surface by side.
            for (v, a) in zip(vdw.mesh.vertices, vdw.nearestAtom) where abs(v.x) > 0.3 { try expect((v.x < 0) == (a == 0), "side") }
        },
        Check("analysis.molsurface.distanceTransform") {
            // EDT against brute force on a small random grid.
            let nx = 9, ny = 7, nz = 11
            var rng = SystemRandomNumberGenerator()
            var f = [Float](repeating: -1, count: nx * ny * nz)
            for q in f.indices where Int.random(in: 0..<10, using: &rng) == 0 { f[q] = 0.3 }
            f[0] = 0.3
            let (d2, seed) = try MolecularSurface.distanceTransform(outside: f, nx: nx, ny: ny, nz: nz, isCancelled: nil).need("edt")
            func ijk(_ q: Int) -> SIMD3<Int> { SIMD3(q / (ny * nz), (q / nz) % ny, q % nz) }
            for q in f.indices {
                var best = Float.infinity
                for s in f.indices where f[s] >= 0 { let d = ijk(q) &- ijk(s); best = min(best, Float(d.x * d.x + d.y * d.y + d.z * d.z)) }
                try expect(abs(d2[q] - best) < 1e-3, "d² at \(q): \(d2[q]) vs \(best)")
                let s = Int(seed[q]); try expect(s >= 0 && f[s] >= 0, "seed is outside")
                let d = ijk(q) &- ijk(s); try expect(abs(Float(d.x * d.x + d.y * d.y + d.z * d.z) - best) < 1e-3, "seed is nearest")
            }
        },
        Check("analysis.molsurface.protein") {
            // A real protein-sized input stays fast and closed (lattice of 3000 atoms).
            var pos: [Vec3] = []
            for i in 0..<15 { for j in 0..<15 { for k in 0..<14 { pos.append(Vec3(Double(i) * 1.5, Double(j) * 1.5, Double(k) * 1.5)) } } }
            let t0 = Date()
            let res = try MolecularSurface.compute(positions: pos, radii: Array(repeating: 1.7, count: pos.count), kind: .ses).need("ses")
            let dt = Date().timeIntervalSince(t0)
            print(String(format: "    %d atoms: SES %.0f Å², spacing %.2f Å, %d triangles in %.2f s", pos.count, res.area, res.spacing, res.mesh.indices.count / 3, dt))
            try expect(dt < 10, "time \(dt)")
            try expect(res.nearestAtom.count == res.mesh.vertices.count, "per-vertex atoms")
            // A probe can't enter a 1.5 Å lattice: the SES is a rounded box, area close to the box's.
            let side = 14 * 1.5 + 2 * 1.7, sideZ = 13 * 1.5 + 2 * 1.7
            let box = 2 * (side * side + 2 * side * sideZ)
            try expect(res.area < box * 1.05 && res.area > box * 0.8, "area \(res.area) vs box \(box)")
        },
        Check("analysis.protein.recordsFollowMDFrames") {
            // Residues come from the PDB records by position; a moved frame (MD) falls back to the record order.
            let text = try String(contentsOf: testDataURL("io/pdb_4hhb_ab.pdb"), encoding: .utf8)
            let m = try MolecularFileLoader.load(text: text).molecules.first.need("pdb")
            let rec = PDBProteinRecords.parseAny(text)
            let still = ProteinAnalysis.analyze(m, records: rec)
            var moved = m
            for i in moved.atoms.indices { moved.atoms[i].position += Vec3(0.31, -0.2, 0.17) * Double(i % 7) }
            let md = ProteinAnalysis.analyze(moved, records: rec)
            try expect(!still.residues.isEmpty && md.residues.count == still.residues.count, "\(md.residues.count) vs \(still.residues.count)")
            try expect(Set(md.residues.map(\.chain)) == Set(still.residues.map(\.chain)), "chains kept")
        },
        Check("analysis.molsurface.colouring") {
            try expect(MolecularSurface.hydropathy("ile") == 4.5 && MolecularSurface.hydropathy("ARG") == -4.5 && MolecularSurface.hydropathy("HOH") == nil)
            let phi = MolecularSurface.coulombPotential(at: [SIMD3(0, 0, 2), SIMD3(0, 0, -2)], positions: [Vec3(0, 0, 1), Vec3(0, 0, -1)], charges: [1, -1])
            try expect(phi[0] > 0 && phi[1] < 0 && abs(phi[0] + phi[1]) < 1e-5, "\(phi)")
            try expect(MolecularSurface.coulombPotential(at: [SIMD3(0, 0, 0)], positions: [.zero], charges: [0]) == [0], "no charges")
        },
    ]
}

private extension Optional {
    func need(_ what: String) throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing \(what)") }
        return v
    }
}
