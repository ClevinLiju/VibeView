import Foundation
import MolCore
import MolBuild
import MolSIMD

// 2D structure drawing (agent "drawing2d"): `drawing.depict` (skeletal drawing as SVG plus the drawn atoms'
// positions, for the inspector's "2D Structure" section) and `drawing.export` (SVG, ChemDraw CDXML, 2D molfile).
// The layout is MolCore's Depictor (ported from the macOS app, Depiction2D.swift / StructureDrawing.swift).
//
// Large structures (proteins, solvated systems) are not drawn whole: the selection is drawn when it fits,
// otherwise the largest ligand (a small molecule not bonded to the polymer), otherwise a message.

extension Engine {
    /// Most heavy atoms drawn in 2D (the same limit as the macOS 2D panel).
    static let drawingHeavyAtomLimit = 300
    /// Largest connected piece of a big structure that counts as a ligand.
    static let drawingLigandHeavyLimit = 150

    /// What to draw: the source molecule, which atoms (nil = all), and flags.
    struct DrawingRequest: Sendable {
        var molecule: Molecule
        var atoms: [Int]?          // force this subset
        var selection: [Int]       // drawn instead of the whole when the whole is too large
        var ordersFromFile: Bool
        var explicitHydrogens: Bool
        var atomNumbers: Bool
        var colorByElement: Bool
        var bondLength: Double
        var smiles: String?        // draw a SMILES instead of a document
        var sketch: SketchInput? = nil // draw the 2D editor's sketch as it is
        var pdbPath: String? = nil // PDB documents: residues tell polymer and water from ligands
        var frame = 0
        var stereoLabels = false      // R/S and E/Z
        var subscriptDigits = false   // free-text labels: R1 with a subscript 1
    }

    /// The prepared drawing (computed inside an Offload body: Depiction holds SIMD values).
    struct PreparedDrawing {
        var depiction: Depiction?
        var source: [Int] = []          // source index of each drawn atom (-1: hydrogen added for the drawing)
        var subset = "all"              // all | selection | ligand | atoms | smiles
        var status = "ok"               // ok | empty | tooLarge | error
        var message: String?
        var hydrogensAdded = 0
        var heavyAtomCount = 0
        var smiles = ""
        var stereo: CIP.Labels?         // when asked for; atoms as in depiction.sourceIndex
    }

    func drawingRequest(_ p: Params) async throws -> DrawingRequest {
        var req = DrawingRequest(molecule: Molecule(), atoms: try p.optInts("atoms"), selection: try p.optInts("selection") ?? [],
                                 ordersFromFile: true, explicitHydrogens: p.bool("explicitHydrogens", default: false),
                                 atomNumbers: p.bool("atomNumbers", default: false), colorByElement: p.bool("colorByElement", default: true),
                                 bondLength: min(80, max(8, p.optDouble("bondLength") ?? 30)), smiles: nil)
        req.subscriptDigits = p.bool("subscriptDigits", default: false)
        req.stereoLabels = p.bool("stereoLabels", default: false)
        if let s = p["sketch"] {
            req.sketch = try Engine.sketchInput(Params(s))
        } else if let s = p.optString("smiles") {
            req.smiles = s
        } else if p.has("docId") {
            let d = try await store.get(try p.docId())
            req.ordersFromFile = d.format.map { [.pdb, .mol, .sdf, .mol2, .cml].contains($0) } ?? true
            if let k = p.optInt("frame"), let f = d.frame(k) { req.molecule = d.preparedFrame(f); req.frame = k } else { req.molecule = d.molecule }
            if d.format == .pdb { req.pdbPath = d.path }
            if req.molecule.title.isEmpty { req.molecule.title = d.displayTitle }
        } else if let j = p["molecule"] {
            req.molecule = try JSONShapes.molecule(from: j)
        } else {
            throw RPCError.badRequest("drawing.depict needs docId, molecule, smiles or sketch")
        }
        return req
    }

    /// `drawing.depict {docId | molecule | smiles | sketch, frame?, atoms?, selection?, explicitHydrogens?, atomNumbers?,
    /// colorByElement?, subscriptDigits?, stereoLabels?, bondLength?}` -> SVG + drawn atom positions (px, in the SVG's coordinates).
    func drawingDepict(_ p: Params) async throws -> JSON {
        let req = try await drawingRequest(p)
        let input = AsyncCapture(Unchecked(req))
        return try await Offload.run(input) { box, _ -> JSON? in
            let r = box.value.value
            let pd = Engine.prepareDrawing(r)
            var out: [String: (any JSONConvertible)?] = [
                "status": pd.status, "message": pd.message, "subset": pd.subset, "smiles": pd.smiles,
                "heavyAtomCount": pd.heavyAtomCount, "hydrogensAdded": pd.hydrogensAdded,
                "limit": Engine.drawingHeavyAtomLimit,
            ]
            guard let dep = pd.depiction else { return obj(out) }
            let drawing = StructureDrawing(dep, options: .init(atomNumbers: r.atomNumbers, subscriptDigits: r.subscriptDigits, stereo: pd.stereo))
            var o = StructureDrawing.SVGOptions()
            o.bondLength = r.bondLength
            o.colorByElement = r.colorByElement
            o.lineWidth = max(1.0, r.bondLength * 0.053)
            let svg = drawing.svg(o)
            let s = o.bondLength
            var xs: [Double] = [], ys: [Double] = []
            for q in dep.points {
                xs.append(((q.x - drawing.minPoint.x) * s + o.padding).rounded2)
                ys.append(((drawing.maxPoint.y - q.y) * s + o.padding).rounded2)
            }
            var bondAtoms: [Int] = []
            for b in dep.molecule.bonds { bondAtoms.append(b.a); bondAtoms.append(b.b) }
            out["svg"] = svg
            out["width"] = (drawing.size.x * s + 2 * o.padding).rounded2
            out["height"] = (drawing.size.y * s + 2 * o.padding).rounded2
            out["bondLength"] = s
            out["atomIndex"] = pd.source
            out["atomX"] = xs
            out["atomY"] = ys
            out["bondAtoms"] = bondAtoms
            // For the sketch editor (sketch-editor.js "Edit"): drawn elements, charges, orders and wedges.
            out["atomZ"] = dep.molecule.atoms.map(\.atomicNumber)
            out["atomLabel"] = dep.molecule.atoms.map { a -> JSON in a.pseudoLabel.map { .string($0) } ?? .null }
            out["atomCharge"] = dep.formalCharge
            out["atomIsotope"] = dep.molecule.atoms.map { a -> JSON in a.isotope.map { .number(Double($0)) } ?? .null }
            out["bondOrders"] = dep.displayOrders.map { o -> Int in
                switch o { case .single: return 1; case .double: return 2; case .triple: return 3; case .aromatic: return 4 }
            }
            out["wedges"] = dep.wedges.sorted { $0.key < $1.key }.map { [$0.key, $0.value.from, $0.value.kind == .solid ? 1 : 6] }
            out["formula"] = dep.molecule.formula
            out["drawnAtomCount"] = dep.molecule.atoms.count
            out["title"] = r.molecule.title
            return obj(out)
        }
    }

    /// `drawing.export {…same as drawing.depict…, format: svg|cdxml|mol}` -> {format, text, extension, mime}.
    func drawingExport(_ p: Params) async throws -> JSON {
        let format = (p.optString("format") ?? "svg").lowercased()
        guard ["svg", "cdxml", "mol"].contains(format) else { throw RPCError.badRequest("format must be svg, cdxml or mol") }
        let req = try await drawingRequest(p)
        let input = AsyncCapture(Unchecked((req, format)))
        return try await Offload.run(input) { box, _ -> JSON? in
            let (r, format) = box.value.value
            let pd = Engine.prepareDrawing(r)
            guard var dep = pd.depiction else {
                return obj(["status": pd.status, "message": pd.message ?? "Nothing to draw.", "format": format])
            }
            if dep.molecule.title.isEmpty { dep.molecule.title = r.molecule.title }
            let text: String, ext: String, mime: String
            switch format {
            case "cdxml": text = dep.cdxml(subscriptDigits: r.subscriptDigits); ext = "cdxml"; mime = "chemical/x-cdxml"
            case "mol": text = dep.molfile2D(); ext = "mol"; mime = "chemical/x-mdl-molfile"
            default:
                var o = StructureDrawing.SVGOptions()
                o.bondLength = r.bondLength
                o.colorByElement = r.colorByElement
                text = StructureDrawing(dep, options: .init(atomNumbers: r.atomNumbers, subscriptDigits: r.subscriptDigits, stereo: pd.stereo)).svg(o); ext = "svg"; mime = "image/svg+xml"
            }
            return obj(["status": "ok", "format": format, "text": text, "extension": ext, "mime": mime,
                        "subset": pd.subset, "message": pd.message, "smiles": pd.smiles])
        }
    }

    // MARK: Preparation

    /// Imidazole, triazole, purine… without hydrogens: five atoms with aromatic bonds only and none that gives two electrons
    /// have no Kekulé structure. One nitrogen carries a hydrogen: single bonds on it, so that it gets one. Not a nitrogen on a metal.
    static func azoleNitrogens(_ m: inout Molecule, onMetal: Set<Int>, source: [Int]) {
        var bondsOf = [[Int]](repeating: [], count: m.atoms.count)
        for (k, b) in m.bonds.enumerated() { bondsOf[b.a].append(k); bondsOf[b.b].append(k) }
        guard m.atoms.contains(where: { $0.atomicNumber == 7 }), m.bonds.contains(where: { $0.order == .aromatic }) else { return }
        for ring in m.smallestSetOfSmallestRings() where ring.count == 5 {
            let own = Set(ring), sides = Set(ring.flatMap { bondsOf[$0] }).filter { own.contains(m.bonds[$0].a) && own.contains(m.bonds[$0].b) }
            guard sides.count == 5, sides.allSatisfy({ m.bonds[$0].order == .aromatic }),
                  ring.allSatisfy({ m.atoms[$0].atomicNumber == 6 || (m.atoms[$0].atomicNumber == 7 && bondsOf[$0].count == 2) }) else { continue }
            let free = ring.filter { m.atoms[$0].atomicNumber == 7 && !onMetal.contains(source[$0]) }.min()
            if let n = free { for k in bondsOf[n] { m.bonds[k].order = .single } }
        }
    }

    static func prepareDrawing(_ r: DrawingRequest) -> PreparedDrawing {
        var out = PreparedDrawing()
        if let s = r.sketch {
            out.subset = "sketch"
            guard !s.points.isEmpty else { out.status = "empty"; out.message = "The sketch is empty."; return out }
            var d = Depiction.sketch(s.molecule, points: s.points, charges: s.charges)
            for (k, from, solid) in s.wedges { d.wedges[k] = Depiction.Wedge(from: from, kind: solid ? .solid : .hashed) }
            out.depiction = d
            out.source = d.sourceIndex
            out.heavyAtomCount = s.molecule.atoms.filter { $0.atomicNumber > 1 }.count
            return out
        }
        if let smi = r.smiles {
            out.subset = "smiles"
            do {
                let parsed = try SMILES.parse(smi, addHydrogens: true)
                var d = Depictor.depict(parsed.molecule, formalCharges: parsed.formalCharges, keepHydrogens: r.explicitHydrogens,
                                        stereo: parsed.stereo)
                d.molecule.title = smi
                out.depiction = d
                out.source = d.sourceIndex
                out.heavyAtomCount = parsed.molecule.atoms.filter { $0.atomicNumber > 1 }.count
                out.smiles = SMILES.canonical(parsed.molecule, spec: parsed.stereo)
                if r.stereoLabels { out.stereo = CIP.labels(SMILES.identificationCopy(parsed.molecule), spec: parsed.stereo) }
            } catch {
                out.status = "error"; out.message = "Not a valid SMILES: \(error)"
            }
            return out
        }
        let m = r.molecule
        let n = m.atoms.count
        guard n > 0 else { out.status = "empty"; out.message = "The document is empty."; return out }
        let heavyAll = m.atoms.filter { $0.atomicNumber > 1 }.count
        out.heavyAtomCount = heavyAll
        let limit = drawingHeavyAtomLimit

        // Which atoms.
        func heavy(_ idx: [Int]) -> Int { idx.filter { m.atoms[$0].atomicNumber > 1 }.count }
        func withHydrogens(_ idx: [Int]) -> [Int] {
            var set = Set(idx.filter { $0 >= 0 && $0 < n })
            for b in m.bonds where b.a < n && b.b < n {
                if set.contains(b.a) && m.atoms[b.b].atomicNumber == 1 { set.insert(b.b) }
                if set.contains(b.b) && m.atoms[b.a].atomicNumber == 1 { set.insert(b.a) }
            }
            return set.sorted()
        }
        var indices: [Int]? = nil
        if let a = r.atoms, !a.isEmpty {
            indices = withHydrogens(a); out.subset = "atoms"
        } else if heavyAll > limit {
            let sel = withHydrogens(r.selection)
            if !sel.isEmpty && heavy(sel) <= limit && heavy(sel) > 0 {
                indices = sel; out.subset = "selection"
                out.message = "The structure is too large to draw whole (\(heavyAll) heavy atoms): showing the selection."
            } else if let lig = largestLigand(m, excluded: polymerAndWater(r)) {
                indices = lig; out.subset = "ligand"
                let f = m.subMolecule(lig).formula
                out.message = "The structure is too large to draw whole (\(heavyAll) heavy atoms): showing the largest ligand (\(f)). Select atoms to draw them instead."
            } else {
                out.status = "tooLarge"
                out.message = "Too large to draw in 2D (\(heavyAll) heavy atoms; the limit is \(limit)). Select a ligand or a few residues to draw them."
                return out
            }
        }
        if let idx = indices, heavy(idx) > limit {
            out.status = "tooLarge"
            out.message = "The selection is too large to draw in 2D (\(heavy(idx)) heavy atoms; the limit is \(limit))."
            return out
        }
        let srcMap = indices ?? Array(0..<n)
        var work = indices.map { m.subMolecule($0) } ?? m
        work.charge = indices == nil ? m.charge : 0
        let subCount = work.atoms.count
        // Atoms crowded together (a damaged file) are all bonded to one another: finding the rings would take minutes.
        if work.bonds.count > 5 * subCount + 50 {
            out.status = "tooLarge"
            out.message = "Too many bonds to draw in 2D (\(work.bonds.count) between \(subCount) atoms)."
            return out
        }

        // No hydrogens at all (PDB ligands, heavy-atom sketches): complete the valences so OH, NH2 read right.
        let heavyWork = work.atoms.filter { $0.atomicNumber > 1 }.count
        if heavyWork > 0, !work.atoms.contains(where: { $0.atomicNumber == 1 }) {
            if !r.ordersFromFile { geometryBondOrders(&work) }
            // A nitrogen with its three bonds gets no hydrogen for binding a metal as well (haem, pyridine complexes).
            var open = Array(work.atoms.indices)
            if work.atoms.contains(where: { Elements.isMetalForDrawing($0.atomicNumber) }) {
                var own = [Double](repeating: 0, count: subCount), metal = [Bool](repeating: false, count: subCount)
                for b in work.bonds {
                    let order = b.order == .aromatic ? 1.5 : Double(b.order.rawValue)
                    for (i, j) in [(b.a, b.b), (b.b, b.a)] {
                        if Elements.isMetalForDrawing(work.atoms[j].atomicNumber) { metal[i] = true } else { own[i] += order }
                    }
                }
                open.removeAll { metal[$0] && work.atoms[$0].atomicNumber == 7 && own[$0] >= 3 }
            }
            azoleNitrogens(&work, onMetal: Set(m.bonds.flatMap { b -> [Int] in
                Elements.isMetalForDrawing(m.atoms[b.a].atomicNumber) ? [b.b] : Elements.isMetalForDrawing(m.atoms[b.b].atomicNumber) ? [b.a] : []
            }), source: srcMap)
            Editing.addHydrogens(&work, atoms: open)
            out.hydrogensAdded = work.atoms.count - subCount
        }
        let prepared = SMILES.identificationCopy(work)
        out.smiles = SMILES.canonical(prepared, prepared: true)
        let d = Depictor.depict(prepared, keepHydrogens: r.explicitHydrogens)
        out.source = d.sourceIndex.map { $0 < subCount ? srcMap[$0] : -1 }
        if r.stereoLabels { out.stereo = CIP.labels(prepared) }
        out.depiction = d
        return out
    }

    /// Atoms of the largest small connected piece (2…150 heavy atoms) of a structure that also has a large one.
    static func largestLigand(_ m: Molecule, excluded: Set<Int> = []) -> [Int]? {
        let n = m.atoms.count
        var adj = m.adjacency()
        // Without residue records, metal-ligand bonds (haem Fe to histidine) would join a ligand to the protein.
        if excluded.isEmpty {
            for i in 0..<n where Elements.isMetalForDrawing(m.atoms[i].atomicNumber) {
                for j in adj[i] { adj[j].removeAll { $0 == i } }
                adj[i] = []
            }
        } else {
            for i in excluded where i < n { for j in adj[i] { adj[j].removeAll { $0 == i } }; adj[i] = [] }
        }
        var comp = [Int](repeating: -1, count: n)
        var best: [Int]? = nil, bestHeavy = 0
        for s in 0..<n where comp[s] < 0 && !excluded.contains(s) {
            var q = [s]; comp[s] = s; var h = 0
            while h < q.count { let u = q[h]; h += 1; for v in adj[u] where comp[v] < 0 { comp[v] = s; q.append(v) } }
            let heavy = q.filter { m.atoms[$0].atomicNumber > 1 }.count
            guard heavy >= 2, heavy <= drawingLigandHeavyLimit else { continue }
            // Pieces of the polymer (chain fragments split by gaps, short peptides) are not ligands.
            if backboneUnits(m, q, adj) >= 3 { continue }
            // Skip pieces without carbon (sulfate, phosphate, metal clusters are still ligands, but rarely the interesting one).
            let carbon = q.contains { m.atoms[$0].atomicNumber == 6 }
            let score = heavy + (carbon ? 1000 : 0)
            if score > bestHeavy { bestHeavy = score; best = q.sorted() }
        }
        return best
    }

    /// Polymer and water atoms of a PDB document (from its ATOM/HETATM records), empty otherwise.
    static func polymerAndWater(_ r: DrawingRequest) -> Set<Int> {
        guard let path = r.pdbPath,
              let j = SecondaryStructure.analyze(r.molecule, pdbPath: path, model: r.frame, mode: "file", cancelled: { false }) else { return [] }
        var out = Set<Int>()
        for k in ["polymerAtoms", "waterAtoms"] { for v in j[k]?.arrayValue ?? [] { if let i = v.intValue { out.insert(i) } } }
        return out
    }

    /// Peptide backbone units N–Cα–C(=O) and nucleotide phosphates (P with 4 O) in `atoms`.
    static func backboneUnits(_ m: Molecule, _ atoms: [Int], _ adj: [[Int]]) -> Int {
        func z(_ i: Int) -> Int { m.atoms[i].atomicNumber }
        func heavyDegree(_ i: Int) -> Int { adj[i].filter { z($0) > 1 }.count }
        var units = 0
        for n in atoms where z(n) == 7 {
            var found = false
            for ca in adj[n] where z(ca) == 6 && !found {
                for c in adj[ca] where c != n && z(c) == 6 {
                    if adj[c].contains(where: { z($0) == 8 && heavyDegree($0) == 1 }) { found = true; break }
                }
            }
            if found { units += 1 }
        }
        let phosphates = atoms.filter { z($0) == 15 && adj[$0].filter { z($0) == 8 }.count == 4 }.count
        return max(units, phosphates >= 4 ? phosphates : 0)   // ATP, CoA: 3 phosphates
    }
}

private extension Double {
    var rounded2: Double { (self * 100).rounded() / 100 }
}

extension Elements {
    /// Metals whose coordination bonds are cut when looking for ligands (alkali, alkaline earth, transition, post-transition).
    static func isMetalForDrawing(_ z: Int) -> Bool {
        [3, 4, 11, 12, 13, 19, 20, 37, 38, 55, 56].contains(z) || (21...30).contains(z) || (39...48).contains(z)
            || (57...80).contains(z) || [31, 49, 50, 81, 82, 83].contains(z)
    }
}
