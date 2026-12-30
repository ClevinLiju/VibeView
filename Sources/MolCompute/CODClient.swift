import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MolCore
import MolIO

// Crystallography Open Database (www.crystallography.net/cod): crystal structures of small molecules, minerals and
// materials, dedicated to the public domain (CC0); it asks its users to cite the original authors, whom the candidates name.
// Search: GET /cod/result?…&format=json by id, formula (Hill order, spaces between elements), cell ranges or text.
// The server is slow and drops connections now and then, so: one request at a time, 2 s apart, one retry, and a search only
// when it is asked for (Enter, not while typing).

public enum CODQuery: Equatable, Sendable {
    case id(String)
    /// "C6 H6"
    case formula(String)
    /// a, b, c (Å), α, β, γ (degrees).
    case cell([Double])
    case text(String)

    /// Seven digits, the first not 0; also "COD 1000041", "cod:1000041". The server ignores what follows the digits, so
    /// this decides alone what goes into an address.
    public static func identifier(_ s: String) -> String? {
        var q = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.lowercased().hasPrefix("cod") { q = String(q.dropFirst(3)).trimmingCharacters(in: CharacterSet(charactersIn: ": #")) }
        let digits = Array(q.utf8)
        return digits.count == 7 && digits.allSatisfy({ (48...57).contains($0) }) && digits[0] != 48 ? q : nil
    }

    public init(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let numbers = q.split(whereSeparator: { " \t,;/".contains($0) }).map { Double($0) }
        if let id = Self.identifier(q) { self = .id(id) }
        else if numbers.count == 6, case let v = numbers.compactMap({ $0 }), v.count == 6, v[..<3].allSatisfy({ $0 > 0.5 && $0 < 1000 }), v[3...].allSatisfy({ $0 > 10 && $0 < 170 }) { self = .cell(v) }
        else if let f = Self.hillFormula(q) { self = .formula(f) }
        else { self = .text(q) }
    }

    /// "NaCl", "C6H6", "C6 H6" in Hill order with spaces ("Cl Na"); nil when it isn't a formula of known elements.
    static func hillFormula(_ s: String) -> String? {
        guard s.range(of: #"^([A-Z][a-z]?(\d{1,4}(\.\d{1,3})?)? *)+$"#, options: .regularExpression) != nil else { return nil }
        var count: [String: Double] = [:], symbol = "", number = ""
        func flush() -> Bool {
            guard !symbol.isEmpty else { return true }
            guard symbol == "D" || (Elements.atomicNumber(symbol: symbol) ?? 0) > 0 else { return false }
            count[symbol, default: 0] += number.isEmpty ? 1 : Double(number) ?? 0
            symbol = ""; number = ""
            return true
        }
        for c in s where c != " " {
            if c.isUppercase { guard flush() else { return nil }; symbol = String(c) } else if c.isLowercase { symbol.append(c) } else { number.append(c) }
        }
        guard flush(), count.values.allSatisfy({ $0 > 0 }) else { return nil }
        let first = count["C"] == nil ? [] : ["C", "H"].filter { count[$0] != nil }
        return (first + count.keys.filter { !first.contains($0) }.sorted()).map { k in count[k] == 1 ? k : k + String(format: "%g", count[k]!) }.joined(separator: " ")
    }

    /// Parameters of the search. Cells: lengths within 1 % (at least 0.05 Å), angles within 1°.
    var parameters: [(String, String)] {
        switch self {
        case .id(let i): return [("id", i)]
        case .formula(let f): return [("formula", f)]
        case .text(let t): return [("text", t)]
        case .cell(let v):
            func s(_ x: Double) -> String { String(format: "%.3f", x) }
            return zip(["a", "b", "c", "alp", "bet", "ga"], v).enumerated().flatMap { k, p in
                let d = k < 3 ? max(0.05, 0.01 * p.1) : 1
                return [(p.0 + "min", s(p.1 - d)), (p.0 + "max", s(p.1 + d))]
            }
        }
    }
}

public struct CODClient: Sendable {
    public var configuration: URLSessionConfiguration
    public var base = "https://www.crystallography.net/cod/"
    public var timeout: TimeInterval = 45
    /// Pause between two requests, and before the one retry.
    public var pause: TimeInterval = 2
    /// Largest answer accepted: about 5,000 matches, or a CIF with its structure factors.
    public var maxBytes = 8 << 20
    private static let turn = CODTurn()

    public init(configuration: URLSessionConfiguration = .ephemeral) { self.configuration = configuration }

    func searchURL(_ q: CODQuery) -> URL? {
        URL(string: base + "result?format=json&" + q.parameters.map { "\($0.0)=\(LookupHTTP.queryValue($0.1))" }.joined(separator: "&"))
    }

    private func get(_ url: URL?) async throws -> Data {
        guard let url else { throw ComputeError.parse("bad address") }
        await Self.turn.take()
        defer { Task { [pause] in await Self.turn.release(after: pause) } }
        do { return try await CappedDownload.run(url, configuration: configuration, timeout: timeout, limit: maxBytes) } catch {
            let e = LookupHTTP.mapError(error)
            switch e {
            case .offline, .httpStatus(429), .httpStatus(500...599):   // the connection was reset, or the server is busy
                try await Task.sleep(nanoseconds: UInt64(pause * 1e9))
                do { return try await CappedDownload.run(url, configuration: configuration, timeout: timeout, limit: maxBytes) } catch { throw LookupHTTP.mapError(error) }
            default: throw e
            }
        }
    }

    public func search(_ query: String, rows: Int) async throws -> (candidates: [LookupCandidate], total: Int) {
        let q = CODQuery(query)
        let all: [LookupCandidate]
        do { all = try Self.parse(try await get(searchURL(q)), matched: query) } catch let e as ComputeError where e == CappedDownload.tooLarge {
            throw ComputeError.parse("Too many matches in the Crystallography Open Database: search for something more specific")
        }
        // An id means that entry only.
        let hits: [LookupCandidate]
        if case .id(let id) = q { hits = all.filter { $0.identifier == id } } else { hits = all }
        return (Array(hits.prefix(rows)), hits.count)
    }

    /// The CIF of an entry.
    public func cif(_ id: String) async throws -> String {
        guard let id = CODQuery.identifier(id) else { throw ComputeError.notFound(id) }
        let data: Data
        do { data = try await get(URL(string: base + id + ".cif")) } catch ComputeError.httpStatus(404) { throw ComputeError.notFound("COD \(id)") } catch let e as ComputeError where e == CappedDownload.tooLarge {
            throw ComputeError.parse("COD \(id) is larger than \(maxBytes >> 20) MB")
        }
        let text = String(decoding: data, as: UTF8.self)
        guard CrystalCIFFormat.looksLikeCrystalCIF(text) else { throw ComputeError.parse("COD \(id): the answer is not a crystal structure") }
        return text
    }

    public static func entryPage(_ id: String) -> URL { URL(string: "https://www.crystallography.net/cod/\(CODQuery.identifier(id) ?? "").html")! }

    /// The search's JSON array. Entries without a valid id are left out.
    static func parse(_ data: Data, matched: String) throws -> [LookupCandidate] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [Any] else { throw ComputeError.parse("the Crystallography Open Database sent an unreadable answer") }
        return list.compactMap { x in
            guard let e = x as? [String: Any] else { return nil }
            func s(_ k: String) -> String? {
                let v = (e[k] as? String) ?? (e[k] as? NSNumber)?.stringValue
                guard let t = v?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !t.isEmpty, t != "?" else { return nil }
                return String(t.prefix(300))
            }
            guard let id = s("file").flatMap(CODQuery.identifier) else { return nil }
            let formula = s("formula")?.trimmingCharacters(in: CharacterSet(charactersIn: "- "))
            var c = LookupCandidate(cid: 0, title: s("commonname") ?? s("mineral") ?? s("chemname") ?? formula ?? "COD \(id)", formula: formula,
                                    depictionURL: entryPage(id), matchKind: CODQuery.identifier(matched) == id ? .exact : .ambiguous, matchedQuery: matched, source: .cod, identifier: id)
            c.webURL = entryPage(id)
            func n(_ k: String, _ digits: Int) -> String { s(k).flatMap(Double.init).map { String(format: "%.\(digits)f", $0) } ?? "?" }
            c.details = [
                "\(s("sg").map { "\($0) · " } ?? "")a \(n("a", 3))  b \(n("b", 3))  c \(n("c", 3)) Å · α \(n("alpha", 1))  β \(n("beta", 1))  γ \(n("gamma", 1))°",
                [s("authors"), s("journal"), s("year")].compactMap { $0 }.joined(separator: ", "),
            ].filter { !$0.isEmpty }
            c.sourceNote = "Crystallography Open Database (CC0). Cite the original paper" + (s("doi").map { ": doi \($0)" } ?? "")
            return c
        }
    }
}

/// One request at a time, with a pause after each.
private actor CODTurn {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func take() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release(after pause: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(pause * 1e9))
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}

/// A GET that stops when the answer grows past `limit`, and follows redirects only within the host, over https.
final class CappedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let tooLarge = ComputeError.parse("the answer is too large")

    private let limit: Int, host: String?
    private let lock = NSLock()
    private var data = Data(), status = 0, tooLarge = false
    private var done: CheckedContinuation<Data, Error>?
    private var task: URLSessionDataTask?, cancelled = false

    private init(limit: Int, host: String?) { self.limit = limit; self.host = host }

    static func run(_ url: URL, configuration: URLSessionConfiguration, timeout: TimeInterval, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        guard url.scheme == "https" else { throw URLError(.unsupportedURL) }
        let me = CappedDownload(limit: limit, host: url.host)
        let session = URLSession(configuration: configuration, delegate: me, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("VibeView", forHTTPHeaderField: "User-Agent")
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let t = session.dataTask(with: req)
                me.lock.lock(); me.done = c; me.task = t; let stop = me.cancelled; me.lock.unlock()
                t.resume()
                if stop { t.cancel() }
            }
        } onCancel: {
            me.lock.lock(); me.cancelled = true; let t = me.task; me.lock.unlock()
            t?.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" && request.url?.host == host ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let big = response.expectedContentLength > Int64(limit)
        lock.lock(); status = (response as? HTTPURLResponse)?.statusCode ?? 0; if big { tooLarge = true }; lock.unlock()
        completionHandler(big ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        if data.count + chunk.count > limit { tooLarge = true; data = Data() } else if !tooLarge { data.append(chunk) }
        let stop = tooLarge
        lock.unlock()
        if stop { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let c = done; done = nil; let (big, code, body) = (tooLarge, status, data); lock.unlock()
        if big { c?.resume(throwing: Self.tooLarge) }
        else if let error { c?.resume(throwing: error) }
        else if !(200..<300).contains(code) { c?.resume(throwing: ComputeError.httpStatus(code)) }
        else { c?.resume(returning: body) }
    }
}
