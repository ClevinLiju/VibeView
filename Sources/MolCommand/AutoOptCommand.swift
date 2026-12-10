import Foundation

/// What `autoopt` needs from the app (Windows: EngineCommandContext; the front end runs the relaxation loop).
public protocol AutoOptimizeCommandHost: AnyObject {
    /// Turns auto-optimise on or off (nil: toggle) and/or saves the force field ("uff" or "surff"); returns the
    /// console message.
    func setAutoOptimize(_ on: Bool?, forceField: String?) throws -> String
}

extension CommandRegistry {
    /// Largest structure auto-optimise relaxes (the macOS clean-up limit).
    public static let autoOptimizeAtomLimit = 500

    static let autooptCommand = CommandDefinition(
        name: "autoopt", aliases: ["autooptimise", "autooptimize"], usage: "autoopt [on|off] [uff|surff]",
        summary: "Relax the structure continuously while you edit (up to \(autoOptimizeAtomLimit) atoms): SURFF with ORCA 7 "
            + "(options in Settings ▸ Auto-Optimise), otherwise UFF; uff or surff picks one. Undo takes back the whole relaxation."
    ) { inv in
        guard let host = inv.context as? AutoOptimizeCommandHost else { throw CommandError("auto-optimise is not available here") }
        var args = inv.arguments.map { $0.lowercased() }
        var forceField: String?
        if let ff = args.first(where: { $0 == "uff" || $0 == "surff" }) {
            forceField = ff
            args.removeAll { $0 == ff }
            if args.isEmpty { args = ["on"] }
        }
        guard args.count <= 1 else { throw CommandError("usage: autoopt [on|off] [uff|surff]") }
        var on: Bool?
        if let a = args.first {
            switch a {
            case "on", "1", "true": on = true
            case "off", "0", "false": on = false
            default: throw CommandError("usage: autoopt [on|off] [uff|surff]")
            }
        }
        return CommandOutput(try host.setAutoOptimize(on, forceField: forceField))
    }
}
