import Foundation
import simd
import MolCore
import MolIO
import MolAnalysis

// GPU (Metal) orbital and density grids against the double-precision CPU path. The GPU is only used when it
// draws the same picture: near the isovalue the values agree to 1e-4 of the isovalue, the isosurfaces have the
// same triangles (vertices within 0.001 Å), and nowhere does a value differ by more than 5e-5 of the grid's peak
// (the largest single-precision differences sit at the nuclei, where steep core functions peak far above any isovalue).

private func gpuWF(_ path: String) throws -> Wavefunction {
    guard let wf = try MoldenFile.read(url: testDataURL(path)).wavefunction else { throw CheckFailure(description: "no wavefunction in \(path)") }
    return wf
}

private func msSince(_ t0: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e6 }

/// max |a − b| / max |b| over the grid.
private func relDiff(_ a: VolumeGrid, _ b: VolumeGrid) -> Double {
    var d: Float = 0, m: Float = 0
    for k in b.values.indices { d = max(d, abs(a.values[k] - b.values[k])); m = max(m, abs(b.values[k])) }
    return m > 0 ? Double(d / m) : Double(d)
}

/// Largest |a − b| / iso over the points that lie near the surface (iso/2 ≤ |b| ≤ 2·iso).
private func nearIsoDiff(_ a: VolumeGrid, _ b: VolumeGrid, iso: Double) -> Double {
    let lo = Float(iso / 2), hi = Float(iso * 2)
    var d: Float = 0
    for k in b.values.indices where abs(b.values[k]) >= lo && abs(b.values[k]) <= hi { d = max(d, abs(a.values[k] - b.values[k])) }
    return Double(d) / iso
}

/// Same triangle count, and every GPU vertex within `tol` Å of a CPU vertex (meshes come out in the same order).
private func sameSurface(_ a: VolumeGrid, _ b: VolumeGrid, iso: Double, label: String) throws {
    for sgn in [1.0, -1.0] {
        let ma = MarchingCubes.extract(grid: a, isovalue: sgn * iso), mb = MarchingCubes.extract(grid: b, isovalue: sgn * iso)
        try expect(ma.indices.count == mb.indices.count, "\(label) iso \(sgn * iso): \(ma.indices.count / 3) vs \(mb.indices.count / 3) triangles")
        var worst: Float = 0
        for k in ma.vertices.indices where k < mb.vertices.count { worst = max(worst, simd_length(ma.vertices[k] - mb.vertices[k])) }
        try expect(worst < 1e-3, "\(label) iso \(sgn * iso): vertices move \(worst) Å")
    }
}

extension Checks {
    static let analysisGPU: [Check] = [
        Check("analysis.gpu.orbitalsMatchCPU") {
            guard GPUOrbitalGrid.isAvailable else { print("    SKIP (no Metal device)"); return }
            // The fixtures are small; force the GPU for them (normally only bigger grids use it).
            let savedMin = GPUOrbitalGrid.minimumWork
            GPUOrbitalGrid.minimumWork = 0
            defer { GPUOrbitalGrid.minimumWork = savedMin }
            for (path, quality) in [("analysis/water_sto3g.molden", OrbitalGridQuality.normal), ("analysis/water_tzvp.molden", .high),
                                    ("io/orca/h2co_tddft.molden.input", .high), ("analysis/oh_uhf_svp.molden", .normal)] {
                let wf = try gpuWF(path)
                let ev = OrbitalEvaluator(wavefunction: wf)
                let spec = GridSpec.adaptive(wf, quality: quality)
                for mo in [wf.homoIndex!, wf.homoIndex! + 1, 0] {
                    let c = Array(wf.alpha.orbital(mo))
                    var t0 = DispatchTime.now()
                    guard let g = ev.evaluateOrbitalFast(c, on: spec) else { throw CheckFailure(description: "gpu nil") }
                    let tg = msSince(t0); t0 = DispatchTime.now()
                    guard let r = ev.cpuEvaluateOrbitalFast(c, on: spec) else { throw CheckFailure(description: "cpu nil") }
                    let tc = msSince(t0)
                    let d = relDiff(g, r)
                    if mo == wf.homoIndex! {
                        print(String(format: "    %@ MO %d, %d pts: GPU %.1f ms, CPU %.1f ms (%.0fx), max rel diff %.1e, near iso %.1e",
                                     (path as NSString).lastPathComponent, mo, spec.pointCount, tg, tc, tc / max(tg, 0.01), d, nearIsoDiff(g, r, iso: 0.05)))
                    }
                    try expect(d < 5e-5, "\(path) MO \(mo): rel diff \(d)")
                    if mo != 0 {
                        try expect(nearIsoDiff(g, r, iso: 0.05) < 1e-4, "\(path) MO \(mo): near-iso diff \(nearIsoDiff(g, r, iso: 0.05))")
                        try sameSurface(g, r, iso: 0.05, label: "\(path) MO \(mo)")
                    }
                }
            }
        },
        Check("analysis.gpu.densitiesMatchCPU") {
            guard GPUOrbitalGrid.isAvailable else { print("    SKIP (no Metal device)"); return }
            let savedMin = GPUOrbitalGrid.minimumWork
            GPUOrbitalGrid.minimumWork = 0
            defer { GPUOrbitalGrid.minimumWork = savedMin }
            for path in ["io/orca/h2co_tddft.molden.input", "analysis/oh_uhf_svp.molden", "analysis/water_tzvp.molden"] {
                let wf = try gpuWF(path)
                let ev = OrbitalEvaluator(wavefunction: wf)
                let spec = GridSpec.adaptive(wf, quality: .normal)
                let nA = wf.alphaElectrons, nB = wf.betaElectrons, bset = wf.beta ?? wf.alpha
                let a = (0..<nA).map { Array(wf.alpha.orbital($0)) }, b = (0..<nB).map { Array(bset.orbital($0)) }
                let total = OrbitalEvaluator.Field.orbitalDensity(orbitals: a + b, weights: Array(repeating: 1, count: nA + nB))
                let spin = OrbitalEvaluator.Field.orbitalDensity(orbitals: a + b, weights: Array(repeating: 1, count: nA) + Array(repeating: -1, count: nB))
                var t0 = DispatchTime.now()
                guard let g = ev.evaluate(total, on: spec) else { throw CheckFailure(description: "gpu nil") }
                let tg = msSince(t0); t0 = DispatchTime.now()
                guard let r = ev.cpuEvaluate(total, on: spec) else { throw CheckFailure(description: "cpu nil") }
                let tc = msSince(t0)
                // Density spans ~6 orders of magnitude; compare where it is drawn (iso 0.002) and in relative terms.
                let d = relDiff(g, r)
                print(String(format: "    %@ density (%d orbitals), %d pts: GPU %.1f ms, CPU %.1f ms (%.0fx), max rel diff %.1e",
                             (path as NSString).lastPathComponent, nA + nB, spec.pointCount, tg, tc, tc / max(tg, 0.01), d))
                try expect(d < 5e-5, "\(path) density rel diff \(d)")
                try expect(nearIsoDiff(g, r, iso: 0.002) < 1e-4, "\(path) density near-iso diff \(nearIsoDiff(g, r, iso: 0.002))")
                try sameSurface(g, r, iso: 0.002, label: "\(path) density")
                if nA != nB {
                    guard let gs = ev.evaluate(spin, on: spec), let rs = ev.cpuEvaluate(spin, on: spec) else { throw CheckFailure(description: "spin nil") }
                    try expect(relDiff(gs, rs) < 1e-4, "\(path) spin rel diff \(relDiff(gs, rs))")
                    try sameSurface(gs, rs, iso: 0.004, label: "\(path) spin")
                }
                // Density matrix P = Σ_occ c cᵀ (written as orbitals on the GPU via an eigendecomposition).
                let n = ev.functionCount
                var p = [Double](repeating: 0, count: n * n)
                for o in a + b { for i in 0..<n where o[i] != 0 { for j in 0..<n { p[i * n + j] += o[i] * o[j] } } }
                guard let gp = ev.evaluate(.densityMatrix(p), on: spec) else { throw CheckFailure(description: "P nil") }
                try expect(relDiff(gp, r) < 5e-5, "\(path) density matrix rel diff \(relDiff(gp, r))")
            }
        },
        Check("analysis.gpu.cancelAndFallback") {
            guard GPUOrbitalGrid.isAvailable else { print("    SKIP (no Metal device)"); return }
            let savedMin = GPUOrbitalGrid.minimumWork
            GPUOrbitalGrid.minimumWork = 0
            defer { GPUOrbitalGrid.minimumWork = savedMin }
            let wf = try gpuWF("analysis/water_tzvp.molden")
            let ev = OrbitalEvaluator(wavefunction: wf)
            let spec = GridSpec.adaptive(wf, quality: .ultra)
            // Cancelled before the first slab: nil, not a partial grid.
            try expect(ev.evaluate(.orbital(Array(wf.alpha.orbital(0))), on: spec, isCancelled: { true }) == nil, "cancelled")
            // Progress reaches 100 %.
            let p = GridProgress()
            _ = ev.evaluate(.orbital(Array(wf.alpha.orbital(1))), on: spec, progress: p)
            try expect(p.fraction == 1, "progress \(String(describing: p.fraction))")
            // Small grids stay on the CPU unless forced (same values as cpuEvaluate).
            GPUOrbitalGrid.minimumWork = savedMin
            let tiny = GridSpec.adaptive(wf, quality: .draft)
            try expect(tiny.pointCount * ev.functionCount < savedMin, "draft water is below the GPU size")
            try expect(ev.evaluate(.orbital(Array(wf.alpha.orbital(3))), on: tiny)?.values == ev.cpuEvaluate(.orbital(Array(wf.alpha.orbital(3))), on: tiny)?.values, "small grid on CPU")
            GPUOrbitalGrid.minimumWork = 0
            // Switched off: the CPU path gives the same grid as cpuEvaluate.
            GPUOrbitalGrid.isEnabled = false
            defer { GPUOrbitalGrid.isEnabled = true }
            let small = GridSpec.adaptive(wf, quality: .draft)
            try expect(ev.evaluate(.orbital(Array(wf.alpha.orbital(2))), on: small)?.values == ev.cpuEvaluate(.orbital(Array(wf.alpha.orbital(2))), on: small)?.values, "fallback")
        },
    ]
}
