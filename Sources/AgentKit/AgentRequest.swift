import Foundation

/// An error reported to the agent as {"error": {"code", "message"}}. Codes match the macOS app
/// (`bad_request`, `no_window`, `bad_smiles`, `not_found`, `read_failed`, `render_failed`, `empty`, `bad_format`,
/// `unknown_method`, `unavailable`, `internal`); `vibeview-mcp` retries once on `no_window`.
public struct AgentFailure: Error, Equatable {
    public let code: String
    public let message: String
    public init(code: String, message: String) { self.code = code; self.message = message }
}

/// A validated agent request (the methods of Sources/VibeViewApp/Agents/AgentServer.swift).
public enum AgentRequest: Equatable {
    case ping
    case state
    case commands
    case run(command: String, window: Int?)
    case loadSmiles(smiles: String, target: Target, window: Int?)
    case open(path: String, asLayer: Bool, window: Int?)
    case screenshot(width: Int, height: Int?, window: Int?)
    case draw(smiles: String?, atomNumbers: Bool, window: Int?)
    case structure(format: String, window: Int?)

    public enum Target: String, Equatable { case replace, new, layer }

    /// Text formats of `structure` written by the app's file writers (3D).
    public static let fileFormats: Set<String> = ["xyz", "mol", "sdf", "pdb", "cml", "gjf", "com"]

    public var window: Int? {
        switch self {
        case .ping, .state, .commands: nil
        case .run(_, let w), .loadSmiles(_, _, let w), .open(_, _, let w), .screenshot(_, _, let w), .draw(_, _, let w),
             .structure(_, let w): w
        }
    }

    public static func parse(method: String, params p: [String: Any]) throws -> AgentRequest {
        let window = int(p["window"])
        switch method {
        case "ping": return .ping
        case "state": return .state
        case "commands": return .commands
        case "run":
            guard let line = p["command"] as? String, !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw AgentFailure(code: "bad_request", message: "give a command, e.g. \"layer list\"")
            }
            return .run(command: line, window: window)
        case "load_smiles":
            guard let smi = p["smiles"] as? String, !smi.isEmpty else { throw AgentFailure(code: "bad_request", message: "give a SMILES") }
            let t = (p["target"] as? String).flatMap(Target.init(rawValue:)) ?? .replace
            return .loadSmiles(smiles: smi, target: t, window: window)
        case "open":
            guard let path = p["path"] as? String, !path.isEmpty else { throw AgentFailure(code: "bad_request", message: "give a path") }
            return .open(path: (path as NSString).expandingTildeInPath, asLayer: bool(p["as_layer"]), window: window)
        case "screenshot":
            let w = min(max(int(p["width"]) ?? 1200, 64), 4096)
            let h = int(p["height"]).map { min(max($0, 64), 4096) }
            return .screenshot(width: w, height: h, window: window)
        case "draw":
            let s = (p["smiles"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return .draw(smiles: s, atomNumbers: bool(p["atom_numbers"]), window: window)
        case "structure":
            var fmt = ((p["format"] as? String) ?? "xyz").lowercased()
            if fmt == "chemdraw" { fmt = "cdxml" }
            guard fileFormats.contains(fmt) || ["smiles", "cdxml", "mol2d"].contains(fmt) else {
                throw AgentFailure(code: "bad_format", message: "formats: xyz, mol, sdf, pdb, cml, gjf, smiles, cdxml, mol2d")
            }
            return .structure(format: fmt, window: window)
        default:
            throw AgentFailure(code: "unknown_method", message: "unknown method \(method)")
        }
    }

    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double, d.rounded() == d { return Int(d) }
        if let n = v as? NSNumber { return n.intValue }
        return nil
    }
    static func bool(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return false
    }
}

public enum AgentWire {
    /// Decode one request line, run it and encode the reply line (no trailing newline).
    public static func reply(to line: Data, _ handle: (AgentRequest) throws -> Any) -> Data {
        var id: Any = NSNull()
        let body: [String: Any]
        do {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let method = obj["method"] as? String else {
                throw AgentFailure(code: "bad_request", message: "expected {\"id\", \"method\", \"params\"}")
            }
            id = obj["id"] ?? NSNull()
            let request = try AgentRequest.parse(method: method, params: obj["params"] as? [String: Any] ?? [:])
            body = ["id": id, "result": try handle(request)]
        } catch let f as AgentFailure {
            body = ["id": id, "error": ["code": f.code, "message": f.message]]
        } catch {
            body = ["id": id, "error": ["code": "internal", "message": "\(error)"]]
        }
        if let d = try? JSONSerialization.data(withJSONObject: body) { return d }
        return Data("{\"id\":null,\"error\":{\"code\":\"internal\",\"message\":\"the reply could not be encoded\"}}".utf8)
    }
}
