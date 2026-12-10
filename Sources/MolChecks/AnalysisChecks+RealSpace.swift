import Foundation
import MolSIMD
import MolCore
import MolIO
import MolAnalysis

// ELF and NCI (RealSpaceAnalysis, DensityFields). Fixtures: ORCA formaldehyde (def2-SVP, d functions) and an ORCA 7.0.0
// B3LYP-D3BJ/def2-SVP water dimer optimisation (water_dimer_b3lyp_svp.inp), H3 donating to O4.

private func rsWF(_ path: String) throws -> Wavefunction {
    guard let wf = try MoldenFile.read(url: testDataURL(path)).wavefunction else { throw CheckFailure(description: "no wavefunction in \(path)") }
    return wf
}

extension Checks {
    static let analysisRealSpace: [Check] = [
        Check("analysis.realspace.gradientsAnalytic") {
            // ∇ρ and τ from analytic basis gradients agree with central differences of ρ and of the orbitals.
            let wf = try rsWF("io/orca/h2co_tddft.molden.input")
            let ev = OrbitalEvaluator(wavefunction: wf)
            let occ = (0..<wf.alphaElectrons).map { Array(wf.alpha.orbital($0)) }
            let pts: [Vec3] = [Vec3(0.3, -0.4, 0.9), Vec3(-0.8, 0.5, -1.2), Vec3(0.05, 1.1, 0.4), Vec3(1.6, 0.2, -0.3)]
            let h = 1e-4
            for p in pts {
                let f = ev.cpuFields(orbitals: occ, atBohr: [p])[0]
                for (axis, comp) in [(Vec3(h, 0, 0), f.grad.x), (Vec3(0, h, 0), f.grad.y), (Vec3(0, 0, h), f.grad.z)] {
                    let fd = (ev.cpuFields(orbitals: occ, atBohr: [p + axis])[0].rho - ev.cpuFields(orbitals: occ, atBohr: [p - axis])[0].rho) / (2 * h)
                    try expect(abs(fd - comp) < 1e-6 * max(1, abs(comp)), "∂ρ at \(p): analytic \(comp) vs FD \(fd)")
                }
                // τ = ½ Σ |∇ψ|² from the orbital values.
                var tau = 0.0
                for c in occ {
                    var g = Vec3.zero
                    for (k, e) in [Vec3(h, 0, 0), Vec3(0, h, 0), Vec3(0, 0, h)].enumerated() {
                        g[k] = (ev.values(coefficients: c, atBohr: [p + e])[0] - ev.values(coefficients: c, atBohr: [p - e])[0]) / (2 * h)
                    }
                    tau += 0.5 * simd_dot(g, g)
                }
                try expect(abs(tau - f.tau) < 1e-6 * max(1, tau), "τ at \(p): analytic \(f.tau) vs FD \(tau)")
            }
        },
        Check("analysis.realspace.gridMatchesReference") {
            // Windows evaluates the fields on the CPU line by line (basis gradients + one product per line, all cores);
            // they match the point-by-point double-precision reference at every grid point, closed and open shell.
            for path in ["io/orca/h2co_tddft.molden.input", "analysis/oh_uhf_svp.molden"] {
                let wf = try rsWF(path)
                let spec = GridSpec.automatic(around: WavefunctionSurfaces.atomPositions(wf), padding: 2.5, spacing: 0.3, maxPoints: 20_000)
                let t0 = Date()
                guard let g = RealSpaceAnalysis.fields(wf, grid: spec) else { throw CheckFailure(description: "grid nil") }
                let tg = Date().timeIntervalSince(t0)
                let ev = OrbitalEvaluator(wavefunction: wf)
                var pts: [Vec3] = []
                for i in 0..<spec.counts[0] { for j in 0..<spec.counts[1] { for k in 0..<spec.counts[2] { pts.append(spec.point(i, j, k) * PhysConst.angstromToBohr) } } }
                let bset = wf.beta ?? wf.alpha
                let sets = [(0..<wf.alphaElectrons).map { Array(wf.alpha.orbital($0)) }, (0..<wf.betaElectrons).map { Array(bset.orbital($0)) }]
                let t1 = Date()
                for s in 0..<2 {
                    let ref = ev.cpuFields(orbitals: sets[s], atBohr: pts)
                    func rel(_ a: [Float], _ b: [Double]) -> Double {
                        var d = 0.0, m = 0.0
                        for k in b.indices { d = max(d, abs(Double(a[k]) - b[k])); m = max(m, abs(b[k])) }
                        return d / max(m, 1e-12)
                    }
                    for (name, a, b) in [("ρ", g.rho[s], ref.map(\.rho)), ("∂xρ", g.gx[s], ref.map(\.grad.x)), ("∂yρ", g.gy[s], ref.map(\.grad.y)),
                                         ("∂zρ", g.gz[s], ref.map(\.grad.z)), ("τ", g.tau[s], ref.map(\.tau))] {
                        try expect(rel(a, b) < 1e-5, "\(path) spin \(s) \(name) rel diff \(rel(a, b))")
                    }
                }
                print(String(format: "    %@: %d points, grid %.1f ms, point-by-point reference %.0f ms", (path as NSString).lastPathComponent,
                             spec.pointCount, tg * 1000, Date().timeIntervalSince(t1) * 1000))
            }
            // Cancelled: nil.
            let wf = try rsWF("io/orca/h2co_tddft.molden.input")
            let spec = GridSpec.automatic(around: WavefunctionSurfaces.atomPositions(wf), padding: 2.5, spacing: 0.3, maxPoints: 20_000)
            try expect(RealSpaceAnalysis.fields(wf, grid: spec, isCancelled: { true }) == nil, "cancel")
        },
        Check("analysis.realspace.elf") {
            let wf = try rsWF("io/orca/h2co_tddft.molden.input")
            let spec = GridSpec.automatic(around: WavefunctionSurfaces.atomPositions(wf), padding: 3, spacing: 0.12, maxPoints: 400_000)
            // One doubly occupied orbital: τ = |∇ρ|²/8ρ (von Weizsäcker), so ELF = 1 wherever there is density.
            var one = wf
            one.alpha.occupiedCount = 1
            one.betaElectronCount = 1
            guard let f1 = RealSpaceAnalysis.fields(one, grid: spec) else { throw CheckFailure(description: "nil") }
            let e1 = RealSpaceAnalysis.elf(f1)
            var lo: Float = 1
            for k in e1.values.indices where f1.rho[0][k] + f1.rho[1][k] > 2e-3 { lo = min(lo, e1.values[k]) }
            try expect(lo > 0.999, "single orbital ELF ≥ 0.999, got \(lo)")
            // Tails fade: nothing above 0.5 where ρ < 5e-4 (the raw function goes to 1 there).
            try expect(e1.values.indices.allSatisfy { f1.rho[0][$0] + f1.rho[1][$0] >= 5e-4 || e1.values[$0] == 0 }, "faded tails")
            let raw = RealSpaceAnalysis.elf(f1, fade: 0)
            try expect(raw.values.contains { $0 > 0.99 } && raw.values.count == e1.values.count, "raw ELF available")
            // Formaldehyde: ELF in (0, 1]; high (> 0.85) somewhere between C and O and on the oxygen's far side (lone pairs).
            guard let f = RealSpaceAnalysis.fields(wf, grid: spec) else { throw CheckFailure(description: "nil") }
            let e = RealSpaceAnalysis.elf(f)
            try expect(e.values.allSatisfy { $0 >= 0 && $0 <= 1.0001 }, "range")
            let pos = WavefunctionSurfaces.atomPositions(wf)
            let el = wf.atomicNumbers
            let c = pos[el.firstIndex(of: 6)!], o = pos[el.firstIndex(of: 8)!]
            let u = simd_normalize(o - c)
            let lonePair = o + 0.6 * u            // beyond O, away from C
            // Largest ELF in a small ball around each probe point.
            func peak(_ p: Vec3, _ r: Double = 0.35) -> Float {
                var best: Float = 0
                for i in 0..<spec.counts[0] { for j in 0..<spec.counts[1] { for k in 0..<spec.counts[2] {
                    if simd_length(spec.point(i, j, k) - p) < r { best = max(best, e.values[(i * spec.counts[1] + j) * spec.counts[2] + k]) }
                } } }
                return best
            }
            let pLP = peak(lonePair, 0.5), pBond = peak((c + o) / 2)
            print(String(format: "    ELF peak: O lone-pair region %.3f, C–O bond region %.3f", pLP, pBond))
            try expect(pLP > 0.85, "lone pair ELF \(pLP)")
            try expect(pBond > 0.7, "bond ELF \(pBond)")
        },
        Check("analysis.realspace.nciWaterDimer") {
            let wf = try rsWF("analysis/water_dimer_b3lyp_svp.molden")
            let pos = WavefunctionSurfaces.atomPositions(wf)
            let spec = GridSpec.automatic(around: pos, padding: 2.5, spacing: 0.1, maxPoints: 2_000_000)
            let t0 = Date()
            guard let f = RealSpaceAnalysis.fields(wf, grid: spec) else { throw CheckFailure(description: "nil") }
            let (s, sl) = RealSpaceAnalysis.nci(f)
            let m = RealSpaceAnalysis.nciSurface(s: s, signedRho: sl)
            print(String(format: "    %d points, %d triangles in %.0f ms", spec.pointCount, m.triangleCount, Date().timeIntervalSince(t0) * 1000))
            try expect(m.triangleCount > 50 && m.vertexColors?.count == m.vertices.count, "surface")
            // The H-bond H3···O4: vertices near the midpoint are attractive, sign(λ₂)ρ ≈ −0.02…−0.04 a.u.
            let mid = (pos[2] + pos[3]) / 2
            let near = m.vertices.indices.filter { simd_length(SIMD3<Double>(m.vertices[$0]) - mid) < 0.6 }
            try expect(!near.isEmpty, "a surface at the hydrogen bond")
            let vals = near.map { Double(m.vertexScalars![$0]) }
            let mean = vals.reduce(0, +) / Double(vals.count)
            print(String(format: "    H-bond disc: %d vertices, mean sign(λ2)ρ %.4f a.u.", near.count, mean))
            try expect(mean < -0.01 && mean > -0.06, "attractive H-bond: mean \(mean)")
            // Nothing drawn in covalent bonds (ρ > 0.05): no vertex at the O–H bond midpoints.
            for (a, b) in [(0, 1), (0, 2), (3, 4)] {
                let c = (pos[a] + pos[b]) / 2
                try expect(!m.vertices.contains { simd_length(SIMD3<Double>($0) - c) < 0.15 }, "no surface in the O–H bond \(a + 1)–\(b + 1)")
            }
            // λ₂ helper: diag(−3, 1, 2) rotated → −… middle eigenvalue 1.
            let R = simd_double3x3(simd_quatd(angle: 0.7, axis: simd_normalize(Vec3(1, 2, 3))))
            let A = R * simd_double3x3(diagonal: Vec3(-3, 1, 2)) * R.transpose
            try expectClose(RealSpaceAnalysis.middleEigenvalueForChecks(A), 1, tol: 1e-9)
        },
        Check("analysis.glycans.chitotriose") {
            // 1HEW: hen lysozyme with tri-N-acetylchitotriose (NAG B1–B3, β(1→4) links O4 → C1).
            let text = try readText(testDataURL("io/pdb_1hew_chitotriose.pdb"))
            let a = GlycanSymbols.analyze(pdb: try PDBFormat.parse(text))
            try expect(a.residues.count == 3 && a.residues.allSatisfy { $0.symbol.name == "GlcNAc" && $0.symbol.shape == .cube }, "\(a.residues.map(\.resName))")
            try expect(a.residues.map(\.seq) == [1, 2, 3] && a.residues.allSatisfy { $0.chain == "B" })
            try expect(a.links.map { [$0.0, $0.1] } == [[0, 1], [1, 2]], "links \(a.links)")
            // Ring centres ~4.5–5.5 Å apart along the chain; normals unit length.
            let d = simd_length(a.residues[0].center - a.residues[1].center)
            try expect(d > 4 && d < 6, "centre distance \(d)")
            try expect(a.residues.allSatisfy { abs(simd_length($0.normal) - 1) < 1e-9 && abs(simd_dot($0.normal, $0.axis)) < 1e-9 })
            try expect(GlycanSymbols.table["MAN"]?.shape == .sphere && GlycanSymbols.table["FUC"]?.shape == .cone && GlycanSymbols.table["SIA"]?.shape == .diamond)
        },
    ]
}
