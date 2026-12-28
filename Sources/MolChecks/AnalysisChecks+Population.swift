import Foundation
import MolSIMD
import MolCore
import MolIO
import MolAnalysis

// Wavefunction analysis (Mulliken / Löwdin / Becke charges, spin populations, Mayer and Wiberg bond orders,
// dipole) against the values of an independent
// Hartree-Fock program (TestData/io/wfn/README.md) and those ORCA 6 printed for the same wavefunctions.

private func fchkWF(_ name: String) throws -> Wavefunction {
    guard let wf = try FormattedCheckpoint.read(url: testDataURL("io/wfn/\(name)")).wavefunction else {
        throw CheckFailure(description: "no wavefunction in \(name)") }
    return wf
}

private func moldenWF(_ name: String) throws -> Wavefunction {
    guard let wf = try MoldenFile.read(url: testDataURL("io/orca/\(name)")).wavefunction else {
        throw CheckFailure(description: "no wavefunction in \(name)") }
    return wf
}

private func analyse(_ wf: Wavefunction, charge: Int = 0, becke: Bool = false) throws -> WavefunctionAnalysis {
    guard let a = WavefunctionAnalysis.compute(wf, options: .init(molecularCharge: charge, numericalIntegration: becke)) else {
        throw CheckFailure(description: "analysis returned nil") }
    return a
}

private func fmt(_ v: [Double]) -> String { v.map { String(format: "%+.6f", $0) }.joined(separator: " ") }

private func expectVector(_ got: [Double]?, _ want: [Double], tol: Double, _ what: String) throws {
    guard let got, got.count == want.count else { throw CheckFailure(description: "\(what): missing / wrong length") }
    let worst = zip(got, want).map { abs($0 - $1) }.max() ?? 0
    try expect(worst <= tol, "\(what): got \(fmt(got)) want \(fmt(want)) (max dev \(worst))")
}

extension Checks {
    static let analysisPopulation: [Check] = [
        Check("analysis.population.overlapIdentity") {
            // S has a unit diagonal and Tr(PS) = N for Cartesian (6D) and pure (5D/7F) bases and SP shells.
            for name in ["w1.fchk", "w2.fchk", "w3.fchk", "w4.fchk"] {
                let wf = try fchkWF(name)
                let a = try analyse(wf)
                try expect(a.maxNormalizationError < 1e-8, "\(name) max |S_μμ − 1| = \(a.maxNormalizationError)")
                try expectClose(a.electronsFromDensity, Double(a.electronCount), tol: 1e-6)
                // Löwdin S^½ S^½ = S.
                let s = AOIntegrals.overlap(AnalysisBasis(wf.basis))
                let n = a.basisFunctionCount
                guard let r = DenseMatrix.sqrtAndInverseSqrt(s, n: n) else { throw CheckFailure(description: "\(name) S^½ failed") }
                let s2 = DenseMatrix.multiply(r.sqrt, r.sqrt, n: n)
                let id = DenseMatrix.multiply(r.sqrt, r.invSqrt, n: n)
                var e1 = 0.0, e2 = 0.0
                for i in 0..<n { for j in 0..<n { e1 = max(e1, abs(s2[i * n + j] - s[i * n + j])); e2 = max(e2, abs(id[i * n + j] - (i == j ? 1 : 0))) } }
                try expect(e1 < 1e-10 && e2 < 1e-9, "\(name) S^½ errors \(e1) \(e2)")
            }
        },
        Check("analysis.population.checkpointMulliken") {
            // Mulliken charges and dipole moment (Debye) of the program that made the files.
            let cases: [(String, [Double], Double)] = [
                ("w1.fchk", [-0.361465, 0.180733, 0.180733], -1.7204),   // HF/STO-3G
                ("w2.fchk", [-0.865610, 0.432805, 0.432805], -2.2320),   // HF/6-31G(d), 6D
                ("w3.fchk", [-0.485245, 0.242623, 0.242623], -2.0315),   // HF/cc-pVTZ, 5D 7F
                ("w4.fchk", [-0.441989, 0.441989], -1.8955),             // UHF/6-31G(d) OH radical
            ]
            for (name, q, dz) in cases {
                let a = try analyse(try fchkWF(name))
                try expectVector(a.charges[.mulliken], q, tol: 2e-6, "\(name) Mulliken")
                try expectClose(a.charges[.mulliken]!.reduce(0, +), 0, tol: 1e-8)
                let d = a.dipoleDebye
                print("    \(name): Mulliken \(fmt(a.charges[.mulliken]!)) dipole \(String(format: "%.4f %.4f %.4f", d.x, d.y, d.z)) D (reference z \(dz))")
                try expect(abs(d.x) < 1e-4 && abs(d.y) < 1e-4 && abs(d.z - dz) < 1e-4, "\(name) dipole \(d) want z \(dz)")
            }
            let oh = try analyse(try fchkWF("w4.fchk"))
            try expectVector(oh.spinPopulations[.mulliken], [1.053887, -0.053887], tol: 2e-6, "w4 Mulliken spin")
            try expect(oh.isOpenShell && oh.isUnrestricted, "w4 open shell")
            try expect(abs((oh.spinContamination ?? 0) - 0.75) < 0.02, "w4 <S²> \(oh.spinContamination ?? .nan)")
        },
        Check("analysis.population.orcaClosedShell") {
            // ORCA 6 B3LYP/def2-SVP formaldehyde (h2co_tddft.out): Mulliken, Löwdin, Mayer, dipole.
            let a = try analyse(try moldenWF("h2co_tddft.molden.input"), becke: true)
            try expectVector(a.charges[.mulliken], [0.176147, -0.210203, 0.017028, 0.017028], tol: 2e-5, "Mulliken")
            try expectVector(a.charges[.lowdin], [0.138925, -0.118408, -0.010258, -0.010258], tol: 2e-5, "Löwdin")
            let co = a.bondOrder(0, 1), ch = a.bondOrder(0, 2)
            print("    h2co: Mayer C–O \(String(format: "%.4f", co)) C–H \(String(format: "%.4f", ch)) (ORCA 2.1379 / 0.9180); Wiberg(Löwdin) C–O \(String(format: "%.4f", a.bondOrder(0, 1, wiberg: true)))")
            try expect(abs(co - 2.1379) < 1e-3 && abs(ch - 0.9180) < 1e-3, "Mayer C–O \(co) C–H \(ch)")
            // Löwdin-basis Wiberg indices run higher than Mayer for polar multiple bonds (≈ 2.4 here).
            try expect(abs(a.bondOrder(0, 1, wiberg: true) - 2.2) < 0.3, "Wiberg C–O \(a.bondOrder(0, 1, wiberg: true))")
            let d = a.dipoleAU
            print("    h2co: dipole \(String(format: "%.6f %.6f %.6f", d.x, d.y, d.z)) au, |μ| = \(String(format: "%.5f", simd_length(a.dipoleDebye))) D (ORCA −0.852137 au, 2.165960 D)")
            try expect(abs(d.z - -0.852137) < 2e-4 && abs(d.x) < 1e-5 && abs(d.y) < 1e-5, "dipole \(d)")
            // Becke: electron count, charges sum to the molecular charge.
            let ne = a.integratedElectrons ?? .nan
            let qb = a.charges[.becke] ?? []
            print("    h2co: ∫ρ = \(String(format: "%.5f", ne)); Becke \(fmt(qb))")
            try expect(abs(ne - 16) < 2e-3, "∫ρ = \(ne)")
            try expect(abs(qb.reduce(0, +)) < 2e-3, "Becke sum \(qb.reduce(0, +))")
            // (Becke charges depend strongly on the cell radii; only symmetry is checked here.)
            try expect(qb.count == 4 && abs(qb[2] - qb[3]) < 1e-6, "Becke symmetry \(qb)")
        },
        Check("analysis.population.orcaOpenShell") {
            // ORCA 6 UHF/STO-3G OH (oh_uhf.out).
            let a = try analyse(try moldenWF("oh_uhf.molden.input"), becke: true)
            try expectVector(a.charges[.mulliken], [-0.164453, 0.164453], tol: 2e-5, "Mulliken")
            try expectVector(a.spinPopulations[.mulliken], [1.069760, -0.069760], tol: 2e-5, "Mulliken spin")
            try expectVector(a.charges[.lowdin], [-0.109515, 0.109515], tol: 2e-5, "Löwdin")
            try expectVector(a.spinPopulations[.lowdin], [1.055980, -0.055980], tol: 2e-5, "Löwdin spin")
            try expect(abs(a.bondOrder(0, 1) - 0.9681) < 1e-3, "Mayer O–H \(a.bondOrder(0, 1))")
            try expect(abs(a.dipoleAU.z - 0.502987) < 2e-4, "dipole \(a.dipoleAU)")
            let sb = a.spinPopulations[.becke] ?? []
            try expect(sb.count == 2 && abs(sb.reduce(0, +) - 1) < 2e-3, "Becke spin \(sb)")
        },
        Check("analysis.population.aimWfn") {
            // AIM .wfn (primitive basis): Mulliken differs from the contracted-basis values, but the density, so
            // the electron count and the dipole, must match.
            for (name, dz) in [("w1.wfn", -1.7204), ("w3.wfn", -2.0315), ("w4.wfn", -1.8955)] {
                guard let wf = try AIMWavefunctionFile.read(url: testDataURL("io/wfn/\(name)")).wavefunction else {
                    throw CheckFailure(description: "no wavefunction in \(name)") }
                let a = try analyse(wf)
                try expectClose(a.electronsFromDensity, Double(a.electronCount), tol: 1e-4)
                try expect(abs(a.dipoleDebye.z - dz) < 2e-3, "\(name) dipole \(a.dipoleDebye) want z \(dz)")
                try expectClose(a.charges[.mulliken]!.reduce(0, +), 0, tol: 1e-4)
            }
        },
        Check("analysis.population.ionAndEcp") {
            // Charges sum to the molecular charge; the automatic dipole origin of an ion is the centre of nuclear
            // charge; ECP cores recognised from the electron deficit.
            var wf = try fchkWF("w1.fchk")
            // Water cation from the same orbitals: drop the HOMO (as a restricted-open shell).
            wf.betaElectronCount = wf.alphaElectrons - 1
            let a = try analyse(wf, charge: 1)
            try expectClose(a.charges[.mulliken]!.reduce(0, +), 1, tol: 1e-8)
            try expectClose(a.charges[.lowdin]!.reduce(0, +), 1, tol: 1e-8)
            try expectClose(a.molecularCharge, 1, tol: 1e-12)
            try expect(a.isOpenShell && a.frontier.count == 2, "ROHF frontier")
            let zc = zip(a.nuclearCharges, wf.nuclearPositions).reduce(Vec3.zero) { $0 + $1.0 * $1.1 } / a.nuclearCharges.reduce(0, +)
            try expect(simd_length(a.dipoleOrigin - zc) < 1e-12, "ion origin")
            try expect(WavefunctionAnalysis.ecpCores([53, 1], electrons: 26, molecularCharge: 0) == [28, 0], "HI ECP")
            try expect(WavefunctionAnalysis.ecpCores([53, 1], electrons: 54, molecularCharge: 0) == [0, 0], "HI all-electron")
            try expect(WavefunctionAnalysis.ecpCores([8, 1, 1], electrons: 9, molecularCharge: 1) == [0, 0, 0], "cation")
        },
    ]
}
