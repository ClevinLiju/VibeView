import Foundation
import MolCore
import MolIO
import MolCommand
import MolSIMD

// Biological assemblies (REMARK 350 / _pdbx_struct_assembly) as atoms (MolIO AssemblyBuilder):
//   protein.assemblies  {docId}               → {current, limit, large, fileAtoms, assemblies: [{id, details, chains, copies, atoms}]}
//   protein.setAssembly {docId, id | null}    → {summary, molecule, message}   one undo step
// Console: `assembly [list|asu|<id>]`. The built structure carries the assembly's id (Molecule.assembly), so its residues,
// chains ("A-2") and secondary structure are found again after undo and in sessions (PDBCache.get(_:assembly:)).

enum ProteinAssemblies {
    struct Choice { var assembly: PDBAssembly; var chains: Int; var atoms: Int }

    private static func entry(_ d: EngineDocument) -> PDBCache.Entry? {
        guard d.format == .pdb, let path = d.path else { return nil }
        return PDBCache.shared.get(path)
    }

    /// What the document's file offers (empty: nothing, or not a PDB file), and its own number of atoms.
    static func choices(_ d: EngineDocument) -> (fileAtoms: Int, list: [Choice]) {
        guard let e = entry(d), let records = e.models.first else { return (0, []) }
        var perChain: [String: Int] = [:]
        for r in records { perChain[r.chainID, default: 0] += 1 }
        return (records.count, e.assemblies.compactMap { a in
            let plan = AssemblyBuilder.plan(a, present: Set(perChain.keys))
            guard !plan.copies.isEmpty else { return nil }
            return Choice(assembly: a, chains: plan.copies.count, atoms: AssemblyBuilder.atomCount(plan, perChain: perChain))
        })
    }

    static func count(_ n: Int, _ what: String) -> String {
        var s = String(n), k = s.count - 3
        while k > 0 { s.insert(",", at: s.index(s.startIndex, offsetBy: k)); k -= 3 }
        return "\(s) \(what)\(n == 1 ? "" : "s")"
    }

    static func describe(_ c: Choice) -> String {
        ([c.assembly.details, count(c.chains, "chain"), count(c.atoms, "atom")]).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The structure for an assembly (nil: the file's atoms) and what to tell. Nil when it is the one shown already.
    static func build(_ d: EngineDocument, id: String?) throws -> (molecule: Molecule, message: String)? {
        guard let e = entry(d), let path = d.path else {
            throw RPCError.badRequest("only structures opened from a PDB or mmCIF file have biological assemblies")
        }
        if id == d.molecule.assembly { return nil }
        // The atoms on the screen, with their edits, unless they are an assembly already: then those of the file.
        var source = d.molecule
        if source.assembly != nil {
            do { source = Preparation.document(id: "", file: try MolecularFileLoader.load(url: URL(fileURLWithPath: path)), path: nil, fileName: nil).molecule } catch {
                throw RPCError.io("could not read \((path as NSString).lastPathComponent) again: \(RPCError.from(error).message)")
            }
        }
        guard let id else { return (source, "the atoms of the file (asymmetric unit): \(count(source.atoms.count, "atom"))") }
        let (_, list) = choices(d)
        guard let c = list.first(where: { $0.assembly.id == id }) else {
            throw RPCError.badRequest(list.isEmpty ? "the file describes no biological assembly" : "no assembly '\(id)' (there is \(list.map(\.assembly.id).joined(separator: ", ")))")
        }
        guard let records = e.models.first else { throw RPCError.badRequest("the file has no atoms") }
        let recordOf = SecondaryStructure.recordOfAtoms(source, records)
        let chains = recordOf.map { $0 >= 0 ? records[$0].chainID : nil }
        guard chains.contains(where: { $0 != nil }) else { throw RPCError.badRequest("the atoms have all moved since the file was opened: undo the changes first") }
        // Counted from the atoms on the screen (hydrogens may have been added since).
        let atoms = Int((Double(c.atoms) * Double(source.atoms.count) / Double(max(records.count, 1))).rounded())
        guard atoms <= AssemblyBuilder.maxAtoms else {
            throw RPCError.badRequest("assembly \(id) would have \(count(atoms, "atom")); the limit is \(count(AssemblyBuilder.maxAtoms, "atom")). The cartoon can draw assembly 1 without building it.")
        }
        let r = AssemblyBuilder.build(c.assembly, from: source, chains: chains)
        var text = "assembly \(id): " + [c.assembly.details, count(c.chains, "chain"), count(r.molecule.atoms.count, "atom")].filter { !$0.isEmpty }.joined(separator: " · ")
        if r.shared > 0 { text += "; \(count(r.shared, "atom")) on a symmetry axis kept once" }
        if r.bridges > 0 { text += "; \(count(r.bridges, "disulfide")) between copies" }
        return (r.molecule, text)
    }

    static func undoName(_ id: String?) -> String { id.map { "Assembly \($0)" } ?? "Asymmetric Unit" }
}

extension Engine {
    func proteinAssemblies(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        return try await Offload.run(AsyncCapture(Unchecked(d))) { box, _ -> JSON? in
            let d = box.value.value
            let (fileAtoms, list) = ProteinAssemblies.choices(d)
            return obj([
                "current": d.molecule.assembly, "limit": AssemblyBuilder.maxAtoms, "large": AssemblyBuilder.largeAtoms, "fileAtoms": fileAtoms,
                "assemblies": JSON.array(list.map {
                    obj(["id": $0.assembly.id, "details": $0.assembly.details, "chains": $0.chains, "atoms": $0.atoms,
                         "copies": $0.assembly.parts.map(\.operators.count).max() ?? 1])
                }),
            ])
        }
    }

    func proteinSetAssembly(_ p: Params) async throws -> JSON {
        let id = try p.docId(), wanted = p.optString("id")
        let snapshot = try await store.get(id)
        let built = try await Offload.run(AsyncCapture(Unchecked((snapshot, wanted)))) { box, _ -> Result<(molecule: Molecule, message: String)?, Error>? in
            let (d, wanted) = box.value.value
            return Result { try ProteinAssemblies.build(d, id: wanted) }
        }.get()
        try Task.checkCancellation()
        guard let built else { return ["summary": snapshot.summary(), "molecule": .null, "message": .null] }
        let d = try await store.commit(id, name: ProteinAssemblies.undoName(wanted), molecule: built.molecule)
        return ["summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule), "message": .string(built.message)]
    }
}

extension EngineCommandContext: AssemblyCommandHost {
    private var current: EngineDocument { var d = doc; d.model = model; return d }

    func assemblyList() throws -> [String] {
        let (fileAtoms, list) = ProteinAssemblies.choices(doc)
        guard !list.isEmpty else {
            throw CommandError(doc.format == .pdb && doc.path != nil ? "the file describes no biological assembly" : "only structures opened from a PDB or mmCIF file have biological assemblies")
        }
        let shown = molecule.assembly
        return ["\(shown == nil ? "*" : " ") asu  the atoms of the file (asymmetric unit) · \(ProteinAssemblies.count(fileAtoms, "atom"))"]
            + list.map { "\(shown == $0.assembly.id ? "*" : " ") \($0.assembly.id)  \(ProteinAssemblies.describe($0))\($0.atoms > AssemblyBuilder.maxAtoms ? " (too large to build)" : "")" }
    }

    func showAssembly(_ id: String?) throws -> String {
        do {
            let built = try ProteinAssemblies.build(current, id: id)
            if let built { setMolecule(built.molecule, actionName: ProteinAssemblies.undoName(id)); fitView() }
            assemblyShown = obj(["id": id])
            return built?.message ?? (id.map { "assembly \($0) is shown already" } ?? "every chain of the file is shown")
        } catch let e as RPCError { throw CommandError(e.message) }
    }
}
