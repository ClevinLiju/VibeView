import Foundation
import MolCore

// `disorder [major|all|<component>] [in <assembly>]` and `ellipsoids [on|off] [50%]`: crystal structures with alternative
// positions (MolCore Disorder.swift) and thermal ellipsoids (Displacement.swift). Contexts that draw ellipsoids adopt
// `EllipsoidCommandHost`.

public protocol EllipsoidCommandHost: AnyObject {
    /// `probability` 0…1; nil: as it is.
    func showEllipsoids(_ on: Bool, probability: Double?) throws
}

public enum DisorderText {
    static func percent(_ o: Double?) -> String { o.map { " \(Int(($0 * 100).rounded())) %" } ?? "" }

    /// "major components shown", "every component shown, minor ones faded", with the atoms left out.
    public static func summary(_ m: Molecule) -> String {
        guard let d = m.disorder else { return "no disorder" }
        let shown = d.shown, n = d.assemblies.count
        let what: String
        if shown.allSatisfy({ $0.allSatisfy { $0 } }) { what = "every component shown" }
        else if zip(shown, d.assemblies).allSatisfy({ s, a in s.enumerated().allSatisfy { $0.element == ($0.offset == a.major) } }) { what = "the major component of \(n == 1 ? "the assembly" : "each of \(n) assemblies") shown" }
        else { what = "chosen components shown" }
        return "\(what): \(m.atoms.count) atoms, \(m.formula)" + (d.hidden.isEmpty ? "" : "; \(d.hidden.count) atoms of other components left out")
    }

    static func list(_ m: Molecule) -> [String] {
        guard let d = m.disorder else { return [] }
        let shown = d.shown
        return d.assemblies.enumerated().map { k, a in
            "\(k + 1)  \(a.name)\(a.sites.isEmpty ? "" : " (\(a.sites))"): "
                + a.components.enumerated().map { "\(shown[k][$0] ? "* " : "")\($0 + 1) \($1.name)\(percent($1.occupancy))" }.joined(separator: " | ")
        } + ["* shown. \(summary(m)). Formula and exports cover the atoms shown."]
    }
}

extension CommandRegistry {
    static let disorderCommand = CommandDefinition(
        name: "disorder", aliases: ["altloc"], usage: "disorder [major|all|<component>] [in <assembly>]",
        summary: "Alternative positions in a crystal structure: list them, show the major component, all, or another one (disorder 2 in 1)."
    ) { inv in
        let m = inv.context.molecule
        guard let d = m.disorder else { throw CommandError("this structure has no alternative positions (disorder groups in a CIF, altLoc in a PDB file)") }
        var args = inv.arguments
        guard !args.isEmpty, args[0].lowercased() != "list" else { return CommandOutput(DisorderText.list(m).map { CommandMessage(.info, $0) }) }
        var assembly: Int?
        if let at = args.firstIndex(where: { $0.lowercased() == "in" }) {
            let name = args[(at + 1)...].joined(separator: " ").lowercased()
            if let n = Int(name), d.assemblies.indices.contains(n - 1) { assembly = n - 1 }
            else { assembly = d.assemblies.firstIndex { $0.name.lowercased() == name || $0.name.lowercased().split(separator: " ").last.map(String.init) == name } }
            guard assembly != nil else { throw CommandError("no assembly '\(name)' (disorder lists them)") }
            args = Array(args[..<at])
        }
        guard !args.isEmpty else { throw CommandError("usage: disorder [major|all|<component>] [in <assembly>]") }
        let what = args.joined(separator: " ").lowercased()
        let out: Molecule
        switch what {
        case "major", "main": out = m.showing(.major, assembly: assembly)
        case "all": out = m.showing(.all, assembly: assembly)
        default:
            var want = d.shown, found = false
            for (k, a) in d.assemblies.enumerated() where assembly == nil || assembly == k {
                guard let c = a.components.firstIndex(where: { $0.name.lowercased() == what }) ?? Int(what).flatMap({ a.components.indices.contains($0 - 1) ? $0 - 1 : nil }) else { continue }
                want[k] = a.components.indices.map { $0 == c }
                found = true
            }
            guard found else { throw CommandError("no component '\(what)' (disorder lists them)") }
            out = m.showing(want)
        }
        if out != m { inv.context.setMolecule(out, actionName: "Show Disorder Components") }
        return CommandOutput(DisorderText.summary(out))
    }

    static let ellipsoidsCommand = CommandDefinition(
        name: "ellipsoids", aliases: ["ortep", "adp"], usage: "ellipsoids [on|off] [<probability>%]",
        summary: "Thermal ellipsoids of a crystal structure, at 50 % probability unless another is given (ellipsoids 30%)."
    ) { inv in
        guard let host = inv.context as? EllipsoidCommandHost else { throw CommandError("ellipsoids can't be drawn here") }
        var on = true, probability: Double?
        for a in inv.arguments {
            switch a.lowercased() {
            case "on", "show": on = true
            case "off", "hide": on = false
            case let s:
                guard let v = Double(s.hasSuffix("%") ? String(s.dropLast()) : s), v >= 1, v <= 99 else { throw CommandError("ellipsoids: '\(a)' is not a probability from 1 to 99 %") }
                probability = v / 100
            }
        }
        guard on else { try host.showEllipsoids(false, probability: nil); return CommandOutput("ellipsoids off") }
        let u = inv.context.molecule.atoms.compactMap(\.displacement)
        guard !u.isEmpty else { throw CommandError("this structure has no displacement parameters (a CIF with Uij, a PDB file with ANISOU)") }
        try host.showEllipsoids(true, probability: probability)
        let tensors = u.filter { $0.count == 6 }.count, bad = u.filter { Displacement.axes($0) == nil }.count
        var out = [CommandMessage(.info, "ellipsoids\(probability.map { " at \(String(format: "%g", $0 * 100)) %" } ?? ""): \(tensors) anisotropic atoms, \(u.count - tensors) isotropic")]
        if bad > 0 { out.append(CommandMessage(.warning, "\(bad) \(bad == 1 ? "atom has a tensor that is" : "atoms have tensors that are") not positive definite: marked NPD, no ellipsoid")) }
        return CommandOutput(out)
    }
}
