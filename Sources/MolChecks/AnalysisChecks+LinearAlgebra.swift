import Foundation
import MolSIMD
import MolCore
import MolIO
@testable import MolAnalysis

// The dense kernels behind the wavefunction analysis (packed products, symmetric eigensolver, S^½), the batch evaluator
// of basis functions, the fuzzy-cell partition and the clustered electrostatic potential: each against a plain reference,
// on small exact cases, degenerate and near-singular matrices, and for any number of threads.

private struct Rng: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
}

private func randomMatrix(_ m: Int, _ n: Int, seed: UInt64) -> [Double] {
    var g = Rng(s: seed)
    return (0..<(m * n)).map { _ in Double.random(in: -1...1, using: &g) }
}

private func loadWavefunction(_ path: String) throws -> Wavefunction {
    let url = testDataURL(path)
    let wf = path.hasSuffix(".fchk") ? try FormattedCheckpoint.read(url: url).wavefunction : try MoldenFile.read(url: url).wavefunction
    guard let wf else { throw CheckFailure(description: "no wavefunction in \(path)") }
    return wf
}

/// Copies of a molecule on a lattice, each with its own orbitals: a wavefunction of any size whose Mulliken charges and
/// electron count are exactly those of the one molecule.
private func waterCopies(_ wf: Wavefunction, _ count: Int, spacing: Double) -> Wavefunction {
    let side = Int(pow(Double(count), 1.0 / 3).rounded(.up)), n = wf.basis.functionCount, nAtoms = wf.atomicNumbers.count
    let occ = wf.alphaElectrons, vir = min(2, wf.alpha.orbitalCount - occ)
    var shells: [BasisSet.Shell] = [], z: [Int] = [], pos: [Vec3] = []
    for c in 0..<count {
        let shift = Vec3(Double(c % side), Double((c / side) % side), Double(c / (side * side))) * spacing
        for s in wf.basis.shells { var t = s; t.center += shift; t.atomIndex += c * nAtoms; shells.append(t) }
        z += wf.atomicNumbers; pos += wf.nuclearPositions.map { $0 + shift }
    }
    let total = n * count
    var coef: [Double] = [], energies: [Double] = []
    for block in [0..<occ, occ..<(occ + vir)] { for k in block { for c in 0..<count {
        var row = [Double](repeating: 0, count: total)
        for (mu, v) in wf.alpha.orbital(k).enumerated() { row[c * n + mu] = v }
        coef += row; energies.append(wf.alpha.energies[k])
    } } }
    var set = wf.alpha
    set.coefficients = coef; set.energies = energies; set.occupiedCount = occ * count
    set.basisCount = total
    return Wavefunction(basis: BasisSet(shells: shells), alpha: set, atomicNumbers: z, nuclearPositions: pos)
}

private func elapsed(_ body: () -> Void) -> Double {
    let t = DispatchTime.now()
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1e9
}

/// Largest |A v − λ v| and |V Vᵀ − 1| of an eigendecomposition (eigenvectors as rows).
private func eigenResiduals(_ a: [Double], _ r: (values: [Double], vectors: [Double]), _ n: Int) -> (Double, Double) {
    var av = [Double](repeating: 0, count: n * n), vv = av
    PortableLA.gemm(m: n, n: n, k: n, r.vectors, a, &av)
    var vt = av
    for i in 0..<n { for j in 0..<n { vt[j * n + i] = r.vectors[i * n + j] } }
    PortableLA.gemm(m: n, n: n, k: n, r.vectors, vt, &vv)
    var e1 = 0.0, e2 = 0.0
    for i in 0..<n { for j in 0..<n {
        e1 = max(e1, abs(av[i * n + j] - r.values[i] * r.vectors[i * n + j]))
        e2 = max(e2, abs(vv[i * n + j] - (i == j ? 1 : 0)))
    } }
    return (e1, e2)
}

/// Matrix with the given eigenvalues and random eigenvectors.
private func matrixWith(eigenvalues: [Double], seed: UInt64) -> [Double] {
    let n = eigenvalues.count
    let r = randomMatrix(n, n, seed: seed)
    var s = r
    for i in 0..<n { for j in 0..<n { s[i * n + j] = r[i * n + j] + r[j * n + i] } }
    let v = SymmetricEigen.decompose(s, n: n)!.vectors
    var w = v
    for i in 0..<n { for j in 0..<n { w[i * n + j] *= eigenvalues[i] } }
    return DenseKernels.symmetricProduct(transposed: w, v, rows: n, n: n)
}

extension Checks {
    static let analysisLinearAlgebra: [Check] = [
        Check("analysis.linalg.products") {
            // Transposes, one triangle, accumulation, and all threads against the plain triple loop; sizes around the
            // 4×4 tiles, the 256-term slices and the task blocks.
            for (m, n, k) in [(1, 9, 4), (4, 4, 4), (5, 7, 300), (49, 257, 31), (130, 130, 513), (260, 3, 40)] {
                let a = randomMatrix(m, k, seed: 1), b = randomMatrix(k, n, seed: 2), c0 = randomMatrix(m, n, seed: 3)
                var at = [Double](repeating: 0, count: m * k), bt = [Double](repeating: 0, count: k * n)
                for i in 0..<m { for p in 0..<k { at[p * m + i] = a[i * k + p] } }
                for p in 0..<k { for j in 0..<n { bt[j * k + p] = b[p * n + j] } }
                var ref = c0
                for i in 0..<m { for j in 0..<n { var s = 0.0; for p in 0..<k { s += a[i * k + p] * b[p * n + j] }; ref[i * n + j] -= 0.5 * s } }
                var serial = c0, threads = c0, plain = c0
                DenseKernels.product(m: m, n: n, k: k, at, 1, m, bt, 1, k, &serial, n, alpha: -0.5, accumulate: true)
                DenseKernels.product(m: m, n: n, k: k, at, 1, m, bt, 1, k, &threads, n, alpha: -0.5, accumulate: true, parallel: true)
                DenseKernels.product(m: m, n: n, k: k, a, k, 1, b, n, 1, &plain, n, alpha: -0.5, accumulate: true)
                try expect(serial == threads, "\(m)×\(k)·\(k)×\(n): threads differ")
                try expect(zip(serial, ref).allSatisfy { abs($0 - $1) < 1e-12 }, "\(m)×\(k)·\(k)×\(n): transposed")
                try expect(zip(plain, ref).allSatisfy { abs($0 - $1) < 1e-12 }, "\(m)×\(k)·\(k)×\(n): plain")
            }
            for n in [3, 64, 131] {
                let a = randomMatrix(70, n, seed: 5)
                let full = DenseKernels.product(transposed: a, a, rows: 70, n: n), half = DenseKernels.symmetricProduct(transposed: a, a, rows: 70, n: n)
                try expect(zip(full, half).allSatisfy { abs($0 - $1) < 1e-13 }, "triangle \(n)")
                for i in 0..<n { for j in 0..<n where half[i * n + j] != half[j * n + i] { throw CheckFailure(description: "not symmetric") } }
            }
        },
        Check("analysis.linalg.exponential") {
            var g = Rng(s: 7), worst = 0.0
            for _ in 0..<20_000 {
                let x = SIMD4<Double>(-.random(in: 0...1, using: &g), -.random(in: 0...40, using: &g), -.random(in: 0...700, using: &g), -.random(in: 0...1e-6, using: &g))
                let e = DenseKernels.exp4(x)
                for k in 0..<4 { worst = max(worst, abs(e[k] / exp(x[k]) - 1)) }
            }
            try expect(worst < 5e-16, "relative error \(worst)")
            let edge = DenseKernels.exp4(SIMD4(0, -708, -1e5, -.infinity))
            try expect(edge[0] == 1 && edge[1] < 1e-300 && edge[2] < 1e-300 && edge[3] < 1e-300, "\(edge)")
        },
        Check("analysis.linalg.eigen") {
            for n in [1, 2, 3, 5, 31, 33, 34, 64, 150, 331] {
                var a = randomMatrix(n, n, seed: UInt64(n))
                for i in 0..<n { for j in 0..<i { a[i * n + j] = a[j * n + i] } }
                guard let r = SymmetricEigen.decompose(a, n: n) else { throw CheckFailure(description: "n = \(n): nil") }
                let (e1, e2) = eigenResiduals(a, r, n)
                try expect(e1 < 1e-13 * Double(n) + 1e-14 && e2 < 1e-13 * Double(n).squareRoot() * 4, "n = \(n): residual \(e1), orthogonality \(e2)")
                try expect(zip(r.values, r.values.dropFirst()).allSatisfy { $0 <= $1 }, "n = \(n): order")
                let again = SymmetricEigen.decompose(a, n: n)!
                try expect(again.values == r.values && again.vectors == r.vectors, "n = \(n): not the same twice")
            }
            // The chain matrix (2 on the diagonal, −1 beside it): λ_k = 2 − 2 cos(kπ/(n + 1)).
            let n = 200
            var chain = [Double](repeating: 0, count: n * n)
            for i in 0..<n { chain[i * n + i] = 2; if i > 0 { chain[i * n + i - 1] = -1; chain[(i - 1) * n + i] = -1 } }
            let c = SymmetricEigen.decompose(chain, n: n)!
            for k in 0..<n { try expectClose(c.values[k], 2 - 2 * cos(Double(k + 1) * .pi / Double(n + 1)), tol: 1e-13) }
            // The cyclic Jacobi of the transition orbitals gives the same eigenvalues.
            var small = randomMatrix(30, 30, seed: 9)
            for i in 0..<30 { for j in 0..<i { small[i * 30 + j] = small[j * 30 + i] } }
            let jac = ExcitedStateDensities.jacobiEigen(small, n: 30).0, ql = SymmetricEigen.decompose(small, n: 30)!.values
            try expect(zip(jac, ql.reversed()).allSatisfy { abs($0 - $1) < 1e-11 }, "Jacobi")
            // Large input takes the new solver, in Jacobi's layout (descending, columns).
            let (vals, vecs) = ExcitedStateDensities.jacobiEigen(chain, n: n)
            try expect(vals[0] > vals[n - 1], "descending")
            var worst = 0.0
            for i in 1..<(n - 1) {
                let here = vecs[i * n], beside: Double = vecs[(i - 1) * n] + vecs[(i + 1) * n]
                worst = max(worst, abs((2 - vals[0]) * here - beside))
            }
            try expect(worst < 1e-12, "columns \(worst)")
            try expect(SymmetricEigen.decompose([1, .nan, .nan, 1], n: 2) == nil, "NaN")
        },
        Check("analysis.linalg.eigenDegenerate") {
            // Repeated eigenvalues, projectors, blocks, zero, and a spread of 16 orders of magnitude.
            let n = 120
            var g = Rng(s: 11)
            let cases: [(String, [Double])] = [
                ("projector", (0..<n).map { $0 < 50 ? 0 : 1 }),
                ("threefold", (0..<n).map { Double($0 / 3) }),
                ("all equal", (0..<n).map { _ in 0.7 }),
                ("graded", (0..<n).map { pow(10, -16 * Double($0) / Double(n - 1)) }),
                ("one large", (0..<n).map { $0 == 0 ? 1e6 : .random(in: 0...1, using: &g) }),
            ]
            for (name, want) in cases {
                let a = matrixWith(eigenvalues: want, seed: 13)
                guard let r = SymmetricEigen.decompose(a, n: n) else { throw CheckFailure(description: "\(name): nil") }
                let scale = want.map(abs).max()!
                let (e1, e2) = eigenResiduals(a, r, n)
                try expect(e1 < 1e-13 * scale && e2 < 1e-12, "\(name): residual \(e1), orthogonality \(e2)")
                try expect(zip(r.values, want.sorted()).allSatisfy { abs($0 - $1) < 1e-13 * scale }, "\(name): eigenvalues")
            }
            let zero = SymmetricEigen.decompose([Double](repeating: 0, count: 25), n: 5)!
            try expect(zero.values.allSatisfy { $0 == 0 } && zero.vectors[0] == 1, "zero")
            // Tiny and huge entries (no overflow in the squares).
            for f in [1e-200, 1e200] {
                let r = SymmetricEigen.decompose([2 * f, f, f, 2 * f], n: 2)!
                try expect(abs(r.values[0] / f - 1) < 1e-14 && abs(r.values[1] / f - 3) < 1e-14, "scale \(f)")
            }
        },
        Check("analysis.linalg.squareRoot") {
            // Against the coupled Newton–Schulz iteration (independent of eigenvectors) on a real overlap matrix.
            let wf = try loadWavefunction("analysis/water_tzvp.molden"), n = wf.basis.functionCount
            let s = AOIntegrals.overlap(AnalysisBasis(wf.basis))
            guard let r = DenseMatrix.sqrtAndInverseSqrt(s, n: n) else { throw CheckFailure(description: "nil") }
            var c = 0.0
            for i in 0..<n { var row = 0.0; for j in 0..<n { row += abs(s[i * n + j]) }; c = max(c, row) }
            var y = s.map { $0 / c }, z = [Double](repeating: 0, count: n * n)
            for i in 0..<n { z[i * n + i] = 1 }
            for _ in 0..<60 {
                var t = DenseMatrix.multiply(z, y, n: n).map { -0.5 * $0 }
                for i in 0..<n { t[i * n + i] += 1.5 }
                y = DenseMatrix.multiply(y, t, n: n); z = DenseMatrix.multiply(t, z, n: n)
            }
            let e1 = zip(r.sqrt, y).map { abs($0 - $1 * c.squareRoot()) }.max()!, e2 = zip(r.invSqrt, z).map { abs($0 - $1 / c.squareRoot()) }.max()!
            try expect(e1 < 1e-11 && e2 < 1e-8, "S^½ \(e1), S^-½ \(e2)")
            // Nearly singular: the roots still multiply to S and 1; singular or indefinite: nil.
            let m = 80
            let near = matrixWith(eigenvalues: (0..<m).map { $0 == 0 ? 1e-9 : 0.01 + Double($0) }, seed: 17)
            guard let q = DenseMatrix.sqrtAndInverseSqrt(near, n: m) else { throw CheckFailure(description: "near-singular: nil") }
            let back = DenseMatrix.multiply(q.sqrt, q.sqrt, n: m), one = DenseMatrix.multiply(q.sqrt, q.invSqrt, n: m)
            var b1 = 0.0, b2 = 0.0
            for i in 0..<(m * m) { b1 = max(b1, abs(back[i] - near[i])); b2 = max(b2, abs(one[i] - (i % (m + 1) == 0 ? 1 : 0))) }
            try expect(b1 < 1e-11 && b2 < 1e-6, "near-singular: \(b1), \(b2)")
            try expect(DenseMatrix.sqrtAndInverseSqrt(matrixWith(eigenvalues: (0..<m).map(Double.init), seed: 19), n: m) == nil, "singular")
            try expect(DenseMatrix.sqrtAndInverseSqrt([1, 2, 2, 1], n: 2) == nil, "indefinite")
        },
        Check("analysis.linalg.lowdinDependentBasis") {
            // A basis function given twice makes S singular. Löwdin's populations need only S^½, and the pair shares
            // what the one function had: same charges per atom, and all electrons accounted for.
            let wf = try loadWavefunction("io/wfn/w1.fchk")
            var twice = wf
            let n = wf.basis.functionCount
            twice.basis.shells.append(wf.basis.shells[0])
            let extra = twice.basis.functionCount - n
            twice.alpha.coefficients = (0..<wf.alpha.orbitalCount).flatMap { Array(wf.alpha.orbital($0)) + [Double](repeating: 0, count: extra) }
            twice.alpha.basisCount = n + extra
            guard let a = WavefunctionAnalysis.compute(twice, options: .init(molecularCharge: 0, numericalIntegration: false)),
                  let q = a.charges[.lowdin] else { throw CheckFailure(description: "no Löwdin charges") }
            try expectClose(q.reduce(0, +), 0, tol: 1e-8)
            try expect(a.wibergBondOrders.count == 9 && a.bondOrder(0, 1, wiberg: true) > 0.8, "Wiberg \(a.wibergBondOrders)")
        },
        Check("analysis.linalg.cholesky") {
            for n in [1, 2, 63, 64, 65, 200] {
                let a = Mat(rows: n, cols: n, v: matrixWith(eigenvalues: (0..<n).map { 0.05 + Double($0 % 7) }, seed: UInt64(n)))
                guard let l = a.cholesky() else { throw CheckFailure(description: "n = \(n): nil") }
                let back = l * l.transposed()
                try expect(zip(back.v, a.v).allSatisfy { abs($0 - $1) < 1e-12 }, "n = \(n): L Lᵀ")
                for i in 0..<n { for j in (i + 1)..<max(n, i + 1) where l.v[i * n + j] != 0 { throw CheckFailure(description: "upper triangle") } }
                let b = Mat(rows: n, cols: 5, v: randomMatrix(n, 5, seed: 23))
                let x = l.choleskySolve(b), ax = a * x
                try expect(zip(ax.v, b.v).allSatisfy { abs($0 - $1) < 1e-10 }, "n = \(n): solve")
            }
            try expect(Mat(rows: 2, cols: 2, v: [1, 2, 2, 1]).cholesky() == nil, "indefinite")
        },
        Check("analysis.linalg.basisBatches") {
            // Batches against the plain evaluator: s to g functions, SP shells, pure and Cartesian, near and far points;
            // gradients against central differences.
            var shells: [AnalysisShell] = []
            var g = Rng(s: 29)
            for (k, l) in [0, 1, 1, 2, 2, 3, 3, 4, 4].enumerated() {
                let c = Vec3(.random(in: -2...2, using: &g), .random(in: -2...2, using: &g), .random(in: -2...2, using: &g))
                shells.append(AnalysisShell(center: c, atomIndex: k, l: l, pure: k % 2 == 0, exponents: [30, 2.1, 0.4], coefficients: [0.2, 0.5, 0.6],
                                            spCoefficients: k == 2 ? [0.1, 0.4, 0.7] : nil))
            }
            shells.append(AnalysisShell(center: Vec3(40, 0, 0), atomIndex: 9, l: 0, pure: false, exponents: [1], coefficients: [1]))
            let ev = OrbitalEvaluator(basis: AnalysisBasis(shells: shells)), n = ev.functionCount
            for count in [1, 3, 64, 101] {
                let pts = (0..<count).map { _ in Vec3(.random(in: -4...4, using: &g), .random(in: -4...4, using: &g), .random(in: -4...4, using: &g)) }
                let ref = ev.basisValues(atBohr: pts)
                let b = BasisBatch(ev, capacity: count, gradients: true)
                for (k, p) in pts.enumerated() { b.x[k] = p.x; b.y[k] = p.y; b.z[k] = p.z }
                b.evaluate(count: count)
                try expect(b.active.count == n - 1 && !b.active.contains(n - 1), "the far shell is left out: \(b.active.count) of \(n)")
                let np = b.stride / 4, h = 1e-4
                for (row, mu) in b.active.enumerated() { for k in 0..<count {
                    try expectClose(b.values[row * b.stride + k], ref[k][mu], tol: 2e-10)
                } }
                for k in [0, count - 1] { for axis in 0..<3 {
                    var e = Vec3.zero; e[axis] = h
                    let d = ev.basisValues(atBohr: [pts[k] + e, pts[k] - e])
                    for (row, mu) in b.active.enumerated() {
                        let fd = (d[0][mu] - d[1][mu]) / (2 * h)
                        try expect(abs(b.values[row * b.stride + (axis + 1) * np + k] - fd) < 2e-5 * max(1, abs(fd)), "∂\(axis) of \(mu)")
                    }
                } }
            }
        },
        Check("analysis.linalg.scatteredPoints") {
            // Points are regrouped inside; the values come back in the caller's order, whatever that is, and a density
            // matrix split into natural orbitals gives the same density.
            let wf = waterCopies(try loadWavefunction("analysis/water_tzvp.molden"), 6, spacing: 6), n = wf.basis.functionCount
            try expect(n >= FieldKernel.splitFrom, "\(n) functions")
            let ev = OrbitalEvaluator(wavefunction: wf)
            var g = Rng(s: 31)
            let pts = (0..<3000).map { _ in Vec3(.random(in: -4...12, using: &g), .random(in: -4...12, using: &g), .random(in: -4...8, using: &g)) }
            let (o, w) = WavefunctionSurfaces.weightedOrbitals(wf, .total)
            let a = ev.evaluate(.orbitalDensity(orbitals: o, weights: w), atBohr: pts)
            let back = ev.evaluate(.orbitalDensity(orbitals: o, weights: w), atBohr: pts.reversed())
            var ref = [Double](repeating: 0, count: 40)
            for (k, row) in ev.basisValues(atBohr: Array(pts.prefix(40))).enumerated() {
                for (c, wt) in zip(o, w) { let v = zip(c, row).reduce(0) { $0 + $1.0 * $1.1 }; ref[k] += wt * v * v }
            }
            let P = WavefunctionSurfaces.densityMatrix(wf)
            let rounded = P.map { ($0 * 1e8).rounded() / 1e8 }   // as printed in a file
            let m = ev.evaluate(.densityMatrix(rounded), atBohr: pts)
            try expect(FieldKernel(.densityMatrix(rounded), functions: n).count == wf.alphaElectrons, "natural orbitals")
            for k in pts.indices {
                try expectClose(a[k], back[pts.count - 1 - k], tol: 1e-9 * max(1, a[k]))
                try expect(abs(a[k] - m[k]) < 2e-6 * max(1, a[k]), "matrix at \(k): \(a[k]) \(m[k])")
                if k < 40 { try expectClose(a[k], ref[k], tol: 1e-8 * max(1, a[k])) }
            }
        },
        Check("analysis.linalg.fuzzyCells") {
            // The screened partition against Becke's plain product over all pairs of atoms.
            let wf = try loadWavefunction("analysis/water_dimer_b3lyp_svp.molden")
            let q = MolecularQuadrature(wavefunction: wf, radialPoints: 12, thetaPoints: 6)
            let nuc = wf.nuclearPositions, z = wf.atomicNumbers, n = nuc.count
            let radii = z.map { max(0.3, Elements.element($0).covalentRadius) }
            func share(_ p: Vec3, _ a: Int) -> Double {
                let cells = (0..<n).map { i -> Double in
                    (0..<n).filter { $0 != i }.reduce(1.0) { prod, j in
                        let mu = (simd_length(p - nuc[i]) - simd_length(p - nuc[j])) / simd_length(nuc[i] - nuc[j])
                        let chi = radii[i] / radii[j], u = (chi - 1) / (chi + 1)
                        var f = mu + min(0.5, max(-0.5, u / (u * u - 1))) * (1 - mu * mu)
                        for _ in 0..<3 { f = 1.5 * f - 0.5 * f * f * f }
                        return prod * 0.5 * (1 - f)
                    }
                }
                return cells[a] / cells.reduce(0, +)
            }
            // The same radial shell of one atom alone gives the weight before the partition.
            var checked = 0
            for a in 0..<n {
                let alone = MolecularQuadrature(nuclei: [nuc[a]], atomicNumbers: [z[a]], radialPoints: 12, thetaPoints: 6)
                var at = 0
                for k in q.points.indices where q.owner[k] == a {
                    while at < alone.points.count, simd_length(alone.points[at] - q.points[k]) > 1e-9 { at += 1 }   // points with no share are left out
                    try expect(at < alone.points.count, "point \(k) isn't one of atom \(a)'s shell")
                    let want = alone.weights[at] * share(q.points[k], a)
                    try expect(abs(q.weights[k] - want) <= 1e-12 * alone.weights[at], "weight at \(k)")
                    checked += 1
                }
            }
            try expect(checked == q.points.count && checked > 1000, "\(checked) points")
        },
        Check("analysis.linalg.clusteredPotential") {
            // Multipole clusters against the sum over every primitive pair.
            let one = try loadWavefunction("analysis/water_tzvp.molden")
            let wf = waterCopies(one, 8, spacing: 6)
            let basis = AnalysisBasis(wf.basis), P = WavefunctionSurfaces.densityMatrix(wf), z = wf.atomicNumbers.map(Double.init)
            let direct = ElectrostaticPotential(basis: basis, densityMatrix: P, nuclearCharges: z, nuclearPositions: wf.nuclearPositions, clusterFrom: .max)
            let fast = ElectrostaticPotential(basis: basis, densityMatrix: P, nuclearCharges: z, nuclearPositions: wf.nuclearPositions, clusterFrom: 1)
            var g = Rng(s: 37)
            let pts = (0..<400).map { _ in Vec3(.random(in: -10...16, using: &g), .random(in: -10...16, using: &g), .random(in: -10...16, using: &g)) }
            // … and around the molecules at 15 to 60 Bohr, where clusters of a real size act through their moments.
                + (0..<400).map { _ -> Vec3 in
                    let u = simd_normalize(Vec3(.random(in: -1...1, using: &g), .random(in: -1...1, using: &g), .random(in: -1...1, using: &g)))
                    return Vec3(repeating: 3) + Double.random(in: 15...60, using: &g) * u
                }
            var expanded = 0
            for p in pts { for c in fast.clusters where c.moments >= 0 && c.radius > 0.3 && c.terms.count > 20 {
                let away = simd_length(Vec3(c.x, c.y, c.z) - p)
                if away - c.radius >= c.reach && away >= ElectrostaticPotential.separation * c.radius { expanded += 1 }
            } }
            try expect(expanded > 1000, "only \(expanded) expansions of extended clusters")
            var a: [Double] = [], b: [Double] = []
            let td = elapsed { a = direct.evaluate(atBohr: pts) }, tf = elapsed { b = fast.evaluate(atBohr: pts) }
            let worst = zip(a, b).map { abs($0 - $1) }.max()!
            print(String(format: "    %d pairs in %d clusters: direct %.0f ms, clustered %.0f ms, largest difference %.1e a.u.", direct.pairs.count, fast.clusters.count, td * 1000, tf * 1000, worst))
            try expect(fast.clusters.contains { $0.moments >= 0 } && worst < 1e-6, "off by \(worst)")
            // Far away the copies are eight point dipoles; the sum of the potentials of the single molecules is exact.
            let single = ElectrostaticPotential(wavefunction: one)
            for p in pts.prefix(30) {
                var sum = 0.0
                for c in 0..<8 {
                    let shift = Vec3(Double(c % 2), Double((c / 2) % 2), Double(c / 4)) * 6.0
                    sum += single.evaluate(atBohr: [p - shift])[0]
                }
                try expectClose(direct.evaluate(atBohr: [p])[0], sum, tol: 1e-9)
            }
        },
        Check("analysis.linalg.missingCores") {
            // Effective core potentials and valence-only methods: the nuclei act with their charge less the core, so far
            // from a neutral molecule the potential vanishes.
            var ecp = try loadWavefunction("io/wfn/w1.fchk")
            ecp.atomicNumbers[0] = 36 + 1   // Rb with 28 core electrons replaced, on water's 10 electrons: a cation
            try expect(WavefunctionAnalysis.missingCores(ecp, molecularCharge: nil) == [28, 0, 0], "ECP")
            try expectClose(ElectrostaticPotential(wavefunction: ecp).evaluate(atBohr: [Vec3(0, 0, 200)])[0] * 200, 1, tol: 0.02)
            let water = try loadWavefunction("io/wfn/w1.fchk")
            try expect(WavefunctionAnalysis.missingCores(water, molecularCharge: nil) == [0, 0, 0], "all-electron")
            let xtb = try loadWavefunction("analysis/h2co_xtb.molden")
            try expect(WavefunctionAnalysis.missingCores(xtb, molecularCharge: 0).reduce(0, +) == 4, "xtb: \(WavefunctionAnalysis.missingCores(xtb, molecularCharge: 0))")
            try expect(abs(ElectrostaticPotential(wavefunction: xtb).evaluate(atBohr: [Vec3(0, 0, 200)])[0] * 200) < 0.02, "xtb potential")
        },
        Check("analysis.linalg.largeMolecule") {
            // Copies of a water molecule: Mulliken charges, electron count and dipole are those of the one molecule.
            // VIBEVIEW_BENCH=<copies> makes a big one and prints the time of each stage.
            let one = try loadWavefunction("analysis/water_tzvp.molden")
            let bench = ProcessInfo.processInfo.environment["VIBEVIEW_BENCH"].flatMap(Int.init)
            let count = bench ?? 4
            let wf = waterCopies(one, count, spacing: 5.5)
            final class Log: @unchecked Sendable { var at: [(String, UInt64)] = [] }
            let log = Log()
            let a = WavefunctionAnalysis.compute(wf, options: .init(molecularCharge: 0)) { log.at.append(($0.rawValue, DispatchTime.now().uptimeNanoseconds)) }!
            log.at.append(("", DispatchTime.now().uptimeNanoseconds))
            let ref = WavefunctionAnalysis.compute(one, options: .init(molecularCharge: 0, numericalIntegration: false))!
            print("    \(a.basisFunctionCount) functions, \(a.atomCount) atoms: "
                  + zip(log.at, log.at.dropFirst()).map { String(format: "%@ %.2f s", $0.0, Double($1.1 - $0.1) / 1e9) }.joined(separator: ", "))
            for k in 0..<a.atomCount { try expectClose(a.charges[.mulliken]![k], ref.charges[.mulliken]![k % 3], tol: 1e-9) }
            try expectClose(a.electronsFromDensity, Double(10 * count), tol: 1e-6 * Double(count))
            try expectClose(a.integratedElectrons!, Double(10 * count), tol: 2e-3 * Double(count))
            try expect(simd_length(a.dipoleAU - Double(count) * ref.dipoleAU) < 1e-6 * Double(count), "dipole \(a.dipoleAU)")
            if bench != nil {
                let n = wf.basis.functionCount
                let S = AOIntegrals.overlap(AnalysisBasis(wf.basis))
                let te = elapsed { _ = SymmetricEigen.decompose(S, n: n) }
                var C = S
                let tm = elapsed { PortableLA.gemmParallel(m: n, n: n, k: n, S, S, &C) }
                let m = min(n, 500)
                let t1 = elapsed { PortableLA.gemm(m: m, n: m, k: m, S, S, &C) }
                print(String(format: "    eigenvectors %.2f s; product %.0f Gflop/s on all cores, %.1f on one", te, 2 * pow(Double(n), 3) / tm / 1e9, 2 * pow(Double(m), 3) / t1 / 1e9))
                let spec = GridSpec.adaptive(wf, quality: .normal)
                let td = elapsed { _ = WavefunctionSurfaces.densityGrid(wf, grid: spec) }
                let to = elapsed { _ = WavefunctionSurfaces.orbitalGrid(wf, mo: 0, grid: spec) }
                let tf = elapsed { _ = RealSpaceAnalysis.fields(wf, grid: spec) }
                let esp = ElectrostaticPotential(wavefunction: wf)
                let pts = (0..<20_000).map { spec.point($0 % spec.counts[0], ($0 * 7) % spec.counts[1], ($0 * 13) % spec.counts[2]) * PhysConst.angstromToBohr }
                let tv = elapsed { _ = esp.evaluate(atBohr: pts) }
                print(String(format: "    %d grid points: density %.2f s, one orbital %.2f s, ELF fields %.2f s; potential at 20000 points %.2f s", spec.pointCount, td, to, tf, tv))
                let tp = elapsed { _ = OrbitalLocalization.pipekMezey(wf) }, ti = elapsed { _ = IntrinsicOrbitals.intrinsicBondOrbitals(wf) }
                print(String(format: "    localised orbitals: Pipek–Mezey %.2f s, intrinsic bond orbitals %.2f s", tp, ti))
            }
        },
    ]
}
