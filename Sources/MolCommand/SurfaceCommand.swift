import Foundation
import MolCore

// `surface [ses|sas|vdw|off] [element|chain|hydrophobicity|charge|uniform] [solid|transparent|mesh|dots] [selection|all]
// [probe=<Å>]` (macOS FeatureCommands.swift `surface`): shows a molecular surface. The front end owns the surface
// settings and computes it (analysis.molecularSurface); the command only checks the options and passes them on.
// Contexts that can show a surface adopt `SurfaceCommandHost`.

/// What `surface` asks the view to do. nil fields keep what the window already shows (or the Settings defaults).
public struct SurfaceDisplayRequest: Sendable, Equatable {
    public var off = false
    public var kind: String?          // ses | sas | vdw
    public var colouring: String?     // uniform | element | chain | hydrophobicity | charge
    public var mode: String?          // solid | transparent | wireframe | points
    public var probe: Double?
    /// Atoms (0-based) for a selection-only surface; `wholeStructure` = back to every atom.
    public var atoms: [Int]?
    public var wholeStructure = false
    public init() {}
}

public protocol SurfaceCommandHost: AnyObject {
    /// True when the structure has atomic charges to colour the surface by.
    var hasAtomicCharges: Bool { get }
    func showSurface(_ request: SurfaceDisplayRequest)
}

extension CommandRegistry {
    static let surfaceCommand = CommandDefinition(
        name: "surface", aliases: ["molsurface"],
        usage: "surface [ses|sas|vdw|off] [element|chain|hydrophobicity|charge|uniform] [solid|transparent|mesh|dots] [selection|all] [probe=<Å>]",
        summary: "Show a molecular surface: solvent excluded (ses, default), solvent accessible (sas) or van der Waals (vdw), coloured by element, chain, hydrophobicity, electrostatics from the atomic charges, or one colour."
    ) { inv in
        guard let host = inv.context as? SurfaceCommandHost else { throw CommandError("molecular surfaces are not available here") }
        let args = inv.arguments.map { $0.lowercased() }
        var r = SurfaceDisplayRequest()
        if args.first == "off" || args.first == "hide" {
            r.off = true
            host.showSurface(r)
            return CommandOutput("surface off")
        }
        guard !inv.context.molecule.atoms.isEmpty else { throw CommandError("no atoms") }
        for a in args {
            switch a {
            case "ses", "molecular", "connolly": r.kind = "ses"
            case "sas", "accessible": r.kind = "sas"
            case "vdw", "vanderwaals": r.kind = "vdw"
            case "element", "elements": r.colouring = "element"
            case "chain", "chains", "molecule": r.colouring = "chain"
            case "hydrophobicity", "hydropathy", "hydrophobic": r.colouring = "hydrophobicity"
            case "charge", "charges", "esp", "electrostatics", "potential":
                guard host.hasAtomicCharges else { throw CommandError("no atomic charges here (open an output that reports them)") }
                r.colouring = "charge"
            case "uniform", "plain", "white": r.colouring = "uniform"
            case "solid": r.mode = "solid"
            case "transparent", "glass": r.mode = "transparent"
            case "mesh", "wire", "wireframe": r.mode = "wireframe"
            case "dots", "points": r.mode = "points"
            case "selection", "selected":
                guard !inv.context.selection.isEmpty else { throw CommandError("nothing selected") }
                r.atoms = inv.context.selection.sorted()
            case "all": r.wholeStructure = true
            case "on", "show": break
            default:
                if a.hasPrefix("probe="), let p = Double(a.dropFirst(6)), (0...5).contains(p) { r.probe = p; continue }
                throw CommandError("surface: unknown option '\(a)'")
            }
        }
        host.showSurface(r)
        let titles = ["ses": "Solvent excluded", "sas": "Solvent accessible", "vdw": "Van der Waals"]
        let colours = ["uniform": "single colour", "element": "element", "chain": "chain / molecule",
                       "hydrophobicity": "hydrophobicity", "charge": "electrostatics (charges)"]
        var msg = "\(r.kind.flatMap { titles[$0] } ?? "Molecular") surface"
        if let c = r.colouring { msg += ", coloured by \(colours[c] ?? c)" }
        if let n = r.atoms?.count { msg += " around \(n) selected atom\(n == 1 ? "" : "s")" }
        return CommandOutput(msg)
    }
}
