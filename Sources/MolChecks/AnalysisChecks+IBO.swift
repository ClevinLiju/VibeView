import Foundation
import MolCore
import MolIO
@testable import MolAnalysis

// Intrinsic atomic and bond orbitals (IntrinsicOrbitals) on real ORCA wavefunctions.

private func iboWF(_ path: String) throws -> Wavefunction {
    guard let wf = try MoldenFile.read(url: testDataURL(path)).wavefunction else { throw CheckFailure(description: "no wavefunction in \(path)") }
    return wf
}

extension Checks {
    static let analysisIBO: [Check] = [
        Check("analysis.ibo.jacobiAngle", check_analysis_ibo_jacobiAngle),
        Check("analysis.ibo.iaoWater", check_analysis_ibo_iaoWater),
        Check("analysis.ibo.formaldehyde", check_analysis_ibo_formaldehyde),
        Check("analysis.ibo.valenceOnlyXTB", check_analysis_ibo_valenceOnlyXTB),
        Check("analysis.ibo.spanGuard", check_analysis_ibo_spanGuard),
        Check("analysis.ibo.openShellAndLimits", check_analysis_ibo_openShellAndLimits),
    ]
}

/// Deterministic generator so the angle check never flakes (SplitMix64).
private struct IBOSeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

extension Checks {
    static let analysisComposition: [Check] = [
        Check("analysis.orbital.composition", check_analysis_orbital_composition),
    ]
}

extension Checks {
    static let analysisPathOrbitals: [Check] = [
        Check("analysis.ibo.pathTracking", check_analysis_ibo_pathTracking),
    ]
}

extension Checks {
    static let analysisQuadratureSpeed: [Check] = [
        Check("analysis.quadrature.screenedEqualsFull", check_analysis_quadrature_screenedEqualsFull),
    ]
}

// Check bodies as separate functions: one array literal of long closures took the Xcode 26.3 compiler too long to type-check.
extension Checks {
    fileprivate static func check_analysis_ibo_jacobiAngle() throws {
            // Exponent 2: the analytic angle is the exact optimum (it beats a fine scan). Exponent 4: the formula keeps the
            // leading Fourier terms only, so it never makes things worse and lands close to the optimum; sweeps converge.
            var rng = IBOSeededRandom(seed: 7)
            for p in [2, 4] {
                for _ in 0..<20 {
                    let nA = 3, m = 4
                    var x = (0..<(nA * m)).map { _ in Double.random(in: -1...1, using: &rng) }
                    var y = (0..<(nA * m)).map { _ in Double.random(in: -1...1, using: &rng) }
                    // Orthonormalise the pair.
                    let nx = x.reduce(0) { $0 + $1 * $1 }.squareRoot(); x = x.map { $0 / nx }
                    let d = zip(x, y).reduce(0) { $0 + $1.0 * $1.1 }; y = zip(y, x).map { $0 - d * $1 }
                    let ny = y.reduce(0) { $0 + $1 * $1 }.squareRoot(); y = y.map { $0 / ny }
                    func f(_ phi: Double) -> Double {
                        let c = cos(phi), s = sin(phi)
                        var t = 0.0
                        for a in 0..<nA {
                            var pi = 0.0, pj = 0.0
                            for k in 0..<m { let u = c * x[a * m + k] + s * y[a * m + k], v = -s * x[a * m + k] + c * y[a * m + k]; pi += u * u; pj += v * v }
                            t += pow(pi, Double(p)) + pow(pj, Double(p))
                        }
                        return t
                    }
                    var qii = [Double](), qjj = [Double](), qij = [Double]()
                    for a in 0..<nA {
                        var ii = 0.0, jj = 0.0, ij = 0.0
                        for k in 0..<m { ii += x[a * m + k] * x[a * m + k]; jj += y[a * m + k] * y[a * m + k]; ij += x[a * m + k] * y[a * m + k] }
                        qii.append(ii); qjj.append(jj); qij.append(ij)
                    }
                    let phi = IntrinsicOrbitals.jacobiAngle(qii: qii, qjj: qjj, qij: qij, exponent: p).phi
                    let best = stride(from: -Double.pi / 2, to: Double.pi / 2, by: 0.001).map(f).max()!
                    if p == 2 { try expect(f(phi) >= best - 1e-6, "p=2: analytic \(f(phi)) < scan \(best)") }
                    else { try expect(f(phi) >= f(0) - 1e-12 && f(phi) >= best - 0.02 * (best - f(0)) - 1e-9, "p=4: \(f(phi)) vs \(f(0))…\(best)") }
                }
            }
    }

    fileprivate static func check_analysis_ibo_iaoWater() throws {
            // Water dimer B3LYP/def2-SVP: the IAOs are orthonormal, span the occupied space exactly, and give
            // charges that sum to zero with O negative and H positive.
            let wf = try iboWF("analysis/water_dimer_b3lyp_svp.molden")
            guard case .success(let ia) = IntrinsicOrbitals.iaos(wf) else { throw CheckFailure(description: "no IAOs") }
            try expect(ia.count == 2 * 5 + 4 * 1, "minimal basis count \(ia.count)")   // O: 1s 2s 2p; H: 1s
            let basis = AnalysisBasis(wf.basis), n = basis.functionCount
            let S = AOIntegrals.overlap(basis)
            let X = Mat(rows: n, cols: ia.count, v: ia.coefficients)
            let G = X.transposed() * (Mat(rows: n, cols: n, v: S) * X)
            for i in 0..<ia.count { for j in 0..<ia.count { try expectClose(G.v[i * ia.count + j], i == j ? 1 : 0, tol: 1e-8) } }
            let back = X * Mat(rows: ia.count, cols: ia.occupiedCount, v: ia.occupied)
            for i in 0..<ia.occupiedCount { for mu in 0..<n {
                try expectClose(back.v[mu * ia.occupiedCount + i], wf.alpha.coefficients[i * n + mu], tol: 1e-7)
            } }
            guard case .success(let q) = IntrinsicOrbitals.charges(wf) else { throw CheckFailure(description: "no charges") }
            print("    IAO charges: " + q.map { String(format: "%.3f", $0) }.joined(separator: " "))
            try expectClose(q.reduce(0, +), 0, tol: 1e-6)
            for (z, c) in zip(wf.atomicNumbers, q) { try expect(z == 8 ? (c < -0.3 && c > -1.1) : (c > 0.15 && c < 0.6), "charge \(c) on Z=\(z)") }
    }

    fileprivate static func check_analysis_ibo_formaldehyde() throws {
            // H2CO: the IBOs are two cores, two O lone pairs, the C=O σ and π and two C–H bonds; the same occupied
            // space (density and Σ⟨F⟩ unchanged), more local than the canonical orbitals.
            let wf = try iboWF("io/orca/h2co_tddft.molden.input")
            let t0 = Date()
            guard case .success(let r) = IntrinsicOrbitals.intrinsicBondOrbitals(wf) else { throw CheckFailure(description: "no IBOs") }
            print(String(format: "    %d sweeps in %.0f ms, objective %.4f → %.4f", r.sweeps, Date().timeIntervalSince(t0) * 1000, r.objectiveBefore, r.objectiveAfter))
            for o in r.orbitals { print(String(format: "      %-22@ %9.4f Eh  ", o.label as NSString, o.energy) + o.atoms.prefix(3).map { String(format: "%d:%.2f", $0.atom + 1, $0.population) }.joined(separator: " ")) }
            try expect(r.converged && r.objectiveAfter > r.objectiveBefore, "converged and more local")
            let labels = r.orbitals.map(\.label)
            let el = wf.atomicNumbers.enumerated().map { (Elements.symbol($0.element), $0.offset + 1) }
            let c = el.first { $0.0 == "C" }!.1, o = el.first { $0.0 == "O" }!.1
            try expect(labels.filter { $0.contains("core") }.count == 2, "two cores: \(labels)")
            try expect(labels.filter { $0.contains("O\(o) lone pair") }.count == 2, "two O lone pairs: \(labels)")
            try expect(labels.filter { $0.hasPrefix("C\(c)–O\(o) bond") }.count == 2, "C=O σ and π: \(labels)")
            try expect(labels.filter { $0.contains("bond") && $0.contains("H") }.count == 2, "two C–H: \(labels)")
            // IBOs are nearly whole: bonds split about 2 electrons over two atoms, lone pairs and cores sit on one.
            for o in r.orbitals { try expect(o.atoms.prefix(2).reduce(0) { $0 + $1.population } > 0.95, "\(o.label) spread out") }
            try expectClose(r.orbitals.map(\.energy).reduce(0, +), wf.alpha.energies.prefix(8).reduce(0, +), tol: 1e-7)
            let canon = WavefunctionSurfaces.densityMatrix(wf, spin: .alpha), loc = WavefunctionSurfaces.densityMatrix(r.wavefunction, spin: .alpha)
            try expect(zip(canon, loc).allSatisfy { abs($0 - $1) < 1e-7 }, "density unchanged")
            try expect(Array(r.wavefunction.alpha.orbital(8)) == Array(wf.alpha.orbital(8)), "LUMO unchanged")
    }

    fileprivate static func check_analysis_ibo_valenceOnlyXTB() throws {
            // xtb (GFN2) writes valence-only orbitals: the IAOs then use STO-3G without the 1s shells, and H2CO gives
            // two O lone pairs, the C=O σ and π and two C–H bonds, with charges summing to zero.
            let wf = try iboWF("analysis/h2co_xtb.molden")
            try expect(IntrinsicOrbitals.isValenceOnly(wf), "valence only")
            guard case .success(let ia) = IntrinsicOrbitals.iaos(wf) else { throw CheckFailure(description: "no IAOs") }
            try expect(ia.count == 4 + 4 + 1 + 1 && ia.occupiedCount == 6, "\(ia.count) IAOs, \(ia.occupiedCount) occupied")
            guard case .success(let r) = IntrinsicOrbitals.intrinsicBondOrbitals(wf) else { throw CheckFailure(description: "no IBOs") }
            let labels = r.orbitals.map(\.label)
            try expect(labels.filter { $0.contains("O2 lone pair") }.count == 2, "\(labels)")
            try expect(labels.filter { $0.hasPrefix("C1–O2 bond") }.count == 2, "\(labels)")
            try expect(labels.filter { $0.contains("bond") && $0.contains("H") }.count == 2, "\(labels)")
            guard case .success(let q) = IntrinsicOrbitals.charges(wf) else { throw CheckFailure(description: "charges") }
            try expectClose(q.reduce(0, +), 0, tol: 1e-6)
            try expect(q[1] < -0.1 && q[2] > 0, "O negative, H positive: \(q)")
    }

    fileprivate static func check_analysis_ibo_spanGuard() throws {
            // The core guess picks the full STO-3G for an all-electron file and the valence shells for xtb's; the span
            // test (‖Qᵢ‖² = 1 for every occupied orbital) passes for both, so neither falls back by mistake.
            let ae = try iboWF("io/orca/h2co_tddft.molden.input")
            try expect(!IntrinsicOrbitals.isValenceOnly(ae), "all-electron")
            guard case .success(let a) = IntrinsicOrbitals.iaos(ae) else { throw CheckFailure(description: "all-electron IAOs") }
            try expect(a.count == 2 * 5 + 2, "full minimal basis: \(a.count)")
            let xtb = try iboWF("analysis/h2co_xtb.molden")
            guard case .success(let v) = IntrinsicOrbitals.iaos(xtb) else { throw CheckFailure(description: "xtb IAOs") }
            try expect(v.count == 4 + 4 + 1 + 1, "valence minimal basis: \(v.count)")
            for ia in [a, v] {
                for i in 0..<ia.occupiedCount {
                    var n = 0.0
                    for k in 0..<ia.count {
                        let q = ia.occupied[k * ia.occupiedCount + i]
                        n += q * q
                    }
                    try expectClose(n, 1, tol: 1e-8)
                }
            }
    }

    fileprivate static func check_analysis_ibo_openShellAndLimits() throws {
            let wf = try iboWF("analysis/oh_uhf_svp.molden")
            guard case .success(let a) = IntrinsicOrbitals.intrinsicBondOrbitals(wf, spin: .alpha),
                  case .success(let b) = IntrinsicOrbitals.intrinsicBondOrbitals(wf, spin: .beta) else { throw CheckFailure(description: "nil") }
            try expect(a.orbitals.count == wf.alphaElectrons && b.orbitals.count == wf.betaElectrons, "\(a.orbitals.count)/\(b.orbitals.count)")
            guard case .success(let q) = IntrinsicOrbitals.charges(wf) else { throw CheckFailure(description: "charges") }
            try expectClose(q.reduce(0, +), 0, tol: 1e-6)
            // An element past Kr has no STO-3G in the library.
            var heavy = wf; heavy.atomicNumbers[0] = 53
            if case .failure(let f) = IntrinsicOrbitals.iaos(heavy) { try expect(f == .elementNotCovered(53), "\(f)") }
            else { throw CheckFailure(description: "iodine should fail") }
    }

    fileprivate static func check_analysis_orbital_composition() throws {
            // H2CO: the core orbitals are pure O 1s and C 1s, the HOMO is mostly the O lone pair (p), shares sum ≤ 1.
            let wf = try iboWF("io/orca/h2co_tddft.molden.input")
            let sh = OrbitalComposition.shares(wf)
            try expect(sh.count == wf.alpha.orbitalCount, "one entry per orbital")
            let z = wf.atomicNumbers
            try expect(z[sh[0][0].atom] == 8 && sh[0][0].fraction > 0.98 && sh[0][0].l == 0, "O 1s first: \(sh[0])")
            try expect(z[sh[1][0].atom] == 6 && sh[1][0].fraction > 0.98, "C 1s: \(sh[1])")
            let homo = sh[7]
            try expect(z[homo[0].atom] == 8 && homo[0].l == 1 && homo[0].fraction > 0.5, "HOMO on O p: \(homo)")
            for s in sh { try expect(s.reduce(0) { $0 + $1.fraction } <= 1 + 1e-9, "sum") }
            let text = OrbitalComposition.describe(homo, atomicNumbers: z)
            try expect(text.hasPrefix("O2 ") && text.contains("% p"), text)
    }

    fileprivate static func check_analysis_ibo_pathTracking() throws {
            // HCN → HNC in five xtb frames: the C–H bond turns into the C lone pair and the N lone pair into the N–H
            // bond (the two most changing tracks); a C≡N bond follows; signs stay continuous between frames.
            let frames = try (0..<5).map { k -> OrbitalLocalization.Result in
                let wf = try iboWF("analysis/hcn_path_\(k).molden")
                guard case .success(let r) = IntrinsicOrbitals.intrinsicBondOrbitals(wf) else { throw CheckFailure(description: "frame \(k)") }
                return r
            }
            guard let p = PathOrbitals.track(frames) else { throw CheckFailure(description: "no tracks") }
            for t in p.tracks { print(String(format: "    %.2f  %@", t.change, t.title)) }
            try expect(p.tracks.count == frames[0].orbitals.count, "one track per orbital")
            let titles = p.tracks.prefix(2).map(\.title)
            try expect(titles.contains { $0.hasPrefix("C1–H3 bond") && $0.hasSuffix("C1 lone pair") }, "C–H → C lone pair: \(titles)")
            try expect(titles.contains { $0.hasPrefix("N2 lone pair") && $0.hasSuffix("N2–H3 bond") }, "N lone pair → N–H: \(titles)")
            try expect(p.tracks[1].change > 0.3, "the reacting pair moves: \(p.tracks[1].change)")
            try expect(p.tracks.last!.change < 0.15, "a spectator: \(p.tracks.last!.title)")
            // Each track uses every frame's orbitals once; neighbouring frames overlap positively along a track.
            for f in 0..<5 { try expect(Set(p.tracks.map { $0.orbitalInFrame[f] }).count == p.tracks.count, "frame \(f) one-to-one") }
            for f in 1..<5 {
                let O = PathOrbitals.crossOverlap(p.frames[f - 1], p.frames[f])
                for t in p.tracks { try expect(O[t.orbitalInFrame[f - 1]][t.orbitalInFrame[f]] > 0.3, "phase/overlap of \(t.title) at \(f)") }
            }
            // Same frame twice: identity matching, nothing changes.
            guard let same = PathOrbitals.track([frames[0], frames[0]]) else { throw CheckFailure(description: "same") }
            try expect(same.tracks.allSatisfy { $0.orbitalInFrame[0] == $0.orbitalInFrame[1] && $0.change < 1e-9 }, "identity")
    }

    fileprivate static func check_analysis_quadrature_screenedEqualsFull() throws {
            // The evaluator multiplies only the functions that reach each chunk; the density matrix path multiplies
            // all of them. Both must give the same density at every Becke point, and the electron count must hold.
            let wf = try iboWF("analysis/water_dimer_b3lyp_svp.molden")
            let q = MolecularQuadrature(nuclei: wf.nuclearPositions, atomicNumbers: wf.atomicNumbers, radialPoints: 40, thetaPoints: 14)
            let ev = OrbitalEvaluator(wavefunction: wf)
            let (o, w) = WavefunctionSurfaces.weightedOrbitals(wf, .total)
            let a = ev.evaluate(.orbitalDensity(orbitals: o, weights: w), atBohr: q.points)
            let b = ev.evaluate(.densityMatrix(WavefunctionSurfaces.densityMatrix(wf)), atBohr: q.points)
            var worst = 0.0
            for i in a.indices { worst = max(worst, abs(a[i] - b[i]) / max(1, abs(b[i]))) }
            try expect(worst < 1e-10, "screened vs full: \(worst)")
            try expectClose(q.integrate(a), Double(wf.alphaElectrons + wf.betaElectrons), tol: 2e-3)
    }
}
