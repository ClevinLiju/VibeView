import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MolCore
@testable import MolCompute

/// A made-up Crystallography Open Database. It counts what it is asked and can drop the first connection.
private final class CODStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var asked: [URLRequest] = []
    nonisolated(unsafe) private static var drops = 0
    static func reset(drops n: Int = 0) { lock.lock(); asked = []; drops = n; lock.unlock() }
    static var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return asked }

    static let list = """
    [ {"file":"1000041","a":"5.62","b":"5.62","c":"5.62","alpha":"90","beta":"90","gamma":"90","sg":"F m -3 m","commonname":null,"chemname":"Sodium chloride","mineral":"Halite","formula":"- Cl Na -","authors":"Somebody, A. B.","journal":"A Journal","year":"1920","doi":"10.0000/xyz"},
      {"file":"../../etc","formula":"- C -"}, {"file":10000420,"formula":"- C -"}, {"file":"2000002","formula":"- C6 H6 -","a":"x"}, 7 ]
    """
    static let cif = "data_1000041\n_cell_length_a 5.62\n_cell_length_b 5.62\n_cell_length_c 5.62\n_cell_angle_alpha 90\n_cell_angle_beta 90\n_cell_angle_gamma 90\nloop_\n_atom_site_label\n_atom_site_fract_x\n_atom_site_fract_y\n_atom_site_fract_z\nNa1 0 0 0\nCl1 0.5 0.5 0.5\n"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.lock.lock(); Self.asked.append(request); let drop = Self.drops > 0; if drop { Self.drops -= 1 }; Self.lock.unlock()
        if drop { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
        let (status, body): (Int, String) = url.path.hasSuffix("/1000041.cif") ? (200, Self.cif) : url.path.hasSuffix("/1000099.cif") ? (200, "<html>busy</html>")
            : url.path.hasSuffix("/result") ? (200, url.query?.contains("everything") == true ? String(repeating: " ", count: 5000) : url.query?.contains("nothing") == true ? "[  ]" : Self.list) : (404, "")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension Checks {
    static let computeCOD: [Check] = [
        Check("compute.cod.query") {
            for (s, id) in [("1000041", "1000041"), (" COD 1000041 ", "1000041"), ("cod:7101234", "7101234")] { try expect(CODQuery(s) == .id(id), s) }
            // Not an id, and never part of an address as one.
            for s in ["1000041x", "0000041", "100004", "10000411", "1000041/../x", "１０００041", "codeine", "1000041&x=1"] { try expect(CODQuery.identifier(s) == nil, s) }
            // Hill order: C, H, then by letter; without carbon all by letter.
            for (s, f) in [("NaCl", "Cl Na"), ("C6H6", "C6 H6"), ("SiO2", "O2 Si"), ("CaTiO3", "Ca O3 Ti"), ("CH3OH", "C H4 O"), ("C2 H6 O", "C2 H6 O"), ("Fe0.95O", "Fe0.95 O"), ("HCl", "Cl H")] {
                try expect(CODQuery(s) == .formula(f), "\(s): \(CODQuery(s))")
            }
            for s in ["quartz", "Quartz", "Xx2", "Cubane", "copper sulfate", "H0"] { try expect(CODQuery(s) == .text(s), "\(s): \(CODQuery(s))") }
            try expect(CODQuery("5.64 5.64, 5.64 90 90 90") == .cell([5.64, 5.64, 5.64, 90, 90, 90]) && CODQuery("5.64 5.64 5.64") == .text("5.64 5.64 5.64"))
            let p = Dictionary(uniqueKeysWithValues: CODQuery("10 20 4 90 101.5 90").parameters)
            try expect(p.count == 12 && p["amin"] == "9.900" && p["bmax"] == "20.200" && p["cmin"] == "3.950" && p["betmax"] == "102.500", "\(p)")
            let u = CODClient().searchURL(.text("a&id=1 b/ü?"))
            try expect(u?.absoluteString == "https://www.crystallography.net/cod/result?format=json&text=a%26id%3D1%20b%2F%C3%BC%3F", u?.absoluteString ?? "-")
        },
        Check("compute.cod.searchAndDownload") {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [CODStub.self]
            var client = CODClient(configuration: cfg)
            client.pause = 0.01; client.maxBytes = 4000
            let lookup = StructureLookup(cod: client)
            func ask(_ q: String, _ s: LookupSource = .cod) throws -> StructureLookupResult { try computeRunAsync { await lookup.suggest(q, source: s) } }

            CODStub.reset(drops: 1)   // the first connection is reset: asked once more
            var r = try ask("NaCl")
            try expect(r.candidates.map(\.id) == ["cod:1000041", "cod:2000002"], "entries without a valid number are left out: \(r.candidates.map(\.id))")
            let c = r.candidates[0]
            try expect(c.title == "Halite" && c.formula == "Cl Na" && c.details[0].hasPrefix("F m -3 m · a 5.620") && c.details[1] == "Somebody, A. B., A Journal, 1920" && c.sourceNote?.contains("10.0000/xyz") == true, "\(c)")
            try expect(c.webURL?.absoluteString == "https://www.crystallography.net/cod/1000041.html")
            let sent = CODStub.requests
            try expect(sent.count == 2 && sent.allSatisfy { $0.url?.scheme == "https" && $0.url?.host == "www.crystallography.net" && $0.value(forHTTPHeaderField: "User-Agent") == "VibeView" }, "\(sent)")
            try expect(sent[1].url?.query == "format=json&formula=Cl%20Na", sent[1].url?.query ?? "-")
            CODStub.reset(drops: 2)
            r = try ask("NaCl")
            try expect(r.candidates.isEmpty && r.error == .offline && CODStub.requests.count == 2, "one retry only")
            CODStub.reset()
            try expect(try ask("cod 1000041", .auto).candidates.map(\.id) == ["cod:1000041"])
            try expect(try ask("nothing").error == .notFound("nothing"))
            if case .parse(let why)? = try ask("everything").error { try expect(why.hasPrefix("Too many"), why) } else { throw CheckFailure(description: "an endless answer must be refused") }

            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-cod-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let f = try computeRunAsync { try await lookup.downloadPDB(id: "cod:1000041", directory: dir) }
            try expect(f.url.lastPathComponent == "COD-1000041.cif" && f.format == "cif" && (try? String(contentsOf: f.url, encoding: .utf8)) == CODStub.cif)
            try expect(try computeRunAsync { try await lookup.structure(id: "cod:1000041") }.atoms.count == 2)
            CODStub.reset()
            for bad in ["cod:1000099", "cod:1000098", "cod:..\\..\\x", "cod:1000041/../../x", "cod:"] {
                do { _ = try computeRunAsync { try await lookup.downloadPDB(id: bad, directory: dir) }; throw CheckFailure(description: "\(bad) was downloaded") } catch is ComputeError {}
            }
            try expect(CODStub.requests.count == 2 && (try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["COD-1000041.cif"], "only well-formed numbers are asked for: \(CODStub.requests.map { $0.url?.absoluteString ?? "" })")
        },
    ]
}
