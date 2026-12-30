import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MolCore
import MolIO

public enum LookupMatchKind: String, Sendable, Hashable { case exact, ambiguous, spellingSuggestion, cas, smiles, cid }

public struct LookupCandidate: Sendable, Identifiable, Hashable {
    /// PubChem compound ID (0 for candidates from other sources).
    public var cid: Int
    /// "pubchem:2244", "pdb:1CRN", "chembl:CHEMBL25", "drugbank:DB00945", "cactus:aspirin".
    public var id: String { source.rawValue + ":" + identifier }
    public var title: String
    public var iupacName: String?
    public var formula: String?
    public var molecularWeight: Double?
    public var canonicalSMILES: String?
    public var synonyms: [String]
    public var casNumber: String?
    public var depictionURL: URL
    public var thumbnail: Data?
    public var matchKind: LookupMatchKind
    public var matchedQuery: String
    /// Where the candidate (and its structure) comes from.
    public var source: LookupSource = .pubchem
    /// The source's identifier: CID, PDB ID, ChEMBL ID, DrugBank ID, or the resolved query (CACTUS).
    public var identifier: String = ""
    /// MIME type of `thumbnail` ("image/png", "image/jpeg", "image/svg+xml").
    public var thumbnailMIME: String = "image/png"
    /// Extra lines for the candidate list ("X-ray diffraction, 1.5 Å", "Homo sapiens", "max phase 4").
    public var details: [String] = []
    /// The entry's web page.
    public var webURL: URL? = nil
    /// DrugBank / ChEMBL IDs found in PubChem's synonyms.
    public var drugBankID: String? = nil
    public var chemblID: String? = nil
    /// How the record was obtained, when it isn't the source's own API ("DrugBank ID resolved through PubChem").
    public var sourceNote: String? = nil
    /// Proteins / nucleic acids (opened as a PDB or mmCIF document).
    public var isMacromolecule: Bool = false
    /// ChEMBL: the record's molfile and InChIKey (the structure is fetched from these).
    public var molfile: String? = nil
    public var inchiKey: String? = nil

    public init(cid: Int, title: String, iupacName: String? = nil, formula: String? = nil, molecularWeight: Double? = nil,
                canonicalSMILES: String? = nil, synonyms: [String] = [], casNumber: String? = nil, depictionURL: URL,
                thumbnail: Data? = nil, matchKind: LookupMatchKind, matchedQuery: String,
                source: LookupSource = .pubchem, identifier: String? = nil) {
        self.cid = cid; self.title = title; self.iupacName = iupacName; self.formula = formula
        self.molecularWeight = molecularWeight; self.canonicalSMILES = canonicalSMILES; self.synonyms = synonyms
        self.casNumber = casNumber; self.depictionURL = depictionURL; self.thumbnail = thumbnail
        self.matchKind = matchKind; self.matchedQuery = matchedQuery
        self.source = source; self.identifier = identifier ?? String(cid)
    }
}

public enum CASNumber {
    public static func isValid(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, (2...7).contains(parts[0].count), parts[1].count == 2, parts[2].count == 1,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return false }
        let digits = (String(parts[0]) + String(parts[1])).compactMap { $0.wholeNumberValue }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() { sum += d * (i + 1) }
        return sum % 10 == Int(parts[2])!
    }
}

public enum LookupQueryKind: Equatable, Sendable {
    case cid(Int), cas(String), smiles(String), name(String)

    public static func classify(_ query: String) -> LookupQueryKind {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = q.range(of: #"^cid\s*[:=]?\s*\d+$"#, options: [.regularExpression, .caseInsensitive]),
           let n = Int(q[m].filter { $0.isNumber }) { return .cid(n) }
        if !q.isEmpty, q.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(q) { return .cid(n) }
        if CASNumber.isValid(q) { return .cas(q) }
        // CAS-shaped but with a wrong check digit: a mistyped registry number, not SMILES. Search it as text.
        if q.range(of: #"^\d{2,7}-\d{2}-\d$"#, options: .regularExpression) != nil { return .name(q) }
        if !q.isEmpty, !q.contains(where: { $0.isWhitespace }), q.count > 2,
           q.range(of: #"^(\[[^\]]+\]|Br|Cl|[BCNOPSFIbcnops]|[=#$:/\\.\-+()@%]|\d)+$"#, options: .regularExpression) != nil {
            let special = q.contains { "=#()[]@/\\+%$:.".contains($0) } || q.contains { $0.isNumber }
            let allCaps = q.allSatisfy { $0.isUppercase }
            if special || allCaps { return .smiles(q) }
        }
        return .name(q)
    }
}

public final class PubChemThrottle: @unchecked Sendable {
    public static let shared = PubChemThrottle()
    private let lock = NSLock()
    private var next = Date.distantPast
    public let minInterval: TimeInterval
    public init(minInterval: TimeInterval = 0.2) { self.minInterval = minInterval }
    public func wait() async {
        let (now, slot) = lock.withLock { () -> (Date, Date) in
            let now = Date()
            let slot = max(now, next)
            next = slot.addingTimeInterval(minInterval)
            return (now, slot)
        }
        let d = slot.timeIntervalSince(now)
        if d > 0 { try? await Task.sleep(nanoseconds: UInt64(d * 1_000_000_000)) }
    }
}

public struct LookupProperties: Sendable, Equatable {
    public var cid: Int
    public var title: String?
    public var iupacName: String?
    public var formula: String?
    public var molecularWeight: Double?
    public var smiles: String?
}

public actor NameLookup {
    /// Whether `term` contains `word` (lowercased) as a whole word ("m-xylene" contains "xylene").
    static func containsWord(_ term: String, _ word: String) -> Bool {
        term.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0 == word }
    }

    /// Autocomplete terms with the simplest variants first: fewer words, then shorter (o-/m-/p-xylene before
    /// "2,5-Dichloro-p-xylene"); ties keep PubChem's order.
    static func rankedTerms(_ terms: [String], query: String) -> [String] {
        func words(_ t: String) -> Int { t.split(whereSeparator: { !$0.isLetter }).filter { $0.count > 1 }.count }
        return terms.enumerated().sorted { a, b in
            let (wa, wb) = (words(a.element), words(b.element))
            if wa != wb { return wa < wb }
            if a.element.count != b.element.count { return a.element.count < b.element.count }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Not an isotopically labelled form ("(2H4)", "13C", "-d6"), and short enough to be a compound people mean
    /// (no long complexes or "compd. with" mixtures).
    public static func isPlainRelative(_ t: String) -> Bool {
        let l = t.lowercased()
        if t.count > 40 || l.contains("compd") || l.contains(" with ") { return false }
        if t.range(of: #"\(\d*[23]?H\d*\)|\b1[345]C\b|-1[345]C|\bd\d+\b|-d\d+\b|\bCD\d\b|deuter|tritium"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        return true
    }

    /// A variant worth listing beside an exact hit: an isomer ("beta-D-glucose") or the name followed by a word or
    /// two ("caffeine citrate", "ibuprofen sodium"), not a derivative named around it ("toluene-3,4-dithiol").
    public static func isVariant(_ t: String, of word: String) -> Bool {
        if isIsomerName(t, of: word) { return true }
        let l = t.lowercased()
        guard l.hasPrefix(word + " ") else { return false }
        return l.dropFirst(word.count + 1).split(separator: " ").count <= 2
    }

    /// "o-xylene", "1,2-xylene", "cis-decalin", "L-alanine": `word` with only locants or stereo prefixes in front.
    public static func isIsomerName(_ t: String, of word: String) -> Bool {
        let p = #"^(?:(?:[omp]|ortho|meta|para|cis|trans|alpha|beta|gamma|[dl]|dl|n|sec|tert|iso|neo|\d+(?:,\d+)*|\(?[rsez+\-]\)?)[- ])+"#
        let w = NSRegularExpression.escapedPattern(for: word)
        return t.range(of: p + w + "$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Damerau–Levenshtein distance (adjacent swaps count once), case-insensitive.
    public static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a.lowercased()), y = Array(b.lowercased())
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var d = [[Int]](repeating: [Int](repeating: 0, count: y.count + 1), count: x.count + 1)
        for i in 0...x.count { d[i][0] = i }
        for j in 0...y.count { d[0][j] = j }
        for i in 1...x.count { for j in 1...y.count {
            let cost = x[i - 1] == y[j - 1] ? 0 : 1
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
            if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
        } }
        return d[x.count][y.count]
    }

    /// The names nearest to a mistyped `query` (within about a quarter of its length), nearest first. Single words
    /// inside the terms count too: autocomplete offers "IBUPROFEN LYSINE" but never plain "ibuprofen".
    public static func closestTerms(_ terms: [String], to query: String, limit: Int) -> [String] {
        let tol = max(2, query.count / 4)
        var seen = Set<String>()
        var scored: [(term: String, d: Int)] = []
        let singleWord = !query.contains(" ")
        var pool = terms
        if singleWord {
            for t in terms {
                for w in t.split(whereSeparator: { !$0.isLetter }) where w.count >= 4 {
                    pool.append(w.prefix(1).uppercased() + w.dropFirst().lowercased())
                }
            }
        }
        for t in pool where seen.insert(t.lowercased()).inserted {
            let d = editDistance(t, query)
            if d <= tol { scored.append((t, d)) }
        }
        scored.sort { a, b in a.d != b.d ? a.d < b.d : a.term.count < b.term.count }
        return scored.prefix(limit).map { $0.term }
    }

    /// PubChem titles that are machine-made ("azane;dichloroplatinum", "Ibuprofen, (+-)-", "Binap, (A+-)-") give way
    /// to the synonym that matches what was typed, else to the first short, plain synonym.
    public static func displayTitle(_ title: String, synonyms: [String], query: String) -> String {
        let ugly = title.contains(";") || title.range(of: #", \(.*\)-?$"#, options: .regularExpression) != nil
        guard ugly else { return title }
        let q = query.lowercased()
        if let s = synonyms.first(where: { $0.lowercased() == q }) { return s.prefix(1).uppercased() + s.dropFirst() }
        if let s = synonyms.first(where: { $0.count <= 30 && !$0.contains(";") && !$0.contains(",") && !CASNumber.isValid($0)
                                         && $0.rangeOfCharacter(from: .letters) != nil }) {
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        return title
    }

    public let timeout: TimeInterval
    public let thumbnailSize: Int
    public let useCactusFallback: Bool
    private let session: URLSession
    private let baseURL: URL
    private let throttle: PubChemThrottle
    public private(set) var lastError: ComputeError?
    private var queryCache: [String: [LookupCandidate]] = [:]
    private var cidCache: [Int: LookupCandidate] = [:]

    public init(timeout: TimeInterval = 10, thumbnailSize: Int = 160, useCactusFallback: Bool = true,
                session: URLSession = .shared, baseURL: URL = URL(string: "https://pubchem.ncbi.nlm.nih.gov/rest")!, throttle: PubChemThrottle = .shared) {
        self.timeout = timeout; self.thumbnailSize = thumbnailSize; self.useCactusFallback = useCactusFallback
        self.session = session; self.baseURL = baseURL; self.throttle = throttle
    }

    // MARK: Parsing helpers

    private static func json(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }

    public static func parseCIDs(_ data: Data) -> [Int] {
        guard let o = json(data) as? [String: Any], let l = o["IdentifierList"] as? [String: Any],
              let arr = l["CID"] as? [Any] else { return [] }
        return arr.compactMap { ($0 as? Int) ?? Int("\($0)") }.filter { $0 > 0 }
    }

    public static func parseProperties(_ data: Data) -> [LookupProperties] {
        guard let o = json(data) as? [String: Any], let t = o["PropertyTable"] as? [String: Any],
              let arr = t["Properties"] as? [[String: Any]] else { return [] }
        func str(_ d: [String: Any], _ k: String) -> String? {
            guard let v = d[k] else { return nil }
            let s = (v as? String) ?? "\(v)"
            return s.isEmpty ? nil : s
        }
        return arr.compactMap { d in
            guard let cid = (d["CID"] as? Int) ?? Int("\(d["CID"] ?? "")") else { return nil }
            let smiles = str(d, "ConnectivitySMILES") ?? str(d, "CanonicalSMILES") ?? str(d, "SMILES") ?? str(d, "IsomericSMILES")
            return LookupProperties(cid: cid, title: str(d, "Title"), iupacName: str(d, "IUPACName"), formula: str(d, "MolecularFormula"),
                                    molecularWeight: (d["MolecularWeight"] as? Double) ?? str(d, "MolecularWeight").flatMap { Double($0) },
                                    smiles: smiles)
        }
    }

    public static func parseSynonyms(_ data: Data) -> [Int: [String]] {
        guard let o = json(data) as? [String: Any], let l = o["InformationList"] as? [String: Any],
              let arr = l["Information"] as? [[String: Any]] else { return [:] }
        var out: [Int: [String]] = [:]
        for d in arr {
            guard let cid = (d["CID"] as? Int) ?? Int("\(d["CID"] ?? "")") else { continue }
            out[cid] = (d["Synonym"] as? [Any])?.compactMap { $0 as? String } ?? []
        }
        return out
    }

    public static func parseAutocomplete(_ data: Data) -> [String] {
        guard let o = json(data) as? [String: Any], let d = o["dictionary_terms"] as? [String: Any],
              let arr = d["compound"] as? [Any] else { return [] }
        return arr.compactMap { $0 as? String }
    }

    // MARK: HTTP

    private static var pathAllowed: CharacterSet {
        var a = CharacterSet.urlPathAllowed
        a.remove(charactersIn: "/?#[]@!$&'()*+,;=%")
        return a
    }
    private static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? s }

    private static func mapError(_ e: Error) -> ComputeError {
        if let c = e as? ComputeError { return c }
        if e is CancellationError { return .cancelled }
        if let u = e as? URLError {
            switch u.code {
            case .timedOut: return .timeout
            case .cancelled: return .cancelled
            default: return .offline
            }
        }
        return .offline
    }

    private func send(_ url: URL, form: String? = nil, retry: Bool = true) async throws -> Data {
        try Task.checkCancellation()
        await throttle.wait()
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        if let form {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = form.data(using: .utf8)
        }
        do {
            let (data, resp) = try await session.portableData(for: req)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                if retry, h.statusCode == 503 || h.statusCode == 429 {   // busy, or too many requests
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    return try await send(url, form: form, retry: false)
                }
                throw ComputeError.httpStatus(h.statusCode)
            }
            return data
        } catch { throw Self.mapError(error) }
    }

    private func pug(_ path: String) -> URL { URL(string: baseURL.absoluteString + "/pug/" + path)! }

    private func cids(forName name: String) async throws -> [Int] {
        guard let u = URL(string: baseURL.absoluteString + "/pug/compound/name/\(Self.enc(name))/cids/JSON") else { return [] }
        do { return Self.parseCIDs(try await send(u)) }
        catch ComputeError.httpStatus(let c) where c == 404 || c == 400 { return [] }
    }

    private func cids(forSMILES s: String) async throws -> [Int] {
        var form = CharacterSet.alphanumerics; form.insert(charactersIn: "-._~")
        let body = "smiles=" + (s.addingPercentEncoding(withAllowedCharacters: form) ?? s)
        do { return Self.parseCIDs(try await send(pug("compound/smiles/cids/JSON"), form: body)) }
        catch ComputeError.httpStatus(let c) where c == 404 || c == 400 { return [] }
    }

    /// The first CID of each name, looked up concurrently (the throttle still spaces the requests); in `terms` order.
    private func firstCIDs(_ terms: [String]) async throws -> [(String, Int)] {
        let found: [Int: Int] = try await withThrowingTaskGroup(of: (Int, Int?).self) { g in
            for (k, t) in terms.enumerated() { g.addTask { [self] in (k, try await self.cids(forName: t).first) } }
            var r: [Int: Int] = [:]
            for try await (k, c) in g { if let c { r[k] = c } }
            return r
        }
        var seen = Set<Int>()
        return terms.indices.compactMap { k in found[k].flatMap { seen.insert($0).inserted ? (terms[k], $0) : nil } }
    }

    private func autocompleteTerms(_ q: String, limit: Int) async throws -> [String] {
        guard let u = URL(string: baseURL.absoluteString + "/autocomplete/compound/\(Self.enc(q))/json?limit=\(limit)") else { return [] }
        do { return Self.parseAutocomplete(try await send(u)) }
        catch ComputeError.httpStatus(let c) where c == 404 || c == 400 { return [] }
    }

    // MARK: Public API

    public func autocomplete(_ prefix: String, limit: Int = 8) async -> [String] {
        let q = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        do { return Array(try await autocompleteTerms(q, limit: limit).prefix(limit)) }
        catch ComputeError.httpStatus { return [] }
        catch { lastError = Self.mapError(error); return [] }
    }

    public func suggest(_ query: String, limit: Int = 8) async -> [LookupCandidate] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        lastError = nil
        guard !q.isEmpty else { return [] }
        let key = "\(limit) \(q)"   // as typed: in SMILES, c1ccccc1 and C1CCCCC1 are different molecules
        if let c = queryCache[key] { return c }
        do {
            var complete = true   // false when a busy server left something out
            func terms(_ s: String, limit: Int) async throws -> [String] {
                do { return try await autocompleteTerms(s, limit: limit) } catch ComputeError.httpStatus { complete = false; return [] }
            }
            var entries: [(cid: Int, kind: LookupMatchKind, matched: String)] = []
            func add(_ cid: Int, _ k: LookupMatchKind, _ m: String) {
                if !entries.contains(where: { $0.cid == cid }) { entries.append((cid, k, m)) }
            }
            switch LookupQueryKind.classify(q) {
            case .cid(let n):
                add(n, .cid, q)
            case .smiles(let s):
                // Capitals only ("NBS", "DMF") read as SMILES but are usually names: try the name first.
                if s.allSatisfy({ $0.isUppercase && $0.isLetter }) {
                    for c in try await cids(forName: s).prefix(limit) { add(c, .exact, s) }
                }
                if entries.isEmpty { for c in try await cids(forSMILES: s).prefix(limit) { add(c, .smiles, s) } }
            case .cas(let s):
                for c in try await cids(forName: s).prefix(limit) { add(c, .cas, s) }
            case .name(let n):
                let found = try await cids(forName: n)
                if !found.isEmpty {
                    for (i, c) in found.enumerated() { add(c, i > 0 ? .ambiguous : .exact, n) }
                    if found.count < 3 {
                        // A few close relatives (isomers, salts, hydrates), never labelled isotopologues or
                        // long complexes; looked up together, not one after another.
                        let ql = n.lowercased()
                        let relatives = Self.rankedTerms(try await terms(n, limit: 20), query: n)
                            .filter { $0.lowercased() != ql && Self.isVariant($0, of: ql) && Self.isPlainRelative($0) }
                        for (t, c) in try await firstCIDs(Array(relatives.prefix(3))) where !entries.contains(where: { $0.cid == c }) {
                            add(c, .ambiguous, t)
                        }
                    }
                } else {
                    // Not a PubChem name: either a class name ("xylene" -> o-/m-/p-xylene) or a typo ("cafeine").
                    let ql = n.lowercased()
                    let close = Self.rankedTerms(try await terms(n, limit: 20), query: n)
                    let words = close.filter { Self.containsWord($0, ql) && Self.isPlainRelative($0) }
                    let isomers = words.filter { Self.isIsomerName($0, of: ql) }
                    var picks = Array((isomers.isEmpty ? words : isomers).prefix(isomers.isEmpty ? 3 : 5))
                    var kind = LookupMatchKind.ambiguous
                    if picks.isEmpty {
                        // A typo: names close to what was typed, also from shorter prefixes ("ibuprofn" -> "ibupro…").
                        var pool = close
                        for cut in [1, 2, 3] where n.count - cut >= 4 {
                            pool += try await terms(String(n.dropLast(cut)), limit: 10)
                        }
                        picks = Self.closestTerms(pool, to: n, limit: 3)
                        kind = .spellingSuggestion
                    }
                    for (t, c) in try await firstCIDs(picks) { add(c, kind, t) }
                    if entries.isEmpty, useCactusFallback, let smi = try await cactusSMILES(n) {
                        for c in try await cids(forSMILES: smi).prefix(limit) { add(c, .exact, smi) }
                    }
                }
            }
            let capped = Array(entries.prefix(limit))
            let base = try await candidates(for: capped.map { $0.cid },
                                            queries: Dictionary(capped.map { ($0.cid, $0.matched) }, uniquingKeysWith: { a, _ in a }))
            var result: [LookupCandidate] = []
            for e in capped {
                guard var c = base[e.cid] else { continue }
                // PubChem's extra matches for a name include labelled forms too: keep the list to plain compounds.
                if e.kind == .ambiguous, !result.isEmpty, !Self.isPlainRelative(c.title) { continue }
                c.matchKind = e.kind; c.matchedQuery = e.matched; result.append(c)
            }
            if result.isEmpty { lastError = .notFound(q) }
            // Kept only when complete: a busy server or a cancelled request leaves out formulas, names, pictures or whole compounds.
            if !Task.isCancelled, complete, !result.isEmpty, result.allSatisfy({ cidCache[$0.cid] != nil }) { queryCache[key] = result }
            return result
        } catch {
            lastError = Self.mapError(error)
            return []
        }
    }

    public func structure(for candidate: LookupCandidate) async throws -> Molecule {
        await throttle.wait()
        let client = PubChemClient(timeout: max(timeout, 15), session: session,
                                   baseURL: URL(string: baseURL.absoluteString + "/pug")!)
        var m = try await client.fetch(cid: candidate.cid).molecule
        m.title = candidate.title
        return m
    }

    // MARK: Internals

    private func cactusSMILES(_ name: String) async throws -> String? {
        guard let u = URL(string: "https://cactus.nci.nih.gov/chemical/structure/\(Self.enc(name))/smiles") else { return nil }
        do {
            let d = try await send(u)
            let s = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (s.isEmpty || s.contains("<") || s.contains(" ")) ? nil : s.components(separatedBy: .newlines).first
        } catch ComputeError.httpStatus { return nil }
    }

    private func depiction(_ cid: Int) -> URL {
        URL(string: baseURL.absoluteString + "/pug/compound/cid/\(cid)/PNG?image_size=\(thumbnailSize)x\(thumbnailSize)")!
    }

    private func candidates(for cidList: [Int], queries titleQuery: [Int: String] = [:]) async throws -> [Int: LookupCandidate] {
        var out: [Int: LookupCandidate] = [:]
        let missing = cidList.filter { cidCache[$0] == nil }
        if !missing.isEmpty {
            let list = missing.map(String.init).joined(separator: ",")
            let props = "Title,IUPACName,MolecularFormula,MolecularWeight,CanonicalSMILES,IsomericSMILES,ConnectivitySMILES,SMILES"
            var pmap: [Int: LookupProperties] = [:]
            do {
                let d = try await send(pug("compound/cid/\(list)/property/\(props)/JSON"))
                for p in Self.parseProperties(d) { pmap[p.cid] = p }
            } catch ComputeError.httpStatus { }
            var smap: [Int: [String]] = [:], named = true
            do { smap = Self.parseSynonyms(try await send(pug("compound/cid/\(list)/synonyms/JSON"))) }
            catch ComputeError.httpStatus(let c) { named = c == 404 || c == 400 }   // 404: none of them has other names
            var built: [Int: LookupCandidate] = [:]
            for cid in missing {
                let p = pmap[cid]
                let syn = smap[cid] ?? []
                var c = LookupCandidate(
                    cid: cid, title: Self.displayTitle(p?.title ?? p?.iupacName ?? "CID \(cid)", synonyms: syn, query: titleQuery[cid] ?? ""), iupacName: p?.iupacName, formula: p?.formula,
                    molecularWeight: p?.molecularWeight, canonicalSMILES: p?.smiles, synonyms: Array(syn.prefix(5)),
                    casNumber: syn.first(where: CASNumber.isValid), depictionURL: depiction(cid), thumbnail: nil,
                    matchKind: .exact, matchedQuery: "")
                c.drugBankID = syn.first(where: LookupSourceGuess.isDrugBankID)
                c.chemblID = syn.first(where: LookupSourceGuess.isChEMBLID)
                c.webURL = URL(string: "https://pubchem.ncbi.nlm.nih.gov/compound/\(cid)")
                built[cid] = c
            }
            let thumbs: [Int: Data] = await withTaskGroup(of: (Int, Data?).self) { group in
                for cid in missing {
                    let u = depiction(cid)
                    group.addTask { [self] in (cid, try? await self.send(u)) }
                }
                var r: [Int: Data] = [:]
                for await (c, d) in group { if let d, !d.isEmpty { r[c] = d } }
                return r
            }
            for cid in missing {
                built[cid]?.thumbnail = thumbs[cid]
                out[cid] = built[cid]
                if pmap[cid]?.formula != nil, named, thumbs[cid] != nil { cidCache[cid] = built[cid] }
            }
        }
        for c in cidList where out[c] == nil { out[c] = cidCache[c] }
        return out
    }
}
