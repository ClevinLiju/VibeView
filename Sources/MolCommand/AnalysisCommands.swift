import Foundation
import MolCore

// `dipole`, `esp extrema`, `cube` and `clip`: what the Results panel and the Display panel do, from the console.
// Contexts that can do them adopt `AnalysisCommandHost`.

/// What `clip` asks of the view. nil fields keep what is set.
public struct ClipRequest: Sendable, Equatable {
    public var on: Bool? = nil
    /// "view" (faces the viewer), "x", "y" or "z".
    public var axis: String? = nil
    /// Å from the middle of the structure.
    public var position: Double? = nil
    public var flip = false
    public init() {}
}

public protocol AnalysisCommandHost: AnyObject {
    /// nil prints only.
    func showDipole(_ show: Bool?) throws -> [String]
    func showESPExtrema(_ show: Bool, isovalue: Double?) throws -> [String]
    /// `what`: the words after the file name (homo, 5, total, spin, esp, elf, volume <name>); none saves what is shown.
    func saveCube(to url: URL, what: [String]) throws -> String
    /// scaleA·a + scaleB·b, or scaleA·a without b. Adds the volume to the document; returns what was done.
    func combineCubes(_ a: String, _ scaleA: Double, _ b: String?, _ scaleB: Double) throws -> String
    var volumeNames: [String] { get }
    func clip(_ request: ClipRequest) throws -> String
}

extension CommandRegistry {
    private static func host(_ inv: CommandInvocation) throws -> AnalysisCommandHost {
        guard let h = inv.context as? AnalysisCommandHost else { throw CommandError("not available here") }
        return h
    }

    private static func lines(_ l: [String]) -> CommandOutput { CommandOutput(l.map { CommandMessage(.info, $0) }, value: .text(l.joined(separator: "\n"))) }

    static let dipoleCommand = CommandDefinition(
        name: "dipole", usage: "dipole [show|hide]",
        summary: "The dipole moment (debye); show draws it as an arrow from the negative to the positive side."
    ) { inv in
        let show: Bool?
        switch inv.arguments.first?.lowercased() {
        case nil: show = nil
        case "show", "on": show = true
        case "hide", "off": show = false
        default: throw CommandError("usage: dipole [show|hide]")
        }
        return lines(try host(inv).showDipole(show))
    }

    static let espCommand = CommandDefinition(
        name: "esp", usage: "esp extrema [on|off] [<isovalue>]",
        summary: "Minima and maxima of the electrostatic potential on the density surface (kcal/mol), marked in the view: lone pairs, acidic hydrogens, σ-holes."
    ) { inv in
        var args = inv.arguments.map { $0.lowercased() }
        guard ["extrema", "extremes", "minima", "maxima"].contains(args.first) else { throw CommandError("usage: esp extrema [on|off] [<isovalue>] (the mapped surface: density esp)") }
        args.removeFirst()
        var show = true
        if let a = args.first, ["on", "show", "off", "hide"].contains(a) { show = a == "on" || a == "show"; args.removeFirst() }
        guard args.count <= 1 else { throw CommandError("usage: esp extrema [on|off] [<isovalue>]") }
        return lines(try host(inv).showESPExtrema(show, isovalue: try densityIsovalue(args.first)))
    }

    static let cubeUsage = "cube save <file.cube> [homo|lumo|<n>|total|spin|esp|elf|volume <name>] | cube subtract|add <a> <b> [<scale of a> <scale of b>] | cube scale <a> <factor> | cube list"

    static let cubeCommand = CommandDefinition(
        name: "cube", usage: cubeUsage,
        summary: "Save an orbital, a density or the potential as a Gaussian cube file, or subtract, add and scale volumes on the same grid (files, or volumes of this document)."
    ) { inv in
        let h = try host(inv), args = inv.arguments
        func number(_ s: String) throws -> Double {
            guard let v = Double(s), v.isFinite, v != 0 else { throw CommandError("'\(s)' is not a scale factor") }
            return v
        }
        switch args.first?.lowercased() {
        case "save", "write":
            guard args.count >= 2 else { throw CommandError("usage: cube save <file.cube> [what]") }
            var url = inv.url(args[1])
            if url.pathExtension.isEmpty { url = url.appendingPathExtension("cube") }
            guard ["cube", "cub"].contains(url.pathExtension.lowercased()) else { throw CommandError("cube files are named .cube or .cub") }
            return CommandOutput(try h.saveCube(to: url, what: Array(args.dropFirst(2))))
        case "subtract", "minus", "difference", "add", "plus":
            guard args.count == 3 || args.count == 5 else { throw CommandError("usage: cube \(args[0]) <a> <b> [<scale of a> <scale of b>]") }
            let sign: Double = ["add", "plus"].contains(args[0].lowercased()) ? 1 : -1
            let (sa, sb) = args.count == 5 ? (try number(args[3]), try number(args[4])) : (1, 1)
            return CommandOutput(try h.combineCubes(args[1], sa, args[2], sign * sb))
        case "scale":
            guard args.count == 3 else { throw CommandError("usage: cube scale <a> <factor>") }
            return CommandOutput(try h.combineCubes(args[1], try number(args[2]), nil, 0))
        case "list", nil:
            return CommandOutput(h.volumeNames.isEmpty ? "no volumes in this document" : "volumes: " + h.volumeNames.joined(separator: ", "))
        default: throw CommandError("usage: " + cubeUsage)
        }
    }

    static let clipCommand = CommandDefinition(
        name: "clip", usage: "clip [on|off] [view|x|y|z] [<Å from the middle>] [flip]",
        summary: "Cut the scene open along a plane, facing you (view) or across the X, Y or Z axis; flip shows the other half."
    ) { inv in
        var r = ClipRequest()
        for a in inv.arguments.map({ $0.lowercased() }) {
            switch a {
            case "on", "show": r.on = true
            case "off", "hide": r.on = false
            case "view", "x", "y", "z": r.axis = a
            case "flip": r.flip = true
            default:
                guard let v = Double(a), v.isFinite, abs(v) < 100_000 else { throw CommandError("usage: clip [on|off] [view|x|y|z] [<Å from the middle>] [flip]") }
                r.position = v
            }
        }
        if r.on == nil { r.on = true }
        return CommandOutput(try host(inv).clip(r))
    }
}
