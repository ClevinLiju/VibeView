import Foundation
import MolCore
import MolIO
import MolBuild
import MolAnalysis
import MolSIMD

// Molecule collections (File ▸ Open Collection…; macOS VibeViewApp/Collections/CollectionWindow.swift) and the
// energy diagram (Window ▸ Energy Diagram; macOS VibeViewApp/Results/EnergyDiagramWindow.swift).
//
// Collections are kept in the engine; the front end pages through them, so a 10 000-entry file never travels whole:
//   collection.open {path}                → {collectionId, fileName, kind, count, columns, truncated, failed, smilesColumn}
//   collection.rows {collectionId, indices: [k…]}  → {rows: [{index, name, smiles, formula, mass, valid, problem,
//                                                     threeD, properties: [[name, value]…]}]}
//   collection.depict {collectionId, indices, bondLength?=20} → {items: [{index, svg?, width, height, message?}]}
//       (2D drawings, computed on demand and cached; the front end asks only for the cards it shows)
//   collection.filter {collectionId, text?, substructure?, sort?: index|name|formula|mass|smiles|prop:<name>, descending?}
//       → {indices: [k…] (matching entries in display order), count, total, substructureStatus, queryValid}
//       Cancellable; the substructure search runs on all cores over cached heavy-atom graphs.
//   collection.entry {collectionId, index, open?=true} → open: {summary, how: file3D|smiles3D} (a new document);
//       otherwise {molecule, how}. SDF records with 3D coordinates keep them; SMILES (and 2D records) go through
//       MolBuild SMILES3D (2D depiction lifted to 3D and relaxed with the UFF cleanup).
//   collection.close {collectionId}
//
// Energy diagram:
//   energy.read {paths: [path…]} → {entries: [{path, fileName, label, energies: {electronic, zpe?, enthalpy?, gibbs?},
//       imaginaryModes, imaginaryFrequencies, isTransitionState, thermoSource: printed|computed|none, temperature?}],
//       problems: [text…]}
//   energy.diagram {levels: [{label, energy (Eh), ts}], unit: kcal|kJ|eV|hartree, kind, reference, decimals, title,
//       showValues, showAxis, highlightTS, width?=760, height?=460, format: svg|pdf, colors?: {accent, foreground,
//       muted, background|null}} → {svg} | {pdfB64}, plus {relative: [values in unit]}

/// One open collection with its caches (2D drawings, substructure graphs).
final class CollectionState: @unchecked Sendable {
    let id: String
    let path: String
    let collection: MoleculeCollection
    let search: [String]
    private let lock = NSLock()
    private var svgs: [Int: (svg: String?, width: Double, height: Double, message: String?)] = [:]
    private var targets: [SubstructureQuery.Target?]?
    private var bondLength = 0.0

    init(id: String, path: String, collection: MoleculeCollection) {
        self.id = id; self.path = path; self.collection = collection
        search = MoleculeCollection.parallelMap(collection.entries.count) { collection.entries[$0].searchText }
    }

    /// Drops drawings made with another bond length.
    func useBondLength(_ b: Double) {
        lock.lock(); defer { lock.unlock() }
        if b != bondLength { bondLength = b; svgs = [:] }
    }

    func cachedSVG(_ k: Int) -> (svg: String?, width: Double, height: Double, message: String?)? {
        lock.lock(); defer { lock.unlock() }; return svgs[k]
    }
    func storeSVG(_ k: Int, _ v: (svg: String?, width: Double, height: Double, message: String?)) {
        lock.lock(); svgs[k] = v; lock.unlock()
    }

    /// Heavy-atom graphs of every entry (computed once, on all cores).
    func substructureTargets() -> [SubstructureQuery.Target?] {
        lock.lock()
        if let t = targets { lock.unlock(); return t }
        lock.unlock()
        let es = collection.entries
        let t = MoleculeCollection.parallelMap(es.count) { k in es[k].molecule.map { SubstructureQuery.Target($0) } }
        lock.lock(); targets = t; lock.unlock()
        return t
    }
}

final class CollectionRegistry: @unchecked Sendable {
    static let shared = CollectionRegistry()
    private let lock = NSLock()
    private var items: [String: CollectionState] = [:]
    private var next = 1

    func newId() -> String { lock.lock(); defer { next += 1; lock.unlock() }; return "C\(next)" }
    func insert(_ c: CollectionState) { lock.lock(); items[c.id] = c; lock.unlock() }
    func get(_ id: String) throws -> CollectionState {
        lock.lock(); defer { lock.unlock() }
        guard let c = items[id] else { throw RPCError.notFound("no collection '\(id)'") }
        return c
    }
    func remove(_ id: String) { lock.lock(); items[id] = nil; lock.unlock() }
}

extension Engine {
    /// Most heavy atoms drawn in a collection thumbnail.
    static let collectionDrawLimit = 250

    // MARK: Collections

    func collectionOpen(_ p: Params) async throws -> JSON {
        let path = try p.string("path")
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw RPCError.io("no such file: \(path)") }
        let id = CollectionRegistry.shared.newId()
        let input = AsyncCapture(Unchecked((url, id)))
        let state: Unchecked<(CollectionState?, String?)> = try await Offload.run(input) { box, _ in
            let (url, id) = box.value.value
            do {
                let c = try MoleculeCollection.read(url: url)
                return Unchecked((CollectionState(id: id, path: url.path, collection: c), nil))
            } catch {
                return Unchecked((nil, (error as? MoleculeCollection.ReadError)?.message ?? RPCError.from(error).message))
            }
        }
        guard let s = state.value.0 else { throw RPCError.parse(state.value.1 ?? "could not read the collection") }
        CollectionRegistry.shared.insert(s)
        let c = s.collection
        Log.info("collection \(id): \(url.lastPathComponent), \(c.entries.count) entries (\(c.kind.rawValue))")
        return obj([
            "collectionId": id, "fileName": url.lastPathComponent, "path": url.path, "kind": c.kind.rawValue,
            "count": c.entries.count, "columns": c.columns, "truncated": c.truncated,
            "failed": c.entries.filter { $0.molecule == nil }.count, "smilesColumn": c.smilesColumn,
        ])
    }

    func collectionClose(_ p: Params) async throws -> JSON {
        CollectionRegistry.shared.remove(try p.string("collectionId"))
        return [:]
    }

    static func collectionRow(_ e: CollectionEntry) -> JSON {
        let threeD = e.molecule.map { Depictor.isThreeDimensionalPublic($0) } ?? false
        return obj([
            "index": e.index, "name": e.name, "smiles": e.smiles, "formula": e.formula,
            "mass": e.molecularWeight.map { ($0 * 1000).rounded() / 1000 }, "valid": e.molecule != nil, "problem": e.problem,
            "threeD": threeD, "atomCount": e.molecule?.atoms.count,
            "properties": JSON.array(e.properties.map { .array([.string($0.name), .string($0.value)]) }),
        ])
    }

    func collectionRows(_ p: Params) async throws -> JSON {
        let s = try CollectionRegistry.shared.get(try p.string("collectionId"))
        let all = s.collection.entries
        var idx = try p.optInts("indices") ?? []
        if idx.isEmpty, let off = p.optInt("offset") {
            let first = min(max(0, off), all.count)
            idx = Array(first..<min(all.count, first + max(0, min(2000, p.optInt("limit") ?? 200))))
        }
        let rows: [JSON] = idx.filter { all.indices.contains($0) }.prefix(5000).map { Engine.collectionRow(all[$0]) }
        return ["rows": .array(rows)]
    }

    func collectionDepict(_ p: Params) async throws -> JSON {
        let s = try CollectionRegistry.shared.get(try p.string("collectionId"))
        let idx = Array((try p.optInts("indices") ?? []).filter { s.collection.entries.indices.contains($0) }.prefix(400))
        let bond = min(40, max(8, p.optDouble("bondLength") ?? 20))
        let input = AsyncCapture(Unchecked((s, idx, bond)))
        return try await Offload.run(input) { box, cancelled -> JSON? in
            let (s, idx, bond) = box.value.value
            s.useBondLength(bond)
            let missing = idx.filter { s.cachedSVG($0) == nil }
            _ = MoleculeCollection.parallelMap(missing.count) { j -> Int in
                if cancelled() { return 0 }
                let k = missing[j]
                s.storeSVG(k, Engine.collectionDrawing(s.collection.entries[k], bondLength: bond))
                return 0
            }
            if cancelled() { return nil }
            let items: [JSON] = idx.map { k in
                let d = s.cachedSVG(k)
                return obj(["index": k, "svg": d?.svg, "width": d?.width, "height": d?.height, "message": d?.message])
            }
            return ["items": .array(items)]
        }
    }

    static func collectionDrawing(_ e: CollectionEntry, bondLength: Double) -> (svg: String?, width: Double, height: Double, message: String?) {
        guard let m = e.molecule else { return (nil, 0, 0, e.problem ?? "No structure") }
        let heavy = m.atoms.filter { $0.atomicNumber > 1 }.count
        if m.atoms.isEmpty { return (nil, 0, 0, "No atoms") }
        if heavy > collectionDrawLimit { return (nil, 0, 0, "\(heavy) heavy atoms: too large to draw") }
        let dep = Depictor.depict(m, formalCharges: e.formalCharges, stereo: e.stereo)
        let drawing = StructureDrawing(dep)
        var o = StructureDrawing.SVGOptions()
        o.bondLength = bondLength
        o.padding = 6
        o.lineWidth = max(1.0, bondLength * 0.055)
        o.background = nil
        return (drawing.svg(o), drawing.size.x * bondLength + 2 * o.padding, drawing.size.y * bondLength + 2 * o.padding, nil)
    }

    func collectionFilter(_ p: Params) async throws -> JSON {
        let s = try CollectionRegistry.shared.get(try p.string("collectionId"))
        let text = (p.optString("text") ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let sub = (p.optString("substructure") ?? "").trimmingCharacters(in: .whitespaces)
        let sort = p.optString("sort") ?? "index"
        let desc = p.bool("descending", default: false)
        let input = AsyncCapture(Unchecked((s, text, sub, sort, desc)))
        return try await Offload.run(input) { box, cancelled -> JSON? in
            let (s, text, sub, sort, desc) = box.value.value
            let es = s.collection.entries
            let words = text.split(separator: " ").map(String.init)
            var keep = es.indices.filter { k in words.allSatisfy { s.search[k].contains($0) } }
            var status = "", valid = true
            if !sub.isEmpty {
                if let q = SubstructureQuery(smiles: sub) {
                    let targets = s.substructureTargets()
                    if cancelled() { return nil }
                    let cand = keep
                    let hits = MoleculeCollection.parallelMap(cand.count) { j -> Bool in
                        if cancelled() { return false }
                        guard let t = targets[cand[j]] else { return false }
                        return q.matches(t)
                    }
                    if cancelled() { return nil }
                    keep = zip(cand, hits).filter(\.1).map(\.0)
                    status = "\(keep.count) of \(cand.count) contain it"
                } else {
                    valid = false; status = "Not a valid SMILES"; keep = []
                }
            }
            if sort != "index" {
                func numeric(_ s: String) -> Double? { Double(s.trimmingCharacters(in: .whitespaces)) }
                let prop = sort.hasPrefix("prop:") ? String(sort.dropFirst(5)) : nil
                func key(_ k: Int) -> String {
                    let e = es[k]
                    switch sort {
                    case "name": return e.name
                    case "formula": return e.formula
                    case "smiles": return e.smiles
                    default: return prop.flatMap { n in e.properties.first { $0.name == n }?.value } ?? ""
                    }
                }
                if sort == "mass" {
                    let w = es.map { $0.molecularWeight ?? .infinity }
                    keep.sort { a, b in
                        let x = w[a], y = w[b]
                        if x.isFinite != y.isFinite { return x.isFinite }        // no structure: last
                        if x != y { return (x < y) != desc }
                        return a < b
                    }
                } else {
                    let keys = Dictionary(uniqueKeysWithValues: keep.map { ($0, key($0)) })
                    keep.sort { a, b in
                        let ka = keys[a]!, kb = keys[b]!
                        if ka.isEmpty != kb.isEmpty { return kb.isEmpty }      // empty values last
                        if let x = numeric(ka), let y = numeric(kb), x != y { return (x < y) != desc }
                        let c = ka.localizedStandardCompare(kb)
                        if c == .orderedSame { return a < b }
                        return (c == .orderedAscending) != desc
                    }
                }
            } else if desc { keep.reverse() }
            return obj(["indices": keep, "count": keep.count, "total": es.count, "substructureStatus": status, "queryValid": valid])
        }
    }

    func collectionEntry(_ p: Params) async throws -> JSON {
        let s = try CollectionRegistry.shared.get(try p.string("collectionId"))
        let k = try p.int("index")
        guard s.collection.entries.indices.contains(k) else { throw RPCError.badRequest("index \(k) is out of range") }
        let input = AsyncCapture(Unchecked(s.collection.entries[k]))
        let built: Unchecked<(Molecule?, String, String?)> = try await Offload.run(input) { box, _ in
            let e = box.value.value
            do {
                if let mol = e.molecule, Depictor.isThreeDimensionalPublic(mol) { return Unchecked((mol, "file3D", nil)) }
                let smi = !e.smiles.isEmpty ? e.smiles : (e.molecule.map { SMILES.write($0) } ?? "")
                guard !smi.isEmpty else { return Unchecked((nil, "", e.problem ?? "No structure")) }
                var m = try SMILES3D.build(smi)
                if let src = e.molecule { m.charge = src.charge != 0 ? src.charge : m.charge }
                return Unchecked((m, "smiles3D", nil))
            } catch {
                return Unchecked((nil, "", "Could not build 3D coordinates: \(error)"))
            }
        }
        guard var mol = built.value.0 else { throw RPCError.badRequest(built.value.2 ?? "No structure") }
        let e = s.collection.entries[k]
        mol.title = e.name
        if !p.bool("open", default: true) {
            return obj(["molecule": JSONShapes.molecule(mol), "how": built.value.1])
        }
        let id = await store.newId()
        let d = EngineDocument(id: id, molecule: mol, title: e.name)
        await store.insert(d)
        return obj(["summary": d.summary(), "how": built.value.1, "name": e.name])
    }

    // MARK: Energy diagram

    func energyRead(_ p: Params) async throws -> JSON {
        guard let paths = p["paths"]?.arrayValue?.compactMap(\.stringValue), !paths.isEmpty else {
            throw RPCError.badRequest("energy.read needs paths")
        }
        let input = AsyncCapture(Unchecked(paths))
        return try await Offload.run(input) { box, cancelled -> JSON? in
            var entries: [JSON] = [], problems: [String] = []
            for path in box.value.value {
                if cancelled() { return nil }
                let url = URL(fileURLWithPath: path)
                do {
                    let r = try Engine.energyEntry(url)
                    if let r { entries.append(r) } else { problems.append("\(url.lastPathComponent): no energy found") }
                } catch {
                    problems.append("\(url.lastPathComponent): \(RPCError.from(error).message)")
                }
            }
            return obj(["entries": JSON.array(entries), "problems": problems])
        }
    }

    /// Energies of one output file (Hartree), or nil when it has none.
    static func energyEntry(_ url: URL) throws -> JSON? {
        let f = try MolecularFileLoader.load(url: url)
        guard let r = f.result else { return nil }
        let t = r.thermochemistry
        guard let el = r.extras?.finalEnergy ?? r.energies.last ?? t?.electronicEnergy else { return nil }
        var e: [String: Double] = ["electronic": el]
        var source = "none"
        var temperature: Double? = nil
        if let t, t.zeroPointEnergy != nil || t.totalEnthalpy != nil || t.totalGibbs != nil {
            source = "printed"; temperature = t.temperature
            if let z = t.zeroPointEnergy { e["zpe"] = (t.electronicEnergy ?? el) + z }
            if let h = t.totalEnthalpy { e["enthalpy"] = h }
            if let g = t.totalGibbs { e["gibbs"] = g }
        } else if !r.normalModes.isEmpty, let geom = f.molecules.last, geom.atoms.count > 1 {
            // Frequencies but no printed thermochemistry: rigid rotor / harmonic oscillator at 298.15 K, 1 atm.
            let th = Thermochemistry.compute(ThermoInput(molecule: geom, frequencies: r.normalModes.map(\.frequency), electronicEnergy: el,
                                                         symmetryNumber: nil, multiplicity: geom.multiplicity),
                                             temperature: 298.15, pressure: 1, frequencyScale: 1, quasiRRHO: nil)
            e["zpe"] = th.sumZPE; e["enthalpy"] = th.sumH; e["gibbs"] = th.sumG
            source = "computed"; temperature = 298.15
        }
        let imag = r.normalModes.map(\.frequency).filter { $0 < 0 }
        return obj([
            "path": url.path, "fileName": url.lastPathComponent, "label": url.deletingPathExtension().lastPathComponent,
            "energies": e, "imaginaryModes": imag.count, "imaginaryFrequencies": imag.map { ($0 * 10).rounded() / 10 },
            "isTransitionState": imag.count == 1, "hasFrequencies": !r.normalModes.isEmpty,
            "thermoSource": source, "temperature": temperature, "formula": f.molecules.last.map { $0.atoms.isEmpty ? "" : $0.formula },
        ])
    }

    static func energyDiagram(_ p: Params) throws -> EnergyDiagram {
        guard let ls = p["levels"]?.arrayValue else { throw RPCError.badRequest("energy.diagram needs levels") }
        let levels: [EnergyLevel] = try ls.map { l in
            guard let e = l["energy"]?.doubleValue, e.isFinite else { throw RPCError.badRequest("each level needs an energy (Hartree)") }
            return EnergyLevel(label: l["label"]?.stringValue ?? "", energy: e, isTransitionState: l["ts"]?.boolValue ?? false)
        }
        var d = EnergyDiagram(levels: levels)
        if let u = p.optString("unit") {
            guard let unit = DiagramUnit.parse(u) else { throw RPCError.badRequest("unit must be kcal, kJ, eV or hartree") }
            d.unit = unit
        }
        if let k = p.optString("kind") {
            guard let kind = EnergyKind(rawValue: k) else { throw RPCError.badRequest("kind must be electronic, zpe, enthalpy or gibbs") }
            d.kind = kind
        }
        d.referenceIndex = min(max(0, p.optInt("reference") ?? 0), max(0, levels.count - 1))
        d.decimals = min(6, max(0, p.optInt("decimals") ?? (d.unit == .hartree ? 4 : 1)))
        d.title = p.optString("title") ?? ""
        d.showValues = p.bool("showValues", default: true)
        d.showAxis = p.bool("showAxis", default: true)
        d.highlightTS = p.bool("highlightTS", default: true)
        return d
    }

    func energyDiagramRender(_ p: Params) async throws -> JSON {
        let d = try Engine.energyDiagram(p)
        let w = min(4000, max(200, p.optDouble("width") ?? 760)), h = min(3000, max(150, p.optDouble("height") ?? 460))
        let c = p["colors"]
        let accent = c?["accent"]?.stringValue ?? "#D0343A", fg = c?["foreground"]?.stringValue ?? "#111111"
        let muted = c?["muted"]?.stringValue ?? "#666666"
        let bg: String? = c?["background"].map { $0.stringValue } ?? "#FFFFFF"
        var out: [String: (any JSONConvertible)?] = ["relative": d.relative, "formatted": d.relative.map { d.formatted($0) },
                                                     "unit": d.unit.title, "width": w, "height": h]
        switch (p.optString("format") ?? "svg").lowercased() {
        case "svg": out["svg"] = d.svg(width: w, height: h, accent: accent, foreground: fg, muted: muted, background: bg)
        case "pdf": out["pdfB64"] = d.pdf(width: w, height: h, accent: accent, foreground: fg, muted: muted, background: bg).base64EncodedString()
        default: throw RPCError.badRequest("format must be svg or pdf")
        }
        return obj(out)
    }
}
