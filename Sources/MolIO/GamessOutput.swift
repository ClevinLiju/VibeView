import Foundation
import MolCore
import MolSIMD

// GAMESS (US) output parser. Layout taken from GAMESS 2017/2018 outputs (the cclib regression set); the fixtures in
// MolChecks/TestData/io/gamess/ are small synthetic files written to that layout, not program output.
//
// Read: "$CONTRL OPTIONS" / "BASIS OPTIONS" echo, "COORDINATES (BOHR)" input table, every
// "COORDINATES OF ALL ATOMS ARE (ANGS)" table, "FINAL ... ENERGY IS", "NSERCH: n E= ... GRAD. MAX= ... R.M.S.= ...",
// "EQUILIBRIUM GEOMETRY LOCATED", E(MP2), EIGENVECTORS / MOLECULAR ORBITALS (alpha / beta sets), Mulliken and
// Loewdin charges, atomic spin populations, the dipole after "ELECTROSTATIC MOMENTS", normal modes
// (FREQUENCY / IR INTENSITY blocks, translations and rotations dropped) and the thermochemistry summary.

public struct GamessOutput: Sendable {
    public var version: String?
    public var result = CalculationResult()

    static func fail(_ m: String) -> MolIOError { .parse(format: "GAMESS output", line: nil, message: m) }

    public static func read(url: URL) throws -> GamessOutput { try parse(try readText(url)) }

    /// Content test used by format detection (GAMESS-UK is tested first: its banner also says GAMESS).
    public static func looksLike(_ head: String) -> Bool {
        head.contains("GAMESS VERSION =") || head.contains("FROM IOWA STATE UNIVERSITY") || head.contains("GAMESS execution script")
    }

    public static func parse(_ text: String) throws -> GamessOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.contains("GAMESS VERSION") || $0.contains("EXECUTION OF GAMESS") || $0.contains("IOWA STATE UNIVERSITY") }) else {
            throw fail("not a GAMESS output (no GAMESS banner)")
        }
        var out = GamessOutput()
        var d = ProgramOutputData()
        var charge = 0, mult = 1
        var nOccA: Int?, nOccB: Int?
        var contrl: [String: String] = [:], basisOpts: [String: String] = [:]
        var spinSet: String? = nil
        var alphaE: [Double] = [], betaE: [Double] = []
        var mp2: Double?
        var rotTransModes = 0
        var thermo = ThermochemistrySummary()
        var haveThermo = false
        var spinPops: [(Double, Double)] = []   // alpha populations waiting for the beta table

        func keyValues(_ l: Substring, into dict: inout [String: String]) {
            let s = l.replacingOccurrences(of: "\\s*=\\s*", with: "=", options: .regularExpression)
            for tk in tokens(Substring(s)) {
                let p = tk.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if p.count == 2, !p[0].isEmpty, dict[String(p[0])] == nil { dict[String(p[0])] = String(p[1]) }
            }
        }
        func table(from start: Int, bohr: Bool) -> (Molecule, Int) {
            var a: [Atom] = []
            var j = start
            while j < lines.count {
                let tk = tokens(lines[j])
                guard tk.count >= 5, let q = Double(tk[1]), let x = Double(tk[2]), let y = Double(tk[3]), let z = Double(tk[4]) else { break }
                if let el = ProgramOutputText.element(label: tk[0], charge: q) {
                    let p = Vec3(x, y, z)
                    a.append(Atom(id: a.count, atomicNumber: el, position: bohr ? p * bohrToAngstrom : p))
                }
                j += 1
            }
            return (Molecule(atoms: a, bonds: [], charge: charge, multiplicity: mult, title: ""), j)
        }

        var i = 0
        while i < lines.count {
            let l = lines[i]
            let t = ProgramOutputText.trimmed(l)
            defer { i += 1 }
            if t.isEmpty { continue }
            if out.version == nil, t.contains("GAMESS VERSION ="), let r = t.range(of: "=") {
                out.version = t[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "* ")).trimmingCharacters(in: .whitespaces)
                continue
            }
            if t == "$CONTRL OPTIONS" || t == "BASIS OPTIONS" {
                var j = i + 2
                while j < lines.count, !ProgramOutputText.trimmed(lines[j]).isEmpty {
                    if t == "BASIS OPTIONS" { keyValues(lines[j], into: &basisOpts) } else { keyValues(lines[j], into: &contrl) }
                    j += 1
                }
                i = j; continue
            }
            if t.hasPrefix("CHARGE OF MOLECULE"), let v = ProgramOutputText.int(after: "=", in: l) { charge = v; continue }
            if t.hasPrefix("SPIN MULTIPLICITY"), let v = ProgramOutputText.int(after: "=", in: l) { mult = v; continue }
            if t.hasPrefix("NUMBER OF ELECTRONS"), let v = ProgramOutputText.int(after: "=", in: l) { d.info.electrons = v; continue }
            if t.hasPrefix("NUMBER OF CARTESIAN GAUSSIAN BASIS FUNCTIONS") || t.hasPrefix("NUMBER OF SPHERICAL GAUSSIAN BASIS FUNCTIONS"),
               let v = ProgramOutputText.int(after: "=", in: l) { d.info.basisFunctions = v; continue }
            if t.hasPrefix("NUMBER OF OCCUPIED ORBITALS (ALPHA)"), let v = ProgramOutputText.int(after: "=", in: l) { nOccA = v; continue }
            if t.hasPrefix("NUMBER OF OCCUPIED ORBITALS (BETA )") || t.hasPrefix("NUMBER OF OCCUPIED ORBITALS (BETA)"),
               let v = ProgramOutputText.int(after: "=", in: l) { nOccB = v; continue }
            if t.hasPrefix("ATOM      ATOMIC") && t.contains("COORDINATES (BOHR)") {
                let (m, j) = table(from: i + 2, bohr: true)
                if !m.atoms.isEmpty { d.frames.append(ProgramOutputFrame(molecule: m)) }
                i = j - 1; continue
            }
            if t.hasPrefix("COORDINATES OF ALL ATOMS ARE") {
                let bohr = t.contains("BOHR")
                var j = i + 1
                while j < lines.count, !ProgramOutputText.trimmed(lines[j]).hasPrefix("---") { j += 1 }
                let (m, e) = table(from: j + 1, bohr: bohr)
                if !m.atoms.isEmpty { d.frames.append(ProgramOutputFrame(molecule: m)) }
                i = e - 1; continue
            }
            if t.hasPrefix("FINAL"), t.contains("ENERGY IS"), let e = ProgramOutputText.number(after: "ENERGY IS", in: l) {
                if !d.frames.isEmpty { d.frames[d.frames.count - 1].energy = e }
                d.finalEnergy = e
                if d.info.method == nil {
                    // "FINAL R-B3LYP ENERGY IS", "FINAL RHF ENERGY IS", "FINAL U-PBE0 ENERGY IS"
                    let w = String(tokens(t)[1])
                    if w.count > 2, w.dropFirst().hasPrefix("-") { d.info.method = String(w.dropFirst(2)); d.info.reference = w.hasPrefix("U") ? "UKS" : (w.hasPrefix("RO") ? "ROKS" : "RKS") }
                    else { d.info.reference = w }
                }
                continue
            }
            if t.hasPrefix("NSERCH:"), !d.frames.isEmpty {
                var s = d.frames[d.frames.count - 1].info
                s.maxForce = ProgramOutputText.number(after: "GRAD. MAX=", in: l)
                s.rmsForce = ProgramOutputText.number(after: "R.M.S.=", in: l)
                d.frames[d.frames.count - 1].info = s
                if d.frames[d.frames.count - 1].energy == nil { d.frames[d.frames.count - 1].energy = ProgramOutputText.number(after: "E=", in: l) }
                continue
            }
            if t.contains("EQUILIBRIUM GEOMETRY LOCATED") { d.optimizationConverged = true; continue }
            if t.contains("FAILURE TO LOCATE STATIONARY POINT") { d.optimizationConverged = false; d.messages.append(t); continue }
            if t.hasPrefix("E(MP2)="), let e = ProgramOutputText.number(after: "=", in: l) { mp2 = e; continue }
            if t.contains("----- ALPHA SET -----") { spinSet = "alpha"; continue }
            if t.contains("----- BETA SET -----") { spinSet = "beta"; continue }
            if t == "EIGENVECTORS" || t == "MOLECULAR ORBITALS" {
                var j = i + 2
                var energies: [Double] = []
                while j + 1 < lines.count {
                    let s = ProgramOutputText.trimmed(lines[j])
                    if s.hasPrefix("......") || s.hasPrefix("-----") || s.hasPrefix("PROPERTY") || s.hasPrefix("CPU") { break }
                    let tk = tokens(s)
                    if !tk.isEmpty, tk.allSatisfy({ Int($0) != nil }) {
                        let e = tokens(lines[j + 1]).compactMap { parseFortranDouble($0) }
                        if e.count == tk.count, tokens(lines[j + 1]).count == tk.count { energies += e; j += 2; continue }
                    }
                    j += 1
                }
                if !energies.isEmpty {
                    if spinSet == "beta" { betaE = energies; spinSet = nil } else { alphaE = energies; betaE = [] }
                }
                i = j - 1; continue
            }
            if t == "TOTAL MULLIKEN AND LOWDIN ATOMIC POPULATIONS" {
                var j = i + 2
                var q: [Double] = [], lw: [Double] = []
                var pops: [(Double, Double)] = []
                while j < lines.count {
                    let tk = tokens(lines[j])
                    if tk.count == 4, Int(tk[0]) != nil, let p = Double(tk[2]), let lp = Double(tk[3]) { pops.append((p, lp)); j += 1; continue }
                    guard tk.count >= 6, Int(tk[0]) != nil, let c = Double(tk[3]), let lc = Double(tk[5]) else { break }
                    q.append(c); lw.append(lc); j += 1
                }
                if !q.isEmpty { d.mulliken = q; d.lowdin = lw; spinPops = [] }
                else if !pops.isEmpty {
                    // open shell: one table per spin (populations only); charge = Z - (alpha + beta)
                    if spinPops.count == pops.count, let m = d.frames.last?.molecule, m.atoms.count == pops.count {
                        d.mulliken = (0..<pops.count).map { Double(m.atoms[$0].atomicNumber) - pops[$0].0 - spinPops[$0].0 }
                        d.lowdin = (0..<pops.count).map { Double(m.atoms[$0].atomicNumber) - pops[$0].1 - spinPops[$0].1 }
                        spinPops = []
                    } else { spinPops = pops }
                }
                i = j - 1; continue
            }
            if t.hasPrefix("ATOMIC SPIN POPULATION") {
                var j = i + 2
                var sp: [Double] = []
                while j < lines.count {
                    let tk = tokens(lines[j])
                    guard tk.count >= 3, Int(tk[0]) != nil, let v = Double(tk[2]) else { break }
                    sp.append(v); j += 1
                }
                if !sp.isEmpty { d.spins = sp }
                i = j - 1; continue
            }
            if t.hasPrefix("DX") && t.contains("/D/") && t.contains("DEBYE"), i + 1 < lines.count {
                let v = tokens(lines[i + 1]).compactMap { Double($0) }
                if v.count >= 3 { d.dipoleDebye = Vec3(v[0], v[1], v[2]) }
                continue
            }
            if t.hasPrefix("MODES"), t.contains("ARE TAKEN AS ROTATIONS AND TRANSLATIONS") {
                let n = tokens(t).compactMap { Int($0) }
                if n.count >= 2 { rotTransModes = n[1] }
                continue
            }
            if t.hasPrefix("FREQUENCY:") {
                var j = i
                let natoms = d.frames.last?.molecule.atoms.count ?? 0
                if let (ms, end) = parseModeBlock(lines, from: j, natoms: natoms) {
                    d.modes += ms; j = end
                }
                i = max(i, j - 1); continue
            }
            if t.hasPrefix("THERMOCHEMISTRY AT T=") {
                thermo.temperature = ProgramOutputText.number(after: "T=", in: l); haveThermo = true; continue
            }
            if t.hasPrefix("P="), haveThermo, let pa = ProgramOutputText.number(after: "P=", in: l) { thermo.pressure = pa / 101325; continue }
            if t.hasPrefix("THE HARMONIC ZERO POINT ENERGY IS"), i + 1 < lines.count {
                if let v = tokens(lines[i + 1]).first.flatMap({ Double($0) }) { thermo.zeroPointEnergy = v; haveThermo = true }
                continue
            }
            if haveThermo, t.hasPrefix("KCAL/MOL"), t.contains("CAL/MOL-K") {
                var j = i + 1
                while j < lines.count, j < i + 8 {
                    let tk = tokens(lines[j])
                    if tk.first == "TOTAL", tk.count >= 7, let e = Double(tk[1]), let h = Double(tk[2]), let g = Double(tk[3]) {
                        let k = ProgramOutputText.hartreePerKcal
                        thermo.thermalEnergyCorrection = e * k; thermo.enthalpyCorrection = h * k; thermo.gibbsCorrection = g * k
                        if let T = thermo.temperature, let s = Double(tk[6]) { thermo.entropy = T * s / 1000 * k }
                        break
                    }
                    j += 1
                }
                continue
            }
            if t.hasPrefix("TOTAL WALL CLOCK TIME="), let v = ProgramOutputText.number(after: "=", in: l) { d.info.wallTimeSeconds = v; continue }
            if t.hasPrefix("EXECUTION OF GAMESS TERMINATED NORMALLY") { d.normalTermination = true; continue }
            if t.contains("TERMINATED -ABNORMALLY-") || t.hasPrefix("*** CHECK YOUR INPUT") || t.contains("SCF IS UNCONVERGED") {
                if d.messages.count < 5 { d.messages.append(t) }
            }
        }

        // occupations from the electron counts
        let na = nOccA ?? 0, nb = nOccB ?? na
        let unres = !betaE.isEmpty
        d.alpha = alphaE.enumerated().map { ($0.element, $0.offset < na) }
        d.beta = betaE.enumerated().map { ($0.element, $0.offset < nb) }
        if !unres, na != nb {
            // ROHF: one list, singly occupied orbitals counted as occupied
            d.alpha = alphaE.enumerated().map { ($0.element, $0.offset < max(na, nb)) }
        }
        // translations / rotations
        if rotTransModes > 0, d.modes.count > rotTransModes { d.modes.removeFirst(rotTransModes) }
        if haveThermo, thermo.zeroPointEnergy != nil || thermo.enthalpyCorrection != nil { d.thermo = thermo }
        if let e = mp2 { d.finalEnergy = e }

        // run info
        var info = d.info
        let scf = contrl["SCFTYP"]?.uppercased() ?? "RHF"
        let dft = contrl["DFTTYP"].flatMap { $0.uppercased() == "NONE" ? nil : $0 }
        let mpl = Int(contrl["MPLEVL"] ?? "0") ?? 0
        let cc = contrl["CCTYP"].flatMap { $0.uppercased() == "NONE" ? nil : $0 }
        if let f = dft {
            info.method = f; info.methodFamily = "DFT"
            info.reference = scf.hasPrefix("U") ? "UKS" : scf.hasPrefix("RO") ? "ROKS" : "RKS"
        } else if let c = cc {
            info.method = c; info.methodFamily = "Coupled cluster"; info.reference = scf
        } else if mpl == 2 {
            info.method = "MP2"; info.methodFamily = "MP2"; info.reference = scf
        } else {
            info.method = "HF"; info.methodFamily = "HF"; info.reference = scf
        }
        info.basisSet = basisName(basisOpts)
        let rt = (contrl["RUNTYP"] ?? "ENERGY").uppercased()
        switch rt {
        case "OPTIMIZE": info.jobTypes = ["Optimization"]
        case "SADPOINT": info.jobTypes = ["Transition state"]
        case "HESSIAN": info.jobTypes = ["Frequencies"]
        case "GRADIENT": info.jobTypes = ["Gradient"]
        case "IRC": info.jobTypes = ["IRC"]
        default: info.jobTypes = ["Single point"]
        }
        info.charge = charge; info.multiplicity = mult
        info.keywords = contrl.sorted { $0.key < $1.key }.filter { !["NONE", "0", "F"].contains($0.value) }.map { "\($0.key)=\($0.value)" }
        d.info = info
        d.routeSection = info.keywords.joined(separator: " ")
        if d.optimizationConverged == nil, rt == "OPTIMIZE" || rt == "SADPOINT" { d.optimizationConverged = false }
        out.result = d.makeResult(program: "GAMESS", version: out.version)
        return out
    }

    /// GBASIS / NGAUSS / polarization / diffuse options → a conventional basis-set name.
    static func basisName(_ b: [String: String]) -> String? {
        guard let g = b["GBASIS"]?.uppercased(), !g.isEmpty else { return nil }
        let n = Int(b["IGAUSS"] ?? b["NGAUSS"] ?? "") ?? 0
        let nd = Int(b["NDFUNC"] ?? "0") ?? 0, np = Int(b["NPFUNC"] ?? "0") ?? 0, nf = Int(b["NFFUNC"] ?? "0") ?? 0
        let diffSP = b["DIFFSP"] == "T", diffS = b["DIFFS"] == "T"
        func pol() -> String {
            var heavy: [String] = []
            if nd > 0 { heavy.append(nd == 1 ? "d" : "\(nd)d") }
            if nf > 0 { heavy.append(nf == 1 ? "f" : "\(nf)f") }
            let light = np > 0 ? (np == 1 ? "p" : "\(np)p") : nil
            if heavy.isEmpty && light == nil { return "" }
            return "(" + heavy.joined() + (light.map { (heavy.isEmpty ? "" : ",") + $0 } ?? "") + ")"
        }
        let plus = (diffSP ? "+" : "") + (diffS ? "+" : "")
        switch g {
        case "STO": return "STO-\(n)G"
        case "N21": return "\(n)-21\(plus)G" + pol()
        case "N31": return "\(n)-31\(plus)G" + pol()
        case "N311": return "\(n)-311\(plus)G" + pol()
        case "CCD", "CCT", "CCQ", "CC5", "CC6": return "cc-pV\(ccLetter(g.dropFirst(2)))Z"
        case "ACCD", "ACCT", "ACCQ", "ACC5", "ACC6": return "aug-cc-pV\(ccLetter(g.dropFirst(3)))Z"
        default:
            if let nm = b["BASNAM"], !nm.isEmpty { return nm }
            return g
        }
    }

    private static func ccLetter(_ s: Substring) -> String { ["D": "D", "T": "T", "Q": "Q", "5": "5", "6": "6"][String(s)] ?? String(s) }

    /// One block of up to five modes from its "FREQUENCY:" line: frequencies ("123.45 I" = imaginary), reduced mass,
    /// IR intensity (Debye²/(amu·Å²), converted to km/mol), then "n  El  X v...", "Y v...", "Z v..." rows.
    static func parseModeBlock(_ lines: [Substring], from start: Int, natoms: Int) -> ([NormalMode], Int)? {
        let ft = tokens(lines[start]).dropFirst()
        var freqs: [Double] = []
        for tk in ft {
            if tk == "I", !freqs.isEmpty { freqs[freqs.count - 1] = -abs(freqs[freqs.count - 1]) }
            else if let v = Double(tk) { freqs.append(v) }
        }
        let n = freqs.count
        guard n > 0 else { return nil }
        var ir: [Double] = [], redMass: [Double] = [], sym: [String] = []
        var j = start + 1
        while j < lines.count {
            let s = ProgramOutputText.trimmed(lines[j])
            if s.isEmpty { j += 1; if !ir.isEmpty || !redMass.isEmpty { break } else { continue } }
            guard let c = s.firstIndex(of: ":") else { break }
            let key = s[..<c], vals = tokens(s[s.index(after: c)...])
            if key == "IR INTENSITY" { ir = vals.compactMap { Double($0) } }
            else if key == "REDUCED MASS" { redMass = vals.compactMap { Double($0) } }
            else if key == "SYMMETRY" { sym = vals.map(String.init) }
            j += 1
        }
        var comps = [[Double]](repeating: [], count: n)
        while j < lines.count {
            let tk = tokens(lines[j])
            if tk.isEmpty { if comps[0].isEmpty { j += 1; continue } else { break } }
            var vals: ArraySlice<Substring>
            if tk.count == 3 + n, Int(tk[0]) != nil, tk[2] == "X" { vals = tk[3...] }
            else if tk.count == 1 + n, tk[0] == "Y" || tk[0] == "Z" || tk[0] == "X" { vals = tk[1...] }
            else { break }
            let v = vals.compactMap { Double($0) }
            guard v.count == n else { break }
            for m in 0..<n { comps[m].append(v[m]) }
            j += 1
        }
        var modes: [NormalMode] = []
        for m in 0..<n {
            let c = comps[m]
            guard c.count == 3 * natoms, natoms > 0 else { continue }
            let disp = stride(from: 0, to: c.count, by: 3).map { Vec3(c[$0], c[$0 + 1], c[$0 + 2]) }
            var mode = NormalMode(frequency: freqs[m], irIntensity: m < ir.count ? ir[m] * ProgramOutputText.kmMolPerDebye2AmuA2 : 0,
                                  symmetry: m < sym.count ? sym[m] : nil, displacements: disp)
            mode.reducedMass = m < redMass.count ? redMass[m] : nil
            modes.append(mode)
        }
        // keep the mode count aligned with the printed numbering even if a block failed
        guard modes.count == n else { return ([], j) }
        return (modes, j)
    }
}
