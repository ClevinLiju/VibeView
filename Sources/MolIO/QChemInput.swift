import Foundation
import MolCore

// Q-Chem input reader, written from the public Q-Chem manual input format
// ($molecule, $rem, $opt, $scan, $solvent, $pcm, $smx sections, "@@@" job separator, "read" geometry).
// Q-Chem is not installed here, so layouts are from the documentation, not from program output.

// MARK: - Reader

public struct QChemInputFile: Sendable {
    public struct Job: Sendable {
        /// Molecule of this job (Angstrom). For `read` jobs this is the previous job's molecule (when known).
        public var molecule: Molecule?
        public var readsGeometry: Bool = false
        /// $rem entries, keys upper-cased, values as written.
        public var rem: [String: String] = [:]
        /// Every other section (lower-cased name -> raw body without the $name/$end lines).
        public var sections: [String: String] = [:]
        public var jobType: String { (rem["JOBTYPE"] ?? "sp").lowercased() }
    }
    public var jobs: [Job] = []

    static func fail(_ line: Int?, _ m: String) -> MolIOError { .parse(format: "Q-Chem input", line: line, message: m) }

    public static func read(url: URL) throws -> QChemInputFile { try parse(try readText(url)) }

    public static func parse(_ text: String) throws -> QChemInputFile {
        var chunks: [[(Int, Substring)]] = [[]]
        for (n, l) in splitLines(text).enumerated() {
            if l.trimmingCharacters(in: .whitespaces) == "@@@" { chunks.append([]) } else { chunks[chunks.count - 1].append((n + 1, l)) }
        }
        var file = QChemInputFile()
        var previous: Molecule? = nil
        for chunk in chunks {
            if chunk.allSatisfy({ $0.1.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            var job = Job()
            var i = 0
            var sawMolecule = false, sawRem = false
            while i < chunk.count {
                let (ln, raw) = chunk[i]
                let t = raw.trimmingCharacters(in: .whitespaces)
                i += 1
                if t.isEmpty || t.hasPrefix("!") || t.hasPrefix("#") { continue }
                guard t.hasPrefix("$") else { throw fail(ln, "text outside any $section: '\(t)'") }
                let name = t.dropFirst().lowercased()
                guard name != "end" else { throw fail(ln, "stray $end") }
                var body: [(Int, Substring)] = []
                var closed = false
                while i < chunk.count {
                    let (bl, br) = chunk[i]; i += 1
                    if br.trimmingCharacters(in: .whitespaces).lowercased() == "$end" { closed = true; break }
                    body.append((bl, br))
                }
                guard closed else { throw fail(ln, "section $\(name) has no $end") }
                switch name {
                case "molecule":
                    sawMolecule = true
                    job.molecule = try parseMolecule(body, readFlag: &job.readsGeometry, previous: previous)
                case "rem":
                    sawRem = true
                    for (rl, r) in body {
                        var s = r.trimmingCharacters(in: .whitespaces)
                        if let c = s.firstIndex(of: "!") { s = String(s[..<c]).trimmingCharacters(in: .whitespaces) }
                        if s.isEmpty { continue }
                        let tk = tokens(s.replacingOccurrences(of: "=", with: " "))
                        guard let key = tk.first else { continue }
                        guard tk.count >= 2 else { throw fail(rl, "$rem keyword '\(key)' has no value") }
                        job.rem[key.uppercased()] = tk.dropFirst().joined(separator: " ")
                    }
                default:
                    job.sections[String(name)] = body.map { String($0.1) }.joined(separator: "\n")
                }
            }
            guard sawMolecule else { throw fail(nil, "job has no $molecule section") }
            guard sawRem else { throw fail(nil, "job has no $rem section") }
            previous = job.molecule ?? previous
            file.jobs.append(job)
        }
        guard !file.jobs.isEmpty else { throw fail(nil, "no jobs found") }
        return file
    }

    private static func parseMolecule(_ body: [(Int, Substring)], readFlag: inout Bool, previous: Molecule?) throws -> Molecule? {
        let lines = body.filter { !$0.1.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = lines.first else { throw fail(nil, "empty $molecule section") }
        let ft = tokens(first.1)
        if ft.count == 1 && ft[0].lowercased() == "read" { readFlag = true; return previous }
        guard ft.count == 2, let q = Int(ft[0]), let m = Int(ft[1]), m >= 1 else {
            throw fail(first.0, "$molecule must start with 'charge multiplicity' or 'read'")
        }
        var mol = Molecule(atoms: [], bonds: [], charge: q, multiplicity: m, title: "")
        for (ln, raw) in lines.dropFirst() {
            let tk = tokens(raw)
            if tk.first == "--" { throw MolIOError.unsupported("Q-Chem fragment molecules") }
            guard tk.count >= 4, let x = parseFortranDouble(tk[1]), let y = parseFortranDouble(tk[2]), let z = parseFortranDouble(tk[3]),
                  let zn = IOElements.atomicNumber(label: String(tk[0])) else {
                throw fail(ln, "unsupported or malformed atom line (Z-matrix input is not supported)")
            }
            mol.atoms.append(Atom(id: mol.atoms.count, atomicNumber: zn, position: Vec3(x, y, z)))
        }
        guard !mol.atoms.isEmpty else { throw fail(first.0, "$molecule has no atoms") }
        return mol
    }
}
