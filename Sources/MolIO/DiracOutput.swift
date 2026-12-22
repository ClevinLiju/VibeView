import Foundation
import MolCore
import MolSIMD

// DIRAC (relativistic) output parser. Layout taken from DIRAC 23/25 test-suite reference outputs; the fixtures in
// MolChecks/TestData/io/dirac/ are small synthetic files written to that layout, not program output.
//
// Read: the input / molecule file echo (method, basis), "Cartesian coordinates in XYZ format (Angstrom)",
// the Hamiltonian line ("* Dirac-Coulomb Hamiltonian", "* Exact-Two-Component (X2C) Hamiltonian", ...),
// "Total energy :", the geometry optimizer ("Next geometry (au)", "Iteration number", "Energy at this geometry is",
// "Norm of gradient / step", "Geometry optimization has converged"), the SCF "Eigenvalues" section and the
// "* Dipole moment:" table of the property module.
//
// Orbitals are Kramers pairs: DIRAC prints each eigenvalue with its degeneracy, "( 2)" for one pair. Every pair
// becomes one spin-restricted level (2 electrons when occupied), so the MO diagram shows one column of spinor
// pairs; a "( 4)" entry (two degenerate pairs) becomes two levels at the same energy. Fractionally occupied
// open-shell pairs ("* Open shell #1, f = 0.5000") count as occupied.

public struct DiracOutput: Sendable {
    public var version: String?
    public var result = CalculationResult()
    /// Hamiltonian as printed, e.g. "Dirac-Coulomb", "Exact-Two-Component (X2C)".
    public var hamiltonian: String?

    static func fail(_ m: String) -> MolIOError { .parse(format: "DIRAC output", line: nil, message: m) }

    public static func read(url: URL) throws -> DiracOutput { try parse(try readText(url)) }

    /// Content test used by format detection.
    public static func looksLike(_ head: String) -> Bool {
        if head.contains("Direct Iterative Relativistic All-electron Calculations") || head.contains("E N D   of   D I R A C  output") { return true }
        for l in head.split(separator: "\n").prefix(40) where l.contains("DIRAC") && l.contains("starts by allocating") { return true }
        return false
    }

    public static func parse(_ text: String) throws -> DiracOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.contains("DIRAC") }) else { throw fail("not a DIRAC output (no DIRAC banner)") }
        var out = DiracOutput()
        var d = ProgramOutputData()
        var charge = 0
        var firstGeom: Molecule?, lastGeom: Molecule?
        var current: Molecule?, pendingNext: Molecule?
        var optFrames: [ProgramOutputFrame] = []
        var lastEnergy: Double?
        var levels: [(energy: Double, occupied: Bool)] = []
        var inputLines: [String] = [], moleculeLines: [String] = []

        func geometryRows(from start: Int, bohr: Bool) -> (Molecule, Int) {
            // "O   0.0  0.0  -0.24" or "H    1   0.0  1.29  0.90": symbol first, the last three tokens are x y z
            var a: [Atom] = []
            var j = start
            var started = false
            while j < lines.count {
                let tk = tokens(lines[j])
                if tk.isEmpty { if started { break } else { j += 1; continue } }
                guard tk.count >= 4, tk.count <= 5, let x = parseFortranDouble(tk[tk.count - 3]), let y = parseFortranDouble(tk[tk.count - 2]),
                      let z = parseFortranDouble(tk[tk.count - 1]), Double(tk[0]) == nil else {
                    if started { break }
                    j += 1; if j > start + 4 { break }; continue
                }
                started = true
                if let el = ProgramOutputText.element(label: tk[0]) {
                    let p = Vec3(x, y, z)
                    a.append(Atom(id: a.count, atomicNumber: el, position: bohr ? p * bohrToAngstrom : p))
                }
                j += 1
            }
            return (Molecule(atoms: a, bonds: [], charge: charge, multiplicity: 1, title: ""), j)
        }
        func echo(from start: Int, until stop: (String) -> Bool) -> ([String], Int) {
            var r: [String] = []
            var j = start
            while j < lines.count {
                let s = ProgramOutputText.trimmed(lines[j])
                if stop(s) || (lines[j].isEmpty && !r.isEmpty) { break }
                r.append(s); j += 1
            }
            return (r, j)
        }

        var i = 0
        while i < lines.count {
            let l = lines[i]
            let t = ProgramOutputText.trimmed(l)
            defer { i += 1 }
            if t.isEmpty { continue }
            if out.version == nil, let r = t.range(of: "Release DIRAC") {
                out.version = tokens(t[r.upperBound...]).first.map(String.init); continue
            }
            if t == "Contents of the input file", inputLines.isEmpty {
                let (r, j) = echo(from: i + 2) { $0.hasPrefix("Contents of the molecule file") || $0.hasPrefix("*END OF") || $0.hasPrefix("**END OF") }
                inputLines = r; i = j - 1; continue
            }
            if t == "Contents of the molecule file", moleculeLines.isEmpty {
                let (r, j) = echo(from: i + 2) { $0 == "FINISH" || $0.hasPrefix("****") }
                moleculeLines = r; i = j - 1; continue
            }
            if t.hasPrefix("Charge of molecule"), let v = ProgramOutputText.int(after: ":", in: l) { charge = v; continue }
            if t.hasPrefix("* "), t.hasSuffix("Hamiltonian"), out.hamiltonian == nil, !t.contains("defined") {
                out.hamiltonian = String(t.dropFirst(2).dropLast("Hamiltonian".count)).trimmingCharacters(in: .whitespaces)
                continue
            }
            if t.hasPrefix("Cartesian coordinates in XYZ format") {
                let (m, j) = geometryRows(from: i + 2, bohr: !t.contains("Angstrom"))
                if !m.atoms.isEmpty {
                    if firstGeom == nil { firstGeom = m; current = m }
                    lastGeom = m
                }
                i = j - 1; continue
            }
            if t.hasPrefix("Next geometry") || t.hasPrefix("New geometry") {
                let (m, j) = geometryRows(from: i + 2, bohr: !t.contains("angstrom"))
                if !m.atoms.isEmpty { pendingNext = m }
                i = j - 1; continue
            }
            if t.hasPrefix("Total energy"), t.contains(":"), let e = ProgramOutputText.number(after: ":", in: l) {
                lastEnergy = e; continue
            }
            if t.hasPrefix("Iteration number"), t.contains(":"), let n = ProgramOutputText.int(after: ":", in: l), let g = current {
                var f = ProgramOutputFrame(molecule: g)
                var j = i + 1
                while j < lines.count, j < i + 14 {
                    let s = lines[j]
                    let st = ProgramOutputText.trimmed(s)
                    if st.isEmpty { break }
                    if st.hasPrefix("Energy at this geometry"), let e = ProgramOutputText.number(after: ":", in: s) { f.energy = e }
                    else if st.hasPrefix("Norm of gradient"), let v = ProgramOutputText.number(after: ":", in: s) { f.info.gradientNorm = v }
                    else if st.hasPrefix("Norm of step"), let v = ProgramOutputText.number(after: ":", in: s) { f.info.maxStep = v }
                    else if st.hasPrefix("Energy change from last geom"), let v = ProgramOutputText.number(after: ":", in: s) { f.info.energyChange = v }
                    else if st.contains("Geometry optimization has converged") { d.optimizationConverged = true; f.info.converged = true }
                    j += 1
                }
                _ = n
                optFrames.append(f)
                if let nx = pendingNext { current = nx; pendingNext = nil }
                i = j - 1; continue
            }
            if t.contains("Geometry optimization has converged") || t.hasPrefix("Geometry converged in") { d.optimizationConverged = true; continue }
            if t == "Eigenvalues", i + 1 < lines.count, ProgramOutputText.trimmed(lines[i + 1]).hasPrefix("---") {
                // the SCF section starts with "* Fermion symmetry" / "* Block"; the optimizer's Hessian table does not
                var j = i + 2
                while j < lines.count, ProgramOutputText.trimmed(lines[j]).isEmpty { j += 1 }
                guard j < lines.count, ProgramOutputText.trimmed(lines[j]).hasPrefix("*") else { continue }
                var set: [(energy: Double, occupied: Bool)] = []
                var occupied = false, skip = false
                while j < lines.count {
                    let s = ProgramOutputText.trimmed(lines[j])
                    if s.isEmpty { j += 1; continue }
                    if s.hasPrefix("* HOMO") || s.hasPrefix("* Occupation") || s.hasPrefix("**") || s.hasPrefix("*****") { break }
                    if s.hasPrefix("*") {
                        let low = s.lowercased()
                        if low.contains("fermion symmetry") || low.hasPrefix("* block") { j += 1; continue }
                        skip = low.contains("positronic") || low.contains("negative energy")
                        if let r = s.range(of: "f =") {
                            let f = tokens(s[r.upperBound...]).first.flatMap { Double($0) } ?? 0
                            occupied = f > 1e-8
                        } else if low.contains("virtual") { occupied = false }
                        j += 1; continue
                    }
                    // "-0.4211315111  ( 2)    0.1148391592  ( 2)": value, degeneracy pairs
                    let flat = s.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
                    let tk = tokens(Substring(flat))
                    guard tk.count >= 2, tk.count % 2 == 0, parseFortranDouble(tk[0]) != nil else { break }
                    var k = 0
                    while k + 1 < tk.count {
                        // the degeneracy sizes the loop below: a damaged number would fill memory
                        if let e = parseFortranDouble(tk[k]), let deg = Int(tk[k + 1]), deg <= 1000, !skip {
                            for _ in 0..<max(1, deg / 2) { set.append((e, occupied)) }
                        }
                        k += 2
                    }
                    j += 1
                }
                if !set.isEmpty { levels = set }
                i = j - 1; continue
            }
            if t.hasPrefix("* Dipole moment:") {
                var j = i + 1
                var v: [String: Double] = [:]
                while j < lines.count, j < i + 14 {
                    let tk = tokens(lines[j])
                    if tk.count >= 7, ["x", "y", "z"].contains(tk[0]), tk[2] == "Debye", let total = parseFortranDouble(tk[5]), v[String(tk[0])] == nil {
                        v[String(tk[0])] = total
                    }
                    j += 1
                }
                if let x = v["x"], let y = v["y"], let z = v["z"] { d.dipoleDebye = Vec3(x, y, z) }
                i = j - 1; continue
            }
            if t.contains("E N D   of   D I R A C  output") { d.normalTermination = true; continue }
            if t.hasPrefix(">>>> Total WALL time used in DIRAC:"), let r = t.range(of: ":") {
                d.info.wallTimeSeconds = duration(String(t[r.upperBound...])); continue
            }
            if t.hasPrefix("ERROR") || t.contains("*** ERROR") || t.contains("SCF NOT CONVERGED") {
                if d.messages.count < 5 { d.messages.append(t) }
            }
        }

        if !optFrames.isEmpty {
            d.frames = optFrames
        } else if let g = lastGeom {
            d.frames = [ProgramOutputFrame(molecule: g, energy: lastEnergy)]
        }
        for k in d.frames.indices { d.frames[k].molecule.charge = charge }
        d.finalEnergy = d.frames.last?.energy ?? lastEnergy
        levels.sort { $0.energy < $1.energy }
        d.alpha = levels

        // run info from the echoed input
        var info = d.info
        let up = inputLines.map { $0.uppercased() }
        func after(_ key: String) -> String? {
            guard let k = up.firstIndex(where: { $0.hasPrefix(key) }), k + 1 < inputLines.count else { return nil }
            let v = inputLines[k + 1].trimmingCharacters(in: .whitespaces)
            return v.hasPrefix(".") || v.hasPrefix("*") ? nil : v
        }
        if up.contains(where: { $0.hasPrefix(".DFT") }) {
            info.method = after(".DFT").flatMap { tokens(Substring($0)).first.map(String.init) } ?? "DFT"
            info.methodFamily = "DFT"
        } else {
            info.method = "HF"; info.methodFamily = "HF"
        }
        if up.contains(where: { $0.hasPrefix(".RELCCSD") || $0.hasPrefix(".EXACC") }) { info.method = "CCSD(T)"; info.methodFamily = "Coupled cluster" }
        else if up.contains(where: { $0.hasPrefix(".MP2") }) { info.method = "MP2"; info.methodFamily = "MP2" }
        info.reference = "Kramers-restricted"
        if let h = out.hamiltonian { info.approximations = [h + " Hamiltonian"] }
        if let b = after(".DEFAULT") { info.basisSet = b }
        else if let lb = moleculeLines.first(where: { $0.uppercased().hasPrefix("LARGE BASIS") }) {
            info.basisSet = tokens(Substring(lb)).dropFirst(2).first.map(String.init)
        } else if let k = moleculeLines.firstIndex(where: { $0.uppercased() == "BASIS" }), k + 1 < moleculeLines.count {
            info.basisSet = moleculeLines[k + 1]
        }
        var jobs: [String] = []
        if up.contains(where: { $0.hasPrefix(".OPTIMIZE") }) || !optFrames.isEmpty { jobs.append("Optimization") }
        if up.contains(where: { $0.hasPrefix(".PROPERTIES") }) { jobs.append("Properties") }
        info.jobTypes = jobs.isEmpty ? ["Single point"] : jobs
        info.charge = charge
        info.keywords = inputLines.filter { $0.hasPrefix("**") || $0.hasPrefix(".") }
        d.info = info
        d.routeSection = inputLines.filter { !$0.isEmpty }.joined(separator: " ")
        if d.optimizationConverged == nil, !optFrames.isEmpty { d.optimizationConverged = false }
        out.result = d.makeResult(program: "DIRAC", version: out.version)
        return out
    }

    /// "6s", "1min 2s", "2h 3min 4s" → seconds.
    static func duration(_ s: String) -> Double? {
        var total = 0.0, any = false
        let scan = s.replacingOccurrences(of: "min", with: "m ").replacingOccurrences(of: "h", with: "h ").replacingOccurrences(of: "s", with: "s ")
        for tk in tokens(Substring(scan)) {
            guard let u = tk.last, let v = Double(tk.dropLast()) else { continue }
            switch u { case "h": total += v * 3600; any = true; case "m": total += v * 60; any = true; case "s": total += v; any = true; default: break }
        }
        return any ? total : nil
    }
}
