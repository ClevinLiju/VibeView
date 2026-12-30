import Foundation
import MolCore

// `inchi`, `stereo` and `isotope`.
//
// Hydrogens and the inversion of a centre need MolBuild (not a dependency of MolCommand): contexts that have them adopt
// `IdentityCommandHost`.

public protocol IdentityCommandHost: AnyObject {
    /// InChI and key of the structure, with hydrogens added where it has none.
    func inchi() throws -> InChI.Result
    /// Stereocentres and double bonds of the structure with their CIP labels.
    func stereoLabels() -> CIP.Labels
    /// Shows the labels in the view and in the 2D drawing.
    func showStereoLabels(_ on: Bool)
    /// Inverts a stereocentre (0-based) as one undoable edit. Returns what to add to the message.
    func invertCenter(_ atom: Int) throws -> String?
}

extension CommandRegistry {
    private static func host(_ inv: CommandInvocation) throws -> IdentityCommandHost {
        guard let h = inv.context as? IdentityCommandHost else { throw CommandError("not available here") }
        return h
    }

    static let inchiCommand = CommandDefinition(
        name: "inchi", aliases: ["inchikey"], usage: "inchi",
        summary: "Print the structure's standard InChI and InChIKey, worked out on this computer."
    ) { inv in
        guard inv.arguments.isEmpty else { throw CommandError("usage: inchi  (smiles 'InChI=…' builds a structure from an InChI)") }
        let r = try host(inv).inchi()
        return CommandOutput([r.inchi, r.key].map { CommandMessage(.info, $0) } + (r.note.map { [CommandMessage(.warning, $0)] } ?? []), value: .text(r.inchi))
    }

    static let stereoCommand = CommandDefinition(
        name: "stereo", aliases: ["cip"], usage: "stereo [labels on|off | invert <atom>]",
        summary: "List the stereocentres (R/S) and double bonds (E/Z), show their labels in the view, or invert a centre."
    ) { inv in
        let usage = "usage: stereo [labels on|off | invert <atom>]", words = inv.arguments.map { $0.lowercased() }
        let host = try host(inv), m = inv.context.molecule
        switch words.first {
        case nil:
            guard !m.atoms.isEmpty else { throw CommandError("no structure") }
            let lines = stereoLines(host.stereoLabels(), in: m)
            return CommandOutput((lines.isEmpty ? ["no stereocentres or double bonds with a configuration"] : lines).map { CommandMessage(.info, $0) },
                                 value: .text(lines.joined(separator: "\n")))
        case "labels", "label", "on", "off":
            let word = words[0] == "on" || words[0] == "off" ? words[0] : words.count == 2 ? words[1] : ""
            guard word == "on" || word == "off", words.count <= 2 else { throw CommandError(usage) }
            host.showStereoLabels(word == "on")
            return CommandOutput("stereo labels \(word)")
        case "invert":
            let atoms = words.count > 1 ? try inv.atoms(Array(inv.arguments.dropFirst())) : inv.context.selection
            guard atoms.count == 1, let c = atoms.first else { throw CommandError("name or select one stereocentre: stereo invert <atom>") }
            let note = try host.invertCenter(c)
            let now = host.stereoLabels().centers.first { $0.atom == c }?.label
            return CommandOutput("inverted \(Elements.symbol(m.atoms[c].atomicNumber))\(c + 1)" + (now.map { ", now \($0.rawValue)" } ?? "") + (note.map { ". \($0)" } ?? ""))
        default: throw CommandError(usage)
        }
    }

    /// "C2  R", "C3=C4  E"; "?" where the rules don't decide.
    public static func stereoLines(_ s: CIP.Labels, in m: Molecule) -> [String] {
        func name(_ i: Int) -> String { "\(Elements.symbol(m.atoms[i].atomicNumber))\(i + 1)" }
        func text(_ l: CIP.Label?) -> String { l?.rawValue ?? "? (the CIP rules in VibeView don't decide)" }
        return s.centers.map { "\(name($0.atom))  \(text($0.label))" } + s.doubleBonds.map { "\(name($0.a))=\(name($0.b))  \(text($0.label))" }
    }

    static let isotopeCommand = CommandDefinition(
        name: "isotope", aliases: [], usage: "isotope <atoms> <mass number|off>",
        summary: "Give atoms a stated isotope (isotope H 2 for deuterium, isotope 3 13 for carbon-13), or the natural mixture again."
    ) { inv in
        guard inv.arguments.count > 1, let word = inv.arguments.last?.lowercased() else { throw CommandError("usage: isotope <atoms> <mass number|off>") }
        let atoms = try inv.atoms(Array(inv.arguments.dropLast()))
        guard !atoms.isEmpty else { throw CommandError("no atoms given") }
        let mass: Int?
        switch word {
        case "off", "natural": mass = nil
        case "d", "t": mass = word == "d" ? 2 : 3
        default:
            guard let n = Int(word) else { throw CommandError("'\(word)' is not a mass number") }
            mass = n
        }
        var m = inv.context.molecule
        try m.setIsotope(mass, atoms: atoms)
        inv.context.setMolecule(m, actionName: "Set Isotope")
        return CommandOutput("\(mass.map { "isotope \($0)" } ?? "natural isotopes") on \(atoms.count) atom(s)", value: .atoms(atoms))
    }
}
