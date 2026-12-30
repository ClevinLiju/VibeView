import Foundation
import MolCore
import MolIO

// Overlay layers: other structures (conformers, optimisation frames, poses from another program) drawn over the
// document's structure, superposed on it with a Kabsch fit and an RMSD (MolCore/Alignment.swift; macOS
// VibeViewApp/Layers). The engine keeps each layer's file coordinates and its aligned coordinates; opacity, tint
// and visibility are display state owned by the front end.
//
//   layer.load {docId, path, align?=true, atoms?, matching?, frame?, maxFrames?=60}
//       → {layers: [layer…] (the new ones), added, ensemble}
//     XYZ / SDF / multi-model PDB files with several structures add one layer per structure; other files (calculation
//     outputs, inputs, …) add their final geometry.
//   layer.add {docId, molecule?, name?, align?=false, frame?}  → {layer}      (no molecule: snapshot of the structure)
//   layer.addFrames {docId, frames: [k…] | "firstLast" | "first" | "last", align?=true} → {layers}
//   layer.list {docId}                                   → {layers}
//   layer.remove {docId, layerId? | all: true}           → {layers (what is left)}
//   layer.align {docId, layerId?, atoms?: heavy|all|protein, matching?: auto|order|graph, chain?, targetChain?, frame?} → {layers (all, or the one)}
//   layer.reset {docId, layerId}                         → {layer}   (back to file coordinates)
//   layer.rmsd {docId, path | molecule, atoms?, matching?, frame?} → {rmsd, heavyRmsd, matched, method, reordered}
//
// A layer: {layerId, name, formula, atomCount, molecule (aligned coordinates when aligned), fit|null, problem|null}
// fit: {atoms, rmsd, heavyRmsd, matched, method: order|connectivity, reordered, summary}; aligned on "protein" (by sequence,
//   Methods+LayerProtein.swift): {atoms, rmsd, matched, method: "sequence", aligned, alignedRmsd, identity, chain, targetChain, summary}, and the layer has
//   chains and targetChains, the protein chains of the layer and of the structure.
// `frame` aligns on that frame of the document instead of its structure (the frame the viewer shows).

struct EngineLayer: Sendable {
    struct Fit: Sendable {
        var atoms: AlignmentAtoms
        var rmsd: Double
        var heavyRMSD: Double
        var matched: Int
        var method: AlignmentResult.Method
        var reordered: Bool
        var protein: ProteinFit? = nil   // Methods+LayerProtein.swift
    }
    let id: String
    var name: String
    /// Coordinates as loaded.
    var source: Molecule
    /// What is drawn: the source, or the source superposed on the structure.
    var molecule: Molecule
    var fit: Fit?
    var problem: String?
    /// The PDB or mmCIF file its residues are read from.
    var path: String? = nil
    /// Protein chains of the layer and of the structure, once aligned by sequence.
    var chains: [String]? = nil, targetChains: [String]? = nil

    /// "0.214 Å over 12 heavy atoms" (macOS EditorModel.fitSummary).
    static func summary(_ f: Fit) -> String {
        if let p = f.protein { return LayerProtein.summary(p) }
        let what = f.atoms == .heavy ? "heavy atoms" : "atoms"
        var s = String(format: "%.3f Å over %d %@", f.rmsd, f.matched, what)
        if f.atoms == .all { s += String(format: " (heavy %.3f Å)", f.heavyRMSD) }
        if f.reordered { s += ", atoms matched by bonds" }
        return s
    }

    var json: JSON {
        let fitJSON: JSON = fit.map { f in
            if let p = f.protein {
                return obj(["atoms": "protein", "rmsd": p.rmsd, "matched": p.matched, "method": "sequence", "aligned": p.aligned, "alignedRmsd": p.alignedRMSD,
                            "identity": p.identity, "chain": p.movingChain, "targetChain": p.targetChain, "summary": LayerProtein.summary(p)])
            }
            return obj(["atoms": f.atoms.rawValue, "rmsd": f.rmsd, "heavyRmsd": f.heavyRMSD, "matched": f.matched,
                 "method": f.method.rawValue, "reordered": f.reordered, "summary": EngineLayer.summary(f)])
        } ?? .null
        return obj(["layerId": id, "name": name, "formula": molecule.atoms.isEmpty ? "" : molecule.formula,
                    "atomCount": molecule.atoms.count, "molecule": JSONShapes.molecule(molecule),
                    "fit": fitJSON, "problem": problem, "chains": chains, "targetChains": targetChains])
    }
}

/// Layers of every document (keyed by document id).
actor LayerStore {
    private var byDoc: [String: [EngineLayer]] = [:]
    private var next = 1

    func newId() -> String { defer { next += 1 }; return "L\(next)" }
    func list(_ doc: String) -> [EngineLayer] { byDoc[doc] ?? [] }
    func append(_ doc: String, _ ls: [EngineLayer]) { byDoc[doc, default: []] += ls }
    func get(_ doc: String, _ id: String) throws -> EngineLayer {
        guard let l = byDoc[doc]?.first(where: { $0.id == id }) else { throw RPCError.notFound("no layer '\(id)'") }
        return l
    }
    func replace(_ doc: String, _ l: EngineLayer) {
        guard let i = byDoc[doc]?.firstIndex(where: { $0.id == l.id }) else { return }
        byDoc[doc]![i] = l
    }
    func remove(_ doc: String, _ id: String?) throws {
        guard let id else { byDoc[doc] = nil; return }
        guard byDoc[doc]?.contains(where: { $0.id == id }) == true else { throw RPCError.notFound("no layer '\(id)'") }
        byDoc[doc]!.removeAll { $0.id == id }
    }
    /// Forget layers of documents that are gone.
    func prune(keeping ids: Set<String>) { byDoc = byDoc.filter { ids.contains($0.key) } }
}

enum LayerOps {
    /// Most structures one file adds as separate layers (conformer ensembles; macOS maxLayerFrames).
    static let maxFrames = 60
    /// Formats whose several structures are an ensemble (one layer each). Others add their final geometry.
    static let ensembleFormats: Set<MoleculeFileFormat> = [.xyz, .sdf, .pdb, .pdbqt, .mol2]

    struct Options {
        var atoms: AlignmentAtoms = .heavy
        var order = true
        var graph = true
        /// By sequence (Methods+LayerProtein.swift), with these chains or the most alike.
        var protein = false
        var chain: String?, targetChain: String?
    }

    static func options(_ p: Params) throws -> Options {
        var o = Options()
        if let a = p.optString("atoms") ?? p.optString("mode") {
            if a.lowercased() == "protein" { o.protein = true; o.chain = p.optString("chain"); o.targetChain = p.optString("targetChain"); return o }
            guard let m = AlignmentAtoms(rawValue: a.lowercased()) else { throw RPCError.badRequest("atoms must be heavy, all or protein (got '\(a)')") }
            o.atoms = m
        }
        switch p.optString("matching")?.lowercased() ?? "auto" {
        case "auto", "best": break
        case "order", "file": o.graph = false
        case "graph", "bonds", "connectivity": o.order = false
        case let s: throw RPCError.badRequest("matching must be auto, order or graph (got '\(s)')")
        }
        return o
    }

    static func align(_ l: inout EngineLayer, onto ref: Molecule, _ o: Options) {
        guard !ref.atoms.isEmpty else { l.fit = nil; l.problem = "the document has no structure to align on"; return }
        do {
            let r = try MoleculeAlignment.align(l.source, onto: ref, atoms: o.atoms, matchByConnectivity: o.graph, matchByOrder: o.order)
            l.molecule = r.transformed(l.source)
            l.fit = .init(atoms: o.atoms, rmsd: r.rmsd, heavyRMSD: r.heavyRMSD, matched: r.matchedAtoms, method: r.method,
                          reordered: r.method == .connectivity && !r.mapping.allSatisfy { $0.key == $0.value })
            l.problem = nil
        } catch {
            l.molecule = l.source
            l.fit = nil
            l.problem = "\(error)"
        }
    }

    /// The structures of a loaded file to add as layers, with names.
    static func structures(_ file: LoadedMolecularFile, base: String, limit: Int) -> [(String, Molecule)] {
        if ensembleFormats.contains(file.format), file.molecules.count > 1 {
            return file.molecules.prefix(limit).enumerated().map { k, m in
                let t = m.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = file.format == .sdf && !t.isEmpty && t.count <= 40 ? "\(t) (\(base) #\(k + 1))" : "\(base) #\(k + 1)"
                return (name, Preparation.prepared(m, perceiveOrders: false))
            }
        }
        let m = Preparation.opensOnFirst.contains(file.format) ? (file.molecules.first ?? file.molecule) : file.molecule
        return [(base, Preparation.prepared(m, perceiveOrders: false))]
    }
}

extension Engine {
    /// The structure layers are aligned on: the document's molecule or one of its frames.
    func layerReference(_ d: EngineDocument, _ p: Params) throws -> Molecule {
        guard let k = p.optInt("frame") else { return d.molecule }
        if d.frames.isEmpty, k == 0 { return d.molecule }
        guard let f = d.frame(k) else { throw RPCError.notFound("no frame \(k) (0..<\(max(d.frames.count, 1)))") }
        return f
    }

    /// The PDB or mmCIF file of a document.
    private func pdbPath(_ d: EngineDocument) -> String? { d.format == .pdb || d.format == .pdbqt ? d.path : nil }

    private func loadLayerFile(_ path: String) throws -> LoadedMolecularFile {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw RPCError.io("no such file: \(url.path)") }
        do { return try MolecularFileLoader.load(url: url) } catch let e as MolIOError {
            // Same fallback as doc.open: the sniffed reader failed, read as the extension's format.
            if case .parse = e, let ext = MoleculeFileFormat.format(forExtension: url.pathExtension),
               let text = try? readText(url),
               let f = try? MolecularFileLoader.load(text: text, format: ext, fileName: url.lastPathComponent) { return f }
            if case .unsupported = e { throw RPCError.parse(e.description) }
            throw RPCError.from(e)
        }
    }

    /// Adds layers unless the document was closed in the meantime (they would stay in memory for good).
    func addLayers(_ docId: String, _ ls: [EngineLayer]) async throws {
        await layers.append(docId, ls)
        do { _ = try await store.get(docId) } catch { try? await layers.remove(docId, nil); throw error }
    }

    func layerLoad(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let d = try await store.get(docId)
        let path = try p.string("path")
        let o = try LayerOps.options(p)
        let file = try loadLayerFile(path)
        try Task.checkCancellation()
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let limit = max(1, min(p.optInt("maxFrames") ?? LayerOps.maxFrames, 500))
        let items = LayerOps.structures(file, base: base, limit: limit).filter { !$0.1.atoms.isEmpty }
        guard !items.isEmpty else { throw RPCError.parse("\((path as NSString).lastPathComponent) has no structure") }
        let ref = try layerReference(d, p)
        let doAlign = p.bool("align", default: true) && !ref.atoms.isEmpty
        var out: [EngineLayer] = []
        for (name, m) in items {
            out.append(EngineLayer(id: await layers.newId(), name: name, source: m, molecule: m, path: file.format == .pdb || file.format == .pdbqt ? path : nil))
        }
        if doAlign { out = try await alignedLayers(out, onto: ref, path: pdbPath(d), o) }
        try await addLayers(docId, out)
        return obj(["layers": JSON.array(out.map(\.json)), "added": out.count,
                    "ensemble": items.count > 1, "truncated": file.molecules.count > limit && items.count == limit])
    }

    func layerAdd(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let d = try await store.get(docId)
        let ref = try layerReference(d, p)
        let m: Molecule
        if let mj = p["molecule"] { m = Preparation.prepared(try JSONShapes.molecule(from: mj), perceiveOrders: false) } else { m = ref }
        guard !m.atoms.isEmpty else { throw RPCError.badRequest("the layer has no atoms") }
        let existing = await layers.list(docId)
        let name = p.optString("name") ?? (p["molecule"] == nil
            ? "Snapshot \(existing.filter { $0.name.hasPrefix("Snapshot") }.count + 1)" : (m.title.isEmpty ? "Layer" : m.title))
        var l = EngineLayer(id: await layers.newId(), name: name, source: m, molecule: m, path: p["molecule"] == nil ? pdbPath(d) : nil)
        if p.bool("align", default: false) { l = try await alignedLayers([l], onto: ref, path: pdbPath(d), try LayerOps.options(p))[0] }
        try await addLayers(docId, [l])
        return ["layer": l.json]
    }

    func layerAddFrames(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let d = try await store.get(docId)
        let n = d.frames.count
        guard n > 1 else { throw RPCError.badRequest("this document has no optimisation or trajectory frames") }
        var which: [Int]
        if let s = p.optString("frames") {
            switch s.lowercased() {
            case "first": which = [0]
            case "last": which = [n - 1]
            case "firstlast", "first-last", "firstandlast": which = [0, n - 1]
            case "all": which = Array(0..<min(n, LayerOps.maxFrames))
            default: throw RPCError.badRequest("frames: first, last, firstLast, all or an index array")
            }
        } else { which = try p.ints("frames") }
        for k in which where !(0..<n).contains(k) { throw RPCError.notFound("no frame \(k) (0..<\(n))") }
        let ref = try layerReference(d, p)
        let o = try LayerOps.options(p)
        let doAlign = p.bool("align", default: true)
        var out: [EngineLayer] = []
        for k in which {
            guard let f = d.frame(k) else { continue }
            out.append(EngineLayer(id: await layers.newId(), name: "Frame \(k + 1)", source: f, molecule: f, path: pdbPath(d)))
        }
        if doAlign { out = try await alignedLayers(out, onto: ref, path: pdbPath(d), o) }
        try await addLayers(docId, out)
        return ["layers": .array(out.map(\.json))]
    }

    func layerList(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        _ = try await store.get(docId)
        return ["layers": .array(await layers.list(docId).map(\.json))]
    }

    func layerRemove(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        if p.bool("all", default: false) { try await layers.remove(docId, nil) } else { try await layers.remove(docId, try p.string("layerId")) }
        return ["layers": .array(await layers.list(docId).map(\.json))]
    }

    func layerAlign(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let d = try await store.get(docId)
        let ref = try layerReference(d, p)
        guard !ref.atoms.isEmpty else { throw RPCError.badRequest("the document has no structure to align on") }
        let o = try LayerOps.options(p)
        var targets = await layers.list(docId)
        if let id = p.optString("layerId") { targets = [try await layers.get(docId, id)] }
        guard !targets.isEmpty else { throw RPCError.badRequest("no layers to align") }
        targets = try await alignedLayers(targets, onto: ref, path: pdbPath(d), o)
        for l in targets { await layers.replace(docId, l) }
        let ok = targets.filter { $0.fit != nil }.count
        return obj(["layers": JSON.array(targets.map(\.json)), "aligned": ok, "failed": targets.count - ok])
    }

    func layerReset(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        var l = try await layers.get(docId, try p.string("layerId"))
        l.molecule = l.source; l.fit = nil; l.problem = nil
        await layers.replace(docId, l)
        return ["layer": l.json]
    }

    func layerRMSD(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let ref = try layerReference(d, p)
        let o = try LayerOps.options(p)
        let m: Molecule
        var file: String?
        if let mj = p["molecule"] { m = Preparation.prepared(try JSONShapes.molecule(from: mj), perceiveOrders: false) } else {
            let path = try p.string("path")
            let loaded = try loadLayerFile(path)
            m = LayerOps.structures(loaded, base: "", limit: 1).first?.1 ?? Molecule()
            if loaded.format == .pdb || loaded.format == .pdbqt { file = path }
        }
        if o.protein {
            let l = try await alignedLayers([EngineLayer(id: "", name: "", source: m, molecule: m, path: file)], onto: ref, path: pdbPath(d), o)[0]
            guard case .object(var out) = l.json["fit"] ?? .null else { throw RPCError.badRequest(l.problem ?? "can't align these structures") }
            out["positions"] = .array(l.molecule.atoms.flatMap { [.number($0.position.x), .number($0.position.y), .number($0.position.z)] })
            return .object(out)
        }
        do {
            let r = try MoleculeAlignment.align(m, onto: ref, atoms: o.atoms, matchByConnectivity: o.graph, matchByOrder: o.order)
            let reordered = r.method == .connectivity && !r.mapping.allSatisfy { $0.key == $0.value }
            let fit = EngineLayer.Fit(atoms: o.atoms, rmsd: r.rmsd, heavyRMSD: r.heavyRMSD, matched: r.matchedAtoms, method: r.method, reordered: reordered)
            var flat: [JSON] = []
            flat.reserveCapacity(m.atoms.count * 3)
            for a in m.atoms { let q = r.apply(a.position); flat += [.number(q.x), .number(q.y), .number(q.z)] }
            return obj(["rmsd": r.rmsd, "heavyRmsd": r.heavyRMSD, "matched": r.matchedAtoms, "method": r.method.rawValue,
                        "reordered": reordered, "atoms": o.atoms.rawValue, "summary": EngineLayer.summary(fit),
                        "positions": JSON.array(flat)])
        } catch let e as AlignmentError {
            throw RPCError.badRequest(e.description)
        }
    }
}
