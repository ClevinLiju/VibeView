// Geometry text for a Calculation Setup without a molecule (from the Windows 0.5.1 engine, Methods+Calc.swift).
import Foundation
import MolCore
import MolIO
import MolCompute

/// A geometry typed or pasted into the Calculation Setup, or read from a text / input file, for a calculation that
/// has no document: an XYZ file, bare Cartesian lines ("El x y z", optionally after a "charge multiplicity" line and
/// with a Gaussian freeze flag "El 0 x y z"), a Z-matrix (Gaussian, with variables, or ORCA "* int"), or a whole
/// Gaussian / ORCA / Q-Chem input (any format MolecularFileLoader reads). Errors carry 1-based line numbers of `text`.
struct CalcGeometryText {
    struct Issue: Error { var line: Int?; var message: String }

    var molecule: Molecule
    /// "xyz", "cartesian", "zmatrix", "orcaInput", "orcaInternal", or a MoleculeFileFormat raw value ("gaussianInput", …).
    var format: String
    var formatLabel: String
    var chargeGiven: Bool
    var dummyCount = 0
    var warnings: [String] = []
    /// From an input file: the program, title, method / basis / task (CalcTask raw value) and the route or "!" keywords.
    var title = ""
    var method: String?
    var basis: String?
    var task: String?
    var route: String?
    var keywords: [String] = []
    /// From an input file: the program as a QCProgram raw value ("gaussian", "orca", "qchem"; a string because MolIO
    /// and MolBuild both declare QCProgram), the implicit solvent ("PCM" / "SMD" and the solvent name as written),
    /// and the input text itself (it can be used verbatim as the input).
    var program: String?
    var solvationModel: String?
    var solvent: String?
    var sourceText: String?
    /// The imported file's name (nil when pasted).
    var sourceName: String?

    static func normalized(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        return t
    }

    private static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init)
    }

    private static func finish(_ m0: Molecule) -> Molecule {
        var m = m0
        m.renumberAtomIDs()
        if m.bonds.isEmpty, m.atoms.count > 1 {
            m.perceiveBonds()
            if m.atoms.count < 2000 { m.perceiveBondOrders() }
        }
        return m
    }

    static func parse(_ text0: String, fileName: String? = nil) throws(Issue) -> CalcGeometryText {
        let text = normalized(text0)
        let lines = text.components(separatedBy: "\n")
        guard let firstIndex = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw Issue(line: nil, message: "No geometry: type or paste XYZ, Cartesian lines (El x y z) or a Z-matrix, or import a file.")
        }
        let first = lines[firstIndex].trimmingCharacters(in: .whitespaces)
        // An ORCA "* int" block on its own is a Z-matrix (ZMatrixText); with "!" keywords it is an ORCA input.
        let orcaIntBlock = lines.contains { l in
            let t = tokens(l.lowercased().replacingOccurrences(of: "*", with: "* "))
            return t.count >= 2 && t[0] == "*" && (t[1] == "int" || t[1] == "gzmt")
        }
        let ext = fileName.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        let named = ["txt", "dat", ""].contains(ext) ? nil : fileName
        if !(orcaIntBlock && !first.hasPrefix("!") && !first.hasPrefix("%")),
           let fmt = MoleculeFileFormat.detect(contents: text, fileName: named) {
            return try fromFile(text, fmt)
        }
        if orcaIntBlock { return try zmatrixText(text, lines) }
        // Bare Cartesian lines, or a Z-matrix.
        var body = firstIndex
        var charge: Int?, mult: Int?
        let t0 = tokens(lines[firstIndex])
        if t0.count == 2, let c = Int(t0[0]), let s = Int(t0[1]) {
            guard s >= 1 else { throw Issue(line: firstIndex + 1, message: "multiplicity must be 1 or more (\"\(first)\" is read as charge and multiplicity)") }
            charge = c; mult = s; body += 1
        }
        func isNum(_ s: String) -> Bool { parseFortranDouble(s).map(\.isFinite) ?? false }
        func cartesian(_ t: [String]) -> Bool {
            guard let f = t.first, Int(f) == nil, !isNum(f) else { return false }
            return (t.count == 4 && t[1...3].allSatisfy(isNum)) || (t.count == 5 && (t[1] == "0" || t[1] == "-1") && t[2...4].allSatisfy(isNum))
        }
        let rows = (body..<lines.count).filter { k in
            let s = lines[k].trimmingCharacters(in: .whitespaces)
            return !s.isEmpty && !s.hasPrefix("!") && !s.hasPrefix("//")
        }
        guard !rows.isEmpty else { throw Issue(line: body + 1, message: "no atoms after the charge and multiplicity line") }
        let cart = rows.filter { cartesian(tokens(lines[$0])) }.count
        // A Z-matrix starts with a lone element and has variable lines; mostly-Cartesian text is read as Cartesian so
        // that each bad line is named.
        if tokens(lines[rows[0]]).count == 1 || cart * 2 < rows.count { return try zmatrixText(text, lines) }
        var m = Molecule()
        var dummies = 0
        for k in rows {
            let t = tokens(lines[k])
            guard cartesian(t) else {
                throw Issue(line: k + 1, message: "expected \"Element x y z\", found \"\(lines[k].trimmingCharacters(in: .whitespaces))\"")
            }
            let c = t.count == 5 ? Array(t[2...4]) : Array(t[1...3])
            guard let z = IOElements.atomicNumber(label: t[0]) else { throw Issue(line: k + 1, message: "unknown element '\(t[0])'") }
            if z == 0 { dummies += 1; continue }
            m.atoms.append(Atom(id: m.atoms.count, atomicNumber: z,
                                position: Vec3(parseFortranDouble(c[0])!, parseFortranDouble(c[1])!, parseFortranDouble(c[2])!)))
        }
        guard !m.atoms.isEmpty else { throw Issue(line: rows[0] + 1, message: "only dummy atoms") }
        if let c = charge { m.charge = c }
        if let s = mult { m.multiplicity = s }
        var r = CalcGeometryText(molecule: finish(m), format: "cartesian", formatLabel: "Cartesian coordinates", chargeGiven: charge != nil)
        r.dummyCount = dummies
        if dummies > 0 { r.warnings.append("\(dummies) dummy / ghost atom\(dummies == 1 ? "" : "s") left out") }
        return r
    }

    /// Z-matrix text (ZMatrixText: Gaussian with variables, ORCA "* int" or internal rows). A failure is mapped to a
    /// line of `text` by parsing the Gaussian body here.
    private static func zmatrixText(_ text: String, _ lines: [String]) throws(Issue) -> CalcGeometryText {
        let p: ZMatrixText.Parsed
        do { p = try ZMatrixText.parse(text) } catch let e as MolIOError { throw zmatrixIssue(lines) ?? issue(e) } catch {
            throw zmatrixIssue(lines) ?? Issue(line: nil, message: "\(error)")
        }
        let label = p.source == "orcaInput" ? "Z-matrix (ORCA * int)" : p.source == "orcaInternal" ? "Z-matrix (ORCA internal)" : "Z-matrix"
        var r = CalcGeometryText(molecule: p.molecule, format: p.source == "gaussian" ? "zmatrix" : p.source, formatLabel: label, chargeGiven: p.chargeGiven)
        r.dummyCount = p.dummyCount
        if p.dummyCount > 0 { r.warnings.append("\(p.dummyCount) dummy atom\(p.dummyCount == 1 ? "" : "s") left out") }
        return r
    }

    /// Re-parses a Gaussian Z-matrix body with ZMatrix.parse to find the failing line.
    private static func zmatrixIssue(_ lines: [String]) -> Issue? {
        var skip = 0
        while skip < lines.count, lines[skip].trimmingCharacters(in: .whitespaces).isEmpty { skip += 1 }
        guard skip < lines.count else { return nil }
        let t0 = tokens(lines[skip])
        if t0.count == 2, Int(t0[0]) != nil, Int(t0[1]) != nil { skip += 1 }
        guard skip < lines.count else { return nil }
        let body = Array(lines[skip...])
        // Row lines: non-blank lines up to the first blank line after a row (ZMatrix.parse's rule), "!" comments cut.
        var rowLines: [Int] = []
        for (i, l) in body.enumerated() {
            let s = (l.firstIndex(of: "!").map { String(l[..<$0]) } ?? l).trimmingCharacters(in: .whitespaces)
            if s.isEmpty { if rowLines.isEmpty { continue } else { break } }
            rowLines.append(skip + i + 1)
        }
        func rowLine(_ r: Int) -> Int? { rowLines.indices.contains(r) ? rowLines[r] : nil }
        do {
            _ = try ZMatrix.parse(body.joined(separator: "\n")).molecule()
            return nil
        } catch let e as ZMatrixError {
            switch e {
            case .parse(let l, let m): return Issue(line: skip + l, message: m)
            case .badReference(let r): return Issue(line: rowLine(r), message: "bad atom reference in Z-matrix row \(r + 1)")
            case .geometry(let r, let m): return Issue(line: rowLine(r), message: "cannot place Z-matrix row \(r + 1): \(m)")
            case .unknownElement(let el):
                return Issue(line: rowLines.first { tokens(lines[$0 - 1]).first == el }, message: "unknown element '\(el)'")
            case .unknownVariable(let v):
                let k = rowLines.first { tokens(lines[$0 - 1]).dropFirst().contains { $0 == v || $0 == "-" + v } }
                return Issue(line: k, message: "the variable '\(v)' has no value (define it as \"\(v) <value>\" after a blank line)")
            }
        } catch { return nil }
    }

    private static func issue(_ e: MolIOError) -> Issue {
        switch e {
        case .parse(_, let line, let message): return Issue(line: line, message: message)
        case .unsupported(let s): return Issue(line: nil, message: s)
        case .unreadable(let s): return Issue(line: nil, message: "cannot read \(s)")
        }
    }

    private static func fromFile(_ text: String, _ fmt: MoleculeFileFormat) throws(Issue) -> CalcGeometryText {
        let file: LoadedMolecularFile
        do { file = try MolecularFileLoader.load(text: text, format: fmt) } catch let e as MolIOError { throw issue(e) } catch {
            throw Issue(line: nil, message: "\(error)")
        }
        var m = file.molecule
        let dummies = m.atoms.filter { $0.atomicNumber == 0 }.count
        if dummies > 0 { m.atoms.removeAll { $0.atomicNumber == 0 }; m.bonds = [] }
        guard !m.atoms.isEmpty else { throw Issue(line: nil, message: "the file contains no atoms") }
        let input = [.gaussianInput, .orcaInput, .qchemInput].contains(fmt)
        var r = CalcGeometryText(molecule: finish(m), format: fmt.rawValue, formatLabel: fmt == .xyz ? "XYZ" : fmt.displayName,
                                 chargeGiven: input || fmt.isCalculationOutput)
        r.dummyCount = dummies
        if dummies > 0 { r.warnings.append("\(dummies) dummy / ghost atom\(dummies == 1 ? "" : "s") left out") }
        if file.molecules.count > 1 { r.warnings.append("\(file.molecules.count) geometries in the file: the last one is used") }
        r.title = m.title
        switch fmt {
        case .gaussianInput: r.program = "gaussian"
        case .orcaInput: r.program = "orca"
        case .qchemInput: r.program = "qchem"
        default: break
        }
        if r.program != nil { r.sourceText = text }
        switch fmt {
        case .gaussianInput:
            if let jobs = try? GaussianInputReader.parse(text), let j = jobs.first {
                r.title = j.title
                r.method = j.route.method.isEmpty ? nil : j.route.method
                r.basis = j.route.basis
                r.route = j.route.text
                let types = jobs.flatMap(\.route.jobTypes).map { $0.lowercased() }
                let opt = types.first { $0.hasPrefix("opt") }
                let freq = types.contains { $0.hasPrefix("freq") }
                if types.contains(where: { $0.hasPrefix("irc") }) { r.task = "irc" }
                else if let o = opt, o.contains("ts") { r.task = "transitionState" }
                else if opt != nil { r.task = freq ? "optimizeAndFrequencies" : "optimize" }
                else if freq { r.task = "frequencies" }
                else if types.contains(where: { $0.hasPrefix("force") }) { r.task = "gradient" }
                else { r.task = "energy" }
                if jobs.count > 1 { r.warnings.append("\(jobs.count) Link1 steps: the first route is shown") }
            }
        case .orcaInput:
            if let o = try? OrcaInputFile.parse(text) {
                r.keywords = o.keywords
                r.route = o.keywordLines.joined(separator: " ")
                r.title = o.title
                let k = Set(o.keywords.map { $0.lowercased() })
                let opt = !k.isDisjoint(with: ["opt", "copt", "zopt", "looseopt", "tightopt", "verytightopt"])
                let freq = !k.isDisjoint(with: ["freq", "numfreq", "anfreq"])
                if k.contains("irc") { r.task = "irc" }
                else if k.contains("optts") { r.task = "transitionState" }
                else if opt { r.task = freq ? "optimizeAndFrequencies" : "optimize" }
                else if freq { r.task = "frequencies" }
                else if k.contains("engrad") { r.task = "gradient" }
                else { r.task = "energy" }
            }
        case .qchemInput:
            if let q = try? QChemInputFile.parse(text), let j = q.jobs.first {
                func rem(_ k: String) -> String? { j.rem.first { $0.key.uppercased() == k }?.value }
                r.method = rem("METHOD") ?? rem("EXCHANGE")
                r.basis = rem("BASIS")
                let types = q.jobs.map(\.jobType)
                switch (types.first ?? "sp", types.contains("freq")) {
                case ("opt", true): r.task = "optimizeAndFrequencies"
                case ("opt", false): r.task = "optimize"
                case ("ts", _): r.task = "transitionState"
                case ("freq", _), ("frequency", _): r.task = "frequencies"
                case ("rpath", _): r.task = "irc"
                case ("force", _): r.task = "gradient"
                default: r.task = "energy"
                }
                r.route = j.rem.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "; ")
            }
        default:
            if fmt.isCalculationOutput { r.warnings.append("\(fmt.displayName): the last geometry is used") }
        }
        if r.program != nil, let (model, solvent) = Self.solvation(text, fmt: fmt, route: r.route, keywords: r.keywords) {
            r.solvationModel = model; r.solvent = solvent
        }
        return r
    }

    /// Implicit solvation written in an input file: Gaussian SCRF=(SMD,Solvent=X), ORCA CPCM(X) / %cpcm SMD true,
    /// Q-Chem SOLVENT_METHOD with a $solvent / $smx section. Returns ("PCM" or "SMD", solvent as written).
    static func solvation(_ text: String, fmt: MoleculeFileFormat, route: String?, keywords: [String]) -> (String, String)? {
        func first(_ pattern: String, in s: String) -> String? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
                  let r = Range(m.range(at: 1), in: s) else { return nil }
            return String(s[r])
        }
        func clean(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \t")) }
        switch fmt {
        case .gaussianInput:
            let r = route ?? ""
            guard r.range(of: #"\bSCRF\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
            let opts = first(#"\bSCRF\s*=?\s*\(([^)]*)\)"#, in: r) ?? first(#"\bSCRF\s*=\s*([^\s(]+)"#, in: r) ?? ""
            let parts = opts.split(whereSeparator: { $0 == "," || $0 == " " }).map { String($0) }
            let smd = parts.contains { $0.lowercased() == "smd" }
            let name = parts.first { $0.lowercased().hasPrefix("solvent=") }.map { clean(String($0.dropFirst(8))) }
                ?? first(#"\bsolvent\s*=\s*([^,)\s]+)"#, in: r).map(clean)
            return (smd ? "SMD" : "PCM", name ?? "Water")
        case .orcaInput:
            let smdSolvent = first(#"SMDsolvent\s+"?([^"\n]+?)"?\s*(?:\n|$)"#, in: text).map(clean)
            let smdOn = first(#"\bsmd\s+(true)\b"#, in: text) != nil
            for k in keywords {
                if let n = first(#"^C?PCM\((.+)\)$"#, in: k) { return (smdOn ? "SMD" : "PCM", smdSolvent ?? clean(n)) }
                if let n = first(#"^SMD\((.+)\)$"#, in: k) { return ("SMD", clean(n)) }
                if let n = first(#"^ALPB\((.+)\)$"#, in: k) { return ("PCM", clean(n)) }
            }
            if smdOn { return ("SMD", smdSolvent ?? "Water") }
            return nil
        case .qchemInput:
            guard let method = first(#"\bSOLVENT_METHOD\s*=?\s*(\w+)"#, in: text) else { return nil }
            let low = text.lowercased()
            let section = low.components(separatedBy: "$solvent").dropFirst().first ?? low.components(separatedBy: "$smx").dropFirst().first ?? ""
            let name = first(#"\bsolvent(?:name)?\s+(\S+)"#, in: section)
            let m = method.lowercased()
            guard m != "none", m != "false" else { return nil }
            return (m.hasPrefix("sm") ? "SMD" : "PCM", name.map(clean) ?? "Water")
        default:
            return nil
        }
    }
}
