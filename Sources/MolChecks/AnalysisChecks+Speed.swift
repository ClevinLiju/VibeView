import Foundation
import MolSIMD
import MolCore
import MolIO
@testable import MolAnalysis

// The faster wavefunction analysis (big outputs such as a 1300-function CASSCF): multithreaded dense products, the
// density matrix as one product, one weighted copy of each orbital of a restricted set, and the Becke grid built atom
// by atom on all cores. Each must give the values of the straightforward computation.

private func speedFchk(_ name: String) throws -> Wavefunction {
    guard let wf = try FormattedCheckpoint.read(url: testDataURL("io/wfn/\(name)")).wavefunction else {
        throw CheckFailure(description: "no wavefunction in \(name)") }
    return wf
}

extension Checks {
    static let analysisSpeed: [Check] = [
        Check("analysis.speed.gemmParallelMatchesGemm") {
            // Row bands on all cores give exactly the serial product (sizes around the 4-row unrolling and the bands).
            var g = SystemRandomNumberGenerator()
            for (m, n, k) in [(1, 1, 1), (7, 5, 3), (37, 41, 43), (130, 129, 131), (300, 7, 301)] {
                var a = (0..<(m * k)).map { _ in Double.random(in: -1...1, using: &g) }
                for i in stride(from: 0, to: a.count, by: 5) { a[i] = 0 }   // zeros are skipped
                let b = (0..<(k * n)).map { _ in Double.random(in: -1...1, using: &g) }
                var c1 = [Double](repeating: .nan, count: m * n), c2 = c1
                PortableLA.gemm(m: m, n: n, k: k, a, b, &c1)
                PortableLA.gemmParallel(m: m, n: n, k: k, a, b, &c2)
                try expect(c1 == c2, "\(m)×\(k)·\(k)×\(n): parallel differs")
                var worst = 0.0
                for i in 0..<m { for j in 0..<n {
                    var s = 0.0
                    for p in 0..<k { s += a[i * k + p] * b[p * n + j] }
                    worst = max(worst, abs(s - c1[i * n + j]))
                } }
                try expect(worst < 1e-12, "\(m)×\(k)·\(k)×\(n): off by \(worst)")
            }
        },
        Check("analysis.speed.densityMatrixAsProduct") {
            // P = Σ_k w_k c_k c_kᵀ over the occupied orbitals, for restricted, unrestricted and restricted-open sets.
            var rohf = try speedFchk("w1.fchk")
            rohf.betaElectronCount = rohf.alphaElectrons - 1
            for (label, wf) in [("RHF", try speedFchk("w2.fchk")), ("UHF", try speedFchk("w4.fchk")), ("ROHF", rohf)] {
                let n = wf.basis.functionCount
                for kind in [WavefunctionSurfaces.DensityKind.total, .spin, .alpha, .beta] {
                    var ref = [Double](repeating: 0, count: n * n)
                    func add(_ set: MOCoefficients, _ count: Int, _ w: Double) {
                        for k in 0..<min(count, set.orbitalCount) {
                            let c = Array(set.orbital(k))
                            for mu in 0..<n { for nu in 0..<n { ref[mu * n + nu] += w * c[mu] * c[nu] } }
                        }
                    }
                    let beta = wf.beta ?? wf.alpha
                    switch kind {
                    case .total: add(wf.alpha, wf.alphaElectrons, 1); add(beta, wf.betaElectrons, 1)
                    case .spin: add(wf.alpha, wf.alphaElectrons, 1); add(beta, wf.betaElectrons, -1)
                    case .alpha: add(wf.alpha, wf.alphaElectrons, 1)
                    case .beta: add(beta, wf.betaElectrons, 1)
                    }
                    let P = WavefunctionSurfaces.densityMatrix(wf, spin: kind)
                    let worst = zip(P, ref).map { abs($0 - $1) }.max() ?? 0
                    try expect(worst < 1e-12, "\(label) \(kind): off by \(worst)")
                }
            }
        },
        Check("analysis.speed.restrictedOrbitalsOnce") {
            // A restricted set lists each occupied orbital once (weight 2, or 1 when singly occupied); the spin
            // density keeps only the singly occupied ones.
            var wf = try speedFchk("w2.fchk")
            let (o, w) = WavefunctionSurfaces.weightedOrbitals(wf, .total)
            try expect(o.count == wf.alphaElectrons && w.allSatisfy { $0 == 2 }, "RHF: \(o.count) orbitals, weights \(w)")
            wf.betaElectronCount = wf.alphaElectrons - 1
            let (o2, w2) = WavefunctionSurfaces.weightedOrbitals(wf, .total)
            try expect(o2.count == wf.alphaElectrons && w2.last == 1 && w2.dropLast().allSatisfy { $0 == 2 }, "ROHF total \(w2)")
            let (o3, w3) = WavefunctionSurfaces.weightedOrbitals(wf, .spin)
            try expect(o3.count == 1 && w3 == [1] && o3[0] == Array(wf.alpha.orbital(wf.alphaElectrons - 1)), "ROHF spin \(w3)")
            // Unrestricted sets keep both lists.
            let u = try speedFchk("w4.fchk")
            let (o4, _) = WavefunctionSurfaces.weightedOrbitals(u, .total)
            try expect(o4.count == u.alphaElectrons + u.betaElectrons, "UHF \(o4.count)")
        },
        Check("analysis.speed.beckeGridIsDeterministic") {
            // The atom-by-atom parallel grid is the same every time, in atom order, and integrates the density to N.
            let wf = try speedFchk("w2.fchk")
            let q1 = MolecularQuadrature(wavefunction: wf, radialPoints: 40, thetaPoints: 14)
            let q2 = MolecularQuadrature(wavefunction: wf, radialPoints: 40, thetaPoints: 14)
            try expect(q1.points == q2.points && q1.weights == q2.weights && q1.owner == q2.owner, "grids differ")
            try expect(zip(q1.owner, q1.owner.dropFirst()).allSatisfy { $0 <= $1 }, "points not in atom order")
            let n = WavefunctionSurfaces.electronCount(wf, quadrature: MolecularQuadrature(wavefunction: wf))
            try expectClose(n, Double(wf.alphaElectrons + wf.betaElectrons), tol: 1e-3)
        },
    ]
}
