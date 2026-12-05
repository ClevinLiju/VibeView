import Foundation
import MolSIMD
import MolCore
import MolIO
import MolAnalysis

// Density surfaces (total, ESP-mapped, spin) and the per-spin density of states used by the Linux Orbitals tab.

private func orca(_ name: String) -> URL { testDataURL("io/orca/\(name)") }

extension Checks {
    static let analysisDensity: [Check] = [
        Check("analysis.density.totalAndESP") {
            guard let wf = try MoldenFile.read(url: orca("h2co_tddft.molden.input")).wavefunction else { throw CheckFailure(description: "no wf") }
            try expect(DensitySurface.missingOccupiedOrbitals(wf) == 0)
            try expect(!DensitySurface.hasSpin(wf))
            let tot = try DensitySurface.compute(wf, kind: .total, quality: .draft).need("total")
            try expect(tot.meshes.count == 1 && tot.triangleCount > 100 && tot.espRange == nil, "\(tot.triangleCount)")
            let esp = try DensitySurface.compute(wf, kind: .esp, quality: .draft).need("esp")
            let m = esp.meshes[0]
            try expect(m.vertexColors?.count == m.vertices.count && m.vertexScalars?.count == m.vertices.count)
            let r = try esp.espRange.need("range")
            try expect(abs(r.lowerBound + r.upperBound) < 1e-12 && r.upperBound > 0, "\(r)")
            // Formaldehyde: negative near O, positive near the hydrogens.
            let lo = try esp.espMin.need("min"), hi = try esp.espMax.need("max")
            try expect(lo < -0.01 && hi > 0.01, "esp \(lo) … \(hi)")
            let pos = WavefunctionSurfaces.atomPositions(wf)
            let o = try wf.atomicNumbers.firstIndex(of: 8).need("O")
            let s = m.vertexScalars!
            let k = m.vertices.indices.min { simd_distance(Vec3(m.vertices[$0]), pos[o]) < simd_distance(Vec3(m.vertices[$1]), pos[o]) }!
            try expect(s[k] < 0, "ESP next to O \(s[k])")
            // Lower isovalue: larger surface.
            let big = try DensitySurface.compute(wf, kind: .total, isovalue: 0.0005, quality: .draft).need("big")
            let ext = { (x: DensitySurface.Output) in x.meshes[0].vertices.map { simd_length(SIMD3<Double>($0)) }.max() ?? 0 }
            try expect(ext(big) > ext(tot), "\(ext(big)) vs \(ext(tot))")
            do { _ = try DensitySurface.compute(wf, kind: .spin); throw CheckFailure(description: "closed shell spin density accepted") }
            catch let f as DensitySurface.Failure { try expect(f == .noSpin) }
        },
        Check("analysis.density.spinAndCancel") {
            guard let wf = try MoldenFile.read(url: orca("oh_uhf.molden.input")).wavefunction else { throw CheckFailure(description: "no wf") }
            try expect(DensitySurface.hasSpin(wf))
            let spin = try DensitySurface.compute(wf, kind: .spin, quality: .draft).need("spin")
            try expect(spin.meshes.contains { $0.sign == .positive && $0.triangleCount > 50 }, "α excess lobe")
            // The density integrates to the electron count; the spin density to nα − nβ.
            let g = try DensitySurface.densityGrid(wf, kind: .spin, quality: .normal).need("grid")
            let dv = abs(simd_dot(g.axes[0], simd_cross(g.axes[1], g.axes[2]))) * pow(PhysConst.angstromToBohr, 3)
            let n = g.values.reduce(0) { $0 + Double($1) } * dv
            try expect(abs(n - Double(wf.alphaElectrons - wf.betaElectrons)) < 0.05, "∫ spin density \(n)")
            try expect(try DensitySurface.compute(wf, kind: .total, isCancelled: { true }) == nil)
        },
        Check("analysis.density.dosChannels") {
            let infos = [OrbitalInfo(index: 1, energy: -0.6, occupied: true), OrbitalInfo(index: 2, energy: -0.3, occupied: true),
                         OrbitalInfo(index: 3, energy: 0.05, occupied: false)]
            let r = DensityOfStates.channels(infos, fwhmEV: 0.4, rangeEV: -25...8, pointCount: 6000)
            try expect(r.count == 1 && r[0].spin == .restricted)
            let dx = r[0].total.points[1].x - r[0].total.points[0].x
            let area = r[0].total.points.reduce(0) { $0 + $1.y } * dx, occ = r[0].occupied.points.reduce(0) { $0 + $1.y } * dx
            try expect(abs(area - 6) < 0.02 && abs(occ - 4) < 0.02, "areas \(area) \(occ)")
            try expect(abs(try r[0].homoEV.need("homo") - (-0.3 * PhysConst.hartreeToEV)) < 1e-9)
            let u = infos.map { var o = $0; o.spin = .alpha; return o } + [OrbitalInfo(index: 1, energy: -0.55, occupied: true, spin: .beta),
                                                                          OrbitalInfo(index: 2, energy: -0.1, occupied: false, spin: .beta)]
            let c = DensityOfStates.channels(u, fwhmEV: 0.3, pointCount: 500)
            try expect(c.count == 2 && c[0].spin == .alpha && c[1].spin == .beta)
            try expect(c[0].total.points.first?.x == c[1].total.points.first?.x, "shared range")
            let csv = DensityOfStates.csv(c).split(separator: "\n")
            try expect(csv.count == 501 && csv[0] == "energy_eV,alpha_total,alpha_occupied,alpha_virtual,beta_total,beta_occupied,beta_virtual", "\(csv.first ?? "")")
            try expect(csv[1].split(separator: ",").count == 7)
        },
    ]
}

fileprivate extension Optional {
    func need(_ what: String) throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing \(what)") }
        return v
    }
}
