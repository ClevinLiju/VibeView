import Foundation
import MolCore
import MolIO
import MolSIMD

// protein.ligandDiagram {docId, group? | name? | prefer?: [atoms], waters?: false}: the 2D ligand-interaction diagram
// (ligand-diagram.js). `group` indexes analysis.secondaryStructure's `groups`; `name` is what a person types ("JZ4",
// "HEM 142 A", "A:142"); otherwise the small molecule holding one of the `prefer` atoms (the selection), or the largest. → {atomCount, ligand: {group, name, compound, chain, seq,
// iCode, atoms, heavyAtoms, formula, label}, choices: [the same, without formula], status: ok | none | tooLarge, message,
// drawing: {svg, width, height, scale, atoms: [{atom, x, y}]}, nodes: [{group, kind: residue | metal | water | molecule,
// name, chain, seq, iCode, label, x, y, w, h, atom}], contacts: [{kind, node, ligandAtoms, ligandNames, partnerAtoms, partnerNames, distance, angle,
// detail, x, y}], view: {x, y, width, height}, criteria}. Coordinates are px of the drawing's own frame, y down.

enum LigandDiagram {
    static let maxHeavyAtoms = 150, scale = 34.0, padding = 12.0
    /// Crystallisation leftovers and lone ions are offered, but never picked first.
    static let additives: Set<String> = ["SO4", "PO4", "GOL", "EDO", "PEG", "PGE", "PG4", "1PE", "ACT", "FMT", "DMS", "MPD", "TRS", "EPE", "MES", "BME", "IMD", "CIT", "NO3", "IPA", "EOH", "NH4", "ACE", "NH2"]

    struct Request { var molecule: Molecule; var pdbPath: String?; var group: Int?; var prefer: [Int]; var name: String?; var waters: Bool }

    struct Residues { var name: [String]; var chain: [String]; var seq: [Int]; var iCode: [String]; var water: [Bool]; var atomGroup: [Int]; var polymer: Set<Int> }

    static func residues(_ m: Molecule, pdbPath: String?, cancelled: () -> Bool) -> (Residues, JSON)? {
        guard let s = ProteinSequence.build(m, pdbPath: pdbPath, cancelled: cancelled),
              let a = SecondaryStructure.analyze(m, pdbPath: pdbPath, model: 0, mode: "auto", cancelled: cancelled) else { return nil }
        let g = a["groups"]
        func strings(_ j: JSON?) -> [String] { j?.arrayValue?.map { $0.stringValue ?? "" } ?? [] }
        func ints(_ j: JSON?) -> [Int] { j?.arrayValue?.map { $0.intValue ?? 0 } ?? [] }
        var polymer = Set<Int>()
        for c in s["chains"]?.arrayValue ?? [] { polymer.formUnion(ints(c["group"]).filter { $0 >= 0 }) }
        var ag = ints(g?["atomGroup"])
        if ag.count != m.atoms.count { ag = [Int](repeating: -1, count: m.atoms.count) }
        // Hydrogens without a record of their own go with their heavy atom.
        for b in m.bonds { if ag[b.a] < 0, m.atoms[b.a].atomicNumber == 1 { ag[b.a] = ag[b.b] } else if ag[b.b] < 0, m.atoms[b.b].atomicNumber == 1 { ag[b.b] = ag[b.a] } }
        return (Residues(name: strings(g?["name"]), chain: strings(g?["chain"]), seq: ints(g?["seq"]), iCode: strings(g?["iCode"]),
                         water: g?["water"]?.arrayValue?.map { $0.boolValue ?? false } ?? [], atomGroup: ag, polymer: polymer), s)
    }

    static func label(_ r: Residues, _ k: Int) -> String { "\(r.name[k]) \(r.seq[k])\(r.iCode[k])\(r.chain[k].isEmpty ? "" : " " + r.chain[k])" }

    /// "JZ4", "HEM 142", "HEM 142 A", "142", "A:142", "A 142" among the small molecules.
    static func resolve(_ text: String, _ r: Residues, _ choices: [Int]) -> Int? {
        let words = text.uppercased().split(whereSeparator: { " :·".contains($0) }).map(String.init)
        guard !words.isEmpty else { return nil }
        func fits(_ k: Int) -> Bool {
            var left = words
            func take(_ s: String) { if let i = left.firstIndex(of: s.uppercased()) { left.remove(at: i) } }
            take(r.name[k]); take("\(r.seq[k])\(r.iCode[k])"); if !r.chain[k].isEmpty { take(r.chain[k]) }
            return left.isEmpty
        }
        return choices.first(where: fits)
    }

    static func build(_ q: Request, cancelled: () -> Bool) -> JSON? {
        let m = q.molecule
        guard let (r, sequence) = residues(m, pdbPath: q.pdbPath, cancelled: cancelled) else { return nil }
        let compounds = Dictionary((sequence["ligands"]?.arrayValue ?? []).compactMap { l in l["group"]?.intValue.map { ($0, l["compound"]?.stringValue) } }, uniquingKeysWith: { a, _ in a })
        var atoms = [[Int]](repeating: [], count: r.name.count)
        for (i, k) in r.atomGroup.enumerated() where k >= 0 { atoms[k].append(i) }
        func heavy(_ k: Int) -> Int { atoms[k].filter { m.atoms[$0].atomicNumber > 1 }.count }
        var choices = r.name.indices.filter { !r.water[$0] && !r.polymer.contains($0) && heavy($0) >= 2 }
        func score(_ k: Int) -> Int { (additives.contains(r.name[k].uppercased()) ? 0 : 10_000) + min(heavy(k), 999) }
        choices.sort { (-score($0), $0) < (-score($1), $1) }
        func info(_ k: Int) -> [String: (any JSONConvertible)?] {
            ["group": k, "name": r.name[k], "compound": compounds[k] ?? nil, "chain": r.chain[k], "seq": r.seq[k], "iCode": r.iCode[k], "atoms": atoms[k].count, "heavyAtoms": heavy(k), "label": label(r, k)]
        }
        let list = JSON.array(choices.map { obj(info($0)) })
        func fail(_ status: String, _ message: String) -> JSON { obj(["atomCount": m.atoms.count, "status": status, "message": message, "choices": list]) }
        var pick = q.group
        if pick == nil, let name = q.name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            pick = resolve(name, r, choices) ?? resolve(name, r, Array(r.name.indices.filter { !r.water[$0] }))
            if pick == nil { return fail("none", choices.isEmpty ? "the structure has no ligand" : "no ligand '\(name)' (there is \(choices.prefix(12).map { label(r, $0) }.joined(separator: ", "))\(choices.count > 12 ? ", …" : ""))") }
        }
        if q.group == nil, q.name == nil {
            let near = Set(q.prefer.compactMap { r.atomGroup.indices.contains($0) ? r.atomGroup[$0] : nil })
            pick = choices.first(where: near.contains) ?? choices.first
        }
        guard let k = pick, r.name.indices.contains(k), !atoms[k].isEmpty else { return fail("none", "The structure has no ligand.") }
        guard heavy(k) <= maxHeavyAtoms else { return fail("tooLarge", "\(label(r, k)) is too large for a diagram (\(heavy(k)) heavy atoms; the limit is \(maxHeavyAtoms)).") }

        let contacts = LigandInteractions.find(in: m, ligand: atoms[k], groups: r.atomGroup, names: r.name, water: r.water, includeWater: q.waters)
        if cancelled() { return nil }
        // The 2D drawing.
        let subset = Engine.DrawingRequest(molecule: m, atoms: atoms[k], selection: [], ordersFromFile: true, explicitHydrogens: false, atomNumbers: false,
                                           colorByElement: true, bondLength: scale, smiles: nil)
        let prepared = Engine.prepareDrawing(subset)
        guard let d = prepared.depiction else { return fail("none", prepared.message ?? "The ligand cannot be drawn.") }
        let drawing = StructureDrawing(d)
        var svg = StructureDrawing.SVGOptions()
        svg.bondLength = scale; svg.padding = padding; svg.background = nil
        func at(_ v: Vec2) -> (Double, Double) { ((v.x - drawing.minPoint.x) * scale + padding, (drawing.maxPoint.y - v.y) * scale + padding) }
        var point: [Int: Vec2] = [:]
        for (i, src) in prepared.source.enumerated() where src >= 0 && i < d.points.count { point[src] = d.points[i] }
        // A folded hydrogen stands where its heavy atom is; only heavy atoms take part anyway.
        func middle(_ a: [Int]) -> Vec2 {
            let p = a.compactMap { point[$0] }
            return p.isEmpty ? (drawing.minPoint + drawing.maxPoint) / 2 : p.reduce(Vec2.zero, +) / Double(p.count)
        }

        var order: [Int] = []
        for c in contacts where !order.contains(c.group) { order.append(c.group) }
        let rank = Dictionary(uniqueKeysWithValues: LigandInteractions.Kind.allCases.enumerated().map { ($1, $0) })
        func names(_ a: [Int]) -> [String] { a.map { m.atoms[$0].label ?? "\(Elements.symbol(m.atoms[$0].atomicNumber))\($0 + 1)" } }
        var nodes: [LigandDiagramLayout.Node] = []
        for g in order {
            let mine = contacts.filter { $0.group == g }
            let polar = mine.filter { $0.kind != .hydrophobic }
            let text = max(TextMetrics.width(label(r, g)) * 12.5, 40) + 16   // px at the diagram's font size
            nodes.append(.init(anchors: (polar.isEmpty ? mine : polar).map { middle($0.ligandAtoms) }, half: Vec2(text / 2 / scale, 11 / scale), rank: mine.compactMap { rank[$0.kind] }.min() ?? 9))
        }
        let places = LigandDiagramLayout.place(nodes, atoms: d.points, bonds: d.molecule.bonds.map { ($0.a, $0.b) })
        if cancelled() { return nil }
        let size = drawing.size * scale
        var lo = Vec2(0, 0), hi = Vec2(size.x + 2 * padding, size.y + 2 * padding)
        var nodeJSON: [JSON] = []
        for (n, g) in order.enumerated() {
            let (x, y) = at(places[n]), w = nodes[n].half.x * 2 * scale, h = nodes[n].half.y * 2 * scale
            lo = simd_min(lo, Vec2(x - w / 2, y - h / 2)); hi = simd_max(hi, Vec2(x + w / 2, y + h / 2))
            let first = atoms[g].first { m.atoms[$0].atomicNumber > 1 } ?? atoms[g][0]
            let kind = r.water[g] ? "water" : r.polymer.contains(g) ? "residue" : atoms[g].count == 1 && Elements.isMetalForDrawing(m.atoms[atoms[g][0]].atomicNumber) ? "metal" : "molecule"
            nodeJSON.append(obj(["group": g, "kind": kind, "name": r.name[g], "chain": r.chain[g], "seq": r.seq[g], "iCode": r.iCode[g], "label": label(r, g), "x": x, "y": y, "w": w, "h": h, "atom": first]))
        }
        let contactJSON = contacts.map { c -> JSON in
            let (x, y) = at(middle(c.ligandAtoms))
            return obj(["kind": c.kind.rawValue, "node": order.firstIndex(of: c.group)!, "ligandAtoms": c.ligandAtoms, "ligandNames": names(c.ligandAtoms),
                        "partnerAtoms": c.partnerAtoms, "partnerNames": names(c.partnerAtoms), "distance": c.distance, "angle": c.angle, "detail": c.detail, "x": x, "y": y])
        }
        let c = LigandInteractions.Criteria.plip
        var ligand = info(k)
        ligand["formula"] = m.subMolecule(atoms[k]).formula
        return obj([
            "atomCount": m.atoms.count, "status": "ok", "message": contacts.isEmpty ? "No contacts within the distances used." : nil, "ligand": obj(ligand), "choices": list,
            "drawing": obj(["svg": drawing.svg(svg), "width": size.x + 2 * padding, "height": size.y + 2 * padding, "scale": scale,
                            "atoms": JSON.array(point.sorted { $0.key < $1.key }.map { let (x, y) = at($0.value); return obj(["atom": $0.key, "x": x, "y": y]) })]),
            "nodes": JSON.array(nodeJSON), "contacts": JSON.array(contactJSON),
            "view": obj(["x": lo.x - 14, "y": lo.y - 14, "width": hi.x - lo.x + 28, "height": hi.y - lo.y + 28]),
            "criteria": obj(["hydrogenBond": c.hydrogenBond, "donorAngle": c.donorAngle, "saltBridge": c.saltBridge, "hydrophobic": c.hydrophobic, "stacking": c.stacking,
                             "cationPi": c.cationPi, "halogenBond": c.halogen, "metal": c.metal]),
        ])
    }
}

extension Engine {
    func proteinLigandDiagram(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let path = d.format == .pdb || d.format == .pdbqt ? d.path : nil
        let q = LigandDiagram.Request(molecule: d.molecule, pdbPath: path, group: p.optInt("group"), prefer: try p.optInts("prefer") ?? [], name: p.optString("name"), waters: p.bool("waters", default: false))
        return try await Offload.run(AsyncCapture(Unchecked(q))) { box, cancelled -> JSON? in LigandDiagram.build(box.value.value, cancelled: cancelled) }
    }
}
