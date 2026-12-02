// Linux-only checks for the AI-agent plumbing (AgentKit) and the vibeview-mcp program built next to vibeview-check.
import Foundation
import Glibc
import AgentKit

private func tempSocketPath(_ tag: String) -> String {
    // sockaddr_un holds 107 bytes: keep test sockets short (under /tmp).
    "/tmp/vv-chk-\(getpid())-\(tag).sock"
}

/// A fake app: answers like AgentHandler with canned results, and records the methods it saw.
private final class FakeApp: @unchecked Sendable {
    let server: AgentSocketServer
    private let lock = NSLock()
    private var seen: [String] = []
    var methods: [String] { lock.lock(); defer { lock.unlock() }; return seen }

    private final class Ref: @unchecked Sendable { weak var app: FakeApp? }

    init(path: String) {
        let box = Ref()
        server = AgentSocketServer(path: path) { line in
            AgentWire.reply(to: line) { req in
                box.app?.record(req)
                switch req {
                case .state: return ["app": "VibeView", "windows": [["window": 0, "atoms": 3, "formula": "H2O"]]]
                case .run(let c, _): return ["success": c != "fail", "output": "ran \(c)"]
                case .commands: return ["commands": [["name": "help", "usage": "help", "summary": "List commands."]]]
                default: throw AgentFailure(code: "unavailable", message: "not in the fake")
                }
            }
        }
        box.app = self
    }
    func record(_ r: AgentRequest) {
        lock.lock(); defer { lock.unlock() }
        switch r {
        case .state: seen.append("state")
        case .run: seen.append("run")
        case .commands: seen.append("commands")
        default: seen.append("other")
        }
    }
}

private func mcpExecutable() -> String {
    URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("vibeview-mcp").path
}

/// Run vibeview-mcp with the given stdin lines and environment; returns its stdout lines.
private func runMCP(_ lines: [String], env extra: [String: String], args: [String] = []) throws -> [String] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: mcpExecutable())
    p.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["VIBEVIEW_APP"] = "/bin/false"      // never launch a real app from the checks
    for (k, v) in extra { env[k] = v }
    p.environment = env
    let input = Pipe(), output = Pipe()
    p.standardInput = input
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
    try p.run()
    input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    try input.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
}

private func json(_ s: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
}

extension Checks {
    static let agents: [Check] = [
        Check("agents.socketPath.linux") {
            let rt = FileManager.default.temporaryDirectory.path
            try expect(AgentSocketPath.resolve(environment: ["VIBEVIEW_SOCKET": "/x/y.sock"], home: "/home/u") == "/x/y.sock")
            try expect(AgentSocketPath.resolve(environment: ["XDG_RUNTIME_DIR": rt], home: "/home/u") == rt + "/VibeView/agent.sock")
            // A runtime dir that does not exist (or is relative) is ignored.
            try expect(AgentSocketPath.resolve(environment: ["XDG_RUNTIME_DIR": "/nonexistent-run"], home: "/home/u") == "/home/u/.local/share/VibeView/agent.sock")
            try expect(AgentSocketPath.resolve(environment: ["XDG_RUNTIME_DIR": "run"], home: "/home/u/") == "/home/u/.local/share/VibeView/agent.sock")
            try expect(AgentSocketPath.resolve(environment: ["XDG_DATA_HOME": "/d"], home: "/home/u") == "/d/VibeView/agent.sock")
            try expect(AgentSocketPath.maxLength == 107)
        },
        Check("agents.request.parse") {
            try expect(try AgentRequest.parse(method: "run", params: ["command": "layer list", "window": 1]) == .run(command: "layer list", window: 1))
            try expect(try AgentRequest.parse(method: "load_smiles", params: ["smiles": "CCO"]) == .loadSmiles(smiles: "CCO", target: .replace, window: nil))
            try expect(try AgentRequest.parse(method: "load_smiles", params: ["smiles": "CCO", "target": "layer"]) == .loadSmiles(smiles: "CCO", target: .layer, window: nil))
            try expect(try AgentRequest.parse(method: "screenshot", params: ["width": 10]) == .screenshot(width: 64, height: nil, window: nil))
            try expect(try AgentRequest.parse(method: "screenshot", params: [:]) == .screenshot(width: 1200, height: nil, window: nil))
            try expect(try AgentRequest.parse(method: "structure", params: ["format": "ChemDraw"]) == .structure(format: "cdxml", window: nil))
            try expect(try AgentRequest.parse(method: "open", params: ["path": "~/a.xyz", "as_layer": true]) == .open(path: NSHomeDirectory() + "/a.xyz", asLayer: true, window: nil))
            func code(_ m: String, _ p: [String: Any]) -> String? {
                do { _ = try AgentRequest.parse(method: m, params: p); return nil } catch { return (error as? AgentFailure)?.code ?? "?" }
            }
            try expect(code("run", ["command": "  "]) == "bad_request")
            try expect(code("load_smiles", [:]) == "bad_request")
            try expect(code("structure", ["format": "docx"]) == "bad_format")
            try expect(code("explode", [:]) == "unknown_method")
        },
        Check("agents.wire.reply") {
            let ok = json(String(decoding: AgentWire.reply(to: Data(#"{"id":7,"method":"ping"}"#.utf8)) { _ in ["app": "VibeView"] }, as: UTF8.self))
            try expect(ok["id"] as? Int == 7 && (ok["result"] as? [String: Any])?["app"] as? String == "VibeView", "\(ok)")
            let bad = json(String(decoding: AgentWire.reply(to: Data("not json".utf8)) { _ in [:] }, as: UTF8.self))
            try expect((bad["error"] as? [String: Any])?["code"] as? String == "bad_request", "\(bad)")
            let fail = json(String(decoding: AgentWire.reply(to: Data(#"{"id":"a","method":"state"}"#.utf8)) { _ in
                throw AgentFailure(code: "no_window", message: "none") }, as: UTF8.self))
            try expect(fail["id"] as? String == "a" && (fail["error"] as? [String: Any])?["code"] as? String == "no_window", "\(fail)")
        },
        Check("agents.socket.permissions") {
            let path = tempSocketPath("perm")
            let app = FakeApp(path: path)
            try app.server.start()
            defer { app.server.stop() }
            var st = stat()
            try expect(lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK, "socket exists")
            try expect(st.st_mode & 0o777 == 0o600, String(st.st_mode & 0o777, radix: 8))
            // A second server on the same path must not steal the live socket.
            let second = AgentSocketServer(path: path) { _ in Data() }
            var refused = false
            do { try second.start() } catch { refused = "\(error)".contains("already listening") }
            try expect(refused, "second listener refused")
            let r = try AgentSocketClient.call(path: path, id: 3, method: "state")
            try expect(r["id"] as? Int == 3 && r["result"] != nil, "\(r)")
            app.server.stop()
            try expect(!FileManager.default.fileExists(atPath: path), "socket removed on stop")
            // A stale socket file (nobody listening) is replaced.
            let stale = try UnixSocket.listen(path: path); close(stale)
            let again = FakeApp(path: path)
            try again.server.start()
            again.server.stop()
        },
        Check("agents.socket.folderMode") {
            let dir = "/tmp/vv-chk-\(getpid())-dir"
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let s = AgentSocketServer(path: dir + "/agent.sock") { _ in Data() }
            try s.start(); s.stop()
            let attrs = try FileManager.default.attributesOfItem(atPath: dir)
            try expect((attrs[.posixPermissions] as? Int) == 0o700, "\(attrs[.posixPermissions] ?? "nil")")
        },
        Check("agents.mcp.help.socketPath") {
            // vibeview-mcp and the app agree on the socket path (both from AgentSocketPath, same environment).
            let rt = FileManager.default.temporaryDirectory.path
            let out = try runMCP([], env: ["XDG_RUNTIME_DIR": rt, "VIBEVIEW_SOCKET": ""], args: ["--help"]).joined(separator: "\n")
            let expected = AgentSocketPath.resolve(environment: ["XDG_RUNTIME_DIR": rt], home: NSHomeDirectory())
            try expect(out.contains("Socket: \(expected) "), out)
            try expect(out.contains("Preferences ▸ Agents"), out)
        },
        Check("agents.mcp.stdio") {
            let path = tempSocketPath("mcp")
            let app = FakeApp(path: path)
            try app.server.start()
            defer { app.server.stop() }
            let lines = try runMCP([
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}}"#,
                #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"vibeview_status","arguments":{}}}"#,
                #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"vibeview_run_command","arguments":{"command":"fail"}}}"#,
                #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"vibeview_screenshot","arguments":{}}}"#,
                #"{"jsonrpc":"2.0","id":6,"method":"nope"}"#,
                "garbage",
            ], env: ["VIBEVIEW_SOCKET": path])
            let replies = lines.map(json)
            try expect(replies.count == 7, "\(lines)")   // 6 replies to requests (no reply to the notification) + parse error
            let ini = replies[0]["result"] as? [String: Any]
            try expect(ini?["protocolVersion"] as? String == "2025-03-26", "\(replies[0])")
            try expect((ini?["instructions"] as? String)?.contains("Linux") == true)
            let tools = ((replies[1]["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            try expect(tools.count == 9 && tools.first == "vibeview_status", "\(tools)")
            let status = replies[2]["result"] as? [String: Any]
            let text = ((status?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            try expect(status?["isError"] as? Bool == false && text.contains("H2O"), "\(replies[2])")
            let failed = replies[3]["result"] as? [String: Any]
            try expect(failed?["isError"] as? Bool == false && (((failed?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "").hasPrefix("Command failed"), "\(replies[3])")
            let shot = replies[4]["result"] as? [String: Any]
            try expect(shot?["isError"] as? Bool == true, "\(replies[4])")   // the fake app answers "unavailable"
            try expect((replies[5]["error"] as? [String: Any])?["code"] as? Int == -32601, "\(replies[5])")
            try expect((replies[6]["error"] as? [String: Any])?["code"] as? Int == -32700, "\(replies[6])")
            try expect(app.methods == ["state", "run", "other"], "\(app.methods)")
        },
        Check("agents.mcp.noApp") {
            // Nothing listening and no app to launch: a clear error, not a hang (≈10 s of retries).
            let lines = try runMCP([
                #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"vibeview_status","arguments":{}}}"#,
            ], env: ["VIBEVIEW_SOCKET": tempSocketPath("none")])
            let r = json(lines.first ?? "")["result"] as? [String: Any]
            let text = ((r?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            try expect(r?["isError"] as? Bool == true && text.contains("Preferences ▸ Agents"), text)
        },
    ]
}
