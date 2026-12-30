import Foundation
import MolCore
import MolBuild
import MolCommand
import MolSIMD

// Offline SMILES → 3D and the 2D sketch editor (agent "stereo"; macOS 0.5.2 SMILES3D / SketchModel, 0.6.0 stereo).
//
//   structure.fromSMILES {smiles, target?: none|replace|new|layer, docId?, name?}
//     → {molecule, formula, atomCount, smiles (canonical, with stereo), stereo: {centres, doubleBonds}, target,
//        summary? (replace: the document's; new: the new document's), layer? (layer)}
//   structure.fromSketch {atoms: [{z, x, y, charge?, label?}], bonds: [{a, b, order: 1|2|3, stereo?: "wedge"|"hash"}],
//                         build?: bool, layout?: bool, target?, docId?, name?}
//     → {smiles, formula, stereo, hydrogens: [per atom]} plus, with build, everything structure.fromSMILES returns.
//     Wedges/hashes start at `a` (the stereocentre). Double-bond geometry (E/Z) is read from the 2D drawing.
//
// Console: `smiles ['SMILES' [replace|new|layer]]` and `draw [edit|'SMILES'|file]` (MolCommand/SMILESCommand.swift);
// view change `drawing: {action: "panel"|"edit", smiles?}` and `layers: {added: [layer]}`.

extension Engine {
    /// Largest SMILES built in 3D (heavy atoms): the UFF clean-up gets slow beyond this.
    static let smilesBuildHeavyLimit = 250

    static func buildSMILES3D(_ smiles: String) throws -> Molecule {
        let s = smiles.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { throw RPCError.badRequest("empty SMILES") }
        let parsed: SMILESParseResult
        do { parsed = try SMILES.parse(s, addHydrogens: false) } catch { throw RPCError.parse("not a valid SMILES: \(error)") }
        let heavy = parsed.molecule.atoms.filter { $0.atomicNumber > 1 }.count
        guard heavy <= smilesBuildHeavyLimit else {
            throw RPCError.badRequest("too large to build offline (\(heavy) heavy atoms; the limit is \(smilesBuildHeavyLimit))")
        }
        do { return try SMILES3D.build(s) } catch { throw RPCError.parse("not a valid SMILES: \(error)") }
    }

    static func stereoJSON(_ spec: StereoSpec) -> JSON {
        obj(["centres": spec.tetrahedral.count, "doubleBonds": spec.doubleBonds.count])
    }

    /// Builds off the main loop (cancellable).
    func buildSMILESOffloaded(_ smiles: String) async throws -> Molecule {
        try await Offload.run(AsyncCapture(Unchecked(smiles))) { box, _ -> Result<Unchecked<Molecule>, Error>? in
            Result { Unchecked(try Engine.buildSMILES3D(box.value.value)) }
        }.get().value
    }

    /// Puts a built structure where `target` says; returns the extra result fields.
    func placeBuilt(_ m: Molecule, target: String, docId: String?, name: String, action: String = "Structure from SMILES") async throws -> [String: JSON] {
        var out: [String: JSON] = ["target": .string(target)]
        switch target {
        case "none", "":
            break
        case "replace":
            guard let id = docId else { throw RPCError.badRequest("replace needs docId") }
            let d = try await store.commit(id, name: action, molecule: m)
            out["summary"] = d.summary()
        case "new":
            let id = await store.newId()
            var mm = m
            mm.title = name
            let d = EngineDocument(id: id, molecule: mm, title: name.isEmpty ? "Untitled" : name)
            await store.insert(d)
            out["summary"] = d.summary()
        case "layer":
            guard let id = docId else { throw RPCError.badRequest("layer needs docId") }
            _ = try await store.get(id)
            let l = EngineLayer(id: await layers.newId(), name: name.isEmpty ? "SMILES" : name, source: m, molecule: m)
            try await addLayers(id, [l])
            out["layer"] = l.json
        default:
            throw RPCError.badRequest("target must be none, replace, new or layer")
        }
        return out
    }

    func structureFromSMILES(_ p: Params) async throws -> JSON {
        let smiles = try p.string("smiles").trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (p.optString("target") ?? "none").lowercased()
        let m = try await buildSMILESOffloaded(smiles)
        try Task.checkCancellation()
        var out: [String: JSON] = [
            "molecule": JSONShapes.molecule(m), "formula": .string(m.formula), "atomCount": .number(Double(m.atoms.count)),
            "smiles": .string(SMILES.canonical(m)),
            "stereo": Engine.stereoJSON((try? SMILES.parse(smiles).stereo) ?? StereoSpec()),
        ]
        let extra = try await placeBuilt(m, target: target, docId: p.has("docId") ? try p.docId() : nil,
                                         name: p.optString("name") ?? smiles)
        out.merge(extra) { $1 }
        return .object(out)
    }

    // MARK: Sketch

    struct SketchInput {
        var molecule = Molecule()
        var points: [Vec2] = []
        var charges: [Int] = []
        /// (bond index, narrow-end atom, solid)
        var wedges: [(Int, Int, Bool)] = []
    }

    static func sketchInput(_ p: Params) throws -> SketchInput {
        var s = SketchInput()
        guard let atoms = p["atoms"]?.arrayValue else { throw RPCError.badRequest("structure.fromSketch needs atoms") }
        for (i, a) in atoms.enumerated() {
            let ap = Params(a)
            let z = try ap.int("z")
            guard z >= 0, z < Elements.all.count else { throw RPCError.badRequest("invalid atomic number \(z)") }
            s.molecule.atoms.append(Atom(id: i, atomicNumber: z, position: .zero))
            s.molecule.atoms[i].pseudoLabel = PseudoLabel.clean(ap.optString("label"))
            s.molecule.atoms[i].isotope = ap.optInt("isotope").flatMap { Isotopes.isPossible($0, z: z) ? $0 : nil }
            s.points.append(Vec2(ap.optDouble("x") ?? 0, ap.optDouble("y") ?? 0))
            let q = ap.optInt("charge") ?? 0
            guard abs(q) <= 20 else { throw RPCError.badRequest("charge \(q) is out of range") }
            s.charges.append(q)
        }
        let n = atoms.count
        var seen = Set<Int>()
        for b in p["bonds"]?.arrayValue ?? [] {
            let bp = Params(b)
            let a = try bp.int("a"), c = try bp.int("b")
            guard a >= 0, c >= 0, a < n, c < n, a != c else { throw RPCError.badRequest("bond atoms out of range") }
            guard seen.insert(min(a, c) * n + max(a, c)).inserted else { continue }
            let o: BondOrder
            switch bp.optInt("order") ?? 1 { case 2: o = .double; case 3: o = .triple; default: o = .single }
            s.molecule.bonds.append(Bond(a, c, order: o))
            if o == .single, let st = bp.optString("stereo"), st == "wedge" || st == "hash" {
                s.wedges.append((s.molecule.bonds.count - 1, a, st == "wedge"))
            }
        }
        return s
    }

    /// The sketch with explicit hydrogens (index order: sketch atoms, then hydrogens), charges and stereo read from
    /// the wedges (tetrahedral centres) and the drawing (double bonds).
    static func sketchMolecule(_ s: SketchInput) -> (molecule: Molecule, charges: [Int], spec: StereoSpec, hydrogens: [Int]) {
        let d = Depiction.sketch(s.molecule, points: s.points, charges: s.charges)
        var m = s.molecule
        var q = s.charges
        let n = m.atoms.count
        var hOf = [[Int]](repeating: [], count: n)
        for i in 0..<n {
            for _ in 0..<d.hydrogenCount[i] {
                let h = m.atoms.count
                m.atoms.append(Atom(id: h, atomicNumber: 1, position: .zero))
                m.bonds.append(Bond(i, h)); q.append(0)
                hOf[i].append(h)
            }
        }
        let adj = m.adjacency()
        var spec = StereoSpec()
        // Tetrahedral centres: 3D points from the drawing, wedge ends up (+z), hash ends down; hydrogens point away
        // from the drawn neighbours, opposite the wedges.
        var zAt: [Int: [Int: Double]] = [:]     // centre → neighbour → z
        for (k, from, solid) in s.wedges {
            let b = m.bonds[k]
            let other = b.a == from ? b.b : b.a
            zAt[from, default: [:]][other] = solid ? 1 : -1
        }
        for (c, zs) in zAt.sorted(by: { $0.key < $1.key }) {
            // Three neighbours leave a lone pair at S and P (the centre itself stands for it, Stereo.swift).
            let nb = adj[c].count == 3 ? adj[c] + [c] : adj[c]
            guard nb.count == 4 else { continue }
            let pc = s.points[c]
            let drawn = nb.filter { $0 < n }
            var sumDir = Vec2.zero
            for j in drawn { let v = s.points[j] - pc; let l = simd_length(v); if l > 1e-6 { sumDir += v / l } }
            let wedgeSum = zs.values.reduce(0, +)
            let hDir: Vec2 = simd_length(sumDir) > 1e-3 ? -simd_normalize(sumDir) : Vec2(0, 1)
            var pts: [Vec3] = []
            var hk = 0
            for j in nb {
                if j < n {
                    let p = s.points[j]
                    pts.append(Vec3(p.x, p.y, zs[j] ?? 0))
                } else {
                    // a second implicit H (CH2) cannot be a stereocentre; spread them anyway
                    let p = pc + hDir * 0.6
                    let z = wedgeSum > 0 ? -1.0 : wedgeSum < 0 ? 1.0 : 0.0
                    pts.append(Vec3(p.x, p.y, z + Double(hk) * 0.3)); hk += 1
                }
            }
            if let ac = Stereo.anticlockwise(pts, tolerance: 1e-3) {
                spec.tetrahedral.append(TetraStereo(center: c, neighbors: nb, anticlockwise: ac))
            }
        }
        // Double bonds: cis/trans as drawn (skipped when a substituent lies on the bond's line).
        for bond in m.bonds where bond.order == .double && bond.a < n && bond.b < n {
            let (a, b) = (bond.a, bond.b)
            guard let ra = adj[a].first(where: { $0 != b && $0 < n }), let rb = adj[b].first(where: { $0 != a && $0 < n }) else { continue }
            let pa = s.points[a], e = s.points[b] - pa
            let el = simd_length(e)
            guard el > 1e-6 else { continue }
            func side(_ q: Vec2) -> Double { let v = q - pa; return (e.x * v.y - e.y * v.x) / el / max(simd_length(v), 1e-6) }
            let sa = side(s.points[ra]), sb = side(s.points[rb])
            guard abs(sa) > 0.15, abs(sb) > 0.15 else { continue }
            spec.doubleBonds.append(DoubleBondStereo(a: a, b: b, refA: ra, refB: rb, cis: sa * sb > 0))
        }
        // (A wedge at an atom that is no centre says nothing.)
        return (m, q, Stereo.meaningful(spec, in: m), d.hydrogenCount)
    }

    func structureFromSketch(_ p: Params) async throws -> JSON {
        let input = try Engine.sketchInput(p)
        guard !input.molecule.atoms.isEmpty else { throw RPCError.badRequest("the sketch is empty") }
        let (m, q, spec, hs) = Engine.sketchMolecule(input)
        let (smiles, order) = SMILES.writeOrdered(m, formalCharges: q, spec: spec)
        var out: [String: JSON] = [
            "smiles": .string(smiles), "formula": .string(m.formula), "stereo": Engine.stereoJSON(spec), "hydrogens": hs.json,
        ]
        if p.bool("layout", default: false) {
            // Clean-up: the depiction engine's layout of the sketch's graph (centred, bond lengths).
            let pts = Depictor.layout(input.molecule)
            var c = Vec2.zero
            for q in pts { c += q }
            if !pts.isEmpty { c /= Double(pts.count) }
            out["points"] = .array(pts.map { JSON.array([.number(($0.x - c.x).rounded4), .number(($0.y - c.y).rounded4)]) })
        }
        if p.bool("build", default: false) {
            var built = try await buildSMILESOffloaded(smiles)
            // SMILES has no free-text labels: put them back on the atoms (built in the order they were written).
            for (k, i) in order.enumerated() where k < built.atoms.count { built.atoms[k].pseudoLabel = m.atoms[i].pseudoLabel }
            try Task.checkCancellation()
            out["molecule"] = JSONShapes.molecule(built)
            out["atomCount"] = .number(Double(built.atoms.count))
            let target = (p.optString("target") ?? "none").lowercased()
            let extra = try await placeBuilt(built, target: target, docId: p.has("docId") ? try p.docId() : nil,
                                             name: p.optString("name") ?? m.formula)
            out.merge(extra) { $1 }
        }
        return .object(out)
    }

    /// Console follow-ups of `smiles 'X' new|layer` (EngineCommandContext.smilesBuilds): new documents are returned
    /// like files opened by `open`; layers go into the view change.
    func smilesCommandFollowUps(_ ctx: EngineCommandContext, docId: String) async -> (opened: [JSON], errors: [JSON]) {
        var opened: [JSON] = [], errors: [JSON] = []
        for b in ctx.smilesBuilds {
            do {
                let r = try await placeBuilt(b.molecule, target: b.target.rawValue, docId: docId, name: b.name)
                if let s = r["summary"] { opened.append(s) }
                if let l = r["layer"] { ctx.layersAdded.append(l) }
            } catch {
                errors.append(obj(["command": "smiles", "success": false,
                                   "messages": [obj(["level": "error", "text": RPCError.from(error).message])]]))
            }
        }
        return (opened, errors)
    }
}

private extension Double {
    var rounded4: Double { (self * 10000).rounded() / 10000 }
}

extension EngineCommandContext: SMILESCommandHost {
    func buildFromSMILES(_ smiles: String) throws -> Molecule {
        do { return try Engine.buildSMILES3D(smiles) } catch let e as RPCError { throw CommandError(e.message) }
    }

    func placeBuiltStructure(_ m: Molecule, target: SMILESBuildTarget, name: String) throws {
        smilesBuilds.append((m, target, name))
    }

    func showDrawing(_ request: DrawingPanelRequest) {
        switch request {
        case .panel: drawing = obj(["action": "panel"])
        case .editStructure: drawing = obj(["action": "edit"])
        case .editSMILES(let s): drawing = obj(["action": "edit", "smiles": s])
        }
    }
}
