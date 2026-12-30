import Foundation
import MolCore
import MolBuild
import MolCommand
import MolSIMD

// Metal complexes, peptides, DNA and solvent boxes (MolBuild MetalComplex, PolymerBuilder, NucleicAcid, SolventBox).
//
//   structure.buildOptions {} → {geometries: [{id, name, sites}], ligands: [{id, name, charge, sites}], solvents: [{id, name, density}],
//                                shapes: [{id, name, phi, psi}]}
//   structure.build {kind, target?: none|replace|new, docId?, …} → {formula, atomCount, charge, message, target, molecule? (when placed), summary?, isomers?}
//     kind "complex": geometry, metal ("Co3+"), ligands: [id…], isomer (from 0). `isomers`: their names.
//     kind "peptide": sequence, shape, mirrored, start, end.   kind "dna": sequence, single.
//     kind "solvent" (needs docId; replaces the structure): solvent, one of padding|edge|count|shell, distance, seed.
//
// Console: `complex`, `build peptide|dna`, `solvate` (MolCommand/BuildCommands.swift) turn their arguments into the same parameters.

enum StructureBuild {
    struct Built { var molecule: Molecule; var action: String; var message: String; var isomers: [String]? = nil }

    static func run(_ p: Params, on current: Molecule, cancelled: () -> Bool) throws -> Built {
        do {
            switch try p.string("kind") {
            case "complex": return try complex(p)
            case "peptide": return try peptide(p, cancelled)
            case "dna":
                let m = try NucleicAcidBuilder.build(try p.string("sequence"), double: !p.bool("single", default: false), cancelled: cancelled)
                return Built(molecule: m, action: "Build DNA", message: "\(m.title): \(m.atoms.count) atoms, charge \(m.charge)")
            case "solvent": return try solvent(p, current, cancelled)
            default: throw RPCError.badRequest("kind must be complex, peptide, dna or solvent")
            }
        } catch let e as RPCError { throw e } catch {
            if cancelled() { throw CancellationError() }
            throw RPCError.badRequest(error.localizedDescription)
        }
    }

    /// "Co3+", "Co+3", "Co(III)" is not read; "Ni0" or "Ni" is the bare metal.
    static func metal(_ s: String) throws -> (z: Int, charge: Int) {
        let symbol = s.prefix { $0.isLetter }, rest = s.dropFirst(symbol.count), digits = rest.filter { $0 != "+" && $0 != "-" }
        guard let z = Elements.atomicNumber(symbol: String(symbol)), rest.count - digits.count <= 1, digits.allSatisfy({ ("0"..."9").contains($0) }),
              let n = digits.isEmpty ? (rest.isEmpty ? 0 : 1) : Int(digits), n <= 8 else {
            throw RPCError.badRequest("“\(s)” is not a metal and its oxidation state; write it like Co3+")
        }
        return (z, rest.contains("-") ? -n : n)
    }

    private static func complex(_ p: Params) throws -> Built {
        let name = try p.string("geometry").lowercased().filter(\.isLetter)
        let found = CoordinationGeometry.allCases.filter { $0.rawValue.lowercased().hasPrefix(name) }
        guard !name.isEmpty, let g = found.first(where: { $0.rawValue.lowercased() == name }) ?? (found.count == 1 ? found[0] : nil) else {
            throw RPCError.badRequest("the geometry must be one of \(CoordinationGeometry.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let (z, q) = try metal(try p.string("metal"))
        let ids = (p["ligands"]?.arrayValue ?? []).prefix(20).map { $0.stringValue ?? "" }
        let ligands = try ids.map { id in
            guard let l = ComplexLigand.named(id) else { throw ComplexError.unknownLigand(id) }
            return l
        }
        let k = p.optInt("isomer") ?? 0
        let r = try MetalComplex.build(metal: z, oxidation: q, geometry: g, ligands: ligands, isomer: k)
        let which = r.isomers.count > 1 ? "isomer \(k + 1) of \(r.isomers.count) (\(r.isomers[k].name)), " : ""
        return Built(molecule: r.molecule, action: "Build Complex", message: "\(r.molecule.title): \(which)charge \(r.molecule.charge). \(r.spinHint)", isomers: r.isomers.map(\.name))
    }

    private static func peptide(_ p: Params, _ cancelled: () -> Bool) throws -> Built {
        func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ standard: T) throws -> T where T.RawValue == String {
            guard let s = p.optString(key) else { return standard }
            guard let v = T(rawValue: s) else { throw RPCError.badRequest("\(key) must be one of \(T.allCases.map(\.rawValue).joined(separator: ", "))") }
            return v
        }
        var spec = PeptideBuilder.Spec(sequence: try p.string("sequence"), shape: try choice("shape", .alpha))
        spec.mirrored = p.bool("mirrored", default: false)
        spec.start = try choice("start", .charged); spec.end = try choice("end", .charged)
        let r = try PeptideBuilder.build(spec, cancelled: cancelled)
        let text = "\(r.molecule.title), \(spec.shape.title): \(r.molecule.atoms.count) atoms, charge \(r.molecule.charge)"
        return Built(molecule: r.molecule, action: "Build Peptide", message: ([text] + r.notes).joined(separator: ". "))
    }

    private static func solvent(_ p: Params, _ m: Molecule, _ cancelled: () -> Bool) throws -> Built {
        let id = p.optString("solvent") ?? "water"
        guard let s = Solvent.named(id) else { throw SolventError.unknown(id) }
        let given = ["padding", "edge", "count", "shell"].filter { p.has($0) }
        guard given.count <= 1 else { throw RPCError.badRequest("give only one of padding, edge, count and shell") }
        let extent: SolventBox.Extent
        switch given.first {
        case "edge": extent = .edge(try p.double("edge"))
        case "count": extent = .count(try p.int("count"))
        case "shell": extent = .shell(try p.double("shell"))
        default: extent = .padding(p.optDouble("padding") ?? 10)
        }
        let r = try SolventBox.build(m, s, extent, distance: p.optDouble("distance") ?? 2, seed: p.optInt("seed") ?? 1, cancelled: cancelled)
        let size = r.molecule.cell.map { String(format: " in a box of %.1f × %.1f × %.1f Å", $0.lengths.x, $0.lengths.y, $0.lengths.z) } ?? ""
        return Built(molecule: r.molecule, action: "Add Solvent",
                     message: "\(r.count) × \(s.name.lowercased())\(size), \(String(format: "%.3f", r.density)) g/cm³. This is a starting packing, not an equilibrated liquid.")
    }

    static var options: JSON {
        obj([
            "geometries": JSON.array(CoordinationGeometry.allCases.map { obj(["id": $0.rawValue, "name": $0.title, "sites": $0.sites.count]) }),
            "ligands": JSON.array(ComplexLigand.all.map { obj(["id": $0.id, "name": $0.name, "charge": $0.charge, "sites": $0.sitesTaken]) }),
            "solvents": JSON.array(Solvent.all.map { obj(["id": $0.id, "name": $0.name, "density": $0.density]) }),
            "shapes": JSON.array(PeptideShape.allCases.map { obj(["id": $0.rawValue, "name": $0.title, "phi": $0.phi, "psi": $0.psi]) }),
        ])
    }

    /// A console line's arguments as structure.build's parameters.
    static func parameters(_ command: String, _ arguments: [String]) throws -> JSON {
        var o: [String: JSON] = [:], words: [String] = []
        func number(_ s: String) throws -> JSON {
            guard let v = Double(s), v.isFinite else { throw CommandError("“\(s)” is not a number") }
            return .number(v)
        }
        let named: Set<String> = switch command { case "complex": ["isomer"]; case "solvate": ["padding", "edge", "count", "shell", "distance", "seed"]; default: ["start", "end"] }
        for a in arguments {
            let part = a.split(separator: "=", maxSplits: 1).map(String.init)
            guard part.count == 2 else { words.append(a); continue }
            let key = part[0].lowercased()
            guard named.contains(key) else { throw CommandError("unknown option “\(a)”") }
            o[key] = command == "build" ? .string(part[1].lowercased()) : try number(part[1])
        }
        switch command {
        case "complex":
            guard words.count >= 3 else { throw CommandError("say the geometry, the metal and the ligands: complex octahedral Co3+ en*3") }
            o["kind"] = "complex"; o["geometry"] = .string(words[0]); o["metal"] = .string(words[1])
            o["isomer"] = .number((o["isomer"]?.doubleValue ?? 1) - 1)
            o["ligands"] = .array(try words.dropFirst(2).flatMap { w -> [JSON] in
                let part = w.split(separator: "*", maxSplits: 1).map(String.init)
                guard part.count < 2 || (1...12).contains(Int(part[1]) ?? 0) else { throw CommandError("“\(w)”: the number of ligands is from 1 to 12") }
                return Array(repeating: .string(part.first ?? w), count: part.count == 2 ? Int(part[1])! : 1)
            })
        case "solvate":
            guard words.count == 1 else { throw CommandError("say one solvent: \(Solvent.all.map(\.id).joined(separator: ", "))") }
            o["kind"] = "solvent"; o["solvent"] = .string(words[0])
        default:
            let kind = words.first?.lowercased() ?? ""
            guard kind != "rna" else { throw CommandError(PolymerError.rna.localizedDescription) }
            guard kind == "peptide" || kind == "dna", words.count >= 2 else { throw CommandError("build peptide <sequence> … or build dna <sequence> [single]") }
            o["kind"] = .string(kind); o["sequence"] = .string(words[1])
            for w in words.dropFirst(2).map({ $0.lowercased() }) {
                if kind == "dna", w == "single" { o["single"] = true }
                else if kind == "peptide", w == "d" { o["mirrored"] = true }
                else if kind == "peptide", let s = w == "310" ? .threeTen : PeptideShape(rawValue: w) { o["shape"] = .string(s.rawValue) }
                else { throw CommandError("unknown option “\(w)”") }
            }
        }
        return .object(o)
    }
}

extension Engine {
    func structureBuild(_ p: Params) async throws -> JSON {
        let target = p.optString("target") ?? "none", solvent = p.optString("kind") == "solvent"
        guard ["none", "replace", "new"].contains(target) else { throw RPCError.badRequest("target must be none, replace or new") }
        let docId = p.has("docId") ? try p.docId() : nil
        let current = solvent ? try await store.get(try p.docId()).molecule : Molecule()
        let built = try await Offload.run(AsyncCapture(Unchecked((p, current)))) { box, cancelled -> Result<Unchecked<StructureBuild.Built>, Error>? in
            Result { Unchecked(try StructureBuild.run(box.value.value.0, on: box.value.value.1, cancelled: cancelled)) }
        }.get().value
        try Task.checkCancellation()
        let m = built.molecule
        var out: [String: JSON] = ["formula": .string(m.formula), "atomCount": .number(Double(m.atoms.count)), "charge": .number(Double(m.charge)),
                                   "message": .string(built.message)]
        if target != "none" { out["molecule"] = JSONShapes.molecule(m) }   // a preview only needs the text
        if let i = built.isomers { out["isomers"] = i.json }
        out.merge(try await placeBuilt(m, target: target, docId: docId, name: m.title, action: built.action)) { $1 }
        return .object(out)
    }
}

extension EngineCommandContext: StructureBuildHost {
    func buildStructure(_ command: String, _ arguments: [String]) throws -> (molecule: Molecule, actionName: String, message: String) {
        if command == "complex", arguments == ["list"] {
            let g = CoordinationGeometry.allCases.map { "\($0.rawValue) (\($0.sites.count))" }, l = ComplexLigand.all.map { "\($0.id) \($0.name.lowercased())" }
            return (Molecule(), "", "geometries (sites): \(g.joined(separator: ", "))\nligands: \(l.joined(separator: "; "))")
        }
        do {
            let r = try StructureBuild.run(Params(try StructureBuild.parameters(command, arguments)), on: molecule, cancelled: { false })
            return (r.molecule, r.action, r.message)
        } catch let e as RPCError { throw CommandError(e.message) }
    }
}
