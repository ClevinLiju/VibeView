import SwiftUI
import AppKit
import MolCore
import MolIO
import MolAnalysis
import MolCommand

extension EditorModel {
    /// The records of the opened PDB or mmCIF file itself (not of an assembly built from it).
    var fileRecords: PDBProteinRecords? { viewport.fileRecords }

    private var sequenceKey: String { "\(molecule.atoms.count)|\(molecule.bonds.count)|\(molecule.assembly ?? "")|\(recordsRevision)" }

    /// Chains, ligands and waters of the structure. Worked out once per structure.
    func structureSequence() -> StructureSequence {
        if let s = sequenceCache, s.key == sequenceKey { return s.value }
        let s = StructureSequence(molecule, records: viewport.records(for: molecule))
        sequenceCache = (sequenceKey, s)
        return s
    }

    /// The same without holding up the window; nil when the structure changed meanwhile.
    func loadStructureSequence() async -> StructureSequence? {
        if let s = sequenceCache, s.key == sequenceKey { return s.value }
        let m = molecule, key = sequenceKey, records = viewport.records(for: m)
        let s = await Task.detached(priority: .userInitiated) { StructureSequence(m, records: records) }.value
        guard key == sequenceKey else { return nil }
        sequenceCache = (key, s)
        return s
    }

    // MARK: Biological assemblies

    struct AssemblyChoice: Identifiable, Equatable {
        var assembly: PDBAssembly
        var chains: Int, atoms: Int
        var id: String { assembly.id }
        var tooLarge: Bool { atoms > AssemblyBuilder.maxAtoms }
        var text: String {
            [assembly.details, "\(chains) chain\(chains == 1 ? "" : "s")", "\(atoms.formatted()) atoms"].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    var assemblyChoices: [AssemblyChoice] {
        guard let r = fileRecords, let atoms = r.models.first, !r.assemblies.isEmpty else { return [] }
        var perChain: [String: Int] = [:]
        for a in atoms { perChain[a.chainID, default: 0] += 1 }
        return r.assemblies.compactMap { a in
            let plan = AssemblyBuilder.plan(a, present: Set(perChain.keys))
            return plan.copies.isEmpty ? nil : AssemblyChoice(assembly: a, chains: plan.copies.count, atoms: AssemblyBuilder.atomCount(plan, perChain: perChain))
        }
    }

    /// The structure for an assembly (nil: the file's own atoms) and what was done. nil when it is the one shown.
    nonisolated static func buildAssembly(_ id: String?, from shown: Molecule, url: URL?, records: PDBProteinRecords?) throws -> (molecule: Molecule, message: String)? {
        guard let url, let records, let atoms = records.models.first else {
            throw CommandError("only structures opened from a PDB or mmCIF file have biological assemblies")
        }
        if id == shown.assembly { return nil }
        // The atoms on the screen, with their edits, unless they are an assembly already: then those of the file.
        var source = shown
        if source.assembly != nil {
            do { source = try IOBridge.read(url: url).molecule } catch { throw CommandError("could not read \(url.lastPathComponent) again: \(error.localizedDescription)") }
        }
        guard let id else { return (source, "the atoms of the file (asymmetric unit): \(source.atoms.count.formatted()) atoms") }
        guard let a = records.assemblies.first(where: { $0.id == id }) else {
            throw CommandError(records.assemblies.isEmpty ? "the file describes no biological assembly"
                               : "no assembly '\(id)' (there is \(records.assemblies.map(\.id).joined(separator: ", ")))")
        }
        let chains = ProteinAnalysis.chains(of: source, records: atoms)
        guard chains.contains(where: { $0 != nil }) else { throw CommandError("the atoms have all moved since the file was opened: undo the changes first") }
        // Counted from the atoms on the screen (hydrogens may have been added since).
        var perChain: [String: Int] = [:]
        for c in chains { if let c { perChain[c, default: 0] += 1 } }
        let n = AssemblyBuilder.atomCount(AssemblyBuilder.plan(a, present: Set(perChain.keys)), perChain: perChain)
        guard n <= AssemblyBuilder.maxAtoms else {
            throw CommandError("assembly \(id) would have \(n.formatted()) atoms; the limit is \(AssemblyBuilder.maxAtoms.formatted())")
        }
        let r = AssemblyBuilder.build(a, from: source, chains: chains)
        var text = "assembly \(id): " + [a.details, "\(r.molecule.atoms.count.formatted()) atoms"].filter { !$0.isEmpty }.joined(separator: " · ")
        if r.shared > 0 { text += "; \(r.shared) atom\(r.shared == 1 ? "" : "s") on a symmetry axis kept once" }
        if r.bridges > 0 { text += "; \(r.bridges) disulfide\(r.bridges == 1 ? "" : "s") between copies" }
        return (r.molecule, text)
    }

    func adoptAssembly(_ id: String?, _ built: Molecule) {
        selection = []
        viewport.clearFocus()
        replaceMolecule(built, actionName: id.map { "Assembly \($0)" } ?? "Asymmetric Unit")
        fitView()
    }

    /// From the inspector: in the background, asking first when it gets large.
    func chooseAssembly(_ id: String?) {
        if let id, let c = assemblyChoices.first(where: { $0.id == id }), c.atoms > AssemblyBuilder.largeAtoms {
            let a = NSAlert()
            a.messageText = "Build assembly \(id) with \(c.atoms.formatted()) atoms?"
            a.informativeText = "A structure of this size takes a while to draw and makes the window slower."
            a.addButton(withTitle: "Build"); a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        let shown = molecule, url = fileURL, records = fileRecords
        assemblyBusy = true
        Task { [weak self] in
            let r = await Task.detached(priority: .userInitiated) { Result { try Self.buildAssembly(id, from: shown, url: url, records: records) } }.value
            guard let self else { return }
            assemblyBusy = false
            switch r {
            case .failure(let e): statusMessage = (e as? CommandError)?.description ?? e.localizedDescription
            case .success(nil): break
            case .success(let b?):
                guard molecule == shown else { statusMessage = "The structure changed meanwhile: choose the assembly again."; return }
                adoptAssembly(id, b.molecule)
                statusMessage = b.message.prefix(1).uppercased() + b.message.dropFirst()
            }
        }
    }

    /// Atoms of residues; double-clicks in the sequence and clicks in the ligand diagram focus on one.
    func focusResidue(atoms: [Int]) {
        guard let i = atoms.first(where: { molecule.atoms.indices.contains($0) && molecule.atoms[$0].atomicNumber != 1 }) ?? atoms.first else { return }
        viewport.focus(atom: i)
    }
}

/// Inspector ▸ Biomolecule: the assembly shown, the sequence and the ligand diagram.
struct BiomoleculeSection: View {
    @ObservedObject var editor: EditorModel

    static func applies(_ e: EditorModel) -> Bool { e.fileRecords != nil && e.molecule.atoms.count >= 20 && e.md == nil }

    var body: some View {
        let choices = editor.assemblyChoices, current = editor.molecule.assembly
        Text("Biomolecule").font(.headline)
        if !choices.isEmpty {
            HStack {
                Picker("Assembly", selection: Binding(get: { current }, set: { editor.chooseAssembly($0) })) {
                    Text("As in the file").tag(String?.none)
                    ForEach(choices) { c in Text("\(c.id): \(c.text)\(c.tooLarge ? " (too large)" : "")").tag(String?.some(c.id)) }
                }
                .disabled(editor.assemblyBusy)
                .help("The molecule as it is thought to work in the cell, built from the copies the file describes")
                if editor.assemblyBusy { ProgressView().controlSize(.small) }
            }
            if let c = choices.first(where: { $0.id == current }) { Text(c.text).font(.caption).foregroundStyle(.secondary) }
        }
        HStack {
            Button(editor.showSequence ? "Hide Sequence" : "Sequence") { editor.showSequence.toggle() }
            Button("Ligand…") { LigandDiagramWindow.show(editor) }.help("2D diagram of a ligand and the residues it touches")
        }
    }
}

// MARK: Commands

extension AppCommandContext: @preconcurrency AssemblyCommandHost {
    func assemblyList() throws -> [String] {
        guard let e = editorRef else { throw CommandError("the window is closed") }
        guard e.fileRecords != nil else { throw CommandError("only structures opened from a PDB or mmCIF file have biological assemblies") }
        let list = e.assemblyChoices, shown = e.molecule.assembly
        guard !list.isEmpty else { throw CommandError("the file describes no biological assembly") }
        return ["\(shown == nil ? "*" : " ") asu  the atoms of the file (asymmetric unit) · \((e.fileRecords?.models.first?.count ?? 0).formatted()) atoms"]
            + list.map { "\(shown == $0.id ? "*" : " ") \($0.id)  \($0.text)\($0.tooLarge ? " (too large to build)" : "")" }
    }

    func showAssembly(_ id: String?) throws -> String {
        guard let e = editorRef else { throw CommandError("the window is closed") }
        guard let b = try EditorModel.buildAssembly(id, from: e.molecule, url: e.fileURL, records: e.fileRecords) else {
            return id.map { "assembly \($0) is shown already" } ?? "the atoms of the file are shown already"
        }
        e.adoptAssembly(id, b.molecule)
        return b.message
    }
}

extension CommandRegistry {
    mutating func registerProteinCommands() {
        register(Self.assemblyCommand)
        register(CommandDefinition(name: "sequence", aliases: ["seq"], usage: "sequence [show|hide|fasta [chain]|find <motif or number>]",
                                   summary: "Protein and nucleic acid sequences: show the panel, print FASTA, find a motif (X: any residue, [ST]: one of several) or a residue number.") { inv in
            try onEditor(inv) { e in
                let what = inv.arguments.first?.lowercased() ?? (e.showSequence ? "hide" : "show")
                if what == "hide" || what == "off" { e.showSequence = false; return CommandOutput("sequence hidden") }
                let s = e.structureSequence()
                guard !s.chains.isEmpty else { throw CommandError("this structure has no protein or nucleic acid chains") }
                switch what {
                case "show", "on":
                    e.showSequence = true
                    return CommandOutput(s.chains.map { "chain \($0.id.isEmpty ? "–" : $0.id): \($0.count) residues\($0.name.isEmpty ? "" : ", \($0.name)")" }.joined(separator: "\n"))
                case "fasta":
                    let only = inv.arguments.dropFirst().first
                    let chains = only.map { id in s.chains.filter { $0.id.uppercased() == id.uppercased() } } ?? s.chains
                    guard !chains.isEmpty else { throw CommandError("no chain \(only ?? "") (there is \(s.chains.map(\.id).joined(separator: ", ")))") }
                    let text = s.fasta(source: s.entryID.isEmpty ? e.tableName : s.entryID, chains: chains)
                    return CommandOutput(text.trimmingCharacters(in: .newlines), value: .text(text))
                case "find" where inv.arguments.count > 1:
                    let text = inv.arguments.dropFirst().joined(separator: " ")
                    guard let hits = s.find(number: text) ?? s.find(motif: text) else { throw CommandError("'\(text)' is no motif") }
                    e.showSequence = true
                    e.sequenceFind = text
                    guard !hits.isEmpty else { throw CommandError("no match for \(text)") }
                    e.selection = Set(hits.flatMap { h in s.chains[h.chain].cells[h.start..<(h.start + h.length)].filter { $0.group >= 0 }.flatMap { s.residues.atoms[$0.group] } })
                    let list = hits.prefix(20).map { h in
                        let c = s.chains[h.chain]
                        return "\(c.id.isEmpty ? "" : c.id + ":")\(c.cells[h.start].number) \(String(c.cells[h.start..<(h.start + h.length)].map(\.letter)))"
                    }
                    return CommandOutput("\(hits.count) match\(hits.count == 1 ? "" : "es"): \(list.joined(separator: ", "))\(hits.count > 20 ? ", …" : "")")
                default: throw CommandError("usage: sequence [show|hide|fasta [chain]|find <motif or number>]")
                }
            }
        })
        register(CommandDefinition(name: "ligand", aliases: ["ligands"], usage: "ligand [list | diagram [name] | close]",
                                   summary: "Ligands of a structure, and the 2D diagram of what one touches: ligand diagram JZ4, ligand diagram HEM 142 A.") { inv in
            try onEditor(inv) { e in
                let what = inv.arguments.first?.lowercased() ?? "list"
                if what == "close" || what == "off" { LigandDiagramWindow.close(e); return CommandOutput("ligand diagram closed") }
                let s = e.structureSequence(), list = LigandDiagram.choices(s, in: e.molecule)
                func line(_ l: StructureSequence.Ligand) -> String {
                    "\(s.residues.label(l.group))  \(s.residues.atoms[l.group].count) atoms\(l.compound.map { ", \($0)" } ?? "")"
                }
                switch what {
                case "list":
                    guard !list.isEmpty else { throw CommandError("the structure has no ligand") }
                    return CommandOutput(list.map(line).joined(separator: "\n"))
                case "diagram", "show":
                    let name = inv.arguments.dropFirst().joined(separator: " ")
                    var group: Int?
                    if !name.isEmpty {
                        group = LigandDiagram.resolve(name, s.residues, among: list.map(\.group) + s.residues.name.indices.filter { !s.residues.water[$0] })
                        if group == nil { throw CommandError("no ligand '\(name)'\(list.isEmpty ? "" : " (there is \(list.prefix(12).map { s.residues.label($0.group) }.joined(separator: ", ")))")") }
                    }
                    guard let k = group ?? LigandDiagramModel.preferred(e, s, list) else { throw CommandError("the structure has no ligand") }
                    let d: LigandDiagram
                    do { d = try LigandDiagram(e.molecule, sequence: s, group: k) } catch let r as LigandDiagram.Refusal { throw CommandError(r.description) }
                    LigandDiagramWindow.show(e, group: k)
                    let rows = d.contacts.map { c in
                        String(format: "%@  %@  %.2f Å", LigandDiagram.title(c.contact.kind), d.nodes[c.node].label, c.contact.distance)
                    }
                    return CommandOutput(([line(.init(group: k, compound: d.compound))] + (rows.isEmpty ? ["no contacts within the distances used"] : rows)).joined(separator: "\n"))
                default: throw CommandError("usage: ligand [list | diagram [name] | close]")
                }
            }
        })
    }
}
