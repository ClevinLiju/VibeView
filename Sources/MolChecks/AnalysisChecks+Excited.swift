import Foundation
import simd
import MolCore
@testable import MolIO
@testable import MolAnalysis

// Excited-state densities (NTOs, hole/electron/difference) and total/spin densities.

private func orca(_ name: String) -> URL { testDataURL("io/orca/\(name)") }

/// ∫ grid dV in Bohr³ (grid values are per Bohr³, spacing in Å).
private func integral(_ g: VolumeGrid) -> Double {
    let dv = abs(simd_dot(g.axes[0], simd_cross(g.axes[1], g.axes[2]))) * pow(PhysConst.angstromToBohr, 3)
    return g.values.reduce(0) { $0 + Double($1) } * dv
}

extension Checks {
    // Each body is a function: Xcode 16's type checker gives up on these closures inside one array literal.
    static let analysisExcited: [Check] = [
        Check("analysis.excited.orcaAmplitudes", excited_analysis_excited_orcaAmplitudes),
        Check("analysis.excited.ntoAndDensities", excited_analysis_excited_ntoAndDensities),
        Check("analysis.progress", excited_analysis_progress),
        Check("analysis.excited.jacobi", excited_analysis_excited_jacobi),
        Check("analysis.excited.spinDensity", excited_analysis_excited_spinDensity),
    ]

    private static func excited_analysis_excited_orcaAmplitudes() throws {
        let out = try OrcaOutput.parse(String(contentsOf: orca("h2co_tddft.out"), encoding: .utf8))
        let s = out.result.excitedStates
        try expect(!s.isEmpty, "states")
        let a = try (s[0].amplitudes).orThrow("amplitudes")
        // "7a -> 8a : 0.998017 (c= -0.99900782)": ORCA counts from 0, the orbital list from 1.
        try expect(a.count == 1 && a[0].from == 8 && a[0].to == 9 && a[0].spin == nil, "\(a)")
        try expect(abs(a[0].coefficient + 0.99900782) < 1e-8, "c kept with its sign")
        // Weight-only lines fall back to sqrt(weight).
        let w = OrcaOutput.amplitudes([OrcaTransition(from: "3b", to: "5b", weight: 0.25)], unrestricted: true)
        try expect(w == [ExcitationAmplitude(from: 4, to: 6, coefficient: 0.5, spin: .beta)], "\(String(describing: w))")
    }

    private static func excited_analysis_excited_ntoAndDensities() throws {
        guard let wf = try MoldenFile.read(url: orca("h2co_tddft.molden.input")).wavefunction else { throw CheckFailure(description: "no wf") }
        // Single pair: the hole NTO is the HOMO (MO 8), the electron NTO the LUMO (MO 9), weight 1.
        let one = try ExcitedStateDensities.analyse(wf, amplitudes: [ExcitationAmplitude(from: 8, to: 9, coefficient: -0.999)]).orThrow("analysis")
        try expect(one.pairs.count == 1 && abs(one.pairs[0].weight - 1) < 1e-9)
        let homo = Array(wf.alpha.orbital(7)), lumo = Array(wf.alpha.orbital(8))
        let dh = zip(one.pairs[0].hole, homo).map { abs(abs($0) - abs($1)) }.max() ?? 1
        let de = zip(one.pairs[0].electron, lumo).map { abs(abs($0) - abs($1)) }.max() ?? 1
        try expect(dh < 1e-9 && de < 1e-9, "NTOs are the MOs \(dh) \(de)")
        // Two pairs from one hole: SVD gives one NTO pair with weight 1 whose electron mixes both virtuals.
        let mix = try ExcitedStateDensities.analyse(wf, amplitudes: [ExcitationAmplitude(from: 8, to: 9, coefficient: 0.6),
                                                                     ExcitationAmplitude(from: 8, to: 10, coefficient: 0.3)]).orThrow("mix")
        try expect(mix.pairs.count == 1 && abs(mix.pairs[0].weight - 1) < 1e-9, "rank one \(mix.pairs.map(\.weight))")
        // Independent pairs keep their shares: c² = 0.36 and 0.09 → 0.8 and 0.2.
        let two = try ExcitedStateDensities.analyse(wf, amplitudes: [ExcitationAmplitude(from: 8, to: 9, coefficient: 0.6),
                                                                     ExcitationAmplitude(from: 7, to: 10, coefficient: 0.3)]).orThrow("two")
        try expect(two.pairs.count == 2 && abs(two.pairs[0].weight - 0.8) < 1e-9 && abs(two.pairs[1].weight - 0.2) < 1e-9, "\(two.pairs.map(\.weight))")
        try expect(abs(two.printedFraction - 0.9) < 1e-9, "Gaussian-style ½ normalisation read as 90 % printed: \(two.printedFraction)")
        // Densities: hole and electron each hold one electron, the difference integrates to zero.
        let grid = WavefunctionSurfaces.defaultGrid(wf, padding: 5, spacing: 0.18)
        let h = try ExcitedStateDensities.densityGrid(two, wf, kind: .hole, grid: grid).orThrow("hole")
        let e = try ExcitedStateDensities.densityGrid(two, wf, kind: .electron, grid: grid).orThrow("electron")
        let d = try ExcitedStateDensities.densityGrid(two, wf, kind: .difference, grid: grid).orThrow("difference")
        let (ih, ie, id) = (integral(h), integral(e), integral(d))
        print(String(format: "    ∫hole %.3f, ∫electron %.3f, ∫difference %.4f", ih, ie, id))
        try expect(abs(ih - 1) < 0.05 && abs(ie - 1) < 0.05 && abs(id) < 0.05, "integrals")
        try expect(h.values.allSatisfy { $0 >= -1e-7 } && d.values.contains { $0 < 0 } && d.values.contains { $0 > 0 }, "signs")
        let ch = try ExcitedStateDensities.centroid(h).orThrow("ch"), ce = try ExcitedStateDensities.centroid(e).orThrow("ce")
        print(String(format: "    hole–electron centroid distance %.3f Å", simd_length(ce - ch)))
        try expect(simd_length(ce - ch) < 3, "a local valence excitation")
        let nto = try ExcitedStateDensities.ntoGrid(two, wf, pair: 0, electron: true, grid: grid).orThrow("nto")
        try expect(abs(integral(VolumeGrid(origin: nto.origin, axes: nto.axes, counts: nto.counts, values: nto.values.map { $0 * $0 })) - 1) < 0.05, "NTO normalised")
        // Out-of-range MOs are refused rather than crashing.
        try expect(ExcitedStateDensities.analyse(wf, amplitudes: [ExcitationAmplitude(from: 8, to: 9999, coefficient: 1)]) == nil, "bad MO")
    }

    private static func excited_analysis_progress() throws {
        // Grid work reports progress up to 100 % and stops early (nil) when cancelled through it.
        guard let wf = try MoldenFile.read(url: orca("h2co_tddft.molden.input")).wavefunction else { throw CheckFailure(description: "no wf") }
        let grid = WavefunctionSurfaces.defaultGrid(wf, padding: 4, spacing: 0.2)
        let p = GridProgress()
        try expect(p.fraction == nil, "no fraction before work starts")
        let g = WavefunctionSurfaces.orbitalGrid(wf, mo: 7, grid: grid, progress: p)
        try expect(g != nil && p.fraction == 1, "orbital grid reaches 100 % (\(String(describing: p.fraction)))")
        let d = GridProgress()
        _ = WavefunctionSurfaces.fileDensityGrid(wf, spin: false, grid: grid, progress: d)
        try expect(d.fraction == 1, "density grid reaches 100 %")
        let c = GridProgress(); c.cancel()
        try expect(WavefunctionSurfaces.orbitalGrid(wf, mo: 7, grid: grid, progress: c) == nil, "cancelled orbital")
        try expect(WavefunctionSurfaces.fileDensityGrid(wf, spin: false, grid: grid, progress: c) == nil, "cancelled density")
        // Surfaces: staged progress ends at 100 %; cancelled returns nil.
        let s = GridProgress()
        let res = MolecularSurface.compute(positions: [Vec3(-1, 0, 0), Vec3(1, 0, 0)], radii: [1.6, 1.6], kind: .ses, progress: s)
        try expect(res != nil && abs((s.fraction ?? 0) - 1) < 1e-9, "surface reaches 100 % (\(String(describing: s.fraction)))")
        try expect(MolecularSurface.compute(positions: [.zero], radii: [1.7], kind: .ses, progress: c) == nil, "cancelled surface")
    }

    private static func excited_analysis_excited_jacobi() throws {
        let m: [Double] = [4, 1, 0.5, 1, 3, 0.2, 0.5, 0.2, 1]
        let (vals, vecs) = ExcitedStateDensities.jacobiEigen(m, n: 3)
        try expect(vals[0] >= vals[1] && vals[1] >= vals[2], "descending")
        for k in 0..<3 {
            let v = (0..<3).map { vecs[$0 * 3 + k] }
            for r in 0..<3 {
                let mv = (0..<3).reduce(0.0) { $0 + m[r * 3 + $1] * v[$1] }
                try expect(abs(mv - vals[k] * v[r]) < 1e-10, "eigenpair \(k)")
            }
        }
    }

    private static func excited_analysis_excited_spinDensity() throws {
        guard let wf = try MoldenFile.read(url: orca("oh_uhf.molden.input")).wavefunction else { throw CheckFailure(description: "no wf") }
        try expect(WavefunctionSurfaces.hasSpin(wf), "OH radical has a spin density")
        let grid = WavefunctionSurfaces.defaultGrid(wf, padding: 5, spacing: 0.15)
        let spin = try WavefunctionSurfaces.fileDensityGrid(wf, spin: true, grid: grid).orThrow("spin")
        let total = try WavefunctionSurfaces.fileDensityGrid(wf, spin: false, grid: grid).orThrow("total")
        let (s, t) = (integral(spin), integral(total))
        print(String(format: "    OH: ∫spin %.3f (1 unpaired electron), ∫total %.2f (%d electrons)", s, t, wf.alphaElectrons + wf.betaElectrons))
        try expect(abs(s - 1) < 0.05, "spin integral \(s)")
        // The O 1s cusp is too sharp for a 0.15 Å grid, so the total comes out a few per cent low.
        try expect(abs(t - Double(wf.alphaElectrons + wf.betaElectrons)) / t < 0.08, "total integral \(t)")
        guard let closed = try MoldenFile.read(url: orca("h2co_tddft.molden.input")).wavefunction else { throw CheckFailure(description: "no wf") }
        try expect(!WavefunctionSurfaces.hasSpin(closed), "closed shell has none")
    }
}

private extension Optional {
    func orThrow(_ what: String) throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing \(what)") }
        return v
    }
}
