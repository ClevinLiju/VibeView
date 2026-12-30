import Foundation
import MolCore
import MolSIMD

// NWChem output parser. Layout taken from NWChem 6.x/7.0 outputs (the cclib regression set) and checked on real
// NWChem 7.3.0 runs (the fixtures in MolChecks/TestData/io/nwchem/, with the .nw inputs next to them).
//
// Read: "Output coordinates in angstroms" geometry tables, "Total SCF/DFT energy", the driver's "@ Step" table rows
// (energy, Gmax, Grms, Xrms, Xmax per optimization step), "Optimization converged", "Final eigenvalues" and the
// "... Final [Alpha|Beta] Molecular Orbital Analysis" vector lists, Mulliken populations of the total density, the
// L = 1 rows of the multipole analysis (dipole, a.u.), MP2 / CCSD(T) total energies, the projected normal modes
// ("NORMAL MODE EIGENVECTORS IN CARTESIAN COORDINATES", "Projected Infra Red Intensities") and the thermochemistry.

public struct NWChemOutput: Sendable {
    public var version: String?
    public var result = CalculationResult()

    static func fail(_ m: String) -> MolIOError { .parse(format: "NWChem output", line: nil, message: m) }

    public static func read(url: URL) throws -> NWChemOutput { try parse(try readText(url)) }

    /// Content test used by format detection.
    public static func looksLike(_ head: String) -> Bool {
        head.fastContains("Northwest Computational Chemistry Package") || head.fastContains("nwchem branch")
    }

    private struct Vector { var index: Int; var occ: Double; var energy: Double }

    public static func parse(_ text: String) throws -> NWChemOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.fastContains("NWChem") }) else { throw fail("not an NWChem output (no NWChem banner)") }
        var out = NWChemOutput()
        var d = ProgramOutputData()
        var charge = 0, mult = 1
        var scfAlpha: Int?, scfBeta: Int?
        var lastGeom: Molecule?
        var lastEnergy: Double?
        var steps: [(n: Int, frame: ProgramOutputFrame)] = []
        var alphaVec: [Vector] = [], betaVec: [Vector] = []
        var eigAlpha: [(Int, Double)] = [], eigBeta: [(Int, Double)] = []
        var correlated: (String, Double)?
        var modes: [NormalMode] = []
        var irKm: [Double] = []
        var th = ThermochemistrySummary(), haveThermo = false
        var xc: String?, scfKind: String?, spinPolarized = false
        var basis: String?
        var jobs: [String] = []

        func geometry(from start: Int, bohr: Bool) -> (Molecule, Int) {
            var j = start
            while j < lines.count, !ProgramOutputText.trimmed(lines[j]).hasPrefix("----") { j += 1 }
            j += 1
            var a: [Atom] = []
            while j < lines.count {
                let tk = tokens(lines[j])
                guard tk.count >= 6, Int(tk[0]) != nil, let q = Double(tk[2]), let x = Double(tk[3]), let y = Double(tk[4]), let z = Double(tk[5]) else { break }
                if let el = ProgramOutputText.element(label: tk[1], charge: q) {
                    let p = Vec3(x, y, z)
                    a.append(Atom(id: a.count, atomicNumber: el, position: bohr ? p * bohrToAngstrom : p))
                }
                j += 1
            }
            return (Molecule(atoms: a, bonds: [], charge: charge, multiplicity: mult, title: ""), j)
        }
        func vectors(from start: Int) -> ([Vector], Int) {
            var v: [Vector] = []
            var j = start
            while j < lines.count {
                let s = ProgramOutputText.trimmed(lines[j])
                if s.hasPrefix("Vector") {
                    let flat = s.replacingOccurrences(of: "=", with: " ")
                    let tk = tokens(Substring(flat))
                    if tk.count >= 6, let n = Int(tk[1]), let k = tk.firstIndex(of: "Occ"), k + 1 < tk.count, let o = parseFortranDouble(tk[k + 1]),
                       let e = tk.firstIndex(of: "E"), e + 1 < tk.count, let en = parseFortranDouble(tk[e + 1]) {
                        v.append(Vector(index: n, occ: o, energy: en))
                    }
                } else if s.hasPrefix("center of mass") || s.hasPrefix("Mulliken") || s.hasPrefix("Multipole") || s.fastContains("Molecular Orbital Analysis") || s.hasPrefix("Task") || s.hasPrefix("Parallel integral") {
                    break
                }
                j += 1
            }
            return (v, j)
        }
        func eigenvalues(from start: Int) -> ([(Int, Double)], Int) {
            var r: [(Int, Double)] = []
            var j = start
            while j < lines.count {
                let tk = tokens(lines[j])
                if tk.isEmpty { if r.isEmpty { j += 1; continue } else { break } }
                if tk.count == 2, let n = Int(tk[0]), let e = parseFortranDouble(tk[1]) { r.append((n, e)) }
                else if !r.isEmpty { break }
                j += 1
            }
            return (r, j)
        }

        var i = 0
        var nextReport = 0
        while i < lines.count {
            let l = lines[i]
            let t = ProgramOutputText.trimmed(l)
            if i >= nextReport { try ReadProgress.report(i, of: lines.count); nextReport = i + 4096 }
            defer { i += 1 }
            if t.isEmpty { continue }
            if out.version == nil, t.hasPrefix("Northwest Computational Chemistry Package"), let r = t.fastRange(of: "(NWChem)") {
                out.version = tokens(t[r.upperBound...]).first.map(String.init); continue
            }
            if out.version == nil, t.hasPrefix("nwchem branch"), let r = t.fastRange(of: "=") {
                out.version = tokens(t[r.upperBound...]).first.map(String.init); continue
            }
            if t.hasPrefix("Charge           :") || t.hasPrefix("Charge :"), let v = ProgramOutputText.int(after: ":", in: l) { charge = v; continue }
            if t.hasPrefix("Spin multiplicity:"), let v = ProgramOutputText.int(after: ":", in: l) { mult = v; continue }
            if t.hasPrefix("No. of electrons :"), let v = ProgramOutputText.int(after: ":", in: l) { d.info.electrons = v; continue }
            // SCF module (HF): "alpha electrons =     5" / "beta  electrons =     4" / "charge          =   0.00"
            // (the DFT module prints "Spin multiplicity:" instead). Checked against NWChem 7.3.0.
            if t.hasPrefix("alpha electrons ="), let v = boundedInt(tokens(t).last ?? "") { scfAlpha = v; continue }
            if t.hasPrefix("beta  electrons =") || t.hasPrefix("beta electrons ="), let v = boundedInt(tokens(t).last ?? "") { scfBeta = v; continue }
            if t.hasPrefix("charge          ="), let v = Double(tokens(t).last ?? ""), v.isFinite, abs(v) < 1e6 { charge = Int(v.rounded()); continue }
            if t.hasPrefix("AO basis - number of functions:"), let v = ProgramOutputText.int(after: ":", in: l) { d.info.basisFunctions = v; continue }
            if t.hasPrefix("SCF calculation type:") { scfKind = tokens(t).last.map(String.init); continue }
            if t.hasPrefix("Wavefunction type:") { spinPolarized = t.fastContains("spin polarized") || t.fastContains("open shell"); continue }
            if t == "XC Information", i + 2 < lines.count {
                let s = ProgramOutputText.trimmed(lines[i + 2])
                if s.hasSuffix("Method XC Potential") || s.hasSuffix("Method XC Functional") { xc = tokens(s).first.map(String.init) }
                continue
            }
            if basis == nil, t.hasPrefix("Tag"), t.fastContains("Description"), t.fastContains("Shells"), i + 2 < lines.count {
                let tk = tokens(lines[i + 2])
                if tk.count >= 2 { basis = String(tk[1]) }
                continue
            }
            if t.fastContains("NWChem Geometry Optimization") { if !jobs.contains("Optimization") { jobs.append("Optimization") }; continue }
            if t.fastContains("Vibrational analysis") || t.fastContains("NWChem Nuclear Hessian and Frequency Analysis") {
                if !jobs.contains("Frequencies") { jobs.append("Frequencies") }; continue
            }
            if t.hasPrefix("Output coordinates in") {
                let (m, j) = geometry(from: i + 1, bohr: !t.fastContains("angstrom"))
                if !m.atoms.isEmpty { lastGeom = m }
                i = j - 1; continue
            }
            if t.hasPrefix("Total SCF energy =") || t.hasPrefix("Total DFT energy ="), let e = ProgramOutputText.number(after: "=", in: l) {
                lastEnergy = e; d.finalEnergy = e; continue
            }
            if t.hasPrefix("Total MP2 energy"), let e = tokens(t).last.flatMap({ parseFortranDouble($0) }) { correlated = ("MP2", e); continue }
            if t.hasPrefix("CCSD(T) total energy / hartree"), let e = ProgramOutputText.number(after: "=", in: l) { correlated = ("CCSD(T)", e); continue }
            if t.hasPrefix("CCSD total energy / hartree"), let e = ProgramOutputText.number(after: "=", in: l), correlated?.0 != "CCSD(T)" { correlated = ("CCSD", e); continue }
            if t.hasPrefix("Final RHF") { scfKind = scfKind ?? "RHF"; continue }
            if t.hasPrefix("Final UHF") { scfKind = scfKind ?? "UHF"; spinPolarized = true; continue }
            if t.hasPrefix("Final ROHF") { scfKind = scfKind ?? "ROHF"; continue }
            if t.hasPrefix("@"), t.count > 1 {
                let tk = tokens(t.dropFirst())
                if tk.count >= 7, let n = Int(tk[0]), let e = parseFortranDouble(tk[1]), let g = lastGeom {
                    var f = ProgramOutputFrame(molecule: g, energy: e)
                    f.info.energyChange = n == 0 ? nil : parseFortranDouble(tk[2])
                    f.info.maxForce = parseFortranDouble(tk[3]); f.info.rmsForce = parseFortranDouble(tk[4])
                    f.info.rmsStep = parseFortranDouble(tk[5]); f.info.maxStep = parseFortranDouble(tk[6])
                    if let k = steps.firstIndex(where: { $0.n == n }) { f.info.converged = steps[k].frame.info.converged ?? f.info.converged; steps[k].frame = f } else { steps.append((n, f)) }
                }
                continue
            }
            if t == "Optimization converged" {
                d.optimizationConverged = true
                if var last = steps.last { last.frame.info.converged = true; steps[steps.count - 1] = last }
                continue
            }
            if t.hasPrefix("Final eigenvalues") || t.hasPrefix("Final alpha eigenvalues") || t.hasPrefix("Final beta eigenvalues") {
                let (r, j) = eigenvalues(from: i + 2)
                if t.hasPrefix("Final beta") { eigBeta = r } else { eigAlpha = r; eigBeta = [] }
                i = j - 1; continue
            }
            if t.hasSuffix("Molecular Orbital Analysis") {
                let (v, j) = vectors(from: i + 1)
                if t.fastContains("Beta") { betaVec = v } else { alphaVec = v; betaVec = [] }
                if t.fastContains("Alpha") || t.fastContains("Beta") { spinPolarized = true }
                i = j - 1; continue
            }
            if t.hasPrefix("Mulliken analysis of the total density") {
                var j = i + 1
                while j < lines.count, !ProgramOutputText.trimmed(lines[j]).hasPrefix("Atom") { j += 1; if j > i + 6 { break } }
                j += 2
                var q: [Double] = []
                while j < lines.count {
                    let tk = tokens(lines[j])
                    guard tk.count >= 4, Int(tk[0]) != nil, let z = Double(tk[2]), let pop = Double(tk[3]) else { break }
                    q.append(z - pop); j += 1
                }
                if !q.isEmpty { d.mulliken = q }
                i = j - 1; continue
            }
            if t.hasPrefix("Multipole analysis of the density") {
                var j = i + 1
                var dip: [Double] = [0, 0, 0], seen = 0
                while j < lines.count, j < i + 30 {
                    let tk = tokens(lines[j])
                    if tk.count >= 5, tk[0] == "1", let a = Int(tk[1]), let b = Int(tk[2]), let c = Int(tk[3]), let v = Double(tk[4]) {
                        if a == 1 { dip[0] = v } else if b == 1 { dip[1] = v } else if c == 1 { dip[2] = v }
                        seen += 1
                    } else if tk.first == "2" { break }
                    j += 1
                }
                if seen == 3 { d.dipoleDebye = Vec3(dip[0], dip[1], dip[2]) * ProgramOutputText.debyePerAU }
                i = j - 1; continue
            }
            if t.hasPrefix("NORMAL MODE EIGENVECTORS IN CARTESIAN COORDINATES") {
                // a later (projected) table replaces an earlier one
                var j = i + 1
                let natoms = lastGeom?.atoms.count ?? 0
                var all: [NormalMode] = []
                while j < lines.count {
                    let s = ProgramOutputText.trimmed(lines[j])
                    if s.hasPrefix("P.Frequency") || s.hasPrefix("Frequency") {
                        let freqs = tokens(s).dropFirst().compactMap { parseFortranDouble($0) }
                        let n = freqs.count
                        var comps = [[Double]](repeating: [], count: n)
                        j += 1
                        while j < lines.count {
                            let tk = tokens(lines[j])
                            if tk.isEmpty { if comps.first?.isEmpty ?? true { j += 1; continue } else { break } }
                            guard tk.count == n + 1, Int(tk[0]) != nil else { break }
                            let v = tk.dropFirst().compactMap { parseFortranDouble($0) }
                            guard v.count == n else { break }
                            for m in 0..<n { comps[m].append(v[m]) }
                            j += 1
                        }
                        for m in 0..<n where comps[m].count == 3 * natoms && natoms > 0 {
                            let c = comps[m]
                            all.append(NormalMode(frequency: freqs[m], irIntensity: 0,
                                                  displacements: stride(from: 0, to: c.count, by: 3).map { Vec3(c[$0], c[$0 + 1], c[$0 + 2]) }))
                        }
                        continue
                    }
                    let tk = tokens(s)
                    if s.isEmpty || s.hasPrefix("(") || s.hasPrefix("---") || (!tk.isEmpty && tk.allSatisfy { Int($0) != nil }) { j += 1; continue }
                    break
                }
                if !all.isEmpty { modes = all }
                i = j - 1; continue
            }
            if t.fastContains("Projected Infra Red Intensities") {
                var j = i + 1
                var km: [Double] = []
                while j < lines.count {
                    let s = ProgramOutputText.trimmed(lines[j])
                    if let r = s.fastRange(of: "||") {
                        let tk = tokens(s[r.upperBound...])
                        if Int(tokens(s).first ?? "") != nil, tk.count >= 3, let v = Double(tk[2]) { km.append(v) }
                    } else if s.hasPrefix("---") && !km.isEmpty { break }
                    else if !s.hasPrefix("---") && !s.isEmpty { break }
                    j += 1
                }
                if !km.isEmpty { irKm = km }
                i = j - 1; continue
            }
            if t.hasPrefix("Temperature"), t.fastContains("="), let v = ProgramOutputText.number(after: "=", in: Substring(t.replacingOccurrences(of: "K", with: " "))) {
                th.temperature = v; continue
            }
            if t.hasPrefix("Zero-Point correction to Energy") { th.zeroPointEnergy = auInParens(t); haveThermo = true; continue }
            if t.hasPrefix("Thermal correction to Energy") { th.thermalEnergyCorrection = auInParens(t); continue }
            if t.hasPrefix("Thermal correction to Enthalpy") { th.enthalpyCorrection = auInParens(t); continue }
            if t.hasPrefix("Total Entropy"), let s = ProgramOutputText.number(after: "=", in: l) {
                if let T = th.temperature {
                    th.entropy = T * s / 1000 * ProgramOutputText.hartreePerKcal
                    if let h = th.enthalpyCorrection { th.gibbsCorrection = h - th.entropy! }
                }
                continue
            }
            if t.hasPrefix("Total times"), t.fastContains("wall:") {
                d.normalTermination = true
                if let r = t.fastRange(of: "wall:") {
                    d.info.wallTimeSeconds = tokens(t[r.upperBound...]).first.flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "s"))) }
                }
                continue
            }
            if t.fastContains("There is an error") || t.hasPrefix("For more information see the NWChem manual") || t.fastContains("NWChem ERROR") {
                if d.messages.count < 5 { d.messages.append(t) }
            }
        }

        // frames: the driver's step table when the run optimized, else the last geometry with its energy
        if !steps.isEmpty {
            d.frames = steps.sorted { $0.n < $1.n }.map(\.frame)
        } else if let g = lastGeom {
            d.frames = [ProgramOutputFrame(molecule: g, energy: lastEnergy)]
        }
        if let a = scfAlpha, let b = scfBeta {
            if mult == 1 { mult = abs(a - b) + 1 }
            if d.info.electrons == nil { d.info.electrons = a + b }
        }
        for k in d.frames.indices { d.frames[k].molecule.charge = charge; d.frames[k].molecule.multiplicity = mult }
        if let c = correlated { d.finalEnergy = c.1 }

        // orbitals: the full eigenvalue list when printed, occupations from the vector analysis
        func merge(_ eig: [(Int, Double)], _ vec: [Vector]) -> (rows: [(energy: Double, occupied: Bool)], idx: [Int]) {
            if !eig.isEmpty {
                let occupied = Set(vec.filter { $0.occ > 1e-6 }.map(\.index))
                let homo = occupied.max() ?? 0
                return (eig.map { ($0.1, occupied.isEmpty ? false : (occupied.contains($0.0) || $0.0 < homo)) }, eig.map(\.0))
            }
            return (vec.map { ($0.energy, $0.occ > 1e-6) }, vec.map(\.index))
        }
        let a = merge(eigAlpha, alphaVec)
        d.alpha = a.rows; d.alphaIndex = a.idx
        if spinPolarized, !betaVec.isEmpty || !eigBeta.isEmpty {
            let b = merge(eigBeta, betaVec)
            d.beta = b.rows; d.betaIndex = b.idx
        }

        // vibrations: drop the translations / rotations (the 6, or 5 for a linear molecule, smallest |ν|)
        if !modes.isEmpty {
            if irKm.count == modes.count { for k in modes.indices { modes[k].irIntensity = irKm[k] } }
            let nat = lastGeom?.atoms.count ?? 0
            let drop = min(modes.count, nat == 2 || (lastGeom.map(isLinear) ?? false) ? 5 : 6)
            let order = modes.indices.sorted { abs(modes[$0].frequency) < abs(modes[$1].frequency) }
            let dropped = Set(order.prefix(modes.count == 3 * nat ? drop : 0))
            d.modes = modes.indices.filter { !dropped.contains($0) }.map { modes[$0] }
        }
        if haveThermo { d.thermo = th }

        // run info
        var info = d.info
        if let f = xc ?? (scfKind == "DFT" ? "DFT" : nil) {
            info.method = f; info.methodFamily = "DFT"; info.reference = spinPolarized ? "UKS" : "RKS"
        } else {
            info.method = "HF"; info.methodFamily = "HF"
            info.reference = scfKind.flatMap { $0 == "DFT" ? nil : $0 } ?? (spinPolarized ? "UHF" : "RHF")
        }
        if let c = correlated { info.method = c.0; info.methodFamily = ProgramOutputText.family(of: c.0) }
        info.basisSet = basis
        info.jobTypes = jobs.isEmpty ? ["Single point"] : jobs
        info.charge = charge; info.multiplicity = mult
        d.info = info
        if d.optimizationConverged == nil, jobs.contains("Optimization") { d.optimizationConverged = false }
        out.result = d.makeResult(program: "NWChem", version: out.version)
        return out
    }

    /// "... =  111.089 kcal/mol  (  0.177031 au)" → 0.177031
    static func auInParens(_ t: String) -> Double? {
        guard let r = t.fastRange(of: "(") else { return nil }
        return tokens(t[r.upperBound...]).first.flatMap { Double($0) }
    }

    static func isLinear(_ m: Molecule) -> Bool {
        guard m.atoms.count >= 2 else { return true }
        let p0 = m.atoms[0].position, p1 = m.atoms[1].position
        let axis = p1 - p0
        let len = (axis.x * axis.x + axis.y * axis.y + axis.z * axis.z).squareRoot()
        guard len > 1e-6 else { return false }
        for a in m.atoms.dropFirst(2) {
            let v = a.position - p0
            let cx = v.y * axis.z - v.z * axis.y, cy = v.z * axis.x - v.x * axis.z, cz = v.x * axis.y - v.y * axis.x
            if (cx * cx + cy * cy + cz * cz).squareRoot() / len > 1e-3 { return false }
        }
        return true
    }
}
