import Foundation
import MolCore
import MolSIMD
import MolIO
import MolAnalysis

// Orbitals from AIM wavefunction files (.wfn/.wfx) and from MO coefficients printed in program outputs.
// Fixtures in TestData/io/wfn/ (README.md there): water and OH from a small Hartree-Fock program of our own, written in
// the layouts of Gaussian's files:
//   w1  HF/STO-3G           pop=full gfinput output=wfn  (.log, .wfn, .wfx, .fchk)
//   w2  HF/6-31G(d)         Cartesian d (6D)              (.log, .wfn, .fchk)
//   w3  HF/cc-pVTZ          pure d and f (5D, 7F)          (.log, .wfn, .fchk)
//   w4  UHF/6-31G(d) OH     doublet, alpha + beta          (.log, .wfn, .fchk)
//   w5  HF/6-31G(d)         pop=full WITHOUT gfinput       (.log, .fchk): basis rebuilt from StandardBasisLibrary
//   w11 HF/6-31G(d)         pop=regular: 10 orbitals       (.log)
// Set VIBEVIEW_WFN_EXTRA to a folder with more <name>.log/.wfn/.fchk triples to compare those too.

func wfnURL(_ n: String) -> URL { testDataURL("io/wfn/" + n) }

/// Deterministic sample points (Bohr) around the nuclei.
func wfnPoints(_ wf: Wavefunction, count: Int = 60) -> [Vec3] {
    var s: UInt64 = 0x9E3779B97F4A7C15
    func r() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) * 2 - 1 }
    var out: [Vec3] = []
    for k in 0..<count {
        let c = wf.nuclearPositions[k % wf.nuclearPositions.count]
        out.append(c + Vec3(r(), r(), r()) * 2.5)
    }
    return out
}

/// Max deviation (relative to the largest value) between orbital `a` of `x` and orbital `b` of `y`, up to sign.
func wfnOrbitalDeviation(_ x: Wavefunction, _ a: Int, _ y: Wavefunction, _ b: Int, beta: Bool = false) -> Double {
    let pts = wfnPoints(x)
    let sx = beta ? (x.beta ?? x.alpha) : x.alpha, sy = beta ? (y.beta ?? y.alpha) : y.alpha
    let vx = OrbitalEvaluator(wavefunction: x).values(coefficients: Array(sx.orbital(a)), atBohr: pts)
    let vy = OrbitalEvaluator(wavefunction: y).values(coefficients: Array(sy.orbital(b)), atBohr: pts)
    let sign: Double = zip(vx, vy).reduce(0) { $0 + $1.0 * $1.1 } < 0 ? -1 : 1
    let scale = max(vx.map(abs).max() ?? 0, 1e-12)
    return zip(vx, vy).map { abs($0 - sign * $1) }.max()! / scale
}

/// Electron density of the occupied orbitals at the sample points.
fileprivate func wfnDensity(_ wf: Wavefunction, _ pts: [Vec3]) -> [Double] {
    let ev = OrbitalEvaluator(wavefunction: wf)
    var rho = [Double](repeating: 0, count: pts.count)
    func add(_ set: MOCoefficients, _ n: Int, _ w: Double) {
        for k in 0..<min(n, set.orbitalCount) {
            for (i, v) in ev.values(coefficients: Array(set.orbital(k)), atBohr: pts).enumerated() { rho[i] += w * v * v }
        }
    }
    if let b = wf.beta { add(wf.alpha, wf.alphaElectrons, 1); add(b, wf.betaElectrons, 1) }
    else { add(wf.alpha, wf.betaElectrons, 1); add(wf.alpha, wf.alphaElectrons, 1) }
    return rho
}

func wfnFchk(_ n: String) throws -> Wavefunction {
    guard let w = try FormattedCheckpoint.read(url: wfnURL(n)).wavefunction else { throw CheckFailure(description: "\(n): no wavefunction") }
    return w
}

fileprivate func wfnLog(_ url: URL) throws -> GaussianLogOrbitals {
    let text = try readText(url)
    guard let g = GaussianLogOrbitals.read(text) else {
        throw CheckFailure(description: "\(url.lastPathComponent): \(GaussianLogOrbitals.diagnose(text).failure ?? "no orbitals")")
    }
    return g
}

/// Log coefficients equal the fchk ones (same functions, order and normalization) to the printed 5 decimals.
fileprivate func wfnCompareCoefficients(_ log: Wavefunction, _ fchk: Wavefunction, tol: Double = 6e-6) throws {
    try expect(log.basis.functionCount == fchk.basis.functionCount, "nbf \(log.basis.functionCount) vs \(fchk.basis.functionCount)")
    try expect(log.basis.shells.count == fchk.basis.shells.count, "shells \(log.basis.shells.count) vs \(fchk.basis.shells.count)")
    for (a, b) in zip(log.basis.shells, fchk.basis.shells) {
        try expect(a.angularMomentum == b.angularMomentum && a.isPure == b.isPure && a.isSP == b.isSP && a.atomIndex == b.atomIndex,
                   "shell type l=\(a.angularMomentum)/\(b.angularMomentum) pure=\(a.isPure)/\(b.isPure)")
        try expect(a.exponents.count == b.exponents.count && a.coefficients.count == b.coefficients.count
                   && a.spCoefficients?.count == b.spCoefficients?.count, "\(a.exponents.count) primitives vs \(b.exponents.count)")
        for (e1, e2) in zip(a.exponents, b.exponents) { try expect(abs(e1 - e2) <= 1e-7 * e2, "exponent \(e1) vs \(e2)") }
        for (c1, c2) in zip(a.coefficients + (a.spCoefficients ?? []), b.coefficients + (b.spCoefficients ?? [])) {
            try expect(abs(c1 - c2) <= 1e-6 * max(0.01, abs(c2)), "contraction coefficient \(c1) vs \(c2)")
        }
        try expect(simd_length(a.center - b.center) < 1e-4, "centre \(a.center) vs \(b.center)")
    }
    func cmp(_ x: MOCoefficients, _ y: MOCoefficients) throws {
        try expect(x.orbitalCount == y.orbitalCount, "MOs \(x.orbitalCount) vs \(y.orbitalCount)")
        try expect(x.occupiedCount == y.occupiedCount, "occupied \(x.occupiedCount) vs \(y.occupiedCount)")
        var worst = 0.0
        for (u, v) in zip(x.coefficients, y.coefficients) { worst = max(worst, abs(u - v)) }
        try expect(worst <= tol, "largest coefficient difference \(worst)")
        for (u, v) in zip(x.energies, y.energies) { try expect(abs(u - v) <= 6e-5 * max(1, abs(v)), "energy \(u) vs \(v)") }
    }
    try cmp(log.alpha, fchk.alpha)
    try expect((log.beta == nil) == (fchk.beta == nil), "unrestricted mismatch")
    if let b = log.beta, let c = fchk.beta { try cmp(b, c) }
    try expect(log.betaElectrons == fchk.betaElectrons, "beta electrons \(log.betaElectrons) vs \(fchk.betaElectrons)")
}

/// Every orbital of the .wfn (occupied only) matches the fchk one point by point; densities agree.
fileprivate func wfnCompareAIM(_ aim: Wavefunction, _ fchk: Wavefunction, tol: Double = 2e-6) throws {
    try expect(aim.alphaElectrons == fchk.alphaElectrons && aim.betaElectrons == fchk.betaElectrons,
               "electrons \(aim.alphaElectrons)/\(aim.betaElectrons) vs \(fchk.alphaElectrons)/\(fchk.betaElectrons)")
    for k in 0..<aim.alphaElectrons {
        let d = wfnOrbitalDeviation(aim, k, fchk, k)
        try expect(d < tol, "alpha MO \(k + 1): deviation \(d)")
    }
    if aim.beta != nil {
        for k in 0..<aim.betaElectrons {
            let d = wfnOrbitalDeviation(aim, k, fchk, k, beta: true)
            try expect(d < tol, "beta MO \(k + 1): deviation \(d)")
        }
    }
    let pts = wfnPoints(fchk)
    let r1 = wfnDensity(aim, pts), r2 = wfnDensity(fchk, pts)
    let m = r2.max() ?? 1
    for (a, b) in zip(r1, r2) { try expect(abs(a - b) <= tol * m, "density \(a) vs \(b)") }
}

extension Checks {
    static let wavefunction: [Check] = [
        Check("io.wfn.parseWater") {
            let f = try AIMWavefunctionFile.read(url: wfnURL("w1.wfn"))
            try expect(f.kind == .wfn && f.nuclei.count == 3 && f.primitives.count == 21 && f.mos.count == 5)
            try expect(f.nuclei.map(\.atomicNumber) == [8, 1, 1])
            try expectClose(f.totalEnergy ?? 0, -74.963630821849, tol: 1e-9)
            try expectClose(f.mos[0].energy, -20.242557, tol: 1e-6)
            let m = f.molecule
            try expect(m.charge == 0 && m.multiplicity == 1)
            try expectClose(m.atoms[1].position.y, 1.43619185 * bohrToAngstrom, tol: 1e-7)
            let wf = try expectWavefunction(f.wavefunction)
            try expect(wf.alpha.occupiedCount == 5 && wf.beta == nil && wf.betaElectrons == 5)
            // 21 primitives: O s×6 (6 distinct exponents), O p×3 exponents, H s×3 each → 6 + 9 + 3 + 3 functions
            try expect(wf.basis.functionCount == 21, "nbf \(wf.basis.functionCount)")
        },
        Check("io.wfn.primitiveTypes") {
            // AIMPAC order: d xx yy zz xy xz yz; f xxx yyy zzz xxy xxz yyz xyy xzz yzz xyz; g zzzz … xxxx
            try expect(AIMWavefunctionFile.powers(ofType: 8)! == (1, 1, 0))
            try expect(AIMWavefunctionFile.powers(ofType: 14)! == (2, 1, 0) && AIMWavefunctionFile.powers(ofType: 17)! == (1, 2, 0))
            try expect(AIMWavefunctionFile.powers(ofType: 20)! == (1, 1, 1))
            try expect(AIMWavefunctionFile.powers(ofType: 21)! == (0, 0, 4) && AIMWavefunctionFile.powers(ofType: 35)! == (4, 0, 0))
            try expect(AIMWavefunctionFile.powers(ofType: 56)! == (5, 0, 0) && AIMWavefunctionFile.powers(ofType: 57) == nil)
        },
        Check("io.wfn.matchesFchk.sto3g") {
            try wfnCompareAIM(try expectWavefunction(try AIMWavefunctionFile.read(url: wfnURL("w1.wfn")).wavefunction), try wfnFchk("w1.fchk"))
        },
        Check("io.wfn.matchesFchk.cartesianD") {
            try wfnCompareAIM(try expectWavefunction(try AIMWavefunctionFile.read(url: wfnURL("w2.wfn")).wavefunction), try wfnFchk("w2.fchk"))
        },
        Check("io.wfn.matchesFchk.pureDF") {
            try wfnCompareAIM(try expectWavefunction(try AIMWavefunctionFile.read(url: wfnURL("w3.wfn")).wavefunction), try wfnFchk("w3.fchk"))
        },
        Check("io.wfn.matchesFchk.unrestricted") {
            let f = try AIMWavefunctionFile.read(url: wfnURL("w4.wfn"))
            try expect(f.isUnrestricted && f.mos.filter { $0.isBeta == true }.count == 4, "beta MOs from the numbering jump")
            try expect(f.molecule.multiplicity == 2 && f.molecule.charge == 0)
            try wfnCompareAIM(try expectWavefunction(f.wavefunction), try wfnFchk("w4.fchk"))
        },
        Check("io.wfx.sameAsWfn") {
            let x = try AIMWavefunctionFile.read(url: wfnURL("w1.wfx"))
            let n = try AIMWavefunctionFile.read(url: wfnURL("w1.wfn"))
            try expect(x.kind == .wfx && x.nuclei.count == 3 && x.primitives == n.primitives && x.mos.count == n.mos.count)
            try expect(x.netCharge == 0 && x.multiplicity == 1 && x.mos.allSatisfy { $0.isBeta == false })
            for (a, b) in zip(x.mos, n.mos) {
                try expect(a.coefficients == b.coefficients && a.occupation == b.occupation && a.energy == b.energy)
            }
            try wfnCompareAIM(try expectWavefunction(x.wavefunction), try wfnFchk("w1.fchk"))
        },
        Check("io.wfn.loaderAndDetection") {
            for name in ["w1.wfn", "w1.wfx"] {
                let text = try readText(wfnURL(name))
                try expect(MoleculeFileFormat.detect(contents: text) == .aimWavefunction, "\(name) sniffed")
                try expect(MoleculeFileFormat.detect(url: wfnURL(name)) == .aimWavefunction, "\(name) by URL")
                let l = try MolecularFileLoader.load(url: wfnURL(name))
                try expect(l.format == .aimWavefunction && l.wavefunction != nil && l.molecule.atoms.count == 3)
                try expect(l.result?.orbitals.count == 5 && l.result?.orbitals.allSatisfy(\.occupied) == true)
            }
            try expect(MoleculeFileFormat.format(forExtension: "WFX") == .aimWavefunction && !MoleculeFileFormat.aimWavefunction.canWrite)
        },
        Check("io.wfn.companionOfLog") {
            // w1.log + w1.wfn + w1.fchk + w1.chk-less folder: the fchk wins (first in rank), the wfn is skipped.
            let (file, comps) = try MolecularFileLoader.loadWithCompanions(url: wfnURL("w1.log"))
            try expect(file.wavefunction != nil)
            let used = comps.filter { $0.role == .wavefunction && $0.used }.map { $0.url.lastPathComponent }
            try expect(used == ["w1.fchk"], "used \(used)")
            try expect(comps.contains { $0.url.lastPathComponent == "w1.wfn" && !$0.used }, "wfn listed as a companion")
            try expect(CompanionFiles.baseName(of: "job.wfx") == "job")
        },
        Check("io.gaussian.logOrbitals.sto3g") {
            let g = try wfnLog(wfnURL("w1.log"))
            try expect(g.basisSource == "gfinput" && g.printedAlpha.count == 7)
            try wfnCompareCoefficients(g.wavefunction, try wfnFchk("w1.fchk"))
        },
        Check("io.gaussian.logOrbitals.cartesianD") {
            let g = try wfnLog(wfnURL("w2.log"))
            try expect(g.wavefunction.basis.shells.contains { $0.angularMomentum == 2 && !$0.isPure }, "6D")
            try wfnCompareCoefficients(g.wavefunction, try wfnFchk("w2.fchk"))
        },
        Check("io.gaussian.logOrbitals.pureDF") {
            let g = try wfnLog(wfnURL("w3.log"))
            try expect(g.wavefunction.basis.shells.contains { $0.angularMomentum == 3 && $0.isPure }, "7F")
            let f = try wfnFchk("w3.fchk")
            try wfnCompareCoefficients(g.wavefunction, f)
            // and the drawn values agree with the checkpoint to the printed precision
            for k in [2, 4, 5, 10] { try expect(wfnOrbitalDeviation(g.wavefunction, k, f, k) < 2e-4, "MO \(k + 1)") }
        },
        Check("io.gaussian.logOrbitals.unrestricted") {
            let g = try wfnLog(wfnURL("w4.log"))
            try expect(g.wavefunction.isUnrestricted && g.wavefunction.alphaElectrons == 5 && g.wavefunction.betaElectrons == 4)
            try wfnCompareCoefficients(g.wavefunction, try wfnFchk("w4.fchk"))
        },
        Check("io.gaussian.logOrbitals.libraryBasis") {
            // pop=full without gfinput: "Standard basis: 6-31G(d) (6D, 7F)" rebuilt from the library.
            let text = try readText(wfnURL("w5.log"))
            try expect(!text.contains("AO basis set in the form"))
            let g = try wfnLog(wfnURL("w5.log"))
            try expect(g.basisSource.hasPrefix("library:"), g.basisSource)
            try wfnCompareCoefficients(g.wavefunction, try wfnFchk("w5.fchk"))
            try expect(StandardBasisLibrary.knows("6-31G*") && StandardBasisLibrary.knows("6-31G**") && StandardBasisLibrary.knows("CC-pVTZ"))
            try expect(!StandardBasisLibrary.knows("nonsense") && StandardBasisLibrary.elements(basis: "STO-3G") == Array(1...36))
        },
        Check("io.gaussian.logOrbitals.partial") {
            // pop=regular (w11, the same HF/6-31G(d) run as w5) prints MOs 1-10 only: the others have zero
            // coefficients but keep their energies from the eigenvalue lines.
            let g = try wfnLog(wfnURL("w11.log"))
            let f = try wfnFchk("w5.fchk")
            try expect(g.printedAlpha == Array(0..<10), "printed \(g.printedAlpha)")
            let w = g.wavefunction
            try expect(w.alpha.orbitalCount == 19 && w.alphaElectrons == 5)
            for k in 0..<19 {
                try expect(abs(w.alpha.energies[k] - f.alpha.energies[k]) < 6e-5, "energy \(k + 1)")
                let row = w.alpha.orbital(k), ref = f.alpha.orbital(k)
                if k < 10 {
                    try expect(zip(row, ref).allSatisfy { abs($0 - $1) < 6e-6 }, "MO \(k + 1) coefficients")
                } else {
                    try expect(row.allSatisfy { $0 == 0 }, "MO \(k + 1) not printed")
                }
            }
        },
        Check("io.gaussian.logOrbitals.loader") {
            let l = try MolecularFileLoader.load(url: wfnURL("w2.log"))
            try expect(l.format == .gaussianOutput && l.wavefunction != nil && l.result?.orbitals.isEmpty == false)
            // A log without coefficients keeps working and explains why there are no orbitals.
            let old = try readText(testDataURL("io/gaussian/water_optfreq_td.log"))
            try expect(GaussianLogOrbitals.read(old) == nil)
            let d = GaussianLogOrbitals.diagnose(old)
            try expect(!d.hasCoefficients && d.failure != nil)
            let d5 = GaussianLogOrbitals.diagnose(try readText(wfnURL("w5.log")))
            try expect(d5.hasCoefficients && !d5.hasBasisPrintout && d5.basisName == "6-31G(d)" && d5.libraryHasBasis && d5.failure == nil)
        },
        Check("io.orca.outOrbitals") {
            // ORCA 6.1.1, Print[P_Basis] 2 + Print[P_MOs] 1: same orbitals as its orca_2mkl Molden file.
            let text = try readText(testDataURL("io/orca/water_optfreq.out"))
            guard let o = OrcaOutputOrbitals.read(text) else {
                throw CheckFailure(description: OrcaOutputOrbitals.diagnose(text).failure ?? "nil")
            }
            let m = try MoldenFile.read(url: testDataURL("io/orca/water_optfreq.molden.input"))
            guard let mw = m.wavefunction else { throw CheckFailure(description: "molden has no wavefunction") }
            let w = o.wavefunction
            try expect(w.basis.functionCount == 7 && w.alpha.orbitalCount == 7 && w.alphaElectrons == 5 && w.betaElectrons == 5)
            for k in 0..<7 {
                let d = wfnOrbitalDeviation(w, k, mw, k)
                try expect(d < 1e-4, "MO \(k + 1): deviation \(d)")   // 6 printed decimals
            }
            let l = try MolecularFileLoader.load(url: testDataURL("io/orca/water_optfreq.out"))
            try expect(l.wavefunction != nil)
            // Outputs without the printouts still load, without orbitals, and say why.
            let plain = try readText(testDataURL("io/orca/h2co_tddft.out"))
            try expect(OrcaOutputOrbitals.read(plain) == nil && !OrcaOutputOrbitals.diagnose(plain).hasBasisPrintout)
        },
    ] + orcaPrintedMOs + wavefunctionExtra

    /// Optional: every <name>.wfn / <name>.log in $VIBEVIEW_WFN_EXTRA against <name>.fchk (more basis sets).
    static var wavefunctionExtra: [Check] {
        guard let dir = ProcessInfo.processInfo.environment["VIBEVIEW_WFN_EXTRA"], !dir.isEmpty else { return [] }
        let base = URL(fileURLWithPath: dir)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".fchk") }.sorted()
        return names.map { fchkName in
            let stem = String(fchkName.dropLast(5))
            return Check("io.wfn.extra.\(stem)") {
                guard let f = try FormattedCheckpoint.read(url: base.appendingPathComponent(fchkName)).wavefunction else { return }
                var did = 0
                let wfn = base.appendingPathComponent(stem + ".wfn")
                if FileManager.default.fileExists(atPath: wfn.path) {
                    try wfnCompareAIM(try expectWavefunction(try AIMWavefunctionFile.read(url: wfn).wavefunction), f, tol: 5e-6); did += 1
                }
                let log = base.appendingPathComponent(stem + ".log")
                if FileManager.default.fileExists(atPath: log.path) {
                    try wfnCompareCoefficients(try wfnLog(log).wavefunction, f); did += 1
                }
                print("    \(stem): \(did) comparison(s), nbf \(f.basis.functionCount)")
            }
        }
    }
}

fileprivate func expectWavefunction(_ w: Wavefunction?) throws -> Wavefunction {
    guard let w else { throw CheckFailure(description: "no wavefunction") }
    return w
}
