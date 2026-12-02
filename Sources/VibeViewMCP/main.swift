import Foundation
#if os(Linux)
import AgentKit   // socket path and Unix-socket helpers shared with the Linux app (Preferences ▸ Agents)
#endif

// vibeview-mcp: a Model Context Protocol server (stdio, JSON-RPC 2.0) that lets AI agents drive the VibeView app.
//
// MCP clients (Claude Code / Desktop, Gemini CLI, Codex CLI, LM Studio, Cursor…) launch this program and talk to it
// over stdin/stdout. Each tool call is forwarded to the running app through its local agent socket
// (~/Library/Application Support/VibeView/agent.sock, created when Settings ▸ Agents is on; on Linux
// $XDG_RUNTIME_DIR/VibeView/agent.sock or ~/.local/share/VibeView/agent.sock, created when Preferences ▸ Agents is on).
// Logs go to stderr; stdout carries only protocol messages.

let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
let serverVersion = "0.6.0"
#if os(Linux)
let settingsPane = "Preferences ▸ Agents"
let appDescription = "VibeView is a molecular viewer/builder (Linux, GTK)."
#else
let settingsPane = "Settings ▸ Agents"
let appDescription = "VibeView is a macOS molecular viewer/builder."
#endif

func log(_ s: String) { FileHandle.standardError.write(Data("[vibeview-mcp] \(s)\n".utf8)) }

// MARK: - App connection

struct BridgeError: Error { let message: String }

enum AppBridge {
    static var socketPath: String {
        #if os(Linux)
        return AgentSocketPath.resolve()
        #else
        if let p = ProcessInfo.processInfo.environment["VIBEVIEW_SOCKET"], !p.isEmpty { return p }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("VibeView/agent.sock").path
        #endif
    }

    static func connect() -> Int32? {
        #if os(Linux)
        return UnixSocket.connect(path: socketPath)
        #else
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let ok = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Foundation.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if ok != 0 { close(fd); return nil }
        return fd
        #endif
    }

    /// Connect, launching VibeView if it isn't running.
    static func connectOrLaunch() throws -> Int32 {
        if let fd = connect() { return fd }
        if !NSRunningApplicationProbe.isRunning {
            log("launching VibeView")
            #if os(Linux)
            LinuxLauncher.launch()
            #else
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-a", "VibeView"]
            try? p.run(); p.waitUntilExit()
            #endif
        }
        for _ in 0..<40 {
            usleep(250_000)
            if let fd = connect() { return fd }
        }
        throw BridgeError(message: """
            Can't reach VibeView. Open VibeView and turn on \(settingsPane) ▸ "Allow AI agents to control VibeView". \
            (Looked for \(socketPath).)
            """)
    }

    static var nextID = 1

    /// Send one request and wait for its reply. Retries once when the app is opening a new window.
    static func call(_ method: String, _ params: [String: Any] = [:], retry: Bool = true) throws -> [String: Any] {
        let fd = try connectOrLaunch()
        defer { close(fd) }
        let id = nextID; nextID += 1
        var data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        data.append(0x0A)
        try data.withUnsafeBytes { p in
            var off = 0
            while off < data.count {
                let w = write(fd, p.baseAddress! + off, data.count - off)
                if w <= 0 { throw BridgeError(message: "lost the connection to VibeView") }
                off += w
            }
        }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while buffer.firstIndex(of: 0x0A) == nil {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { throw BridgeError(message: "VibeView closed the connection") }
            buffer.append(contentsOf: chunk[0..<n])
        }
        let line = buffer[buffer.startIndex..<buffer.firstIndex(of: 0x0A)!]
        guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw BridgeError(message: "bad reply") }
        if let err = obj["error"] as? [String: Any] {
            if retry, err["code"] as? String == "no_window" {
                usleep(1_500_000)
                return try call(method, params, retry: false)
            }
            throw BridgeError(message: err["message"] as? String ?? "VibeView reported an error")
        }
        return obj["result"] as? [String: Any] ?? [:]
    }
}

#if os(Linux)
enum LinuxLauncher {
    /// Start the GTK app: VIBEVIEW_APP, the `VibeView` binary next to this program (install layout
    /// lib/vibeview/), or `vibeview` on PATH. Its output must not reach our stdout (the MCP channel).
    static func launch() {
        let env = ProcessInfo.processInfo.environment
        let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        var candidates: [String] = []
        if let a = env["VIBEVIEW_APP"], !a.isEmpty { candidates.append(a) }
        candidates.append(me.appendingPathComponent("VibeView").path)
        for dir in (env["PATH"] ?? "/usr/local/bin:/usr/bin").split(separator: ":") { candidates.append("\(dir)/vibeview") }
        guard let exe = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            log("VibeView not found (set VIBEVIEW_APP)"); return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { log("could not start \(exe): \(error)") }
    }
}
#endif

enum NSRunningApplicationProbe {
    /// True when a VibeView process is running (pgrep; avoids linking AppKit).
    static var isRunning: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", "VibeView"]
        p.standardOutput = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        return p.terminationStatus == 0
    }
}

// MARK: - Tools

struct Tool {
    let name: String
    let description: String
    let schema: [String: Any]
    let run: ([String: Any]) throws -> [[String: Any]]
}

func text(_ s: String) -> [String: Any] { ["type": "text", "text": s] }
func image(_ b64: String) -> [String: Any] { ["type": "image", "data": b64, "mimeType": "image/png"] }
func json(_ o: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) else { return "\(o)" }
    return String(decoding: d, as: UTF8.self)
}
func obj(_ props: [String: Any], required: [String] = []) -> [String: Any] {
    ["type": "object", "properties": props, "required": required]
}
let windowProp: [String: Any] = ["type": "integer", "description": "Window index from vibeview_status (default: the front window)."]
func withWindow(_ args: [String: Any], _ p: [String: Any] = [:]) -> [String: Any] {
    var p = p
    if let w = args["window"] { p["window"] = w }
    return p
}

let tools: [Tool] = [
    Tool(name: "vibeview_status",
         description: "List VibeView's open windows: structure (atoms, formula, SMILES, charge), selection, layers with RMSD, calculation results. Call this first.",
         schema: obj([:])) { _ in
        [text(json(try AppBridge.call("state")))]
    },
    Tool(name: "vibeview_run_command",
         description: """
         Run VibeView command-line commands in a window (several can be separated by ';'). Atom numbers are 1-based. \
         Useful commands: open <file>; save <file>; smiles; draw <file.svg|png|pdf>; layer add <files> | align heavy|all | list | opacity <n> <0-1>; \
         rmsd [heavy|all] [file]; select <atoms>; color <atoms> <colour>; style ball|stick|spacefill|wire|cartoon; labels atoms|charges|off; \
         measure <a> <b> [c] [d]; addh; xtb (optimise); orbital homo|lumo|<n>; vibration <n>; export image <file.png>; undo; help. \
         Call vibeview_help for the full list.
         """,
         schema: obj(["command": ["type": "string", "description": "e.g. \"layer align heavy\""], "window": windowProp], required: ["command"])) { a in
        let r = try AppBridge.call("run", withWindow(a, ["command": a["command"] ?? ""]))
        let ok = r["success"] as? Bool ?? false
        let out = (r["output"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (ok ? "done" : "failed")
        return [text(ok ? out : "Command failed:\n" + out)]
    },
    Tool(name: "vibeview_help", description: "List every VibeView command with its usage.", schema: obj([:])) { _ in
        let r = try AppBridge.call("commands")
        let list = (r["commands"] as? [[String: Any]] ?? []).map { "\($0["usage"] ?? "")  — \($0["summary"] ?? "")" }
        return [text(list.joined(separator: "\n"))]
    },
    Tool(name: "vibeview_load_smiles",
         description: "Build a 3D structure from a SMILES string (offline, UFF-cleaned) and show it: replace the window's structure, open a new window, or overlay it as a layer.",
         schema: obj(["smiles": ["type": "string"], "target": ["type": "string", "enum": ["replace", "new", "layer"], "default": "replace"],
                      "window": windowProp], required: ["smiles"])) { a in
        [text(json(try AppBridge.call("load_smiles", withWindow(a, ["smiles": a["smiles"] ?? "", "target": a["target"] ?? "replace"]))))]
    },
    Tool(name: "vibeview_open_file",
         description: "Open a structure or calculation file (XYZ, PDB, mmCIF, MOL/SDF, CML, Gaussian/ORCA/Q-Chem/xtb outputs, Molden, fchk, cube) in a new window, or overlay it as a layer on the front window.",
         schema: obj(["path": ["type": "string", "description": "Absolute path (~ allowed)."],
                      "as_layer": ["type": "boolean", "default": false], "window": windowProp], required: ["path"])) { a in
        [text(json(try AppBridge.call("open", withWindow(a, ["path": a["path"] ?? "", "as_layer": a["as_layer"] ?? false]))))]
    },
    Tool(name: "vibeview_screenshot",
         description: "Render the 3D view of a window to a PNG image, to see what the user sees.",
         schema: obj(["width": ["type": "integer", "default": 1000], "window": windowProp])) { a in
        let r = try AppBridge.call("screenshot", withWindow(a, ["width": a["width"] ?? 1000]))
        guard let b64 = r["png_base64"] as? String else { throw BridgeError(message: "no image returned") }
        return [image(b64)]
    },
    Tool(name: "vibeview_draw_2d",
         description: "2D skeletal (ChemDraw-style) drawing of the window's structure, or of a SMILES if given. Returns a PNG and the SVG source.",
         schema: obj(["smiles": ["type": "string", "description": "Optional; default: the window's structure."],
                      "atom_numbers": ["type": "boolean", "default": false], "window": windowProp])) { a in
        var p = withWindow(a)
        if let s = a["smiles"] { p["smiles"] = s }
        if let n = a["atom_numbers"] { p["atom_numbers"] = n }
        let r = try AppBridge.call("draw", p)
        var out: [[String: Any]] = []
        if let b64 = r["png_base64"] as? String { out.append(image(b64)) }
        out.append(text("SMILES: \(r["smiles"] ?? "")\n\nSVG:\n\(r["svg"] ?? "")"))
        return out
    },
    Tool(name: "vibeview_get_structure",
         description: "Get the window's current structure (or the browsed frame) as text: xyz (default), mol, sdf, pdb, cml, gjf (3D), or smiles, cdxml (ChemDraw 2D), mol2d (2D molfile).",
         schema: obj(["format": ["type": "string", "default": "xyz"], "window": windowProp])) { a in
        let r = try AppBridge.call("structure", withWindow(a, ["format": a["format"] ?? "xyz"]))
        return [text(r["text"] as? String ?? "")]
    },
    Tool(name: "vibeview_compare_structures",
         description: "Overlay structure files as layers on the window's structure, superpose them (Kabsch; atoms matched by order or by bonds, symmetry-aware) and report the RMSD of each.",
         schema: obj(["paths": ["type": "array", "items": ["type": "string"]],
                      "align_on": ["type": "string", "enum": ["heavy", "all"], "default": "heavy"], "window": windowProp], required: ["paths"])) { a in
        let paths = (a["paths"] as? [String] ?? []).map { "\"\(($0 as NSString).expandingTildeInPath)\"" }
        guard !paths.isEmpty else { throw BridgeError(message: "give at least one path") }
        let mode = (a["align_on"] as? String) == "all" ? "all" : "heavy"
        let r = try AppBridge.call("run", withWindow(a, ["command": "layer add \(paths.joined(separator: " ")); layer align \(mode)"]))
        return [text(r["output"] as? String ?? "")]
    },
]

// MARK: - JSON-RPC loop

func send(_ o: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
    d.append(0x0A)
    FileHandle.standardOutput.write(d)
}

func handle(_ msg: [String: Any]) {
    let id = msg["id"]
    let method = msg["method"] as? String ?? ""
    let params = msg["params"] as? [String: Any] ?? [:]
    func reply(_ result: [String: Any]) { if let id { send(["jsonrpc": "2.0", "id": id, "result": result]) } }
    func fail(_ code: Int, _ message: String) { if let id { send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]) } }

    switch method {
    case "initialize":
        let asked = params["protocolVersion"] as? String ?? protocolVersions[0]
        reply([
            "protocolVersion": protocolVersions.contains(asked) ? asked : protocolVersions[0],
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "vibeview", "title": "VibeView", "version": serverVersion],
            "instructions": """
                \(appDescription) Start with vibeview_status. Build molecules with vibeview_load_smiles, \
                look with vibeview_screenshot or vibeview_draw_2d, compare conformers with vibeview_compare_structures, and do anything \
                else with vibeview_run_command (vibeview_help lists the commands). Atom numbers are 1-based.
                """,
        ])
    case "notifications/initialized", "notifications/cancelled":
        break
    case "ping":
        reply([:])
    case "tools/list":
        reply(["tools": tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.schema] }])
    case "tools/call":
        guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
            fail(-32602, "unknown tool"); return
        }
        do {
            reply(["content": try tool.run(params["arguments"] as? [String: Any] ?? [:]), "isError": false])
        } catch let e as BridgeError {
            reply(["content": [text(e.message)], "isError": true])
        } catch {
            reply(["content": [text("\(error)")], "isError": true])
        }
    default:
        if id != nil { fail(-32601, "method not found: \(method)") }
    }
}

if CommandLine.arguments.contains("--version") { print("vibeview-mcp \(serverVersion)"); exit(0) }
if CommandLine.arguments.contains("--help") {
    print("""
    vibeview-mcp \(serverVersion): MCP server (stdio) for the VibeView app.
    Configure your MCP client to run this program; turn on VibeView ▸ \(settingsPane).
    Socket: \(AppBridge.socketPath) (override with VIBEVIEW_SOCKET).
    """)
    exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
#if os(Linux)
signal(SIGPIPE, SIG_IGN)   // a closed agent socket is reported as an error, not a crash
#endif
log("ready (socket \(AppBridge.socketPath))")
while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let data = line.data(using: .utf8) else { continue }
    guard let msg = try? JSONSerialization.jsonObject(with: data) else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]]); continue
    }
    if let batch = msg as? [[String: Any]] { batch.forEach(handle) } else if let m = msg as? [String: Any] { handle(m) }
}
