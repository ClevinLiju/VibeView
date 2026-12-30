import Foundation
import MolCore

// `complex`, `build` and `solvate`: metal complexes, peptides and DNA from a sequence, and solvent around the structure.
// The builders are in MolBuild (not a dependency of MolCommand): contexts that have them adopt `StructureBuildHost`.

public protocol StructureBuildHost: AnyObject {
    /// Builds what a command's arguments ask for. Throws `CommandError` when they are wrong.
    func buildStructure(_ command: String, _ arguments: [String]) throws -> (molecule: Molecule, actionName: String, message: String)
}

extension CommandRegistry {
    static let buildCommands: [CommandDefinition] = [
        ("complex", "complex <geometry> <metal><charge> <ligand>[*n]... [isomer=n]",
         "Build a metal complex, e.g. complex octahedral Co3+ en*3. complex list shows the geometries and ligands."),
        ("build", "build peptide <sequence> [alpha|310|beta|ppii|extended] [D] [start=charged|neutral|acetyl] [end=charged|neutral|methylamide] | build dna <sequence> [single]",
         "Build a peptide or B-DNA from its one-letter sequence."),
        ("solvate", "solvate <solvent> [padding=Å | edge=Å | count=n | shell=Å] [distance=Å] [seed=n]",
         "Put solvent around the structure at the liquid's density: a starting packing, not equilibrated."),
    ].map { name, usage, summary in
        CommandDefinition(name: name, usage: usage, summary: summary) { inv in
            guard !inv.arguments.isEmpty else { throw CommandError("usage: \(usage)") }
            guard let host = inv.context as? StructureBuildHost else { throw CommandError("building is not available here") }
            if name == "complex", inv.arguments == ["list"] { return CommandOutput(try host.buildStructure(name, inv.arguments).message) }
            let r = try host.buildStructure(name, inv.arguments)
            inv.context.setMolecule(r.molecule, actionName: r.actionName)
            inv.context.fitView()
            return CommandOutput(r.message, value: .text(r.molecule.formula))
        }
    }
}
