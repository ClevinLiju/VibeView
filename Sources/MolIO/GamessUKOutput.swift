import Foundation
import MolCore
import MolSIMD

// GAMESS-UK output parser. Layout taken from GAMESS-UK 7.0/8.0 outputs (the cclib regression set); the fixtures in
// MolChecks/TestData/io/gamessuk/ are small synthetic files written to that layout, not program output.
//
// Read: input echo (">>>>> BASIS sto3g", RUNTYPE, SCFTYPE, DFT), the "molecular geometry" table and every
// "nuclear coordinates" table of an optimization (bohr), "total energy" of each SCF, "largest component of
// gradient", "optimization converged", the "m.o. irrep ... orbital occupancy" eigenvalue tables (alpha / beta sets),
// "total gross population on atoms" (all electrons) and "atomic spin population", the "dipole moments" table
// (a.u.), "harmonic frequencies (cm**-1) and normalised normal coordinates" and the infrared intensity table.

public struct GamessUKOutput: Sendable {
    public var version: String?
    public var result = CalculationResult()
    public var geometries: [Molecule] { result.steps }

    static func fail(_ m: String) -> MolIOError { .parse(format: "GAMESS-UK output", line: nil, message: m) }

    public static func read(url: URL) throws -> GamessUKOutput { try parse(try readText(url)) }

    /// Content test used by format detection.
    public static func looksLike(_ head: String) -> Bool {
        head.contains("G A M E S S - U K") || head.contains("GAMESS-UK Input Data Set") || head.contains("GAMESS-UK Executable")
    }

    public static func parse(_ text: String) throws -> GamessUKOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.contains("G A M E S S - U K") || $0.contains("GAMESS-UK") }) else {
            throw fail("not a GAMESS-UK output (no GAMESS-UK banner)")
        }
        var d = ProgramOutputData()
        var out = GamessUKOutput()
        var charge = 0, mult = 1
        var input: [String: String] = [:]
        var popKind = "all"
        var spinSet: String? = nil
        var irRows: [(freq: Double, km: Double)] = []
        var mp2Energy: Double?, correlatedMethod: String?
        var scfType: String?, runType: String?, dftFunctional: String?

        func frame(_ atoms: [Atom]) {
            guard !atoms.isEmpty else { return }
            d.frames.append(ProgramOutputFrame(molecule: Molecule(atoms: atoms, bonds: [], charge: charge, multiplicity: mult, title: "")))
        }
        func atom(_ label: Substring, _ chg: Double?, _ x: Double, _ y: Double, _ z: Double, into a: inout [Atom]) {
            guard let el = ProgramOutputText.element(label: label, charge: chg) else { return }
            a.append(Atom(id: a.count, atomicNumber: el, position: Vec3(x, y, z) * bohrToAngstrom))
        }

        var i = 0
        while i < lines.count {
            let l = lines[i]
            let t = ProgramOutputText.trimmed(l)
            defer { i += 1 }
            if t.isEmpty { continue }
            if t.hasPrefix(">>>>>") {
                let tk = tokens(t.dropFirst(5))
                if let k = tk.first?.uppercased(), tk.count >= 2, input[k] == nil { input[k] = tk.dropFirst().joined(separator: " ") }
                continue
            }
            if out.version == nil, t.hasPrefix("*"), t.contains("version"), let r = t.range(of: "version") {
                out.version = tokens(Substring(t[r.upperBound...])).first.map(String.init)
                continue
            }
            if t.hasPrefix("charge of molecule"), let v = ProgramOutputText.int(after: "molecule", in: l) { charge = v; continue }
            if t.hasPrefix("state multiplicity"), let v = ProgramOutputText.int(after: "multiplicity", in: l) { mult = v; continue }
            if t.hasPrefix("number of electrons"), let v = ProgramOutputText.int(after: "electrons", in: l) { d.info.electrons = v; continue }
            if t.hasPrefix("total number of basis functions"), let v = ProgramOutputText.int(after: "functions", in: l) { d.info.basisFunctions = v; continue }
            if t.hasPrefix("* SCF TYPE") { scfType = tokens(t).dropFirst(3).first.map(String.init); continue }
            if t.hasPrefix("* RUN TYPE") { runType = tokens(t).dropFirst(3).first.map(String.init); continue }
            if t.hasSuffix("exchange-correlation functional selected") { dftFunctional = tokens(t).first.map(String.init); continue }
            if t == "molecular geometry" {
                // asterisk table: "*    o    8.0   0.0000000   0.0000000  -0.2251786    2    *" (bohr)
                var a: [Atom] = []
                var j = i + 1
                var started = false
                while j < lines.count {
                    let s = ProgramOutputText.trimmed(lines[j])
                    let tk = tokens(s)
                    if tk.count == 8, tk[0] == "*", tk[7] == "*", let q = Double(tk[2]), let x = Double(tk[3]), let y = Double(tk[4]), let z = Double(tk[5]) {
                        atom(tk[1], q, x, y, z, into: &a); started = true
                    } else if started, s.count > 20, s.allSatisfy({ $0 == "*" }) { break }
                    else if !started, j > i + 60 { break }
                    j += 1
                }
                frame(a)
                i = j; continue
            }
            if t.hasSuffix("nuclear coordinates"), t.hasPrefix("point") {
                // "x  y  z  chg  tag", "=====", rows "x y z chg tag" (bohr), "====="
                var j = i + 1
                while j < lines.count, !ProgramOutputText.trimmed(lines[j]).hasPrefix("====") { j += 1 }
                j += 1
                var a: [Atom] = []
                while j < lines.count {
                    let tk = tokens(lines[j])
                    guard tk.count >= 5, let x = Double(tk[0]), let y = Double(tk[1]), let z = Double(tk[2]), let q = Double(tk[3]) else { break }
                    atom(tk[4], q, x, y, z, into: &a)
                    j += 1
                }
                frame(a)
                i = j; continue
            }
            if t.hasPrefix("total energy") {
                let tk = tokens(t)
                if tk.count == 3, let e = parseFortranDouble(tk[2]) {
                    if !d.frames.isEmpty { d.frames[d.frames.count - 1].energy = e }
                    d.finalEnergy = e
                } else if tk.count == 4, tk[2].hasPrefix("("), let e = parseFortranDouble(tk[3]) {
                    // "total energy (mp2)   -75.00237872"
                    mp2Energy = e
                    correlatedMethod = tk[2].trimmingCharacters(in: CharacterSet(charactersIn: "()")).uppercased()
                }
                continue
            }
            if t.hasPrefix("largest component of gradient"), !d.frames.isEmpty {
                let tk = tokens(t.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ").replacingOccurrences(of: "=", with: " "))
                let nums = tk.compactMap { Double($0) }
                if let g = nums.first {
                    var s = d.frames[d.frames.count - 1].info
                    s.maxForce = g
                    if nums.count >= 2 { s.converged = g <= nums[1] }
                    d.frames[d.frames.count - 1].info = s
                }
                continue
            }
            if t == "optimization converged" { d.optimizationConverged = true; continue }
            if t.contains("----- alpha set -----") { spinSet = "alpha"; continue }
            if t.contains("----- beta set -----") { spinSet = "beta"; continue }
            if t.hasPrefix("m.o. irrep"), t.contains("orbital") {
                // "m.o. irrep  orbital  orbital  orbital" / "energy (a.u.)  energy (e.v.)  occupancy" / "====" / rows
                var j = i + 1
                while j < lines.count, !ProgramOutputText.trimmed(lines[j]).hasPrefix("====") { j += 1 }
                j += 1
                var rows: [(energy: Double, occupied: Bool)] = []
                while j < lines.count {
                    let tk = tokens(lines[j])
                    guard tk.count >= 5, Int(tk[0]) != nil, let e = parseFortranDouble(tk[tk.count - 3]),
                          let occ = parseFortranDouble(tk[tk.count - 1]) else { break }
                    rows.append((e, occ > 1e-6))
                    j += 1
                }
                if !rows.isEmpty {
                    if spinSet == "beta" { d.beta = rows } else { d.alpha = rows; d.beta = [] }
                }
                if spinSet == "beta" { spinSet = nil }
                i = j; continue
            }
            if t.hasPrefix("mulliken and lowdin population analyses") {
                popKind = t.contains("alpha electrons") ? "alpha" : t.contains("beta electrons") ? "beta" : "all"
                continue
            }
            if t.hasPrefix("----- total gross population on atoms") || t.hasPrefix("----- atomic spin population") {
                let spin = t.contains("spin")
                var j = i + 1
                var q: [Double] = [], lw: [Double] = [], sp: [Double] = []
                while j < lines.count {
                    let tk = tokens(lines[j])
                    if tk.isEmpty { if q.isEmpty && sp.isEmpty { j += 1; continue } else { break } }
                    guard tk.count >= 5, Int(tk[0]) != nil, let z = Double(tk[2]), let mp = Double(tk[3]), let lp = Double(tk[4]) else { break }
                    if spin { sp.append(mp) } else { q.append(z - mp); lw.append(z - lp) }
                    j += 1
                }
                if spin { if !sp.isEmpty { d.spins = sp } }
                else if popKind == "all", !q.isEmpty { d.mulliken = q; d.lowdin = lw }
                i = j - 1; continue
            }
            if t == "dipole moments" {
                var j = i + 1
                var v: [String: Double] = [:]
                while j < lines.count, j < i + 16 {
                    let s = ProgramOutputText.trimmed(lines[j])
                    let tk = tokens(s)
                    if tk.count >= 2, ["x", "y", "z"].contains(tk[0]), let val = Double(tk[tk.count - 1]) { v[String(tk[0])] = val }
                    if s.hasPrefix("total dipole moment") { break }
                    j += 1
                }
                if let x = v["x"], let y = v["y"], let z = v["z"] {
                    let f = ProgramOutputText.debyePerAU   // the table is in atomic units
                    d.dipoleDebye = Vec3(x * f, y * f, z * f)
                }
                i = j; continue
            }
            if t.hasPrefix("harmonic frequencies (cm**-1) and normalised normal coordinates") {
                var j = i + 1
                d.modes = parseNormalCoordinates(lines, &j, natoms: d.frames.last?.molecule.atoms.count)
                i = j - 1; continue
            }
            if t.hasPrefix("="), t.contains("normal mode"), t.contains("intensity") {
                var j = i + 1
                irRows = []
                while j < lines.count {
                    let s = ProgramOutputText.trimmed(lines[j])
                    if s.hasPrefix("====") { if irRows.isEmpty { j += 1; continue } else { break } }
                    let tk = tokens(s).filter { $0 != "=" }
                    if tk.count >= 6, let f = parseFortranDouble(tk[0]), let km = parseFortranDouble(tk[tk.count - 1]) { irRows.append((f, km)) }
                    j += 1
                }
                i = j; continue
            }
            if t.hasPrefix("end of  G A M E S S") || t.hasPrefix("end of G A M E S S") {
                d.normalTermination = true
                let tk = tokens(t)
                if let w = tk.firstIndex(of: "wall"), w > 0 { d.info.wallTimeSeconds = clockSeconds(tk[w - 1]) }
                continue
            }
            if t.contains("*** error") || t.hasPrefix("error detected") {
                if d.messages.count < 5 { d.messages.append(t) }
            }
        }

        // IR intensities belong to the vibrations in frequency order (translations/rotations are not listed).
        if !irRows.isEmpty {
            for k in d.modes.indices {
                let f = d.modes[k].frequency
                if let m = irRows.min(by: { abs($0.freq - f) < abs($1.freq - f) }), abs(m.freq - f) < 0.5 { d.modes[k].irIntensity = m.km }
            }
        }
        d.finalEnergy = mp2Energy ?? d.finalEnergy

        // run info
        var info = d.info
        if let b = input["BASIS"] { info.basisSet = tokens(Substring(b)).first.map(String.init) }
        let scf = (scfType ?? input["SCFTYPE"] ?? "rhf").lowercased()
        let open = scf.hasPrefix("u") || scf.hasPrefix("ro") || mult > 1
        if let f = dftFunctional ?? input["DFT"].flatMap({ tokens(Substring($0)).first.map(String.init) }) {
            info.method = f.uppercased(); info.methodFamily = "DFT"
            info.reference = scf.hasPrefix("u") ? "UKS" : (scf.hasPrefix("ro") ? "ROKS" : "RKS")
        } else if let c = correlatedMethod ?? (scf.contains("mp2") ? "MP2" : scf.contains("mp3") ? "MP3" : nil) {
            info.method = c; info.methodFamily = ProgramOutputText.family(of: c)
            info.reference = open ? "UHF" : "RHF"
        } else {
            info.method = "HF"; info.methodFamily = "HF"
            info.reference = scf.hasPrefix("u") ? "UHF" : scf.hasPrefix("ro") ? "ROHF" : (open ? "UHF" : "RHF")
        }
        let rt = (runType ?? input["RUNTYPE"] ?? "scf").lowercased()
        if rt.hasPrefix("opt") { info.jobTypes = ["Optimization"] }
        else if rt.hasPrefix("saddle") { info.jobTypes = ["Transition state"] }
        else if rt.hasPrefix("hess") || rt.hasPrefix("infra") || rt.hasPrefix("force") || rt.hasPrefix("raman") { info.jobTypes = ["Frequencies"] }
        else if rt.hasPrefix("grad") { info.jobTypes = ["Gradient"] }
        else { info.jobTypes = ["Single point"] }
        info.charge = charge; info.multiplicity = mult
        info.keywords = input.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        d.info = info
        d.routeSection = info.keywords.joined(separator: "; ")
        if d.optimizationConverged == nil, rt.hasPrefix("opt") { d.optimizationConverged = false }
        out.result = d.makeResult(program: "GAMESS-UK", version: out.version)
        return out
    }

    /// "h:mm:ss" → seconds.
    static func clockSeconds(_ s: Substring) -> Double? {
        let p = s.split(separator: ":").compactMap { Double($0) }
        guard p.count == 3 else { return nil }
        return p[0] * 3600 + p[1] * 60 + p[2]
    }

    /// Blocks of up to nine modes: "frequencies ----  f1 ... fn", then one row per Cartesian coordinate
    /// "coord atom element v1 ... vn" (x, y, z per atom). `j` ends after the last block.
    static func parseNormalCoordinates(_ lines: [Substring], _ j: inout Int, natoms: Int?) -> [NormalMode] {
        var modes: [NormalMode] = []
        var idle = 0
        while j < lines.count {
            let s = ProgramOutputText.trimmed(lines[j])
            if s.hasPrefix("frequencies ----") {
                idle = 0
                let freqs = tokens(Substring(s.dropFirst("frequencies ----".count))).compactMap { parseFortranDouble($0) }
                let n = freqs.count
                guard n > 0 else { j += 1; continue }
                var comps: [[Double]] = Array(repeating: [], count: n)
                j += 1
                while j < lines.count {
                    let tk = tokens(lines[j])
                    let r = ProgramOutputText.trimmed(lines[j])
                    if r.hasPrefix("frequencies") { break }
                    if tk.count == 3 + n, Int(tk[0]) != nil, Int(tk[1]) != nil {
                        let v = tk.dropFirst(3).compactMap { parseFortranDouble($0) }
                        if v.count == n { for m in 0..<n { comps[m].append(v[m]) } }
                    } else if !comps[0].isEmpty, !r.isEmpty, !r.allSatisfy({ $0 == "=" }) { break }
                    else if !comps.isEmpty, !comps[0].isEmpty, r.isEmpty { break }
                    j += 1
                }
                for m in 0..<n where comps[m].count % 3 == 0 && !comps[m].isEmpty {
                    let c = comps[m]
                    let disp = stride(from: 0, to: c.count, by: 3).map { Vec3(c[$0], c[$0 + 1], c[$0 + 2]) }
                    if let na = natoms, disp.count != na { continue }
                    modes.append(NormalMode(frequency: freqs[m], irIntensity: 0, displacements: disp))
                }
                continue
            }
            let tk = tokens(s)
            if s.isEmpty || s.allSatisfy({ $0 == "=" }) || s.hasPrefix("coord atom") || (!tk.isEmpty && tk.allSatisfy { Int($0) != nil }) {
                j += 1; continue
            }
            idle += 1
            if idle > 0 { break }
        }
        return modes
    }
}
