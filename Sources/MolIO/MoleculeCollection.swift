import Foundation
import MolCore

// Molecule collections (File ▸ Open Collection…; ported from the macOS app, VibeViewApp/Collections): an SD file,
// a SMILES file ("SMILES [name]" per line) or a CSV/TSV table with a SMILES column, read as a list of entries.
// Unlike `MDLMolFormat.parse`, one broken SDF record does not fail the file: it becomes an entry without a structure.

public struct CollectionEntry: Sendable {
    public var index: Int
    public var name: String
    public var smiles: String
    /// Parsed structure (explicit hydrogens for SMILES; SDF records keep their coordinates). nil: did not parse.
    public var molecule: Molecule?
    /// Formal charges per atom of `molecule` (SMILES entries), for the 2D drawing.
    public var formalCharges: [Int]?
    /// Stereo as written in the SMILES (nil for SDF records: read from their coordinates when 3D).
    public var stereo: StereoSpec?
    /// Other columns / SD data items, in file order.
    public var properties: [(name: String, value: String)]
    /// Why the structure is missing.
    public var problem: String?

    public init(index: Int, name: String, smiles: String, molecule: Molecule?, formalCharges: [Int]? = nil,
                stereo: StereoSpec? = nil, properties: [(name: String, value: String)] = [], problem: String? = nil) {
        self.index = index; self.name = name; self.smiles = smiles; self.molecule = molecule
        self.formalCharges = formalCharges; self.stereo = stereo; self.properties = properties; self.problem = problem
    }

    public var formula: String { molecule.map { $0.atoms.isEmpty ? "" : $0.formula } ?? "" }
    public var molecularWeight: Double? { molecule.flatMap { $0.atoms.isEmpty ? nil : $0.molecularWeight } }
    /// Lower-cased text the search box looks in.
    public var searchText: String { ([name, smiles, formula] + properties.map(\.value)).joined(separator: " ").lowercased() }
}

public struct MoleculeCollection: Sendable {
    public enum Kind: String, Sendable { case sdf, smiles, csv }
    public var kind: Kind
    public var entries: [CollectionEntry]
    /// Property / column names over all entries, in first-seen order.
    public var columns: [String]
    /// The file had more entries than `maxEntries`.
    public var truncated = false
    /// CSV: the column the SMILES came from.
    public var smilesColumn: String?

    public static let maxEntries = 100_000

    public struct ReadError: Error, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    public static func kind(forExtension ext: String) -> Kind {
        switch ext.lowercased() {
        case "sdf", "sd", "mol", "sdfile": .sdf
        case "csv", "tsv", "tab": .csv
        default: .smiles
        }
    }

    public static func read(url: URL, maxEntries: Int = maxEntries) throws -> MoleculeCollection {
        let text = try readText(url)   // Excel writes a byte-order mark, UTF-16 or the Windows code page
        let ext = url.pathExtension.lowercased()
        return try parse(text, kind: kind(forExtension: ext), separator: ext == "tsv" || ext == "tab" ? "\t" : nil,
                         fileName: url.lastPathComponent, maxEntries: maxEntries)
    }

    /// `separator`: CSV field separator (nil: guessed from the header: tab, semicolon or comma).
    /// Parsing of the structures runs on all cores.
    public static func parse(_ text: String, kind: Kind, separator: Character? = nil, fileName: String = "",
                             maxEntries: Int = maxEntries) throws -> MoleculeCollection {
        switch kind {
        case .sdf: return try readSDF(text, maxEntries: maxEntries)
        case .csv: return try readTable(text, separator: separator, maxEntries: maxEntries)
        case .smiles: return try readSMILES(text, fileName: fileName, maxEntries: maxEntries)
        }
    }

    // MARK: SDF

    static func readSDF(_ text: String, maxEntries: Int) throws -> MoleculeCollection {
        // Split on "$$$$" lines; each chunk parses on its own.
        var chunks: [String] = []
        var cur: [Substring] = []
        var truncated = false
        for l in splitLines(text) {   // also lone CR, which would otherwise make the whole file one record
            if l.hasPrefix("$$$$") {
                if chunks.count >= maxEntries { truncated = true; cur = []; break }
                chunks.append(cur.joined(separator: "\n") + "\n"); cur = []
            } else { cur.append(l) }
        }
        if !truncated, cur.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            if chunks.count < maxEntries { chunks.append(cur.joined(separator: "\n") + "\n") } else { truncated = true }
        }
        // Blank separator lines after "$$$$" are common: drop leading blank lines unless the record then fails.
        let entries = parallelMap(chunks.count) { k -> CollectionEntry in
            let chunk = chunks[k]
            var rec: SDFRecord?
            var problem: String?
            do { rec = try MDLMolFormat.parse(chunk).first } catch {
                let trimmed = String(chunk.drop { $0 == "\n" || $0 == " " || $0 == "\t" })
                if let r = try? MDLMolFormat.parse(trimmed).first { rec = r } else { problem = "\(error)" }
            }
            guard let r = rec else {
                let title = chunk.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init)?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                return CollectionEntry(index: k, name: title.isEmpty ? "Molecule \(k + 1)" : title, smiles: "", molecule: nil,
                                       problem: problem ?? "Not a valid MOL record")
            }
            let props = r.properties.map { (name: $0.name, value: $0.value.trimmingCharacters(in: .whitespacesAndNewlines)) }
            let named = props.first { ["name", "_name", "title", "id", "compound", "compound_name", "molecule_name"].contains($0.name.lowercased()) }?.value
            let title = r.molecule.title.trimmingCharacters(in: .whitespaces)
            let name = !title.isEmpty ? title : (named.flatMap { $0.isEmpty ? nil : $0 } ?? "Molecule \(k + 1)")
            let smiles = r.molecule.atoms.isEmpty ? "" : SMILES.write(r.molecule)
            return CollectionEntry(index: k, name: name, smiles: smiles, molecule: r.molecule, properties: props)
        }
        guard !entries.isEmpty else { throw ReadError(message: "No MOL records found") }
        return MoleculeCollection(kind: .sdf, entries: entries, columns: columnNames(entries), truncated: truncated)
    }

    // MARK: SMILES

    static func readSMILES(_ text: String, fileName: String, maxEntries: Int) throws -> MoleculeCollection {
        var lines: [(String, String?)] = []
        var truncated = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if lines.count >= maxEntries { truncated = true; break }
            lines.append((parts[0], parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil))
        }
        var entries = parallelMap(lines.count) { k -> CollectionEntry in
            let (smi, name) = lines[k]
            return smilesEntry(index: k, smiles: smi, name: name ?? "Molecule \(k + 1)", properties: [])
        }
        // A header line ("smiles name") that doesn't parse.
        if let f = entries.first, f.molecule == nil, ["smiles", "smi", "structure"].contains(f.smiles.lowercased()) {
            entries.removeFirst()
            for k in entries.indices { entries[k].index = k; if entries[k].name == "Molecule \(k + 2)" { entries[k].name = "Molecule \(k + 1)" } }
        }
        guard entries.contains(where: { $0.molecule != nil }) else {
            throw ReadError(message: "No SMILES found in \(fileName.isEmpty ? "the file" : fileName)")
        }
        return MoleculeCollection(kind: .smiles, entries: entries, columns: [], truncated: truncated)
    }

    static func smilesEntry(index: Int, smiles: String, name: String, properties: [(name: String, value: String)]) -> CollectionEntry {
        do {
            let p = try SMILES.parse(smiles, addHydrogens: true)
            return CollectionEntry(index: index, name: name, smiles: smiles, molecule: p.molecule, formalCharges: p.formalCharges,
                                   stereo: p.stereo, properties: properties)
        } catch {
            return CollectionEntry(index: index, name: name, smiles: smiles, molecule: nil, properties: properties,
                                   problem: smiles.isEmpty ? "No SMILES" : "Not a valid SMILES")
        }
    }

    // MARK: CSV / TSV

    /// Splits one CSV line (quoted fields with "" escapes). A quote inside a field is part of it (4,4',4"-trimethyl…).
    public static func splitCSV(_ line: Substring, separator: Character) -> [String] { split(line, separator: separator).fields }

    /// `open`: the last field's quote is not closed on this line. `loose`: more text follows a closing quote (`"5" pipe`).
    private static func split(_ line: Substring, separator: Character) -> (fields: [String], open: Bool, loose: Bool) {
        var out: [String] = [], cur = "", quoted = false, closed = false, loose = false
        var it = line.makeIterator()
        var pending: Character? = nil
        while let ch = pending ?? it.next() {
            pending = nil
            if ch == "\"", quoted || cur.allSatisfy(\.isWhitespace) {
                if quoted, let n = it.next() {
                    if n == "\"" { cur.append("\"") } else { quoted = false; closed = true; pending = n }
                } else { quoted.toggle() }
            } else if ch == separator && !quoted {
                out.append(cur); cur = ""; closed = false
            } else {
                if closed, !ch.isWhitespace { loose = true }
                cur.append(ch)
            }
        }
        out.append(cur)
        return (out.map { $0.trimmingCharacters(in: .whitespaces) }, quoted, loose)
    }

    static func readTable(_ text: String, separator: Character?, maxEntries: Int) throws -> MoleculeCollection {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let head = lines.first else { throw ReadError(message: "The file is empty") }
        let sep: Character = separator ?? (head.contains("\t") ? "\t" : (head.filter { $0 == ";" }.count > head.filter { $0 == "," }.count ? ";" : ","))
        let header = splitCSV(head, separator: sep)
        var rows: [[String]] = []
        var next = 1
        while next < lines.count, rows.count <= maxEntries {
            var row = split(lines[next], separator: sep), joined = String(lines[next])
            next += 1
            if row.open {   // a cell with several lines goes on below; a stray quote (5" pipe) does not
                for j in next..<min(lines.count, next + 100) {
                    joined += "\n" + lines[j]
                    guard lines[j].contains("\"") else { continue }
                    let r = split(Substring(joined), separator: sep)
                    if !r.open { if !r.loose { row = r; next = j + 1 }; break }
                }
                if row.open {
                    let rest = row.fields.removeLast()
                    row.fields += rest.split(separator: sep, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                }
            }
            rows.append(row.fields)
        }
        var truncated = false
        if rows.count > maxEntries { rows = Array(rows.prefix(maxEntries)); truncated = true }
        var smilesCol = header.firstIndex { $0.lowercased().contains("smiles") }
        if smilesCol == nil, let first = rows.first {      // no header name: the first column that parses as SMILES
            smilesCol = first.indices.first { k in
                first[k].count > 1 && Double(first[k]) == nil && (try? SMILES.parse(first[k], addHydrogens: false)) != nil
            }
        }
        guard let sc = smilesCol else { throw ReadError(message: "No SMILES column found (name a column “smiles”)") }
        let lower = header.map { $0.lowercased() }
        let nameCol = ["name", "compound_name", "molecule_name", "title", "compound", "molecule", "id", "compound id"].lazy
            .compactMap { lower.firstIndex(of: $0) }.first
        let entries = parallelMap(rows.count) { k -> CollectionEntry in
            let row = rows[k]
            let smi = sc < row.count ? row[sc] : ""
            let props = header.indices.filter { $0 != sc && $0 != nameCol }.map { (name: header[$0], value: $0 < row.count ? row[$0] : "") }
            let nm = nameCol.flatMap { $0 < row.count && !row[$0].isEmpty ? row[$0] : nil } ?? "Molecule \(k + 1)"
            return smilesEntry(index: k, smiles: smi, name: nm, properties: props)
        }
        guard !entries.isEmpty else { throw ReadError(message: "The table has no rows") }
        let cols = header.indices.filter { $0 != sc && $0 != nameCol }.map { header[$0] }
        return MoleculeCollection(kind: .csv, entries: entries, columns: cols, truncated: truncated, smilesColumn: sc < header.count ? header[sc] : nil)
    }

    // MARK: Helpers

    static func columnNames(_ entries: [CollectionEntry]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for e in entries { for p in e.properties where !seen.contains(p.name) { seen.insert(p.name); out.append(p.name) } }
        return out
    }

    /// `body(k)` for k in 0..<n on all cores, results in order.
    public static func parallelMap<T>(_ n: Int, _ body: (Int) -> T) -> [T] {
        guard n > 64 else { return (0..<n).map(body) }
        var out = [T?](repeating: nil, count: n)
        let chunk = max(32, n / (ProcessInfo.processInfo.activeProcessorCount * 4))
        let pieces = (n + chunk - 1) / chunk
        out.withUnsafeMutableBufferPointer { buf in
            let b = UnsafeSendableBuffer(buf)
            withoutActuallyEscaping(body) { body in
                let f = UnsafeSendableClosure(body)
                DispatchQueue.concurrentPerform(iterations: pieces) { p in
                    for k in (p * chunk)..<min(n, (p + 1) * chunk) { b.buffer[k] = f.body(k) }
                }
            }
        }
        return out.map { $0! }
    }
}

struct UnsafeSendableBuffer<T>: @unchecked Sendable { let buffer: UnsafeMutableBufferPointer<T>; init(_ b: UnsafeMutableBufferPointer<T>) { buffer = b } }
struct UnsafeSendableClosure<A, R>: @unchecked Sendable { let body: (A) -> R; init(_ b: @escaping (A) -> R) { body = b } }
