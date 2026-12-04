import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import MolCore
import MolBuild

// Structure -> name: asks PubChem (PUG REST) which compound a structure is. Only the structure itself is sent
// (a MOL block with 3D coordinates, so PubChem perceives stereo; or a SMILES string as fallback).

public struct PubChemIdentity: Sendable, Equatable {
    public var cid: Int
    public var title: String?
    public var iupacName: String?
    public var formula: String?
    public var molecularWeight: Double?
    public var smiles: String?
    public var connectivitySMILES: String?
    public var inchi: String?
    public var inchiKey: String?
    public var synonyms: [String] = []
    public var casNumber: String?
    /// "sdf" (3D structure, stereo perceived by PubChem) or "smiles" (connectivity only).
    public var matchedBy: String
    public var webURL: String { "https://pubchem.ncbi.nlm.nih.gov/compound/\(cid)" }
}

public enum PubChemIdentify {
    static let properties = "Title,IUPACName,MolecularFormula,MolecularWeight,SMILES,ConnectivitySMILES,InChI,InChIKey"

    /// V2000 MOL block with Kekulé bond orders and per-atom formal charges (M  CHG).
    public static func molfile(_ mol: Molecule, formalCharges: [Int]) -> String {
        var m = mol
        if m.bonds.contains(where: { $0.order == .aromatic }) { _ = m.kekulize() }
        func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
        var out = "\n  VibeView\n\n"
        out += pad(String(m.atoms.count), 3) + pad(String(m.bonds.count), 3) + "  0  0  0  0  0  0  0  0999 V2000\n"
        for a in m.atoms {
            let sym = a.atomicNumber > 0 ? Elements.symbol(a.atomicNumber) : "*"
            out += String(format: "%10.4f%10.4f%10.4f ", a.position.x, a.position.y, a.position.z)
            out += sym.padding(toLength: 3, withPad: " ", startingAt: 0) + " 0  0  0  0  0  0  0  0  0  0  0  0\n"
        }
        for b in m.bonds {
            let t: Int
            switch b.order { case .single: t = 1; case .double: t = 2; case .triple: t = 3; case .aromatic: t = 4 }
            out += pad(String(b.a + 1), 3) + pad(String(b.b + 1), 3) + pad(String(t), 3) + "  0  0  0  0\n"
        }
        let charged = formalCharges.enumerated().filter { $0.element != 0 && $0.offset < m.atoms.count }
        var k = 0
        while k < charged.count {
            let chunk = charged[k..<min(k + 8, charged.count)]
            out += "M  CHG" + pad(String(chunk.count), 3)
            for (i, c) in chunk { out += " " + pad(String(i + 1), 3) + " " + pad(String(c), 3) }
            out += "\n"
            k += 8
        }
        return out + "M  END\n$$$$\n"
    }

    /// Identifies a structure: the MOL block first (stereo from 3D), then the SMILES. nil = not in PubChem.
    public static func identify(molfile: String?, smiles: String, timeout: TimeInterval = 15,
                                session: URLSession = .shared) async throws -> PubChemIdentity? {
        var lastError: Error? = nil
        for (domain, value) in [("sdf", molfile), ("smiles", smiles)] {
            guard let value, !value.isEmpty else { continue }
            do {
                let data = try await post("compound/\(domain)/property/\(properties)/JSON", form: [domain: value], timeout: timeout, session: session)
                guard var id = parse(data, matchedBy: domain) else { return nil }
                if let syn = try? await post("compound/cid/\(id.cid)/synonyms/JSON", form: [:], timeout: timeout, session: session) {
                    id.synonyms = parseSynonyms(syn)
                    id.casNumber = id.synonyms.first(where: isCAS)
                }
                return id
            } catch ComputeError.httpStatus(let c) where c == 404 {
                return nil
            } catch ComputeError.httpStatus(let c) where c == 400 || c >= 500 {
                lastError = ComputeError.httpStatus(c)   // PubChem rejected the MOL block: try the SMILES
                continue
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    /// CAS registry number shape with a valid check digit (e.g. 50-78-2).
    public static func isCAS(_ s: String) -> Bool {
        let parts = s.split(separator: "-")
        guard parts.count == 3, (2...7).contains(parts[0].count), parts[1].count == 2, parts[2].count == 1,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return false }
        let digits = (parts[0] + parts[1]).compactMap { $0.wholeNumberValue }
        let sum = digits.reversed().enumerated().reduce(0) { $0 + ($1.offset + 1) * $1.element }
        return sum % 10 == parts[2].first?.wholeNumberValue
    }

    static func parse(_ data: Data, matchedBy: String) -> PubChemIdentity? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let table = root["PropertyTable"] as? [String: Any],
              let rows = table["Properties"] as? [[String: Any]], let p = rows.first else { return nil }
        let cid = (p["CID"] as? Int) ?? (p["CID"] as? NSNumber)?.intValue ?? 0
        guard cid > 0 else { return nil }
        func str(_ k: String) -> String? { (p[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let mw = str("MolecularWeight").flatMap(Double.init) ?? (p["MolecularWeight"] as? NSNumber)?.doubleValue
        return PubChemIdentity(cid: cid, title: str("Title"), iupacName: str("IUPACName"), formula: str("MolecularFormula"),
                               molecularWeight: mw, smiles: str("SMILES") ?? str("IsomericSMILES"),
                               connectivitySMILES: str("ConnectivitySMILES") ?? str("CanonicalSMILES"),
                               inchi: str("InChI"), inchiKey: str("InChIKey"), matchedBy: matchedBy)
    }

    static func parseSynonyms(_ data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["InformationList"] as? [String: Any],
              let info = (list["Information"] as? [[String: Any]])?.first,
              let syn = info["Synonym"] as? [String] else { return [] }
        return Array(syn.prefix(40))
    }

    static func post(_ path: String, form: [String: String], timeout: TimeInterval, session: URLSession) async throws -> Data {
        let u = URL(string: "https://pubchem.ncbi.nlm.nih.gov/rest/pug/" + path)!
        var req = URLRequest(url: u)
        req.timeoutInterval = timeout
        if !form.isEmpty {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
            req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
                .joined(separator: "&").data(using: .utf8)
        }
        do {
            let (data, resp) = try await session.portableData(for: req)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw ComputeError.httpStatus(h.statusCode) }
            return data
        } catch let e as ComputeError { throw e
        } catch let e as URLError {
            switch e.code {
            case .timedOut: throw ComputeError.timeout
            case .cancelled: throw ComputeError.cancelled
            default: throw ComputeError.offline
            }
        } catch is CancellationError { throw ComputeError.cancelled }
    }
}

// MARK: - Preparing a structure for identification

extension PubChemIdentify {
    /// What identification sends for `mol`: a hydrogen-complete copy (valences filled on structures without any
    /// hydrogen, bond orders from bond lengths when all are single) as canonical SMILES and a MOL block.
    public static func prepare(_ mol: Molecule) -> (smiles: String, molfile: String, formula: String, hydrogensAdded: Int) {
        var work = mol
        let heavy = mol.atoms.filter { $0.atomicNumber > 1 }.count
        if heavy > 0, !mol.atoms.contains(where: { $0.atomicNumber == 1 }) {
            if work.bonds.isEmpty { work.bonds = work.perceivedBonds() }
            if work.bonds.allSatisfy({ $0.order == .single }) { geometryBondOrders(&work) }
            Editing.addHydrogens(&work)
        }
        let prepared = SMILES.identificationCopy(work)
        return (SMILES.canonical(prepared, prepared: true), molfile(prepared, formalCharges: prepared.formalCharges()),
                work.formula, work.atoms.count - mol.atoms.count)
    }

    /// Bond orders from bond lengths alone (structures without hydrogens): C=C, C≡N, C=O… and aromatic 5/6 rings.
    public static func geometryBondOrders(_ m: inout Molecule) {
        let limits: [String: (Double, Double, Double)] = [
            "6-6": (1.365, 1.26, 1.43), "6-7": (1.315, 1.20, 1.39), "6-8": (1.29, 0, 0), "7-7": (1.30, 1.15, 1.38),
            "7-8": (1.27, 0, 0), "6-16": (1.70, 0, 1.76), "8-16": (1.52, 0, 0), "8-15": (1.53, 0, 0),
        ]
        var aromaticCandidate = [Bool](repeating: false, count: m.bonds.count)
        for k in m.bonds.indices {
            let b = m.bonds[k]
            let za = m.atoms[b.a].atomicNumber, zb = m.atoms[b.b].atomicNumber
            m.bonds[k].order = .single
            guard let l = limits["\(min(za, zb))-\(max(za, zb))"] else { continue }
            let d = VecMath.distance(m.atoms[b.a].position, m.atoms[b.b].position)
            if d < l.1 { m.bonds[k].order = .triple } else if d < l.0 { m.bonds[k].order = .double } else if d < l.2 { aromaticCandidate[k] = true }
        }
        var index: [Int64: Int] = [:]
        for (k, b) in m.bonds.enumerated() { index[Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b))] = k }
        for ring in m.smallestSetOfSmallestRings() where (5...6).contains(ring.count) {
            let ks = ring.indices.compactMap { i -> Int? in
                let a = ring[i], b = ring[(i + 1) % ring.count]
                return index[Int64(min(a, b)) << 32 | Int64(max(a, b))]
            }
            guard ks.count == ring.count, ks.allSatisfy({ aromaticCandidate[$0] || m.bonds[$0].order == .aromatic || m.bonds[$0].order == .double }),
                  ks.contains(where: { aromaticCandidate[$0] }) else { continue }
            for k in ks { m.bonds[k].order = .aromatic }
        }
    }
}
