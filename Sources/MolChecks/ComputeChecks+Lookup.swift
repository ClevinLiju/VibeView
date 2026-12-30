import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MolCore
import MolCompute

/// Answers requests from a closure instead of the network.
private final class LookupStub: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answer: (@Sendable (String) -> (Int, String))?
    static func install(_ f: (@Sendable (String) -> (Int, String))?) { lock.lock(); answer = f; lock.unlock() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.lock.lock(); let f = Self.answer; Self.lock.unlock()
        let url = request.url!, (status, body) = f?(url.path) ?? (500, "")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// What the stubbed server knows, and how often it was asked.
private final class LookupState: @unchecked Sendable {
    private let lock = NSLock()
    private var cid = 0, busy = false, names = 404, searches = 0
    /// `names`: the answer to requests for synonyms and similar names.
    func set(cid c: Int, busy b: Bool, names n: Int = 404) { lock.lock(); cid = c; busy = b; names = n; lock.unlock() }
    var searched: Int { lock.lock(); defer { lock.unlock() }; return searches }
    func answer(_ path: String) -> (Int, String) {
        lock.lock(); defer { lock.unlock() }
        if path.hasSuffix("/compound/smiles/cids/JSON") { searches += 1; return (200, #"{"IdentifierList":{"CID":[\#(cid)]}}"#) }
        if path.contains("/compound/name/") { return (200, #"{"IdentifierList":{"CID":[\#(path.contains("citrate") ? 6241 : cid)]}}"#) }
        if path.contains("/autocomplete/") { return (names, #"{"dictionary_terms":{"compound":["caffeine","caffeine citrate"]}}"#) }
        if path.hasSuffix("/synonyms/JSON") {
            return (names, #"{"InformationList":{"Information":[{"CID":241,"Synonym":["benzene","71-43-2"]},{"CID":2519,"Synonym":["caffeine","58-08-2"]}]}}"#)
        }
        if path.contains("/cid/2519") || path.contains("/cid/6241") {
            if path.hasSuffix("/PNG") { return (200, "a picture") }
            return (200, #"{"PropertyTable":{"Properties":[{"CID":2519,"Title":"Caffeine","MolecularFormula":"C8H10N4O2"},{"CID":6241,"Title":"Caffeine citrate","MolecularFormula":"C14H18N4O9"}]}}"#)
        }
        if path.contains("/property/") {
            let (name, formula) = path.contains("/cid/241/") ? ("Benzene", "C6H6") : ("Cyclohexane", "C6H12")
            return busy ? (500, "") : (200, #"{"PropertyTable":{"Properties":[{"CID":\#(cid),"Title":"\#(name)","MolecularFormula":"\#(formula)"}]}}"#)
        }
        return path.hasSuffix("/PNG") ? (200, "a picture") : (404, "")
    }
}

extension Checks {
    static let computeLookup: [Check] = [
        Check("compute.lookup.cache") {
            // Against a made-up server. Capitals matter in SMILES, and what a busy server left out is asked for again.
            let state = LookupState()
            LookupStub.install { state.answer($0) }
            defer { LookupStub.install(nil) }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [LookupStub.self]
            let lookup = NameLookup(session: URLSession(configuration: cfg), baseURL: URL(string: "https://lookup.invalid/rest")!, throttle: PubChemThrottle(minInterval: 0))
            func ask(_ q: String) throws -> LookupCandidate? { try computeRunAsync { await lookup.suggest(q, limit: 4) }.first }
            state.set(cid: 241, busy: true)
            let bare = try ask("c1ccccc1")
            try expect(bare?.cid == 241 && bare?.formula == nil, "a busy server: \(String(describing: bare))")
            state.set(cid: 241, busy: false)
            try expect(try ask("c1ccccc1")?.formula == "C6H6", "asked again")
            // The same for names: without the synonyms there is no CAS number, without similar names no citrate.
            state.set(cid: 2519, busy: false, names: 500)
            func all(_ q: String) throws -> [LookupCandidate] { try computeRunAsync { await lookup.suggest(q, limit: 4) } }
            let half = try all("caffeine")
            try expect(half.map(\.cid) == [2519] && half[0].casNumber == nil, "no names: \(half.map { ($0.cid, $0.casNumber ?? "-") })")
            state.set(cid: 2519, busy: false, names: 200)
            let whole = try all("caffeine")
            try expect(whole.map(\.cid) == [2519, 6241] && whole[0].casNumber == "58-08-2", "names again: \(whole.map { ($0.cid, $0.casNumber ?? "-") })")
            state.set(cid: 8078, busy: false)
            let other = try ask("C1CCCCC1")
            try expect(other?.cid == 8078 && other?.title == "Cyclohexane", "C1CCCCC1 after c1ccccc1: \(other?.title ?? "nothing")")
            let before = state.searched
            try expect(try ask("c1ccccc1")?.title == "Benzene" && ask("C1CCCCC1")?.title == "Cyclohexane" && state.searched == before, "complete answers are kept")
        },
        Check("compute.lookup.classify") {
            func k(_ s: String) -> LookupQueryKind { LookupQueryKind.classify(s) }
            try expect(k("caffeine") == .name("caffeine"))
            try expect(k("benzene") == .name("benzene") && k("water") == .name("water"))
            try expect(k("CO") == .name("CO"), "2-letter is a name")
            try expect(k("58-08-2") == .cas("58-08-2"))
            try expect(k("58-08-3") == .name("58-08-3"), "bad check digit")
            try expect(k("CCO") == .smiles("CCO") && k("c1ccccc1") == .smiles("c1ccccc1") && k("CC(=O)O") == .smiles("CC(=O)O"))
            try expect(k("CID 2519") == .cid(2519) && k("2519") == .cid(2519))
            try expect(k("1,2-dichloroethane") == .name("1,2-dichloroethane"))
        },
        Check("compute.lookup.refine") {
            // Isomers and plain variants; labelled forms, complexes and derivatives are not listed.
            try expect(NameLookup.isIsomerName("o-Xylene", of: "xylene") && NameLookup.isIsomerName("1,2-xylene", of: "xylene"))
            try expect(NameLookup.isIsomerName("beta-D-Glucose", of: "glucose") && NameLookup.isIsomerName("(R)-(-)-Ibuprofen", of: "ibuprofen"))
            try expect(!NameLookup.isIsomerName("Musk Xylene", of: "xylene") && !NameLookup.isIsomerName("4-Iodo-m-xylene", of: "xylene"))
            try expect(!NameLookup.isIsomerName("2,3,4,5,6-Penta-O-acetyl-D-glucose", of: "glucose"))
            try expect(NameLookup.isVariant("Caffeine Citrate", of: "caffeine") && !NameLookup.isVariant("Toluene-3,4-dithiol", of: "toluene"))
            try expect(!NameLookup.isVariant("Udp-Glucose", of: "glucose"))
            try expect(!NameLookup.isPlainRelative("Di((2H3)methyl) sulphoxide") && !NameLookup.isPlainRelative("D-Glucose-1-13C"))
            try expect(!NameLookup.isPlainRelative("Aspirin CD3") && !NameLookup.isPlainRelative("Paracetamol-d4") && NameLookup.isPlainRelative("Caffeine Monohydrate"))
            // Typos: nearest names, including single words inside longer suggestions.
            try expect(NameLookup.editDistance("ibuprofn", "ibuprofen") == 1 && NameLookup.editDistance("cafiene", "caffeine") == 2)
            try expect(NameLookup.closestTerms(["IBUPROFEN LYSINE", "Ibuproxam", "1-Oxo Ibuprofen"], to: "ibuprofn", limit: 1) == ["Ibuprofen"])
            try expect(NameLookup.closestTerms(["Ethylbenzene"], to: "ibuprofn", limit: 3).isEmpty)
            // Machine-made titles give way to the matching or first plain synonym.
            try expect(NameLookup.displayTitle("azane;dichloroplatinum", synonyms: ["cisplatin", "15663-27-1"], query: "cisplatin") == "Cisplatin")
            try expect(NameLookup.displayTitle("Ibuprofen, (+-)-", synonyms: ["ibuprofen", "15687-27-1"], query: "x") == "Ibuprofen")
            try expect(NameLookup.displayTitle("Caffeine", synonyms: ["x"], query: "caffeine") == "Caffeine")
        },
        Check("compute.lookup.cas") {
            for s in ["58-08-2", "50-00-0", "64-17-5", "7732-18-5", "50-78-2"] { try expect(CASNumber.isValid(s), s) }
            for s in ["58-08-3", "5808-2", "abc", "58-8-2", ""] { try expect(!CASNumber.isValid(s), s) }
        },
        Check("compute.lookup.parse") {
            let props = Data("""
            {"PropertyTable":{"Properties":[{"CID":2519,"Title":"Caffeine","IUPACName":"x","MolecularFormula":"C8H10N4O2","MolecularWeight":"194.19","ConnectivitySMILES":"CN1C=NC2=C1C(=O)N(C(=O)N2C)C","SMILES":"CN1C"},{"CID":5,"CanonicalSMILES":"CC","MolecularWeight":30.07}]}}
            """.utf8)
            let p = NameLookup.parseProperties(props)
            try expect(p.count == 2 && p[0].cid == 2519 && p[0].title == "Caffeine" && p[0].formula == "C8H10N4O2")
            try expectClose(p[0].molecularWeight ?? 0, 194.19)
            try expect(p[0].smiles?.hasPrefix("CN1C=NC2") == true && p[1].smiles == "CC")
            try expectClose(p[1].molecularWeight ?? 0, 30.07)
            let syn = NameLookup.parseSynonyms(Data(#"{"InformationList":{"Information":[{"CID":2519,"Synonym":["caffeine","58-08-2"]}]}}"#.utf8))
            try expect(syn[2519] == ["caffeine", "58-08-2"])
            let ac = NameLookup.parseAutocomplete(Data(#"{"status":{"code":0},"total":2,"dictionary_terms":{"compound":["caffeine","caffeic acid"]}}"#.utf8))
            try expect(ac == ["caffeine", "caffeic acid"])
            try expect(NameLookup.parseCIDs(Data(#"{"IdentifierList":{"CID":[2519,0,7]}}"#.utf8)) == [2519, 7])
            try expect(NameLookup.parseCIDs(Data("garbage".utf8)).isEmpty)
        },
        Check("compute.lookup.throttle") {
            let t0 = Date()
            try computeRunAsync(timeout: 20) {
                let th = PubChemThrottle()
                for _ in 0..<6 { await th.wait() }
            }
            let dt = Date().timeIntervalSince(t0)
            print("    6 waits: \(String(format: "%.2f", dt)) s")
            try expect(dt >= 0.97, "too fast: \(dt)")
        },
        Check("compute.lookup.live", whenAnswered {
            let lookup = NameLookup()
            let probe: Bool = try computeRunAsync(timeout: 20) {
                let r = await lookup.suggest("CID 2244", limit: 1)
                if r.isEmpty, let e = await lookup.lastError, e == .offline || e == .timeout { return false }
                return true
            }
            if !probe { print("    SKIP (offline)"); return }
            func timed(_ q: String) throws -> [LookupCandidate] {
                let t0 = Date()
                let (r, error) = try computeRunAsync(timeout: 60) { () -> ([LookupCandidate], ComputeError?) in
                    let lookup = NameLookup()
                    return (await lookup.suggest(q), await lookup.lastError)
                }
                if r.isEmpty, computeNoAnswer(error), let error { throw error }
                print("    \(q): \(String(format: "%.2f", Date().timeIntervalSince(t0))) s -> " +
                      r.map { "\($0.cid) \($0.title) [\($0.matchKind)]" }.joined(separator: "; "))
                return r
            }
            let caf = try timed("caffeine")
            guard let c = caf.first else { throw CheckFailure(description: "no caffeine result") }
            try expect(c.cid == 2519, "cid \(c.cid)")
            try expect(c.formula == "C8H10N4O2", "formula \(c.formula ?? "nil")")
            try expect(c.casNumber == "58-08-2", "cas \(c.casNumber ?? "nil")")
            try expect(c.synonyms.count <= 5 && c.canonicalSMILES != nil)
            let png = [UInt8](c.thumbnail ?? Data()).prefix(4)
            try expect(Array(png) == [0x89, 0x50, 0x4E, 0x47], "thumbnail not PNG")
            let xy = try timed("xylene")
            try expect(xy.count >= 3, "xylene candidates: \(xy.count)")
            try expect(Set([7237, 7929, 7809]).isSubset(of: Set(xy.map(\.cid))), "o/m/p-xylene: \(xy.map(\.cid))")
            try expect(try timed("58-08-2").first?.cid == 2519)
            try expect(try timed("aspirin").first?.cid == 2244)
            try expect(try timed("cafeine").contains { $0.cid == 2519 }, "typo not corrected")
            let mol = try computeRunAsync(timeout: 60) { try await NameLookup().structure(for: c) }
            try expect(mol.atoms.count == 24, "atoms \(mol.atoms.count)")
            let zs = mol.atoms.map { $0.position.z }
            try expect((zs.max() ?? 0) - (zs.min() ?? 0) > 0.1, "planar")
        }),
    ]
}
