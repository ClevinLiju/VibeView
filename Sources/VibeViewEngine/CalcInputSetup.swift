import Foundation
import MolCore
import MolIO

/// The Calculation Setup options read back from an input file (Gaussian .gjf/.com, ORCA .inp, Q-Chem .in), so the
/// dialog shows what the file asks for: cores and memory, reference, dispersion, solvation, excited states, iteration
/// limits, and whatever has no control of its own as extra keywords / extra input (in the program's own syntax).
/// Method, basis and task are read by CalcGeometryText (ORCA "!" words are classified by the front end's catalog, so the
/// ORCA `extraKeywords` still hold the method and basis words).
struct CalcInputSetup: Equatable {
    var nprocs: Int?
    var memoryMB: Int?
    var unrestricted: Bool?
    /// "d3bj", "d3zero" or "d4".
    var dispersion: String?
    /// "pcm", "cpcm", "smd" or "iefpcm" (ORCA 7) and the solvent as written.
    var solvationModel: String?
    var solvent: String?
    var customSolvent: CustomSolvent?
    var roots: Int?
    /// The followed excited state: ExcitedStatesSpec.root, rootTriplet, followRoot.
    var root: Int?
    var rootTriplet = false
    var followRoot = false
    var irc: SpecIRC?
    var frozenAtoms: [Int] = []
    var frozenCoordinates: [[Int]] = []
    var triplets = false
    var tammDancoff = false
    var tightOptimization = false
    var maxIterations: Int?
    var scfMaxIter: Int?
    /// ORCA RI choice: "rijcosx", "rij", "rijk", "autoaux" or "nori".
    var aux: String?
    /// ORCA "! UHF" / "! RHF": Hartree–Fock is the method when no other method word is given.
    var referenceHF = false
    var extraKeywords: [String] = []
    var extraInput = ""
    /// What the file asks for and the setup has no place for, in words, so that it isn't lost unnoticed.
    var notCarried: [String] = []

    var json: JSON {
        obj([
            "nprocs": nprocs, "memoryMB": memoryMB, "unrestricted": unrestricted, "dispersion": dispersion,
            "solvation": solvationModel.map { obj(["model": $0, "solvent": solvent ?? "water", "custom": customSolvent.flatMap { try? JSON.encode($0) }]) },
            "excitedStates": roots.map { obj(["roots": $0, "triplets": triplets, "tammDancoff": tammDancoff, "root": root, "rootTriplet": rootTriplet, "followRoot": followRoot]) },
            "irc": irc.flatMap { try? JSON.encode($0) }, "frozenAtoms": frozenAtoms, "frozenCoordinates": JSON.array(frozenCoordinates.map(\.json)),
            "tightOptimization": tightOptimization, "maxIterations": maxIterations, "scfMaxIter": scfMaxIter,
            "aux": aux, "referenceHF": referenceHF, "extraKeywords": extraKeywords, "extraInput": extraInput,
            "notCarried": notCarried,
        ])
    }

    private static func solvationModel(_ s: String?) -> String {
        switch (s ?? "").lowercased() {
        case "cpcm", "c-pcm": return "cpcm"
        case "smd": return "smd"
        default: return "pcm"
        }
    }

    private static func words(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    /// "Opt=(Tight,MaxCycles=50)", "Opt(TS)", "SCF=XQC" → name and options (top-level commas).
    static func splitKeyword(_ piece: String) -> (name: String, options: [String]) {
        guard let i = piece.firstIndex(where: { $0 == "=" || $0 == "(" }) else { return (piece, []) }
        var rest = Substring(piece[i...])
        if rest.hasPrefix("=") { rest = rest.dropFirst() }
        if rest.hasPrefix("("), rest.hasSuffix(")") { rest = rest.dropFirst().dropLast() }
        var out: [String] = [], cur = "", depth = 0
        for c in rest {
            if c == "(" { depth += 1 } else if c == ")" { depth = max(0, depth - 1) }
            if c == ",", depth == 0 { out.append(cur); cur = "" } else { cur.append(c) }
        }
        out.append(cur)
        return (String(piece[..<i]), out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Takes a coordinate the file holds fixed. With a value it is the same request only when the structure has that value now.
    private mutating func freeze(_ atoms: [Int], value: Double?, in m: Molecule, as written: String) {
        guard atoms.allSatisfy(m.atoms.indices.contains), Set(atoms).count == atoms.count, !atoms.isEmpty, atoms.count <= 4 else { notCarried.append(written); return }
        if atoms.count == 1 { if !frozenAtoms.contains(atoms[0]) { frozenAtoms.append(atoms[0]) }; return }
        if let v = value {
            var d = abs(CalcSpec.value(atoms, in: m) - v)
            if atoms.count == 4 { d = d.truncatingRemainder(dividingBy: 360); d = min(d, 360 - d) }
            if d > (atoms.count == 2 ? 0.001 : 0.1) { notCarried.append("\(written) (it moves the coordinate to another value)"); return }
        }
        if !frozenCoordinates.contains(atoms) { frozenCoordinates.append(atoms) }
    }

    /// The structure was read without the file's dummy atoms, so its atom numbers no longer fit.
    mutating func dropAtomNumbers() {
        if frozenAtoms.isEmpty && frozenCoordinates.isEmpty { return }
        frozenAtoms = []; frozenCoordinates = []
        notCarried.append("the frozen atoms and coordinates (the file numbers dummy atoms too)")
    }

    // MARK: Gaussian

    static func gaussian(_ j: GaussianJob) -> CalcInputSetup {
        var r = CalcInputSetup()
        r.nprocs = j.link0.nprocShared
        r.memoryMB = j.link0.memory.flatMap { GaussianInputCheck.memoryMB($0) }.flatMap { $0 > 0 && $0 < 1e9 ? Int($0.rounded()) : nil }
        let mu = j.route.method.uppercased()
        if mu.hasPrefix("U"), mu != "UFF" { r.unrestricted = true }
        for t in j.route.jobTypes {
            let (name, opts) = splitKeyword(t)
            let lname = name.lowercased()
            let lo = opts.map { $0.lowercased() }
            /// Names the options that have no field here and that the setup doesn't write itself.
            func others(than known: [String]) {
                let left = opts.filter { o in !known.contains { o.lowercased() == $0 || o.lowercased().hasPrefix($0 + "=") } }
                if !left.isEmpty { r.notCarried.append("\(name)(\(left.joined(separator: ",")))") }
            }
            if lname == "opt" || lname == "optimize" {
                if lo.contains("tight") || lo.contains("verytight") { r.tightOptimization = true }
                if let m = lo.first(where: { $0.hasPrefix("maxcycles=") || $0.hasPrefix("maxcycle=") }),
                   let n = Int(m.split(separator: "=").last ?? "") { r.maxIterations = n }
                others(than: ["tight", "maxcycles", "maxcycle", "modredundant"] + (lo.contains("ts") ? ["ts", "calcfc", "noeigentest", "noeigen"] : []))
            } else if lname == "td" || lname == "tda" {
                r.tammDancoff = lname == "tda"
                r.roots = lo.first { $0.hasPrefix("nstates=") }.flatMap { Int($0.dropFirst(8)) } ?? 3
                r.triplets = lo.contains("50-50")
                r.rootTriplet = lo.contains("triplets")
                r.root = lo.first { $0.hasPrefix("root=") }.flatMap { Int($0.dropFirst(5)) }
                others(than: ["nstates", "triplets", "50-50", "singlets"] + (r.root == nil ? [] : ["root"]))
            } else if lname == "irc" {
                var i = SpecIRC()
                func value(_ k: String) -> Int? { lo.first { $0.hasPrefix(k + "=") }.flatMap { Int($0.dropFirst(k.count + 1)) } }
                i.maxPoints = value("maxpoints") ?? 10   // Gaussian's default
                if let s = value("stepsize"), s > 0 { i.stepSize = Double(s) / 100 }
                if lo.contains("rcfc") { i.hessian = .read; i.hessianFile = j.link0.oldCheckpoint ?? j.link0.checkpoint ?? "" }
                else if lo.contains("calcall") { i.hessian = .every }
                i.direction = lo.contains("downhill") ? .downhill : lo.contains("forward") == lo.contains("reverse") ? .both : lo.contains("forward") ? .forward : .reverse
                if lo.contains("massweighted") { i.massWeighted = true } else if lo.contains("cartesian") { i.massWeighted = false }
                i.algorithm = SpecIRC.algorithms(.gaussian).first { lo.contains($0.lowercased()) }
                r.irc = i
                others(than: ["calcfc", "calcall", "rcfc", "maxpoints", "forward", "reverse", "downhill", "massweighted", "cartesian"]
                       + (i.stepSize == nil ? [] : ["stepsize"]) + (i.algorithm.map { [$0.lowercased()] } ?? []))
            } else if ["freq", "frequency", "force", "sp"].contains(lname) {
                others(than: [])
            } else if lname == "scan" {
                r.notCarried.append("the rigid scan")   // (its steps are in the Z-matrix)
            } else {
                r.extraKeywords.append(t)   // NMR, Polar, Stable, Volume, …: no task of their own here
            }
        }
        for (k, a) in j.atomSpecs.enumerated() where a.freeze == -1 { r.freeze([k], value: nil, in: j.molecule, as: "frozen atoms") }
        for l in j.modRedundant where !l.trimmingCharacters(in: .whitespaces).isEmpty {
            // "[X|B|A|D] n1 [n2 …] [value] F"
            var t = l.replacingOccurrences(of: ",", with: " ").split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            let type = t.first.flatMap { ["x": 1, "b": 2, "a": 3, "d": 4][$0.lowercased()] }
            if type != nil { t.removeFirst() }
            let written = "the ModRedundant line “\(l.trimmingCharacters(in: .whitespaces))”"
            guard t.last?.lowercased() == "f" else { r.notCarried.append(written); continue }
            t.removeLast()
            let value = t.last.flatMap { $0.contains(".") ? Double($0) : nil }
            if value != nil { t.removeLast() }
            let atoms = t.compactMap { Int($0).map { $0 - 1 } }
            guard atoms.count == t.count, type == nil || type == atoms.count else { r.notCarried.append(written); continue }
            r.freeze(atoms, value: value, in: j.molecule, as: written)
        }
        if j.atomSpecs.contains(where: { $0.layer != nil }) { r.notCarried.append("the ONIOM layers") }
        for k in j.route.keywords {
            let (name, opts) = splitKeyword(k)
            switch name.lowercased() {
            case "empiricaldispersion":
                switch opts.first?.lowercased() {
                case "gd3bj": r.dispersion = "d3bj"
                case "gd3": r.dispersion = "d3zero"
                default: r.extraKeywords.append(k)
                }
            case "scf":
                var rest: [String] = []
                for o in opts {
                    let lo = o.lowercased()
                    if lo.hasPrefix("maxcycle=") || lo.hasPrefix("maxcycles="), let n = Int(lo.split(separator: "=").last ?? "") { r.scfMaxIter = n }
                    else { rest.append(o) }
                }
                if !rest.isEmpty { r.extraKeywords.append(rest.count == 1 ? "SCF=\(rest[0])" : "SCF=(\(rest.joined(separator: ",")))") }
            default: r.extraKeywords.append(k)
            }
        }
        if let s = j.route.solvation {
            r.solvationModel = solvationModel(s.model)
            r.solvent = s.solvent ?? "water"
        }
        var sections = j.extraSections.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if let s = j.route.solvation, !s.options.isEmpty {
            var left = s.options
            if s.solvent?.lowercased() == "generic", let k = sections.firstIndex(where: { gaussianSolvent($0, smd: r.solvationModel == "smd") != nil }) {
                r.customSolvent = gaussianSolvent(sections.remove(at: k), smd: r.solvationModel == "smd")
                r.solvent = ""
                left.removeAll { $0.lowercased() == "read" }
            }
            if !left.isEmpty { r.notCarried.append("SCRF(\(left.joined(separator: ",")))") }
        }
        r.extraInput = sections.joined(separator: "\n\n")
        return r
    }

    /// The PCM input section of a generic solvent ("Eps=…", "EpsInf=…" and the five SMD numbers), or nil when it says anything else.
    private static func gaussianSolvent(_ section: String, smd: Bool) -> CustomSolvent? {
        var c = CustomSolvent()
        for word in section.split(whereSeparator: \.isWhitespace) {
            let kv = word.split(separator: "=")
            guard kv.count == 2, let v = Double(kv[1]) else { return nil }
            switch kv[0].lowercased() {
            case "eps": c.epsilon = v
            case "epsinf" where v > 0: c.refractiveIndex = CustomSolvent.refractiveIndex(epsilonInfinity: v)
            case "hbondacidity" where smd: c.acidity = v
            case "hbondbasicity" where smd: c.basicity = v
            case "surfacetensionatinterface" where smd: c.surfaceTension = v
            case "carbonaromaticity" where smd: c.aromaticity = v
            case "electronegativehalogenicity" where smd: c.halogenicity = v
            default: return nil
            }
        }
        return c.epsilon == nil ? nil : c
    }

    // MARK: ORCA

    /// Takes the "Constraints … end" part out of a %geom block when every line of it is one the setup can hold; else it stays.
    private mutating func takeConstraints(_ body: String, _ m: Molecule) -> String {
        guard let r = body.range(of: "(?is)(?<![A-Za-z])constraints\\s*(\\{[^{}]*\\}\\s*)+end(?![A-Za-z])", options: .regularExpression) else { return body }
        var held = CalcInputSetup()
        for group in body[r].split(separator: "{").dropFirst() {
            var t = Self.words(group.prefix { $0 != "}" }.replacingOccurrences(of: "\n", with: " "))
            guard t.count >= 3, t.removeLast().lowercased() == "c", let n = ["c": 1, "b": 2, "a": 3, "d": 4][t.removeFirst().lowercased()] else { return body }
            if n == 1 {   // "{ C 0:5 8 C }"
                for w in t {
                    let ends = w.split(separator: ":").compactMap { Int($0) }
                    guard ends.count == (w.contains(":") ? 2 : 1), let a = ends.first, let b = ends.last, a <= b, m.atoms.indices.contains(a), m.atoms.indices.contains(b) else { return body }
                    for k in a...b { held.freeze([k], value: nil, in: m, as: "") }
                }
                continue
            }
            let atoms = t.prefix(n).compactMap { Int($0) }
            guard atoms.count == n, t.count == n || (t.count == n + 1 && Double(t[n]) != nil) else { return body }
            held.freeze(atoms, value: t.count > n ? Double(t[n]) : nil, in: m, as: "")
        }
        guard held.notCarried.isEmpty else { return body }
        frozenAtoms += held.frozenAtoms; frozenCoordinates += held.frozenCoordinates
        return body.replacingCharacters(in: r, with: "\n")
    }

    static func orca(_ o: OrcaInputFile) -> CalcInputSetup {
        var r = CalcInputSetup()
        r.nprocs = o.nprocs
        if let mc = o.maxcore { 
            let (mb, overflow) = mc.multipliedReportingOverflow(by: max(1, o.nprocs ?? 1))
            if !overflow { r.memoryMB = mb }
        }
        let taskWords: Set<String> = ["opt", "copt", "zopt", "looseopt", "normalopt", "tightopt", "verytightopt", "optts", "freq",
                                      "numfreq", "anfreq", "irc", "engrad", "sp"]
        let lower = Set(o.keywords.map { $0.lowercased() })
        if lower.contains("rijcosx") { r.aux = "rijcosx" }
        else if lower.contains("rijk") { r.aux = "rijk" }
        else if lower.contains("ri") || lower.contains("ri-j") { r.aux = "rij" }
        else if lower.contains("autoaux") { r.aux = "autoaux" }
        else if lower.contains("nori") { r.aux = "nori" }
        var sawCPCM = false
        for w in o.keywords {
            let l = w.lowercased()
            if taskWords.contains(l) {
                if l == "tightopt" || l == "verytightopt" { r.tightOptimization = true }
                continue
            }
            switch l {
            case "d3bj", "d3": r.dispersion = "d3bj"
            case "d3zero": r.dispersion = "d3zero"
            case "d4": r.dispersion = "d4"
            case "uks": r.unrestricted = true
            case "uhf": r.unrestricted = true; r.referenceHF = true
            case "rks": r.unrestricted = false
            case "rhf": r.unrestricted = false; r.referenceHF = true
            case "rijcosx", "rijk", "ri", "ri-j", "autoaux", "nori", "def2/j", "def2/jk": break
            case "cpcm": sawCPCM = true; r.solvationModel = r.solvationModel ?? "cpcm"
            default:
                if l.hasSuffix("/c") { break }   // correlation fitting basis: the setup adds the matching one
                if let p = l.firstIndex(of: "("), l.hasSuffix(")"), ["cpcm", "smd", "iefpcm"].contains(String(l[..<p])) {
                    r.solvationModel = String(l[..<p])
                    r.solvent = String(w[w.index(after: w.firstIndex(of: "(")!)..<w.index(before: w.endIndex)])
                    sawCPCM = true
                } else { r.extraKeywords.append(w) }
            }
        }
        var extra: [String] = []
        for l in o.unreadMasses { r.notCarried.append("the mass in “\(l)”") }
        for b in o.blocks {
            let name = b.name.lowercased()
            if ["pal", "maxcore", "base"].contains(name) { continue }
            var keep: [String] = []
            let body = name == "geom" ? r.takeConstraints(b.body, o.molecule) : b.body
            var irc = SpecIRC(), solvent = CustomSolvent()
            for line in body.components(separatedBy: "\n") {
                let t = words(line.trimmingCharacters(in: .whitespaces))
                guard let k = t.first?.lowercased() else { continue }
                let quotes = CharacterSet(charactersIn: "\"")
                let v = t.count > 1 ? t[1].trimmingCharacters(in: quotes) : ""
                let rest = t.dropFirst().joined(separator: " ").trimmingCharacters(in: quotes)   // names and paths may have spaces
                let number = t.count == 2 ? Double(v) : nil
                switch (name, k) {
                case ("tddft", "iroot"): r.root = Int(v); continue
                case ("tddft", "irootmult"): r.rootTriplet = v.lowercased() == "triplet"; continue
                case ("tddft", "followiroot"): r.followRoot = v.lowercased() == "true"; continue
                case ("irc", "maxiter") where Int(v) != nil: irc.maxPoints = Int(v)!; continue
                case ("irc", "scale_displ_sd") where number != nil: irc.stepSize = number; continue
                case ("irc", "direction") where ["both", "forward", "backward", "down"].contains(v.lowercased()):
                    irc.direction = v.lowercased() == "forward" ? .forward : v.lowercased() == "backward" ? .reverse : v.lowercased() == "down" ? .downhill : .both; continue
                case ("irc", "inithess") where ["read", "calc_anfreq", "calc_numfreq"].contains(v.lowercased()):
                    irc.hessian = v.lowercased() == "read" ? .read : v.lowercased() == "calc_numfreq" ? .numerical : .calculate; continue
                case ("irc", "hess_filename"): irc.hessianFile = rest; continue
                case ("irc", "follow_coordtype") where ["cartesian", "massweighted"].contains(v.lowercased()): irc.massWeighted = v.lowercased() == "massweighted"; continue
                case ("irc", "method") where SpecIRC.algorithms(.orca).contains { $0.lowercased() == v.lowercased() }:
                    irc.algorithm = SpecIRC.algorithms(.orca).first { $0.lowercased() == v.lowercased() }; continue
                case ("cpcm", "solvent"): r.solvent = rest; sawCPCM = true; continue
                case ("cpcm", "epsilon") where number != nil: solvent.epsilon = number; continue
                case ("cpcm", "refrac") where number != nil: solvent.refractiveIndex = number; continue
                case ("cpcm", "soln") where number != nil: solvent.refractiveIndex = number; continue
                case ("cpcm", "soln25") where number != nil && number == solvent.refractiveIndex: continue
                case ("cpcm", "sola") where number != nil: solvent.acidity = number; continue
                case ("cpcm", "solb") where number != nil: solvent.basicity = number; continue
                case ("cpcm", "solg") where number != nil: solvent.surfaceTension = number; continue
                case ("cpcm", "solc") where number != nil: solvent.aromaticity = number; continue
                case ("cpcm", "solh") where number != nil: solvent.halogenicity = number; continue
                case ("tddft", "nroots"): r.roots = Int(v); continue
                case ("tddft", "tda"): r.tammDancoff = v.lowercased() == "true"; continue
                case ("tddft", "triplets"): r.triplets = v.lowercased() == "true"; continue
                case ("geom", "maxiter"): r.maxIterations = Int(v); continue
                case ("geom", "calc_hess"): continue   // written for OptTS by the setup
                case ("scf", "maxiter"): r.scfMaxIter = Int(v); continue
                case ("cpcm", "smd"): if v.lowercased() == "true" { r.solvationModel = "smd" }; continue
                case ("cpcm", "smdsolvent"): r.solvent = rest; continue
                default: keep.append(line)
                }
            }
            if name == "tddft" {
                if r.roots == nil { r.roots = 5 }
                if !b.body.lowercased().contains("tda") { r.tammDancoff = true }   // ORCA's default
            }
            if name == "irc" { r.irc = irc }
            if name == "cpcm", solvent != CustomSolvent() {
                if r.solvent == nil {
                    r.customSolvent = solvent; r.solvent = ""
                    r.solvationModel = r.solvationModel ?? "cpcm"
                } else { keep = b.body.components(separatedBy: "\n").filter { !["smd", "smdsolvent", "solvent"].contains(words($0).first?.lowercased() ?? "") } }   // a named solvent with numbers of its own
            }
            guard !keep.isEmpty else { continue }
            if ["moinp", "basis_name"].contains(name) { extra.append("%\(b.name) \(b.body)") }
            else { extra.append("%\(b.name)\n" + keep.map { "  " + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n") + "\nend") }
        }
        if sawCPCM, r.solvent == nil { r.solvent = "water" }
        if lower.contains("irc"), r.irc == nil { r.irc = SpecIRC() }
        r.extraInput = extra.joined(separator: "\n")
        return r
    }

    // MARK: Q-Chem

    /// Reads a $opt section; false when it says something the setup can't hold (the section then stays as extra input).
    private mutating func takeOpt(_ body: String, _ m: Molecule) -> Bool {
        var part = ""
        for line in body.components(separatedBy: "\n") {
            let t = Self.words(line.components(separatedBy: "!")[0].lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
            guard let k = t.first else { continue }
            if ["fixed", "constraint"].contains(k), part.isEmpty, t.count == 1 { part = k; continue }
            if k == "end" + part, !part.isEmpty { part = ""; continue }
            if part == "fixed", t.count == 2, t[1] == "xyz" {   // "3 XYZ", "1:3 XYZ"
                let ends = k.split(separator: ":").compactMap { Int($0) }
                guard let a = ends.first, let b = ends.last, a >= 1, a <= b, b <= m.atoms.count else { return false }
                for n in a...b { freeze([n - 1], value: nil, in: m, as: "") }
            } else if part == "constraint", let n = ["stre": 2, "bend": 3, "tors": 4][k], t.count == n + 2, let v = Double(t[n + 1]) {
                let atoms = t[1...n].compactMap { Int($0).map { $0 - 1 } }
                guard atoms.count == n else { return false }
                freeze(atoms, value: v, in: m, as: line)
            } else { return false }
        }
        return part.isEmpty && notCarried.isEmpty
    }

    static func qchem(_ q: QChemInputFile) -> CalcInputSetup {
        var r = CalcInputSetup()
        guard let j = q.jobs.first else { return r }
        let mapped: Set<String> = ["METHOD", "EXCHANGE", "BASIS", "JOBTYPE", "DFT_D", "UNRESTRICTED", "SOLVENT_METHOD", "MEM_TOTAL",
                                   "CIS_N_ROOTS", "CIS_TRIPLETS", "CIS_SINGLETS", "CIS_STATE_DERIV", "RPA", "MAX_SCF_CYCLES", "GEOM_OPT_MAX_CYCLES",
                                   "RPATH_MAX_CYCLES", "RPATH_MAX_STEPSIZE", "RPATH_COORDS", "ISOTOPES"]
        func rem(_ k: String) -> String? { j.rem[k] }
        switch rem("DFT_D")?.uppercased() {
        case "D3_BJ"?: r.dispersion = "d3bj"
        case "D3_ZERO"?, "D3"?: r.dispersion = "d3zero"
        case "D4"?: r.dispersion = "d4"
        default: break
        }
        if let u = rem("UNRESTRICTED")?.lowercased() { r.unrestricted = ["true", "1"].contains(u) }
        if !["sp", "opt", "ts", "freq", "frequency", "force", "rpath"].contains(j.jobType) { r.notCarried.append("JOBTYPE \(j.jobType)") }
        r.memoryMB = rem("MEM_TOTAL").flatMap { Int($0) }
        r.scfMaxIter = rem("MAX_SCF_CYCLES").flatMap { Int($0) }
        r.maxIterations = rem("GEOM_OPT_MAX_CYCLES").flatMap { Int($0) }
        // Excited states may sit in a later job (opt, freq, then the TDDFT single point).
        if let es = q.jobs.first(where: { $0.rem["CIS_N_ROOTS"] != nil }) {
            r.roots = es.rem["CIS_N_ROOTS"].flatMap { Int($0) }
            func on(_ k: String) -> Bool { !["false", "0"].contains(es.rem[k]?.lowercased() ?? "true") }   // both are Q-Chem's default
            r.triplets = on("CIS_TRIPLETS") && on("CIS_SINGLETS") && !(r.unrestricted ?? ((j.molecule?.multiplicity ?? 1) != 1))
            r.rootTriplet = on("CIS_TRIPLETS") && !on("CIS_SINGLETS")
            r.root = es.rem["CIS_STATE_DERIV"].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
            r.tammDancoff = !["true", "1"].contains(es.rem["RPA"]?.lowercased() ?? "")
        }
        if let path = q.jobs.first(where: { $0.jobType == "rpath" }) {
            var i = SpecIRC()
            i.maxPoints = path.rem["RPATH_MAX_CYCLES"].flatMap { Int($0) } ?? 20
            i.stepSize = path.rem["RPATH_MAX_STEPSIZE"].flatMap { Double($0) }.map { $0 / 1000 }
            switch path.rem["RPATH_COORDS"] {
            case "0"?: i.massWeighted = true
            case "1"?: i.massWeighted = false
            case nil: break
            default: r.notCarried.append("RPATH_COORDS")
            }
            for k in ["RPATH_DIRECTION", "RPATH_TOL_DISPLACEMENT", "RPATH_PRINT"] where path.rem[k] != nil && j.rem[k] == nil { r.notCarried.append(k) }
            r.irc = i
        }
        let tightKeys = ["GEOM_OPT_TOL_GRADIENT": "15", "GEOM_OPT_TOL_DISPLACEMENT": "60", "GEOM_OPT_TOL_ENERGY": "5"]
        r.tightOptimization = tightKeys.allSatisfy { rem($0.key) == $0.value }
        if let sm = rem("SOLVENT_METHOD")?.lowercased() {
            if sm == "smd" {
                r.solvationModel = "smd"
                r.solvent = j.sections["smx"].flatMap { body in
                    body.components(separatedBy: "\n").map { words($0) }.first { $0.first?.lowercased() == "solvent" && $0.count > 1 }?[1]
                }
            } else {
                let theory = j.sections["pcm"]?.components(separatedBy: "\n").map { words($0) }
                    .first { $0.first?.lowercased() == "theory" && $0.count > 1 }?[1].lowercased()
                r.solvationModel = theory == "cpcm" ? "cpcm" : "pcm"
                for l in (j.sections["solvent"] ?? "").components(separatedBy: "\n").map({ words($0.components(separatedBy: "!")[0]) }) where l.count > 1 {
                    switch l[0].lowercased() {
                    case "solventname": r.solvent = l[1]
                    case "dielectric" where Double(l[1]) != nil: r.customSolvent = r.customSolvent ?? CustomSolvent(); r.customSolvent?.epsilon = Double(l[1])
                    case "opticaldielectric" where (Double(l[1]) ?? 0) > 0:
                        r.customSolvent = r.customSolvent ?? CustomSolvent()
                        r.customSolvent?.refractiveIndex = CustomSolvent.refractiveIndex(epsilonInfinity: Double(l[1])!)
                    default: r.notCarried.append("$solvent \(l.joined(separator: " "))")
                    }
                }
                if r.customSolvent != nil {
                    if r.solvent == nil { r.solvent = "" } else { r.customSolvent = nil; r.notCarried.append("the dielectric constants in $solvent") }
                }
            }
            if r.solvent == nil { r.solvent = "water" }
        }
        for (k, v) in j.rem.sorted(by: { $0.key < $1.key }) {
            if mapped.contains(k) { continue }
            if r.tightOptimization, tightKeys[k] != nil { continue }
            if k == "ECP", ["def2-ecp", "fit-lanl2dz"].contains(v.lowercased()) { continue }   // added for heavy atoms
            if ["MOLDEN_FORMAT", "PRINT_ORBITALS"].contains(k), ["true", "1"].contains(v.lowercased()) { continue }   // always written
            r.extraKeywords.append("\(k) \(v)")
        }
        var skip: Set<String> = ["molecule", "rem", "comment", "smx", "pcm", "solvent", "isotopes"]
        if q.jobs.contains(where: { $0.sections["isotopes"] != nil }), j.molecule?.hasIsotopes != true { r.notCarried.append("$isotopes") }
        if let opt = j.sections["opt"], let m = j.molecule {
            var held = CalcInputSetup()
            if held.takeOpt(opt, m) { r.frozenAtoms = held.frozenAtoms; r.frozenCoordinates = held.frozenCoordinates; skip.insert("opt") }
        }
        r.extraInput = j.sections.filter { !skip.contains($0.key) }.sorted { $0.key < $1.key }
            .map { "$\($0.key)\n\($0.value.trimmingCharacters(in: .newlines))\n$end" }.joined(separator: "\n\n")
        return r
    }
}
