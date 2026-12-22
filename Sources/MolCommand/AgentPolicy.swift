import Foundation

/// What AI agents may run through the agent pipe in View & Build mode (Edit ▸ AI Agents ▸ Agents can; Full control
/// allows everything). Names go through the registry, so aliases and unique prefixes are caught too. On Windows the
/// main process asks the engine for this (`command.agentRefusal`, windows/main/agent-server.js) before a request
/// reaches the window.
public enum AgentCommandPolicy {
    /// Commands refused outright, with what they do.
    static let refused: [String: String] = [
        "save": "writes files", "export": "writes files", "convert": "writes files",
        "xtb": "starts a calculation", "close": "closes windows", "ls": "lists folders",
    ]
    /// The 2D files `draw` writes (draw, draw flat|edit|tilt and draw 'SMILES' only drive the 2D panel).
    static let drawingExtensions: Set<String> = ["svg", "png", "pdf", "cdxml", "mol"]

    /// Why `line` isn't allowed in View & Build mode, or nil when it is. Lines that don't parse are left to the executor.
    public static func viewAndBuildRefusal(_ line: String, registry: CommandRegistry) -> String? {
        guard let cmds = try? CommandTokenizer.parse(line) else { return nil }
        for c in cmds {
            let name = registry.lookup(c.name)?.name ?? c.name.lowercased()
            var reason = refused[name]
            switch name {
            case "draw":
                // As the command reads it: numbers and mono are flags, the first other word is the file (or a mode or SMILES).
                if let file = c.arguments.first(where: { $0 != "numbers" && $0 != "mono" }),
                   drawingExtensions.contains((file as NSString).pathExtension.lowercased()) { reason = "writes files" }
            case "orbital":
                // 'orbital path' runs xtb, ORCA or Gaussian at every frame.
                if c.arguments.first?.lowercased() == "path", c.arguments.dropFirst().first?.lowercased() != "off" {
                    reason = "starts calculations"
                }
            case "autoopt":
                // Turning it off is fine. On runs ORCA (SURFF) after every edit; uff/surff changes the saved force field.
                if !(c.arguments.count == 1 && ["off", "0", "false"].contains(c.arguments[0].lowercased())) {
                    reason = "starts auto-optimise or changes its force field"
                }
            default:
                break
            }
            if let reason {
                return "'\(c.raw)' \(reason), which agents can't do in View & Build mode. "
                    + "The user can allow it in VibeView: Edit > AI Agents… > Agents can: Full control."
            }
        }
        return nil
    }
}
