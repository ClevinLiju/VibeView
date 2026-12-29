import Foundation
import MolCore
import simd
import MolIO
import MolAnalysis

// Orbitals of a Q-Chem output (QChemOutputOrbitals.swift). The layouts and the function order were taken from published
// outputs of Q-Chem 5 and 6; here the wavefunction of an ORCA fixture is written in the same layouts and read back.
// With VIBEVIEW_QCHEM_SAMPLES=<folder of real outputs>, `io.qchem.orbitals.samples` tests the orbitals of each.

fileprivate func orthoDeviation(_ set: MOCoefficients, _ S: [Double]) -> Double {
    let n = set.basisCount
    let mos = (0..<set.orbitalCount).map { Array(set.orbital($0)) }.filter { $0.contains { $0 != 0 } }
    var worst = 0.0
    for (i, a) in mos.enumerated() {
        var sa = [Double](repeating: 0, count: n)
        for r in 0..<n { for k in 0..<n { sa[r] += S[r * n + k] * a[k] } }
        for j in i..<mos.count {
            var v = i == j ? -1.0 : 0.0
            for k in 0..<n { v += sa[k] * mos[j][k] }
            worst = max(worst, abs(v))
        }
    }
    return worst
}

fileprivate enum Form { case printed, final, molden }

/// Row r of a shell in Q-Chem's order: its label and its place in the `BasisSet` order.
fileprivate func rows(_ s: BasisSet.Shell) -> [(String, Int)] {
    let p = [("px", 0), ("py", 1), ("pz", 2)]
    if s.isSP { return [("s", 0)] + p.map { ($0.0, $0.1 + 1) } }
    switch s.angularMomentum {
    case 0: return [("s", 0)]
    case 1: return p
    case 2 where !s.isPure: return [("dxx", 0), ("dxy", 3), ("dyy", 1), ("dxz", 4), ("dyz", 5), ("dzz", 2)]
    case let l: // m = -l … +l; BasisSet has 0, +1, -1, +2, -2
        return (-l...l).map { m in ("\(Array("spdfg")[l]) \(m + l + 1)", m == 0 ? 0 : m > 0 ? 2 * m - 1 : -2 * m) }
    }
}

fileprivate func basisText(_ wf: Wavefunction, zero: String, end: String) -> String {
    var s = ""
    for (a, z) in wf.atomicNumbers.enumerated() {
        s += zero == "C" ? "\(IOElements.symbol(z))    0\n" : "\(a + 1)    0\n"
        for sh in wf.basis.shells where sh.atomIndex == a {
            s += "\(sh.isSP ? "SP" : String(Array("SPDFG")[sh.angularMomentum]))   \(sh.exponents.count)    1.000000\n"
            for k in sh.exponents.indices {
                s += String(format: "   %.8E    %.8E", sh.exponents[k], sh.coefficients[k]) + (sh.spCoefficients.map { String(format: "   %.8E", $0[k]) } ?? "") + "\n"
            }
        }
        s += end + "\n"
    }
    return s
}

/// A Q-Chem output with the orbitals of `wf` in one of the three layouts.
fileprivate func output(_ wf: Wavefunction, _ form: Form, basis: String = "non-standard", printBasis: Bool = true, orbitals: Int? = nil) -> String {
    let nA = wf.alpha.occupiedCount, nB = wf.betaElectrons
    let n = wf.basis.functionCount
    var s = "                  Welcome to Q-Chem\n Q-Chem 6.0\n Running Job 1 of 1 test.in\n"
    s += "             Standard Nuclear Orientation (Angstroms)\n    I     Atom           X                Y                Z\n"
    let rule = " ----------------------------------------------------------------\n"
    s += rule
    for (i, z) in wf.atomicNumbers.enumerated() {
        let p = wf.nuclearPositions[i] * bohrToAngstrom
        s += "    \(i + 1)      \(IOElements.symbol(z))" + String(format: "  %17.10f%17.10f%17.10f\n", p.x, p.y, p.z)
    }
    s += rule + " There are       \(nA) alpha and       \(nB) beta electrons\n Requested basis set is \(basis)\n"
    s += " There are \(wf.basis.shells.count) shells and \(n) basis functions\n"
    if printBasis { s += " Basis set in general basis input format:\n -----------------------------------------------------------------------\n$basis\n\(basisText(wf, zero: "C", end: "****"))$end\n" }
    s += " Total energy in the final basis set =     -114.0000000000\n"
    func energies(_ m: MOCoefficients) -> String {
        func block(_ e: ArraySlice<Double>) -> String {
            // Step by step: one expression is too much for the type checker of Xcode 26.3.
            var text = ""
            for start in stride(from: e.startIndex, to: e.endIndex, by: 8) {
                let row: Range<Int> = start..<min(start + 8, e.endIndex)
                for k in row { text += String(format: "%8.3f", e[k]) }
                text += "\n"
                for k in row { text += " \(start % 9) A\(k % 2 + 1)  " }
                text += "\n"
            }
            return text
        }
        return " -- Occupied --\n" + block(m.energies[..<m.occupiedCount]) + " -- Virtual --\n" + block(m.energies[m.occupiedCount...])
    }
    var list = "\n --------------------------------------------------------------\n             Orbital Energies (a.u.) and Symmetries\n --------------------------------------------------------------\n\n"
    list += " Alpha MOs, \(wf.isUnrestricted ? "Unrestricted" : "Restricted")\n" + energies(wf.alpha)
    if let b = wf.beta { list += "\n Beta MOs, Unrestricted\n" + energies(b) }
    list += " --------------------------------------------------------------\n\n"
    if form != .final { s += list }   // SCF_FINAL_PRINT prints the orbitals first
    let symbols = wf.atomicNumbers.map { IOElements.symbol($0) }
    func names() -> [(String, Int)] {
        var out: [(String, Int)] = []
        for (sh, off) in zip(wf.basis.shells, wf.basis.shellOffsets) {
            let el = symbols[sh.atomIndex]
            let k = symbols[...sh.atomIndex].filter { $0 == el }.count
            let atom = symbols.filter { $0 == el }.count == 1 ? el : "\(el) \(k)"
            for r in rows(sh) { out.append((atom.padding(toLength: 6, withPad: " ", startingAt: 0) + r.0.padding(toLength: 4, withPad: " ", startingAt: 0), off + r.1)) }
        }
        return out
    }
    func coefficients(_ m: MOCoefficients, title: String) -> String {
        let r = names(), count = min(orbitals ?? m.orbitalCount, m.orbitalCount)
        var t = title + "\n"
        for k in stride(from: 0, to: count, by: 6) {
            let c = k..<min(k + 6, count)
            t += String(repeating: " ", count: 16) + c.map { String(format: "%10d", $0 + 1) }.joined() + "\n"
            if form == .printed { t += " eigenvalues:    " + c.map { String(format: "%10.3f", m.energies[$0]) }.joined() + "\n" }
            for (i, x) in r.enumerated() {
                t += String(format: "%4d", i + 1) + (form == .printed ? "  " + x.0 : "  ")
                t += c.map { String(format: form == .printed ? "%10.5f" : "%14.7f", m.coefficients[$0 * n + x.1]) }.joined() + "\n"
            }
        }
        return t + "\n"
    }
    switch form {
    case .printed:
        s += coefficients(wf.alpha, title: wf.isUnrestricted ? "                         ALPHA MOLECULAR ORBITAL COEFFICIENTS" : "                        RESTRICTED (RHF) MOLECULAR ORBITAL COEFFICIENTS")
        if let b = wf.beta { s += coefficients(b, title: "                         BETA  MOLECULAR ORBITAL COEFFICIENTS") }
    case .final:
        for (m, spin) in [(wf.alpha, "Alpha")] + (wf.beta.map { [($0, "Beta")] } ?? []) {
            s += " Final \(spin) MO Eigenvalues\n"
            for k in stride(from: 0, to: m.orbitalCount, by: 6) {
                let c = k..<min(k + 6, m.orbitalCount)
                s += c.map { String(format: "%12d", $0 + 1) }.joined() + "\n    1" + c.map { String(format: "%12.7f", m.energies[$0]) }.joined() + "\n"
            }
        }
        s += coefficients(wf.alpha, title: " Final Alpha MO Coefficients")
        if let b = wf.beta { s += coefficients(b, title: " Final Beta MO Coefficients") }
        s += list
    case .molden:
        s += "======= MOLDEN-FORMATTED INPUT FILE FOLLOWS =======\n[Molden Format]\n[Atoms] (Angs)\n"
        for (i, z) in wf.atomicNumbers.enumerated() {
            let p = wf.nuclearPositions[i] * bohrToAngstrom
            s += "  \(symbols[i])  \(i + 1)  \(z)" + String(format: " %15.8f %15.8f %15.8f\n", p.x, p.y, p.z)
        }
        s += "[GTO]\n" + basisText(wf, zero: "1", end: "") + "[MO]\n"
        for (m, spin) in [(wf.alpha, "Alpha")] + (wf.beta.map { [($0, "Beta")] } ?? []) {
            for k in 0..<min(orbitals ?? m.orbitalCount, m.orbitalCount) {
                s += "Sym=X\nEne= " + String(format: "%.6f", m.energies[k]) + "\nSpin=\(spin)\nOccup=\(k < m.occupiedCount ? 1 : 0)\n"
                for (i, c) in m.orbital(k).enumerated() { s += String(format: "%6d   %.12e\n", i + 1, c) }
            }
        }
        if wf.basis.shells.contains(where: \.isPure) { s += "[5D7F]\n" }
        s += "\n======= END OF MOLDEN-FORMATTED INPUT FILE =======\n"
    }
    return s + "\n Thank you very much for using Q-Chem.  Have a nice day.\n"
}

fileprivate func orca(_ name: String) throws -> Wavefunction {
    guard let w = try MoldenFile.parse(try readText(testDataURL("io/orca/" + name))).wavefunction else { throw CheckFailure(description: "no wavefunction") }
    return w
}

fileprivate func same(_ a: MOCoefficients, _ b: MOCoefficients, tol: Double, _ what: String) throws {
    try expect(a.basisCount == b.basisCount && a.orbitalCount == b.orbitalCount && a.occupiedCount == b.occupiedCount,
               "\(what): \(a.orbitalCount)×\(a.basisCount), \(a.occupiedCount) occupied; expected \(b.orbitalCount)×\(b.basisCount), \(b.occupiedCount)")
    let d = zip(a.coefficients, b.coefficients).map { abs($0 - $1) }.max() ?? 0
    try expect(d < tol, "\(what): coefficients differ by \(d)")
    let e = zip(a.energies, b.energies).map { abs($0 - $1) }.max() ?? 0
    try expect(e < 6e-4, "\(what): energies differ by \(e)")
}

extension Checks {
    static let ioQChemOrbitals: [Check] = [
        Check("io.qchem.orbitals.layouts") {
            for (name, unrestricted) in [("h2co_tddft.molden.input", false), ("oh_uhf.molden.input", true)] {
                let wf = try orca(name)
                for (form, tol, source) in [(Form.printed, 6e-6, QChemOutputOrbitals.Source.printed), (.final, 6e-8, .finalPrint), (.molden, 1e-11, .molden)] {
                    let text = output(wf, form)
                    for t in [text, text.replacingOccurrences(of: "\n", with: "\r\n")] {
                        let q = try QChemOutputOrbitals.parse(t)
                        let what = "\(name) \(source.rawValue)"
                        try expect(q.source == source && q.wavefunction.isUnrestricted == unrestricted, what)
                        try same(q.wavefunction.alpha, wf.alpha, tol: tol, what + " alpha")
                        if let b = wf.beta { try same(q.wavefunction.beta!, b, tol: tol, what + " beta") }
                        try expect(q.wavefunction.betaElectrons == wf.betaElectrons, what + ": beta electrons")
                        let S = AOIntegrals.overlap(AnalysisBasis(q.wavefunction.basis))
                        let dev = orthoDeviation(q.wavefunction.alpha, S)
                        try expect(dev < 1e-4, what + ": C S Cᵀ deviates from 1 by \(dev)")
                    }
                }
            }
        },
        Check("io.qchem.orbitals.loader_and_missing") {
            let wf = try orca("h2co_tddft.molden.input")
            let f = try MolecularFileLoader.load(text: output(wf, .printed, orbitals: 13), fileName: "h2co.out")
            guard let w = f.wavefunction else { throw CheckFailure(description: "the loader found no orbitals") }
            // 13 printed; the others are in the list of energies, without coefficients.
            try expect(w.alpha.orbitalCount == wf.alpha.orbitalCount && w.alpha.occupiedCount == 8, "\(w.alpha.orbitalCount) orbitals")
            try expect(w.alpha.orbital(12).contains { $0 != 0 } && !w.alpha.orbital(13).contains { $0 != 0 }, "orbital 14 has no coefficients")
            try expect(f.result?.orbitals.count == wf.alpha.orbitalCount && f.result?.orbitals.filter(\.occupied).count == 8,
                       "symmetry labels are not energies: \(f.result?.orbitals.count ?? 0)")
        },
        Check("io.qchem.orbitals.cartesian_and_library") {
            // 6-31G(d) has sp shells and Cartesian d functions; the basis comes from VibeView's library.
            guard let lib = StandardBasisLibrary.shells(basis: "6-31G(d)", atomicNumbers: [7, 8]) else { throw CheckFailure(description: "no 6-31G(d)") }
            let pos = [Vec3(0, 0, 0), Vec3(0, 0, 2.2)]
            var shells: [BasisSet.Shell] = []
            for (a, list) in lib.enumerated() {
                for s in list {
                    let l = ["S": 0, "P": 1, "SP": 1, "D": 2][s.type]!
                    shells.append(BasisSet.Shell(atomIndex: a, center: pos[a], angularMomentum: l, isSP: s.type == "SP", isPure: false,
                                                 exponents: s.exponents, coefficients: s.coefficients, spCoefficients: s.type == "SP" ? s.spCoefficients : nil))
                }
            }
            let basis = BasisSet(shells: shells), n = basis.functionCount
            try expect(n == 30, "\(n) functions")
            let c: [Double] = (0..<(n * n)).map { (k: Int) -> Double in Double((k * 7919) % 1999 - 999) / 1000 }
            let energies: [Double] = (0..<n).map { (k: Int) -> Double in Double(k) - 8 }
            let mos = MOCoefficients(energies: energies, coefficients: c, basisCount: n, occupiedCount: 8)
            let wf = Wavefunction(basis: basis, alpha: mos,
                                  atomicNumbers: [7, 8], nuclearPositions: pos, betaElectronCount: 7)
            for form in [Form.printed, .final] {
                let q = try QChemOutputOrbitals.parse(output(wf, form, basis: "6-31G(d)", printBasis: false))
                try expect(q.basisSource == "library:6-31G(d)" && q.wavefunction.basis.shells.contains { $0.angularMomentum == 2 && !$0.isPure }, q.basisSource)
                try same(q.wavefunction.alpha, wf.alpha, tol: 6e-6, "\(form)")
                try expect(q.wavefunction.betaElectrons == 7, "beta electrons")
            }
        },
        Check("io.qchem.orbitals.pure_order") {
            let f = BasisSet.Shell(atomIndex: 0, center: Vec3(0, 0, 0), angularMomentum: 3, isPure: true, exponents: [1], coefficients: [1])
            try expect(BasisSet.pureOrder(3) == [0, 1, -1, 2, -2, 3, -3], "BasisSet order")
            try expect(rows(f).map(\.1) == [6, 4, 2, 0, 1, 3, 5], "f 1 … f 7 are m = -3 … +3")
        },
        Check("io.qchem.orbitals.reasons") {
            let wf = try orca("h2co_tddft.molden.input")
            let none = QChemOutputOrbitals.diagnose(" Q-Chem 6.0\n Total energy in the final basis set = -1.0\n")
            try expect(!none.hasCoefficients && !none.hasMolden && none.failure == nil, "nothing printed")
            let unknown = QChemOutputOrbitals.diagnose(output(wf, .printed, basis: "my-basis", printBasis: false))
            try expect(unknown.failure?.contains("my-basis") == true && unknown.failure?.contains("PRINT_GENERAL_BASIS") == true, unknown.failure ?? "no reason")
            let gen = QChemOutputOrbitals.diagnose(output(wf, .printed, printBasis: false))
            try expect(gen.failure?.contains("does not print the basis set") == true, gen.failure ?? "no reason")
            // A second geometry after the orbitals: they would be drawn out of place.
            let moved = output(wf, .molden) + "             Standard Nuclear Orientation (Angstroms)\n x\n ------\n 1 C 0 0 5\n 2 O 0 0 6\n 3 H 1 0 0\n 4 H 0 1 0\n ------\n"
            try expect(QChemOutputOrbitals.diagnose(moved).failure?.contains("earlier geometry") == true, "earlier geometry")
            let lines = output(wf, .printed).split(separator: "\n", omittingEmptySubsequences: false)
            for k in stride(from: 0, to: lines.count, by: 7) { _ = QChemOutputOrbitals.diagnose(lines.prefix(k).joined(separator: "\n")) }
        },
        Check("io.qchem.output.restricted_open_shell_energies") {
            let text = """
             Q-Chem 6.0
             Standard Nuclear Orientation (Angstroms)
             I Atom X Y Z
             ------
             1 N 0.0 0.0 0.0
             ------
             Orbital Energies (a.u.) and Symmetries
             ------

             Alpha MOs, Restricted
             -- Doubly Occupied --
            -20.697 -20.697
              1 B1    1 A1
             -- Singly Occupied (Occupied) --
             -0.504
              6 A1
             -- Virtual --
              0.077   0.437
              2 B2    7 A1

             Beta MOs, Restricted
             -- Doubly Occupied --
            -20.687 -20.687
              1 B1    1 A1
             -- Singly Occupied (Vacant) --
              0.040
              6 A1
             -- Virtual --
              0.105   0.455
              2 B2    7 A1
             ------
            """
            let o = try QChemOutput.parse(text).result.orbitals
            let a = o.filter { $0.spin == .alpha }, b = o.filter { $0.spin == .beta }
            try expect(a.map(\.energy) == [-20.697, -20.697, -0.504, 0.077, 0.437] && a.filter(\.occupied).count == 3, "alpha \(a.map(\.energy))")
            try expect(b.map(\.energy) == [-20.687, -20.687, 0.040, 0.105, 0.455] && b.filter(\.occupied).count == 2, "beta \(b.map(\.energy))")
        },
        Check("io.molden.normalized_primitives_found") {
            // Q-Chem's Molden files (and Molden's own description) give coefficients for normalized primitives, ORCA's
            // include the normalization; Occup= is 1 also for doubly occupied orbitals.
            let wf = try orca("h2co_tddft.molden.input")
            let t = output(wf, .molden)
            let from = t.range(of: "[Molden Format]")!.lowerBound, to = t.range(of: "\n======= END")!.lowerBound
            let m = try MoldenFile.parse(String(t[from..<to]))
            guard let w = m.wavefunction else { throw CheckFailure(description: "no wavefunction") }
            try expect(m.molecule.charge == 0 && m.molecule.multiplicity == 1 && w.betaElectrons == 8, "charge \(m.molecule.charge)")
            let dev = orthoDeviation(w.alpha, AOIntegrals.overlap(AnalysisBasis(w.basis)))
            try expect(dev < 1e-4, "C S Cᵀ deviates from 1 by \(dev)")
        },
        Check("io.qchem.orbitals.samples") {
            guard let dir = ProcessInfo.processInfo.environment["VIBEVIEW_QCHEM_SAMPLES"] else { return }
            for n in try FileManager.default.contentsOfDirectory(atPath: dir).sorted() where n.hasSuffix(".out") {
                let text = try readText(URL(fileURLWithPath: dir).appendingPathComponent(n))
                let r = try QChemOutput.parse(text).result
                var line = "\(n): \(r.steps.count) geometries, \(r.orbitals.count) energies (\(r.orbitals.filter(\.occupied).count) occupied), \(r.normalModes.count) modes, \(r.excitedStates.count) states"
                if QChemOutputOrbitals.hasOrbitals(text) {
                    do {
                        let q = try QChemOutputOrbitals.parse(text), w = q.wavefunction
                        let e = w.alpha.energies
                        // Restricted open shells are not listed strictly in order.
                        try expect(e.contains { $0 < -5 } && zip(e, e.dropFirst()).allSatisfy { $0 <= $1 + 0.1 }, "\(n): orbital energies \(e.prefix(5))")
                        let S = AOIntegrals.overlap(AnalysisBasis(w.basis))
                        let dev = max(orthoDeviation(w.alpha, S), w.beta.map { orthoDeviation($0, S) } ?? 0)
                        line += "; \(q.source.rawValue), basis \(q.basisSource), \(w.alpha.orbitalCount)×\(w.alpha.basisCount), \(w.alphaElectrons)/\(w.betaElectrons) electrons, orthonormal to \(dev)"
                        print(line)
                        try expect(dev < 1e-3, line)
                    } catch let e as CheckFailure { throw e } catch { print(line + "; no orbitals: \(error)") }
                } else { print(line) }
            }
        },
    ]
}
