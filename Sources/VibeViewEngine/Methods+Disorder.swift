import Foundation
import MolCore
import MolIO
import MolCommand
import MolSIMD

// Disorder, displacement ellipsoids and the unit of the coordinates (MolCore Disorder.swift, Displacement.swift; MolIO
// CrystalSites.swift, AltLocs.swift, LengthUnits.swift). See docs/WINDOWS_PROTOCOL.md, "Disorder, ellipsoids, units":
//   crystal.setDisorder {docId, show: "major"|"all"|"component", component?, assembly?} → {summary, molecule, message}
//   doc.unitHint        {docId}                       → {unit: "nm"|"bohr"|null, factor}
//   doc.convertUnits    {docId, from: "nm"|"bohr"}    → {summary, molecule}
// Console: `disorder …`, `ellipsoids …` (MolCommand DisorderCommand.swift; view change `ellipsoids: {on, probability?}`).

enum DisorderJSON {
    /// The new keys of an atom, present only when it has them.
    static func add(_ a: Atom, to o: inout [String: JSON]) {
        if let v = a.occupancy { o["occupancy"] = .number(v) }
        if let t = a.disorder { o["alt"] = .array([.number(Double(t.assembly)), .number(Double(t.component))]) }
        if let u = a.displacement {
            o["u"] = u.json
            // Its principal axes, each as long as the r.m.s. displacement along it; none: not positive definite.
            if u.count == 6 { o["axes"] = Displacement.axes(u).map { x in .array(x.flatMap { [$0.x, $0.y, $0.z] }.map { .number($0) }) } ?? .null }
        }
    }

    static func read(_ o: [String: JSON], into a: inout Atom) {
        a.occupancy = o["occupancy"]?.doubleValue
        if let u = o["u"]?.arrayValue?.compactMap(\.doubleValue), u.count == 1 || u.count == 6 { a.displacement = u }
    }

    /// `{assemblies: [{name, sites, major, components: [{name, occupancy, shown}]}], hidden, text}`, or null.
    static func model(_ m: Molecule) -> JSON {
        guard let d = m.disorder else { return .null }
        let shown = d.shown
        return obj(["hidden": d.hidden.count, "text": DisorderText.summary(m), "assemblies": JSON.array(d.assemblies.enumerated().map { k, a in
            obj(["name": a.name, "sites": a.sites, "major": a.major, "components": JSON.array(a.components.enumerated().map { c, x in
                obj(["name": x.name, "occupancy": x.occupancy, "shown": shown[k][c]])
            })])
        })])
    }

    /// Export dialog: what the file leaves out.
    static func exportNote(_ m: Molecule) -> String? {
        guard let d = m.disorder else { return nil }
        return d.hidden.isEmpty ? "disordered structure: every component is written, as shown" : "disordered structure: the components shown are written, \(d.hidden.count) atoms of the others are not"
    }
}

extension Engine {
    func crystalSetDisorder(_ p: Params) async throws -> JSON {
        let id = try p.docId(), snapshot = try await store.get(id), m = snapshot.molecule
        guard let d = m.disorder else { throw RPCError.badRequest("this structure has no alternative positions") }
        let assembly = p.optInt("assembly")
        if let k = assembly, !d.assemblies.indices.contains(k) { throw RPCError.badRequest("no assembly \(k)") }
        let choice: DisorderChoice
        switch try p.string("show") {
        case "major": choice = .major
        case "all": choice = .all
        case "component":
            guard let c = p.optInt("component"), c >= 0, c < 1000 else { throw RPCError.badRequest("'component' must be the index of a component") }
            choice = .component(c)
        case let s: throw RPCError.badRequest("unknown choice '\(s)' (major, all or component)")
        }
        let out = try await Offload.run(AsyncCapture(Unchecked((m, choice, assembly)))) { input, _ -> Molecule? in
            let (m, choice, assembly) = input.value.value
            return m.showing(choice, assembly: assembly)
        }
        try Task.checkCancellation()
        guard out != m else { return ["summary": snapshot.summary(), "molecule": JSONShapes.molecule(m), "message": .string(DisorderText.summary(m))] }
        let doc = try await store.commit(id, name: "Show Disorder Components", molecule: out)
        return ["summary": doc.summary(), "molecule": JSONShapes.molecule(doc.molecule), "message": .string(DisorderText.summary(doc.molecule))]
    }

    /// Only for XYZ, which states no unit and is always read as Å.
    func docUnitHint(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        guard d.format == .xyz, d.molecule.lengthScale == nil else { return ["unit": .null] }
        let frames = d.fileFrames.isEmpty ? [d.molecule] : [d.fileFrames.first!, d.fileFrames.last!]
        let unit = try await Offload.run(AsyncCapture(frames)) { input, _ -> LengthUnits?? in .some(LengthUnits.suspected(input.value)) }
        return obj(["unit": unit?.rawValue, "factor": unit?.factor])
    }

    func docConvertUnits(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        guard let unit = LengthUnits(rawValue: try p.string("from")) else { throw RPCError.badRequest("'from' must be nm or bohr") }
        let snapshot = try await store.get(id)
        guard !snapshot.molecule.atoms.isEmpty else { throw RPCError.badRequest("the document has no atoms") }
        let m = try await Offload.run(AsyncCapture((snapshot.molecule, unit))) { input, _ -> Molecule? in
            Preparation.prepared(input.value.0.converted(from: input.value.1))
        }
        try Task.checkCancellation()
        // The other frames follow (EngineDocument.frames), and go back with undo.
        let d = try await store.commit(id, name: unit == .nanometre ? "Convert from nm" : "Convert from Bohr", molecule: m)
        return ["summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule)]
    }
}

extension EngineCommandContext: EllipsoidCommandHost {
    func showEllipsoids(_ on: Bool, probability: Double?) throws { ellipsoidDisplay = obj(["on": on, "probability": probability]) }
}
