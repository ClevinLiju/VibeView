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
    var roots: Int?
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

    var json: JSON {
        obj([
            "nprocs": nprocs, "memoryMB": memoryMB, "unrestricted": unrestricted, "dispersion": dispersion,
            "solvation": solvationModel.map { obj(["model": $0, "solvent": solvent ?? "water"]) },
            "excitedStates": roots.map { obj(["roots": $0, "triplets": triplets, "tammDancoff": tammDancoff]) },
            "tightOptimization": tightOptimization, "maxIterations": maxIterations, "scfMaxIter": scfMaxIter,
            "aux": aux, "referenceHF": referenceHF, "extraKeywords": extraKeywords, "extraInput": extraInput,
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
            if lname == "opt" || lname == "optimize" {
                if lo.contains("tight") || lo.contains("verytight") { r.tightOptimization = true }
                if let m = lo.first(where: { $0.hasPrefix("maxcycles=") || $0.hasPrefix("maxcycle=") }),
                   let n = Int(m.split(separator: "=").last ?? "") { r.maxIterations = n }
            } else if lname == "td" || lname == "tda" {
                r.tammDancoff = lname == "tda"
                r.roots = lo.first { $0.hasPrefix("nstates=") }.flatMap { Int($0.dropFirst(8)) } ?? 3
                r.triplets = lo.contains("triplets") || lo.contains("50-50")
            }
        }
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
        r.extraInput = j.extraSections.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return r
    }

    // MARK: ORCA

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
        for b in o.blocks {
            let name = b.name.lowercased()
            if ["pal", "maxcore", "base"].contains(name) { continue }
            var keep: [String] = []
            for line in b.body.components(separatedBy: "\n") {
                let t = words(line.trimmingCharacters(in: .whitespaces))
                guard let k = t.first?.lowercased() else { continue }
                let v = t.count > 1 ? t[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) : ""
                switch (name, k) {
                case ("tddft", "nroots"): r.roots = Int(v); continue
                case ("tddft", "tda"): r.tammDancoff = v.lowercased() == "true"; continue
                case ("tddft", "triplets"): r.triplets = v.lowercased() == "true"; continue
                case ("geom", "maxiter"): r.maxIterations = Int(v); continue
                case ("geom", "calc_hess"): continue   // written for OptTS by the setup
                case ("scf", "maxiter"): r.scfMaxIter = Int(v); continue
                case ("cpcm", "smd"): if v.lowercased() == "true" { r.solvationModel = "smd" }; continue
                case ("cpcm", "smdsolvent"): r.solvent = v; continue
                default: keep.append(line)
                }
            }
            if name == "tddft" {
                if r.roots == nil { r.roots = 5 }
                if !b.body.lowercased().contains("tda") { r.tammDancoff = true }   // ORCA's default
            }
            guard !keep.isEmpty else { continue }
            if ["moinp", "basis_name"].contains(name) { extra.append("%\(b.name) \(b.body)") }
            else { extra.append("%\(b.name)\n" + keep.map { "  " + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n") + "\nend") }
        }
        if sawCPCM, r.solvent == nil { r.solvent = "water" }
        r.extraInput = extra.joined(separator: "\n")
        return r
    }

    // MARK: Q-Chem

    static func qchem(_ q: QChemInputFile) -> CalcInputSetup {
        var r = CalcInputSetup()
        guard let j = q.jobs.first else { return r }
        let mapped: Set<String> = ["METHOD", "EXCHANGE", "BASIS", "JOBTYPE", "DFT_D", "UNRESTRICTED", "SOLVENT_METHOD", "MEM_TOTAL",
                                   "CIS_N_ROOTS", "CIS_TRIPLETS", "RPA", "MAX_SCF_CYCLES", "GEOM_OPT_MAX_CYCLES"]
        func rem(_ k: String) -> String? { j.rem[k] }
        switch rem("DFT_D")?.uppercased() {
        case "D3_BJ"?: r.dispersion = "d3bj"
        case "D3_ZERO"?, "D3"?: r.dispersion = "d3zero"
        case "D4"?: r.dispersion = "d4"
        default: break
        }
        if let u = rem("UNRESTRICTED")?.lowercased() { r.unrestricted = ["true", "1"].contains(u) }
        r.memoryMB = rem("MEM_TOTAL").flatMap { Int($0) }
        r.scfMaxIter = rem("MAX_SCF_CYCLES").flatMap { Int($0) }
        r.maxIterations = rem("GEOM_OPT_MAX_CYCLES").flatMap { Int($0) }
        // Excited states may sit in a later job (opt, freq, then the TDDFT single point).
        if let es = q.jobs.first(where: { $0.rem["CIS_N_ROOTS"] != nil }) {
            r.roots = es.rem["CIS_N_ROOTS"].flatMap { Int($0) }
            r.triplets = ["true", "1"].contains(es.rem["CIS_TRIPLETS"]?.lowercased() ?? "")
            r.tammDancoff = !["true", "1"].contains(es.rem["RPA"]?.lowercased() ?? "")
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
                r.solvent = j.sections["solvent"].flatMap { body in
                    body.components(separatedBy: "\n").map { words($0) }.first { $0.first?.lowercased() == "solventname" && $0.count > 1 }?[1]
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
        let skip: Set<String> = ["molecule", "rem", "comment", "smx", "pcm", "solvent"]
        r.extraInput = j.sections.filter { !skip.contains($0.key) }.sorted { $0.key < $1.key }
            .map { "$\($0.key)\n\($0.value.trimmingCharacters(in: .newlines))\n$end" }.joined(separator: "\n\n")
        return r
    }
}
