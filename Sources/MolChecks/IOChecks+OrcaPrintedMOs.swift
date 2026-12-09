import Foundation
import MolCore
@testable import MolIO
import MolAnalysis

// ORCA "MOLECULAR ORBITALS" printouts (Print[P_MOs] 1 / LargePrint) beyond the small STO-3G water fixture:
// d/f/g functions, coefficients that fill their 10-character field and run into the previous one, atom numbers
// past 999, UHF alpha + beta, optimizations with one printout per cycle (the last complete one is used), one element
// with two basis sets. The outputs are written here in ORCA 6's layout (see water_optfreq.out) from fchk / Molden
// wavefunctions, so the expected orbitals are known.

/// One ORCA-style printout: coordinates, basis dimension, basis set in input format, MO coefficients.
struct OrcaPrintoutWriter {
    var basis: BasisSet
    var atomicNumbers: [Int]
    var positions: [Vec3]                    // Bohr
    /// Per set (alpha, beta): orbital index → coefficients in BasisSet order, energy, occupation.
    var sets: [[(mo: Int, coefs: [Double], energy: Double, occ: Double)]]
    var title = "MOLECULAR ORBITALS (RHF, ROHF)"
    /// Rows to print before stopping (a run killed while printing).
    var cutAfterRows: Int?
    var inputLines: [String] = ["! B3LYP def2-SVP LargePrint PrintBasis"]
    var version = "6.1.1"
    /// Extra text after the MO block of each cycle (charges, dipole, …) and at the very end.
    var afterMOs = ""
    var trailer = ""

    static func sym(_ z: Int) -> String { IOElements.symbol(z) }

    /// ORCA function labels and signs of a shell, in ORCA's row order, with the BasisSet position of each row.
    static func rows(l: Int, shellNumber k: Int) -> [(label: String, target: Int, sign: Double)] {
        switch l {
        case 0: return [("\(k)s", 0, 1)]
        case 1: return [("\(k)pz", 2, 1), ("\(k)px", 0, 1), ("\(k)py", 1, 1)]
        case 2: return zip(["dz2", "dxz", "dyz", "dx2y2", "dxy"], 0..<5).map { ("\(k)\($0.0)", $0.1, 1) }
        default:
            let letter = Array("spdfghi")[l]
            return BasisSet.pureOrder(l).enumerated().map { (i, m) in
                ("\(k)\(letter)\(m > 0 ? "+" : "")\(m)", i, abs(m) >= 3 ? -1 : 1)
            }
        }
    }

    func coordinates() -> String {
        var o = "----------------------------\nCARTESIAN COORDINATES (A.U.)\n----------------------------\n"
        o += "  NO LB      ZA    FRAG     MASS         X           Y           Z\n"
        for (a, z) in atomicNumbers.enumerated() {
            let p = positions[a]
            o += String(format: "%4d %-2@ %8.4f %4d %9.3f %12.6f %12.6f %12.6f\n", a, Self.sym(z) as NSString, Double(z), 0, 1.0, p.x, p.y, p.z)
        }
        return o + "\n"
    }

    /// Basis printout, one block per distinct shell list (several per element when atoms differ).
    func basisPrintout() -> (String, groups: String) {
        var blocks: [(z: Int, shells: [BasisSet.Shell])] = []
        var atomGroup: [Int] = []
        for a in atomicNumbers.indices {
            let sh = basis.shells.filter { $0.atomIndex == a }
            func same(_ x: [BasisSet.Shell]) -> Bool {
                x.count == sh.count && zip(x, sh).allSatisfy { $0.angularMomentum == $1.angularMomentum && $0.exponents == $1.exponents }
            }
            if let g = blocks.firstIndex(where: { $0.z == atomicNumbers[a] && same($0.shells) }) { atomGroup.append(g) }
            else { blocks.append((atomicNumbers[a], sh)); atomGroup.append(blocks.count - 1) }
        }
        var info = "---------------------\nBASIS SET INFORMATION\n---------------------\nThere are \(blocks.count) groups of distinct atoms\n\n"
        for (g, b) in blocks.enumerated() {
            var counts = [Int](repeating: 0, count: 7)
            for s in b.shells { counts[s.angularMomentum] += 1 }
            let pat = zip(Array("spdfghi"), counts).filter { $0.1 > 0 }.map { "\($0.1)\($0.0)" }.joined()
            info += " Group \(String(format: "%3d", g + 1)) Type \(Self.sym(b.z).padding(toLength: 3, withPad: " ", startingAt: 0)): \(pat) contracted to \(pat) pattern {1}\n"
        }
        info += "\n"
        for (a, g) in atomGroup.enumerated() { info += "Atom \(String(format: "%3d", a))\(Self.sym(atomicNumbers[a]).padding(toLength: 2, withPad: " ", startingAt: 0))   basis set group =>   \(g + 1)\n" }
        var o = "-------------------------\nBASIS SET IN INPUT FORMAT\n-------------------------\n\n"
        for b in blocks {
            o += " # Basis set for element : \(Self.sym(b.z)) \n NewGTO \(Self.sym(b.z)) \n"
            for s in b.shells {
                o += " \(Array("SPDFGHI")[s.angularMomentum]) \(s.exponents.count) \n"
                for (k, e) in s.exponents.enumerated() { o += String(format: "%4d %18.10f %15.10f\n", k + 1, e, s.coefficients[k]) }
            }
            o += "  end;\n\n"
        }
        return (o + "------------------------------------------------------------------------------\n", info + "\n")
    }

    func moBlock() -> String {
        // ORCA rows: per atom, per shell (in printout order), labels numbered per l on the atom.
        var rowMap: [(label: String, index: Int, sign: Double, atom: Int)] = []
        var counter: [Int: [Int: Int]] = [:]
        for (si, off) in basis.shellOffsets.enumerated() {
            let s = basis.shells[si]
            let k = (counter[s.atomIndex]?[s.angularMomentum] ?? 0) + 1
            counter[s.atomIndex, default: [:]][s.angularMomentum] = k
            for r in Self.rows(l: s.angularMomentum, shellNumber: k) { rowMap.append((r.label, off + r.target, r.sign, s.atomIndex)) }
        }
        var o = "\(String(repeating: "-", count: title.count))\n\(title)\n\(String(repeating: "-", count: title.count))\n"
        var printedRows = 0
        for (si, set) in sets.enumerated() {
            if si > 0 { o += "\n" }
            for g in stride(from: 0, to: set.count, by: 6) {
                let cols = Array(set[g..<min(g + 6, set.count)])
                o += String(repeating: " ", count: 16) + cols.map { String(format: "%10d", $0.mo) }.joined() + "   \n"
                o += String(repeating: " ", count: 16) + cols.map { String(format: "%10.5f", $0.energy) }.joined() + "\n"
                o += String(repeating: " ", count: 16) + cols.map { String(format: "%10.5f", $0.occ) }.joined() + "\n"
                o += String(repeating: " ", count: 16) + cols.map { _ in "  --------" }.joined() + "\n"
                for r in rowMap {
                    if let cut = cutAfterRows, printedRows >= cut { return o }
                    let head = String(format: "%3d", r.atom) + Self.sym(atomicNumbers[r.atom]).padding(toLength: 2, withPad: " ", startingAt: 0)
                        + "  " + r.label.padding(toLength: 9, withPad: " ", startingAt: 0)
                    o += head + cols.map { String(format: "%10.6f", $0.coefs[r.index] * r.sign) }.joined() + "\n"
                    printedRows += 1
                }
            }
        }
        return o + "\n"
    }

    func text(cycles: Int = 1) -> String {
        var o = "                                 *****************\n                                 * O   R   C   A *\n                                 *****************\n\n"
        o += "                         Program Version \(version)  -  RELEASE   -\n\n"
        o += "================================================================================\n                                       INPUT FILE\n"
        o += "================================================================================\nNAME = job.inp\n"
        for (k, l) in inputLines.enumerated() { o += "|\(String(format: "%3d", k + 1))> \(l)\n" }
        o += "|\(String(format: "%3d", inputLines.count + 1))>                          ****END OF INPUT****\n"
        o += "================================================================================\n\n"
        let (bp, info) = basisPrintout()
        for _ in 0..<cycles {
            o += "---------------------------------\nCARTESIAN COORDINATES (ANGSTROEM)\n---------------------------------\n"
            for (a, z) in atomicNumbers.enumerated() {
                let p = positions[a] * bohrToAngstrom
                o += String(format: "  %-2@ %13.6f %11.6f %11.6f\n", Self.sym(z) as NSString, p.x, p.y, p.z)
            }
            o += "\n" + coordinates() + info + bp
            o += " Basis Dimension        Dim             .... \(String(format: "%4d", basis.functionCount))\n\n"
            o += moBlock()
            o += "------------------------------\nLOEWDIN REDUCED ORBITAL CHARGES\n------------------------------\n  0 C s       :     3.0\n\n"
            o += afterMOs
        }
        return o + trailer
    }

    /// Sets from a wavefunction (all orbitals, or `mos`).
    static func sets(_ wf: Wavefunction, mos: [Int]? = nil, alphaOcc: Double = 2) -> [[(mo: Int, coefs: [Double], energy: Double, occ: Double)]] {
        func one(_ c: MOCoefficients, _ nOcc: Int, _ occ: Double) -> [(mo: Int, coefs: [Double], energy: Double, occ: Double)] {
            (mos ?? Array(0..<c.orbitalCount)).map { ($0, Array(c.orbital($0)), c.energies[$0], $0 < nOcc ? occ : 0) }
        }
        if let b = wf.beta { return [one(wf.alpha, wf.alphaElectrons, 1), one(b, wf.betaElectrons, 1)] }
        return [one(wf.alpha, wf.alphaElectrons, alphaOcc)]
    }
}

/// Deterministic pseudo-random numbers in [-1, 1).
fileprivate struct OrcaPrintRandom {
    var s: UInt64
    mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) * 2 - 1 }
}

fileprivate func orcaRead(_ text: String) throws -> Wavefunction {
    guard let o = OrcaOutputOrbitals.read(text) else { throw CheckFailure(description: OrcaOutputOrbitals.diagnose(text).failure ?? "nil") }
    return o.wavefunction
}

/// Every printed coefficient (BasisSet order) equals the source to the 6 printed decimals.
fileprivate func orcaExpectCoefficients(_ w: MOCoefficients, _ sets: [(mo: Int, coefs: [Double], energy: Double, occ: Double)]) throws {
    for s in sets {
        let got = w.orbital(s.mo)
        for (k, v) in s.coefs.enumerated() {
            try expect(abs(got[got.startIndex + k] - v) < 5.1e-7, "MO \(s.mo) function \(k): \(got[got.startIndex + k]) vs \(v)")
        }
    }
}

extension Checks {
    static var orcaPrintedMOs: [Check] { orcaPrintedMOsBase + orcaPrintedMOsExtra }

    /// Optional: every ORCA output listed in $VIBEVIEW_ORCA_EXTRA (separated by ";") must yield printed orbitals.
    static var orcaPrintedMOsExtra: [Check] {
        guard let list = ProcessInfo.processInfo.environment["VIBEVIEW_ORCA_EXTRA"], !list.isEmpty else { return [] }
        return list.split(separator: ";").map { p in
            let url = URL(fileURLWithPath: String(p))
            return Check("io.orca.printedMOs.extra.\(url.deletingPathExtension().lastPathComponent)") {
                let text = try readText(url)
                let t0 = Date()
                let w = try orcaRead(text)
                let dt = Date().timeIntervalSince(t0)
                let out = try OrcaOutput.parse(text)
                let dipole = out.dipoleDebye.map { "\($0)" } ?? "-", energy = out.finalEnergy.map { "\($0)" } ?? "-"
                print("    \(url.lastPathComponent): ORCA \(out.programVersion ?? "?"), \(w.basis.functionCount) functions, "
                      + "\(w.alpha.orbitalCount) MOs, electrons \(w.alphaElectrons)/\(w.betaElectrons), read in \(String(format: "%.1f", dt)) s; "
                      + "method \(out.info?.method ?? "-"), basis \(out.info?.basisSet ?? "-"), Mulliken \(out.mullikenCharges.count), "
                      + "Loewdin \(out.loewdinCharges.count), dipole \(dipole), E \(energy), geometries \(out.geometries.count), "
                      + "normal termination \(out.normalTermination)")
            }
        }
    }

    static let orcaPrintedMOsBase: [Check] = [
        Check("io.orca.printedMOs.pureDF") {
            // cc-pVTZ water (pure d and f, fchk): the ORCA printout gives the same orbitals.
            let fchk = try wfnFchk("w3.fchk")
            let w = OrcaPrintoutWriter(basis: fchk.basis, atomicNumbers: fchk.atomicNumbers, positions: fchk.nuclearPositions,
                                       sets: OrcaPrintoutWriter.sets(fchk))
            let o = try orcaRead(w.text())
            try expect(o.basis.functionCount == fchk.basis.functionCount && o.alpha.orbitalCount == fchk.alpha.orbitalCount)
            try expect(o.alphaElectrons == fchk.alphaElectrons && o.beta == nil)
            for k in [0, 2, 4, 5, 10, 30, o.alpha.orbitalCount - 1] {
                let d = wfnOrbitalDeviation(o, k, fchk, k)
                try expect(d < 2e-4, "MO \(k + 1): deviation \(d)")
            }
        },
        Check("io.orca.printedMOs.matchesOrcaMolden") {
            // The same orbitals written as an ORCA Molden file (f sign convention) and as an ORCA printout read alike.
            let fchk = try wfnFchk("w3.fchk")
            let mol = Molecule(atoms: fchk.atomicNumbers.enumerated().map { Atom(id: $0.offset, atomicNumber: $0.element, position: fchk.nuclearPositions[$0.offset] * bohrToAngstrom) })
            let molden = MoldenFile.write(molecule: mol, wavefunction: fchk, title: "Molden file created by orca_2mkl", orcaSignConvention: true)
            guard let m = try MoldenFile.parse(molden).wavefunction else { throw CheckFailure(description: "no molden wavefunction") }
            let w = OrcaPrintoutWriter(basis: fchk.basis, atomicNumbers: fchk.atomicNumbers, positions: fchk.nuclearPositions,
                                       sets: OrcaPrintoutWriter.sets(fchk))
            let o = try orcaRead(w.text())
            for k in [3, 4, 5, 20, 40] { try expect(wfnOrbitalDeviation(o, k, m, k) < 2e-4, "MO \(k + 1)") }
            // def2-SVP formaldehyde from orca_2mkl (d functions).
            guard let h = try MoldenFile.read(url: testDataURL("io/orca/h2co_tddft.molden.input")).wavefunction else { throw CheckFailure(description: "no wf") }
            let wh = OrcaPrintoutWriter(basis: h.basis, atomicNumbers: h.atomicNumbers, positions: h.nuclearPositions, sets: OrcaPrintoutWriter.sets(h))
            let oh = try orcaRead(wh.text())
            for k in [7, 8, 9, 15] { try expect(wfnOrbitalDeviation(oh, k, h, k) < 2e-4, "H2CO MO \(k + 1)") }
        },
        Check("io.orca.printedMOs.largeBasisMergedFields") {
            // 20 waters with cc-pVTZ: 1160 functions. Virtual-like orbitals with coefficients ≤ −10 and ≥ 100, which
            // fill the 10-character field and touch the previous value ("0.123456-12.345678"); an optimization
            // printing one block per cycle.
            let fchk = try wfnFchk("w3.fchk")
            var shells: [BasisSet.Shell] = [], zs: [Int] = [], pos: [Vec3] = []
            for c in 0..<20 {
                let shift = Vec3(Double(c % 5) * 9, Double(c / 5) * 9, 0)
                for s in fchk.basis.shells {
                    var t = s; t.atomIndex += c * 3; t.center = t.center + shift; shells.append(t)
                }
                zs += fchk.atomicNumbers; pos += fchk.nuclearPositions.map { $0 + shift }
            }
            let basis = BasisSet(shells: shells)
            let nbf = basis.functionCount
            try expect(nbf == 20 * fchk.basis.functionCount && nbf > 1000)
            var rnd = OrcaPrintRandom(s: 42)
            let set: [(mo: Int, coefs: [Double], energy: Double, occ: Double)] = (0..<14).map { mo in
                let c = (0..<nbf).map { k -> Double in
                    let v = rnd.next()
                    if k % 7 == 3 { return -10 - 80 * abs(v) }          // -10 … -90: 10 characters
                    if k % 11 == 5 { return 100 + 800 * abs(v) }        // 100 … 900: 10 characters
                    return (v * 1e6).rounded() / 1e6
                }.map { ($0 * 1e6).rounded() / 1e6 }
                return (mo + 1000, c, -1234.5 + Double(mo), mo < 3 ? 2 : 0)   // MO numbers and energies past 999
            }
            var w = OrcaPrintoutWriter(basis: basis, atomicNumbers: zs, positions: pos, sets: [set])
            let text = w.text(cycles: 2)
            try expect(text.contains("-0.") && text.range(of: #"\d-\d\d\.\d{6}"#, options: .regularExpression) != nil
                       && text.range(of: #"\d\d\d\d\.\d{6}"#, options: .regularExpression) != nil, "fields do not touch")
            let o = try orcaRead(text)
            try expect(o.basis.functionCount == nbf && o.alpha.orbitalCount == 1014)
            try orcaExpectCoefficients(o.alpha, set)
            try expect(abs(o.alpha.energies[1000] + 1234.5) < 1e-9)
            // A run stopped while printing the last block: the previous complete one is used.
            w.cutAfterRows = 700
            let cut = text + w.text().components(separatedBy: "Program Version 6.1.1  -  RELEASE   -").last!
            let oc = try orcaRead(cut)
            try orcaExpectCoefficients(oc.alpha, set)
            // Only the broken block: the reason names the orbitals and where the rows stop.
            let only = w.text()
            let d = OrcaOutputOrbitals.diagnose(only)
            try expect(d.hasCoefficients && d.hasBasisPrintout && d.inputHasLargePrint && d.inputHasPrintBasis)
            try expect(d.failure?.contains("orbitals 1000–1005 stop after 700 of the \(nbf) basis-function rows") == true, d.failure ?? "nil")
        },
        Check("io.orca.printedMOs.atomsPast999UHF") {
            // 1100 hydrogen atoms (STO-3G s): labels "999H   1s", "1000H   1s"; UHF alpha and beta sets.
            let h = BasisSet.Shell(atomIndex: 0, center: Vec3(0, 0, 0), angularMomentum: 0, isPure: false,
                                   exponents: [3.42525091, 0.62391373, 0.16885540], coefficients: [0.15432897, 0.53532814, 0.44463454])
            var shells: [BasisSet.Shell] = [], pos: [Vec3] = []
            for a in 0..<1100 {
                let p = Vec3(Double(a % 10) * 3, Double((a / 10) % 10) * 3, Double(a / 100) * 3)
                var s = h; s.atomIndex = a; s.center = p; shells.append(s); pos.append(p)
            }
            let basis = BasisSet(shells: shells)
            var rnd = OrcaPrintRandom(s: 7)
            func set(_ n: Int) -> [(mo: Int, coefs: [Double], energy: Double, occ: Double)] {
                (0..<n).map { mo in (mo, (0..<1100).map { _ in (rnd.next() * 1e6).rounded() / 1e6 }, -0.5 + 0.1 * Double(mo), mo < 4 ? 1 : 0) }
            }
            let a = set(8), b = set(7)
            var w = OrcaPrintoutWriter(basis: basis, atomicNumbers: [Int](repeating: 1, count: 1100), positions: pos, sets: [a, b])
            w.title = "MOLECULAR ORBITALS (UHF)"
            w.inputLines = ["! UHF STO-3G", "%output", "  Print[ P_MOs ] 1", "  Print[ P_Basis ] 2", "end"]
            let text = w.text()
            try expect(text.contains("\n999H   1s") && text.contains("\n1000H   1s"))   // the index widens the row label
            let o = try orcaRead(text)
            try expect(o.basis.functionCount == 1100 && o.alpha.orbitalCount == 8 && o.beta?.orbitalCount == 7)
            try orcaExpectCoefficients(o.alpha, a)
            try orcaExpectCoefficients(o.beta!, b)
            try expect(o.alphaElectrons == 4 && o.betaElectrons == 4)
            let d = OrcaOutputOrbitals.diagnose(text)
            try expect(d.inputPrintsMOs && d.inputHasPrintBasis && !d.inputHasLargePrint && d.failure == nil)
        },
        Check("io.orca.printedMOs.twoBasisSetsForOneElement") {
            // The second hydrogen carries a smaller basis than the first: two "NewGTO H" blocks, told apart by the groups.
            let fchk = try wfnFchk("w3.fchk")
            let h2 = fchk.atomicNumbers.lastIndex(of: 1)!
            var dropped = false
            let shells = fchk.basis.shells.filter { s in
                guard s.atomIndex == h2, s.angularMomentum == 2, !dropped else { return true }
                dropped = true; return false
            }
            let basis = BasisSet(shells: shells)
            var rnd = OrcaPrintRandom(s: 3)
            let set: [(mo: Int, coefs: [Double], energy: Double, occ: Double)] = (0..<6).map { mo in
                (mo, (0..<basis.functionCount).map { _ in (rnd.next() * 1e6).rounded() / 1e6 }, Double(mo), mo < 5 ? 2 : 0)
            }
            let w = OrcaPrintoutWriter(basis: basis, atomicNumbers: fchk.atomicNumbers, positions: fchk.nuclearPositions, sets: [set])
            let text = w.text()
            try expect(text.components(separatedBy: "NewGTO H").count == 3)
            let o = try orcaRead(text)
            try expect(o.basis.functionCount == basis.functionCount && o.basis.shells.count == shells.count)
            try orcaExpectCoefficients(o.alpha, set)
        },
        Check("io.orca.printedMOs.fixedDecimalFields") {
            // Unit cases of the field splitter used for coefficients, energies and occupations.
            func v(_ s: String, _ n: Int) -> [Double]? { OrcaOutputOrbitals.fixedDecimalValues(Substring(s), count: n) }
            try expect(v("  0.466145-12.345678 -0.002206", 3) == [0.466145, -12.345678, -0.002206])
            try expect(v(" -0.000001123.456789", 2) == [-0.000001, 123.456789])
            try expect(v(" -2400.12345-1200.54321  -0.50000", 3) == [-2400.12345, -1200.54321, -0.5])
            try expect(v("  1.00000   1.00000", 3) == nil && v("  abc", 1) == nil)
            let r = OrcaOutputOrbitals.coefficientRow("1000Ru 10s        0.100000-10.000000", count: 2)
            try expect(r?.label == "10s" && r?.values == [0.1, -10])
            try expect(OrcaOutputOrbitals.coefficientRow("  12C   1f+3      0.100000", count: 1)?.label == "1f+3")
            try expect(OrcaOutputOrbitals.coefficientRow("                  0         1", count: 2) == nil)
        },
        Check("io.orca.printedMOs.orca7TransitionMetalECP") {
            // ORCA 7.0.0 layout of the reported failure: a two-letter metal with an ECP ("17.0000*" core charge,
            // "ECP BASIS IN INPUT FORMAT" after the basis printout), "MOLECULAR ORBITALS" without "(RHF, ROHF)",
            // print[p_mos] true / print[p_basis] 5, more than 999 functions, natural-orbital occupations, and the
            // 6th row of a block (metal 6s) where "-0.927198-23.072865" runs together. Before the fix the reader
            // stopped there: "the basis has 1032 functions but the output prints 5 coefficient rows".
            var rnd = OrcaPrintRandom(s: 77)
            func shell(_ a: Int, _ p: Vec3, _ l: Int, _ e: [Double]) -> BasisSet.Shell {
                BasisSet.Shell(atomIndex: a, center: p, angularMomentum: l, isPure: l >= 2, exponents: e,
                               coefficients: e.count == 1 ? [1] : e.indices.map { 0.3 + 0.2 * Double($0) })
            }
            var shells: [BasisSet.Shell] = [], zs: [Int] = [77], pos: [Vec3] = [Vec3(0, 0, 0.03)]
            // Metal: 6s4p3d1f (def2-TZVP-like pattern; the core is in the ECP).
            for (l, es) in [(0, [[19.1, 8.3, 2.9], [1.3], [0.6], [0.25], [0.09], [0.03]]), (1, [[6.2, 3.1, 1.2, 0.5], [0.21], [0.08], [0.03]]),
                            (2, [[2.7, 1.0, 0.4, 0.15], [0.06], [0.02]]), (3, [[0.9]])] {
                for e in es { shells.append(shell(0, pos[0], l, e)) }
            }
            // 32 carbons: 5s3p2d1f.
            for c in 0..<32 {
                let p = Vec3(4 * cos(Double(c) * 0.39), 4 * sin(Double(c) * 0.39), Double(c / 16) * 3 - 1.5)
                zs.append(6); pos.append(p)
                for (l, es) in [(0, [[13575.3, 2035.2, 463.2, 131.2, 42.9, 15.5], [6.2, 2.6], [0.58], [0.24], [0.08]]),
                                (1, [[34.7, 7.96, 2.38, 0.81], [0.29], [0.09]]), (2, [[1.1], [0.32]]), (3, [[0.76]])] {
                    for e in es { shells.append(shell(c + 1, p, l, e)) }
                }
            }
            let basis = BasisSet(shells: shells)
            let nbf = basis.functionCount
            try expect(nbf == 40 + 32 * 31 && nbf > 999)
            let mos = Array(0..<12) + Array((nbf - 12)..<nbf)
            let occ: [Int: Double] = [0: 2, 1: 2, 2: 2, 3: 1.93, 4: 1.80, 5: 1.63, 6: 0.37, 7: 0.20, 8: 0.07]
            let set: [(mo: Int, coefs: [Double], energy: Double, occ: Double)] = mos.map { mo in
                var c = (0..<nbf).map { _ in (rnd.next() * 1e6).rounded() / 1e6 }
                if mo == 5 { c[5] = -23.072865 }          // metal 6s, last column of the first block
                if mo == nbf - 7 { c[5] = -10.856072 }   // and in a block of orbitals past 999
                return (mo, c, -15.7 + 0.05 * Double(mo), occ[mo] ?? 0)
            }
            var w = OrcaPrintoutWriter(basis: basis, atomicNumbers: zs, positions: pos, sets: [set])
            w.version = "7.0.0"
            w.title = "MOLECULAR ORBITALS"
            w.inputLines = ["!def2-TZVP MOREAD RIJCOSX def2/J def2-TZVP/C NOITER", "%moinp \"guess.gbw\"", "%pal nprocs 8 end", "%casscf", "   nel        6", "   norb       6",
                            "   PTMethod FIC_NEVPT2", "end", "%output", "   print[p_mos] true", "   print[p_basis] 5", "end", "", "*xyz 1 1"]
                + zip(zs, pos).map { "  \(IOElements.symbol($0.0))  \($0.1.x * bohrToAngstrom) \($0.1.y * bohrToAngstrom) \($0.1.z * bohrToAngstrom)" } + ["*"]
            w.afterMOs = " Total Charge           Charge          ....    1\n Multiplicity           Mult            ....    1\n\n"
                + "----------------\nORBITAL ENERGIES\n----------------\n\n  NO   OCC          E(Eh)            E(eV) \n"
                + "   0   2.0000     -15.718873      -427.7323 \n   1   1.6297      -0.354980        -9.6595 \n"
                + "   2   0.8181      -0.120345        -3.2748 \n   3   0.0656       0.010540         0.2868 \n\n"
                + "------------------------------------------\nMULLIKEN ATOMIC CHARGES AND SPIN DENSITIES\n------------------------------------------\n"
                + zs.enumerated().map { String(format: "%4d %-2@:  %10.6f  %10.6f\n", $0.offset, IOElements.symbol($0.element) as NSString, $0.offset == 0 ? 1.05 : -0.001, 0.0) }.joined()
                + "Sum of atomic charges         :    1.0000000\n\n"
                + "-------------------------\nECP PARAMETER INFORMATION\n-------------------------\n\n"
                + "-------------------------\nECP BASIS IN INPUT FORMAT\n-------------------------\n\n #ECP Def2-ECP\n NewECP Ir\n   N_core 60\n   lmax f\n   s 1\n     1      14.5      400.0  2\n End\n\n"
                + "Total Dipole Moment    :      0.097999936       0.043773382       0.141792605\n\nFINAL SINGLE POINT ENERGY     -1553.733475701353\n"
            w.trailer = "                             ****ORCA TERMINATED NORMALLY****\nTOTAL RUN TIME: 0 days 1 hours 24 minutes 13 seconds 383 msec\n"
            var text = w.text()
            // ECP marker in the A.U. table, as ORCA prints it.
            text = text.replacingOccurrences(of: "Ir  77.0000", with: "Ir  17.0000*")
            try expect(text.contains("Ir  17.0000*"))
            try expect(text.contains("  0Ir  6s ") && text.contains("-23.072865") && text.range(of: #"\d-23\.072865"#, options: .regularExpression) != nil)
            let o = try orcaRead(text)
            try expect(o.basis.functionCount == nbf && o.alpha.orbitalCount == nbf)
            try orcaExpectCoefficients(o.alpha, set)
            try expect(o.alphaElectrons == 6 && o.betaElectrons == 6, "electrons \(o.alphaElectrons)/\(o.betaElectrons)")   // occupations sum to 12
            let d = OrcaOutputOrbitals.diagnose(text)
            try expect(d.inputPrintsMOs && d.inputHasPrintBasis && !d.inputHasLargePrint && d.failure == nil)
            // The rest of the ORCA 7 output.
            let out = try OrcaOutput.parse(text)
            try expect(out.programVersion == "7.0.0")
            try expect(out.normalTermination && out.geometries.count == 1 && out.geometries[0].atoms.count == 33)
            try expect(out.charge == 1 && out.geometries[0].charge == 1, "charge stated after the coordinates")
            try expect(out.mullikenCharges.count == 33 && abs(out.mullikenCharges[0] - 1.05) < 1e-9, "Mulliken \(out.mullikenCharges.count)")
            try expect(out.finalEnergy == -1553.733475701353 && out.dipoleDebye != nil)
            try expect(out.info?.method == "CASSCF(6,6)/NEVPT2" && out.info?.methodFamily == "Multireference", out.info?.method ?? "nil")
            try expect(out.info?.cores == 8, "cores \(String(describing: out.info?.cores))")
            try expect(abs((out.info?.wallTimeSeconds ?? 0) - 5053.383) < 1e-6)
            // Natural orbitals keep the printed occupations: HOMO = highest orbital at least half full (1.63),
            // LUMO the next (0.37), the other fractional ones "NO 1.93"; no aufbau 2/0 filling.
            try expect(o.alpha.occupations?.count == nbf && o.alpha.occupations?[5] == 1.63)
            let col = OrbitalLevelDiagram(wavefunction: o).columns[0]
            func level(_ mo: Int) -> OrbitalLevelDiagram.Level? { col.levels.first { $0.orbitalIndices.contains(mo) } }
            try expect(col.homo?.orbitalIndices == [5] && col.lumo?.orbitalIndices == [6], "HOMO \(String(describing: col.homo?.orbitalIndices)) LUMO \(String(describing: col.lumo?.orbitalIndices))")
            try expect(abs((col.homo?.occupation ?? 0) - 1.63) < 1e-9 && col.homo?.isFractional == true && col.homo?.isOccupied == true)
            try expect(level(6)?.isOccupied == false && abs((level(6)?.occupation ?? 0) - 0.37) < 1e-9)
            try expect(level(3)?.label == "NO 1.93" && level(4)?.label == "NO 1.80" && level(7)?.label == "NO 0.20", level(3)?.label ?? "nil")
            try expect(level(2)?.label == "HOMO−3" && level(2)?.occupation == 2 && level(2)?.isFractional == false)
            // The ORBITAL ENERGIES table: occupations kept, "occupied" = at least one electron.
            try expect(out.orbitals.map(\.occupied) == [true, true, false, false] && out.orbitals[2].occupation == 0.8181)
            let tcol = OrbitalLevelDiagram(orbitals: out.orbitals).columns[0]
            try expect(tcol.homo?.orbitalIndices == [1] && tcol.lumo?.orbitalIndices == [2] && tcol.levels[3].label == "NO 0.07")
        },
    ]
}
