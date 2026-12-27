import Foundation
import MolCore

// `smiles` and `draw` (macOS FeatureCommands.swift). `smiles` prints the structure's SMILES (canonical, with @/@@ and
// / \ read from the 3D coordinates); `smiles 'SMILES' [replace|new|layer]` builds a 3D structure offline (SMILES3D:
// 2D depiction lifted and relaxed with UFF, stereo kept). `draw` shows the 2D Structure panel, `draw edit` opens the
// 2D sketch editor, `draw 'SMILES'` opens the editor with that SMILES, and `draw file.svg|cdxml|mol ['SMILES']
// [numbers] [mono]` saves a 2D skeletal drawing.
//
// Building needs MolBuild (not a dependency of MolCommand): contexts that support it adopt `SMILESCommandHost`.

/// Where `smiles 'SMILES' <target>` puts the built structure.
public enum SMILESBuildTarget: String, Sendable, CaseIterable { case replace, new, layer }

/// What `draw` asks the front end to show.
public enum DrawingPanelRequest: Sendable, Equatable {
    /// The 2D Structure panel.
    case panel
    /// The 2D sketch editor, starting from the structure.
    case editStructure
    /// The 2D sketch editor, starting from a SMILES.
    case editSMILES(String)
}

/// Contexts that can build 3D structures from SMILES and show the 2D drawing UI.
public protocol SMILESCommandHost: AnyObject {
    /// SMILES → 3D (hydrogens added, stereo kept). Throws `CommandError` for invalid SMILES.
    func buildFromSMILES(_ smiles: String) throws -> Molecule
    /// Puts a built structure into a new document or a layer (`replace` goes through `setMolecule`).
    func placeBuiltStructure(_ m: Molecule, target: SMILESBuildTarget, name: String) throws
    func showDrawing(_ request: DrawingPanelRequest)
}

extension CommandRegistry {
    /// SMILES of a structure as the 2D panel shows it: canonical, stereo from 3D (non-canonical over 2000 atoms).
    public static func structureSMILES(_ m: Molecule) -> String {
        m.atoms.count <= 2000 ? SMILES.canonical(m) : SMILES.write(m, stereo: false)
    }

    static let smilesCommand = CommandDefinition(
        name: "smiles", aliases: [], usage: "smiles ['SMILES' [replace|new|layer]]",
        summary: "Print the structure's SMILES, or build a 3D structure from one offline (quote SMILES that contain \\ or spaces)."
    ) { inv in
        guard let smi = inv.arguments.first else {
            let m = inv.context.molecule
            guard !m.atoms.isEmpty else { throw CommandError("no structure") }
            let s = structureSMILES(m)
            return CommandOutput(s, value: .text(s))
        }
        let word = inv.arguments.dropFirst().first?.lowercased() ?? "replace"
        guard let target = SMILESBuildTarget(rawValue: word) else {
            throw CommandError("where to put it: replace, new or layer (got '\(word)')")
        }
        guard let host = inv.context as? SMILESCommandHost else { throw CommandError("building from SMILES is not available here") }
        let m = try host.buildFromSMILES(smi)
        switch target {
        case .replace:
            inv.context.setMolecule(m, actionName: "Structure from SMILES")
            inv.context.fitView()
        case .new, .layer:
            try host.placeBuiltStructure(m, target: target, name: smi)
        }
        let whereText = target == .replace ? "" : target == .new ? " in a new document" : " as a layer"
        return CommandOutput("built \(m.formula) (\(m.atoms.count) atoms, UFF geometry\(whereText); run xtb for a real one)",
                             value: .text(m.formula))
    }

    static let drawCommand = CommandDefinition(
        name: "draw", aliases: ["depict"], usage: "draw [edit | 'SMILES' | file.svg|cdxml|mol ['SMILES'] [numbers] [mono]]",
        summary: "Show the 2D structure panel, open the 2D editor (edit, or with a SMILES), or save a 2D skeletal drawing."
    ) { inv in
        var args = inv.arguments
        let numbers = args.contains("numbers"); args.removeAll { $0 == "numbers" }
        let mono = args.contains("mono"); args.removeAll { $0 == "mono" }
        let host = inv.context as? SMILESCommandHost
        guard let first = args.first else {
            guard let host else { throw CommandError("the 2D panel is not available here") }
            host.showDrawing(.panel)
            return CommandOutput("2D panel shown")
        }
        if first.lowercased() == "edit" {
            guard let host else { throw CommandError("the 2D editor is not available here") }
            host.showDrawing(.editStructure)
            return CommandOutput("2D editor open\(inv.context.molecule.atoms.isEmpty ? "" : " with the structure")")
        }
        if !first.contains("."), (try? SMILES.parse(first)) != nil {
            guard let host else { throw CommandError("the 2D editor is not available here") }
            host.showDrawing(.editSMILES(first))
            return CommandOutput("drawing \(first) (Render 3D to use it)")
        }
        let url = inv.url(first)
        let ext = url.pathExtension.lowercased()
        guard ["svg", "cdxml", "mol"].contains(ext) else {
            throw CommandError(ext.isEmpty ? "usage: \(drawCommandUsage)" : "draw saves .svg, .cdxml or .mol (for PNG use Save image in the 2D panel)")
        }
        try inv.context.checkWrite(url)
        let d: Depiction
        if args.count > 1 {
            do { d = try Depictor.depict(smiles: args[1]) } catch { throw CommandError("not a valid SMILES: \(error)") }
        } else {
            let m = inv.context.molecule
            guard !m.atoms.isEmpty else { throw CommandError("no structure to draw") }
            guard m.atoms.filter({ $0.atomicNumber > 1 }).count <= 300 else { throw CommandError("too large to draw in 2D (limit 300 heavy atoms)") }
            d = Depictor.depict(SMILES.identificationCopy(m))
        }
        let text: String
        switch ext {
        case "cdxml": text = d.cdxml()
        case "mol": text = d.molfile2D()
        default:
            var o = StructureDrawing.SVGOptions()
            o.colorByElement = !mono
            text = StructureDrawing(d, options: .init(atomNumbers: numbers)).svg(o)
        }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
            throw CommandError("could not save the drawing: \(error.localizedDescription)")
        }
        return CommandOutput("saved \(url.path)", value: .text(url.path))
    }

    static let drawCommandUsage = "draw [edit | 'SMILES' | file.svg|cdxml|mol ['SMILES'] [numbers] [mono]]"
}
