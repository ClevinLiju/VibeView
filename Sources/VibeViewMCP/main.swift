import Foundation

// vibeview-mcp: a Model Context Protocol server (stdio, JSON-RPC 2.0) that lets AI agents drive the VibeView app.
//
// MCP clients (Claude Code / Desktop, Gemini CLI, Codex CLI, LM Studio, Cursor…) launch this program and talk to it
// over stdin/stdout. Each tool call is forwarded to the running app through its local agent socket
// (~/Library/Application Support/VibeView/agent.sock, created when Settings ▸ Agents is on).
// Logs go to stderr; stdout carries only protocol messages.

let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
/// The version of the app this copy ships in (VibeView.app/Contents/MacOS/vibeview-mcp), or "dev" for a development
/// build, like the app's own AppInfo.version.
let serverVersion: String = {
    let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let macOS = exe.deletingLastPathComponent(), contents = macOS.deletingLastPathComponent()
    guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
          let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
          let v = info["CFBundleShortVersionString"] as? String, !v.isEmpty else { return "dev" }
    return v
}()

func log(_ s: String) { FileHandle.standardError.write(Data("[vibeview-mcp] \(s)\n".utf8)) }

// MARK: - App connection

struct BridgeError: Error { let message: String }
struct Cancelled: Error {}

/// One tool call: tells the client how it goes (if it asked), and can be cancelled from the thread reading stdin.
final class CallContext: @unchecked Sendable {
    let token: Any?
    private let started = Date()
    private let lock = NSLock()
    private var last = 0.0
    private var fd: Int32 = -1
    private var request = 0
    private var _cancelled = false
    var cancelled: Bool { lock.withLock { _cancelled } }

    init(params: [String: Any]) {
        let t = (params["_meta"] as? [String: Any])?["progressToken"]
        token = t is String || t is NSNumber ? t : nil
    }

    func progress(_ message: String) {
        guard let token, !cancelled else { return }
        last = max(last + 0.1, Date().timeIntervalSince(started))   // seconds; must grow with each notification
        send(["jsonrpc": "2.0", "method": "notifications/progress",
              "params": ["progressToken": token, "progress": (last * 10).rounded() / 10, "message": message.isEmpty ? "working" : message]])
    }

    /// The connection a cancellation goes to; -1 when the request is over.
    func attach(_ fd: Int32, request: Int) { lock.withLock { self.fd = fd; self.request = request } }

    func cancel() {
        lock.withLock {
            guard !_cancelled else { return }
            _cancelled = true
            if fd >= 0 { _ = AppBridge.write(["id": 0, "method": "cancel", "params": ["id": request]], to: fd) }
        }
    }
}

enum AppBridge {
    static var socketPath: String {
        if let p = ProcessInfo.processInfo.environment["VIBEVIEW_SOCKET"], !p.isEmpty { return p }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("VibeView/agent.sock").path
    }

    static func connect() -> Int32? {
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
    }

    /// Connect, launching VibeView if it isn't running.
    static func connectOrLaunch(_ ctx: CallContext) throws -> Int32 {
        if let fd = connect() { return fd }
        if !NSRunningApplicationProbe.isRunning {
            log("launching VibeView")
            ctx.progress("starting VibeView")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-g", "-a", "VibeView"]
            try? p.run(); p.waitUntilExit()
        }
        for _ in 0..<40 {
            usleep(250_000)
            if ctx.cancelled { throw Cancelled() }
            if let fd = connect() { return fd }
        }
        throw BridgeError(message: """
            Can't reach VibeView. Open VibeView and turn on Settings ▸ Agents ▸ "Allow AI agents to control VibeView". \
            (Looked for \(socketPath).)
            """)
    }

    static var nextID = 1

    /// Writes one message; false when VibeView hung up.
    static func write(_ o: [String: Any], to fd: Int32) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: o) else { return false }
        data.append(0x0A)
        return data.withUnsafeBytes { p in
            var off = 0
            while off < data.count {
                let w = Darwin.write(fd, p.baseAddress! + off, data.count - off)
                if w < 0, errno == EINTR { continue }
                if w <= 0 { return false }
                off += w
            }
            return true
        }
    }

    /// Send one request and wait for its reply. Retries once when the app is opening a new window.
    static func call(_ ctx: CallContext, _ method: String, _ params: [String: Any] = [:], retry: Bool = true) throws -> [String: Any] {
        if ctx.cancelled { throw Cancelled() }
        let fd = try connectOrLaunch(ctx)
        defer { ctx.attach(-1, request: 0); close(fd) }
        let id = nextID; nextID += 1
        var message: [String: Any] = ["id": id, "method": method, "params": params]
        if ctx.token != nil { message["progress"] = true }
        guard write(message, to: fd) else { throw BridgeError(message: "lost the connection to VibeView") }
        ctx.attach(fd, request: id)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            // A second is enough to notice a cancellation; VibeView then has a moment to say that it stopped.
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if ctx.cancelled { if poll(&p, 1, 2000) <= 0 { throw Cancelled() } }
            else if poll(&p, 1, 1000) == 0 { continue }
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { throw BridgeError(message: "VibeView closed the connection") }
            buffer.append(contentsOf: chunk[0..<n])
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw BridgeError(message: "bad reply") }
                guard obj["id"] as? Int == id else { continue }   // the answer to a cancel
                if let step = obj["progress"] as? [String: Any] { ctx.progress(step["message"] as? String ?? ""); continue }
                if ctx.cancelled { throw Cancelled() }
                if let err = obj["error"] as? [String: Any] {
                    if retry, err["code"] as? String == "no_window" {
                        usleep(1_500_000)
                        return try call(ctx, method, params, retry: false)
                    }
                    throw BridgeError(message: err["message"] as? String ?? "VibeView reported an error")
                }
                return obj["result"] as? [String: Any] ?? [:]
            }
        }
    }
}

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

/// What a tool returns: content for every client, and `structured` (see `outputs`) for those that take it.
struct ToolResult { var content: [[String: Any]]; var structured: [String: Any]? = nil }

struct Tool {
    let name: String
    let description: String
    let schema: [String: Any]
    let run: ([String: Any], CallContext) throws -> ToolResult
}

func text(_ s: String) -> [String: Any] { ["type": "text", "text": s] }
func image(_ b64: String) -> [String: Any] { ["type": "image", "data": b64, "mimeType": "image/png"] }
func json(_ o: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) else { return "\(o)" }
    return String(decoding: d, as: UTF8.self)
}
/// A result as JSON, `shown` as its text.
func data(_ o: [String: Any], _ shown: String? = nil) -> ToolResult { ToolResult(content: [text(shown ?? json(o))], structured: o) }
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
         description: "List VibeView's open windows: structure (atoms, formula, SMILES, charge), selection, layers with RMSD, calculation results, what agents may do, and `busy` (computations still running). Call this first.",
         schema: obj([:])) { _, ctx in
        data(try AppBridge.call(ctx, "state"))
    },
    Tool(name: "vibeview_run_command",
         description: """
         Run VibeView command-line commands in a window (several can be separated by ';'). Atom numbers are 1-based. \
         Useful commands: open <file>; save <file>; smiles; draw <file.svg|png|pdf>; layer add <files> | align heavy|all | list | opacity <n> <0-1>; \
         rmsd [heavy|all] [file]; select <atoms>; color <atoms> <colour>; style ball|stick|spacefill|wire|cartoon; label on|off [atoms|charges]; \
         measure <a> <b> [c] [d]; addh; xtb opt; orbital homo|lumo|<n>|off; orbital keep [<n>|off] (several orbitals at once); orbital look glass|solid|transparent; orbital iso 0.03|80%; orbital localised ibo|pm; orbital path [xtb|orca|gaussian] (reaction-path orbitals, runs a single point per frame); vibration <n>; export image <file.png>; undo; help. \
         Call vibeview_help for the full list. By default the user allows View & Build only: save, export, convert, xtb, orbital path, close, ls, \
         autoopt (except autoopt off) and draw <file> are refused unless they switch Settings ▸ AI Agents to Full control \
         or to Ask me, where VibeView asks them about each one (vibeview_status shows the mode). \
         Commands that start a computation return at once; with wait: true the reply comes when it has finished.
         """,
         schema: obj(["command": ["type": "string", "description": "e.g. \"layer align heavy\""], "wait": ["type": "boolean", "default": false, "description": "Wait for the calculation or grid the command starts."],
                      "timeout": ["type": "number", "default": 600, "description": "With wait: seconds to wait at most."], "window": windowProp], required: ["command"])) { a, ctx in
        let r = try AppBridge.call(ctx, "run", withWindow(a, ["command": a["command"] ?? "", "wait": a["wait"] ?? false, "timeout": a["timeout"] ?? 600]))
        let ok = r["success"] as? Bool ?? false
        let out = (r["output"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (ok ? "done" : "failed")
        var shown = ok ? out : "Command failed:\n" + out
        if let still = r["still_running"] as? [String] { shown += "\nstill running: " + still.joined(separator: "; ") }
        else if let end = r["status"] as? String, !end.isEmpty { shown += "\nfinished: " + end }
        return data(r, shown)
    },
    Tool(name: "vibeview_help", description: "List every VibeView command with its usage.", schema: obj([:])) { _, ctx in
        let r = try AppBridge.call(ctx, "commands")
        let list = (r["commands"] as? [[String: Any]] ?? []).map { "\($0["usage"] ?? "")  — \($0["summary"] ?? "")" }
        return data(r, list.joined(separator: "\n"))
    },
    Tool(name: "vibeview_load_smiles",
         description: "Build a 3D structure from a SMILES string (offline, UFF-cleaned) and show it: replace the window's structure, open a new window, or overlay it as a layer.",
         schema: obj(["smiles": ["type": "string"], "target": ["type": "string", "enum": ["replace", "new", "layer"], "default": "replace"],
                      "window": windowProp], required: ["smiles"])) { a, ctx in
        data(try AppBridge.call(ctx, "load_smiles", withWindow(a, ["smiles": a["smiles"] ?? "", "target": a["target"] ?? "replace"])))
    },
    Tool(name: "vibeview_open_file",
         description: "Open a structure or calculation file (XYZ, PDB, mmCIF, MOL/SDF, CML, Gaussian/ORCA/Q-Chem/xtb outputs, Molden, fchk, cube) in a new window, or overlay it as a layer on the front window.",
         schema: obj(["path": ["type": "string", "description": "Absolute path (~ allowed)."],
                      "as_layer": ["type": "boolean", "default": false], "window": windowProp], required: ["path"])) { a, ctx in
        data(try AppBridge.call(ctx, "open", withWindow(a, ["path": a["path"] ?? "", "as_layer": a["as_layer"] ?? false])))
    },
    Tool(name: "vibeview_screenshot",
         description: "Render the 3D view of a window to a PNG image, to see what the user sees.",
         schema: obj(["width": ["type": "integer", "default": 1000], "window": windowProp])) { a, ctx in
        let r = try AppBridge.call(ctx, "screenshot", withWindow(a, ["width": a["width"] ?? 1000]))
        guard let b64 = r["png_base64"] as? String else { throw BridgeError(message: "no image returned") }
        return ToolResult(content: [image(b64)])
    },
    Tool(name: "vibeview_draw_2d",
         description: "2D skeletal (ChemDraw-style) drawing of the window's structure, or of a SMILES if given. Returns a PNG and the SVG source.",
         schema: obj(["smiles": ["type": "string", "description": "Optional; default: the window's structure."],
                      "atom_numbers": ["type": "boolean", "default": false], "window": windowProp])) { a, ctx in
        var p = withWindow(a)
        if let s = a["smiles"] { p["smiles"] = s }
        if let n = a["atom_numbers"] { p["atom_numbers"] = n }
        let r = try AppBridge.call(ctx, "draw", p)
        var out: [[String: Any]] = []
        if let b64 = r["png_base64"] as? String { out.append(image(b64)) }
        out.append(text("SMILES: \(r["smiles"] ?? "")\n\nSVG:\n\(r["svg"] ?? "")"))
        return ToolResult(content: out)
    },
    Tool(name: "vibeview_get_structure",
         description: "Get the window's current structure (or the browsed frame) as text: xyz (default), mol, sdf, pdb, cml, com (Gaussian input, 3D), or smiles, cdxml (ChemDraw 2D), mol2d (2D molfile).",
         schema: obj(["format": ["type": "string", "default": "xyz"], "window": windowProp])) { a, ctx in
        let r = try AppBridge.call(ctx, "structure", withWindow(a, ["format": a["format"] ?? "xyz"]))
        return ToolResult(content: [text(r["text"] as? String ?? "")])
    },
    Tool(name: "vibeview_get_results",
         description: "The results of the window's calculation as JSON: electronic energy, ZPE, H and G (Hartree), vibrations, frontier orbitals, excited states, dipole, atomic charges, level of theory. `missing` and `notes` say what the file lacks and what to be careful about.",
         schema: obj(["temperature": ["type": "number", "default": 298.15, "description": "K"], "pressure": ["type": "number", "default": 1, "description": "atm"],
                      "frequency_scale": ["type": "number", "default": 1],
                      "quasi_rrho": ["type": "boolean", "default": false, "description": "Quasi-RRHO entropy for low frequencies"], "window": windowProp])) { a, ctx in
        data(try AppBridge.call(ctx, "results", a))
    },
    Tool(name: "vibeview_compare_structures",
         description: "Overlay structure files as layers on the window's structure, superpose them (Kabsch; atoms matched by order or by bonds, symmetry-aware) and report the RMSD of each.",
         schema: obj(["paths": ["type": "array", "items": ["type": "string"]],
                      "align_on": ["type": "string", "enum": ["heavy", "all"], "default": "heavy"], "window": windowProp], required: ["paths"])) { a, ctx in
        // Quoted for the command line, with backslashes and quotes in the path escaped.
        let paths = (a["paths"] as? [String] ?? []).map { p -> String in
            let full = (p as NSString).expandingTildeInPath
            return "\"" + full.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        guard !paths.isEmpty else { throw BridgeError(message: "give at least one path") }
        let mode = (a["align_on"] as? String) == "all" ? "all" : "heavy"
        let r = try AppBridge.call(ctx, "run", withWindow(a, ["command": "layer add \(paths.joined(separator: " ")); layer align \(mode)"]))
        let out = r["output"] as? String ?? ""
        guard r["success"] as? Bool != false else { throw BridgeError(message: out) }
        let windows = try AppBridge.call(ctx, "state")["windows"] as? [[String: Any]] ?? []
        let w = windows.first { a["window"] == nil ? $0["front"] as? Bool == true : $0["window"] as? Int == a["window"] as? Int }
        return data(["added": paths.count, "output": out, "layers": w?["layers"] ?? [Any]()], out)
    },
]

// MARK: - Output schemas and hints

let int: [String: Any] = ["type": "integer"], num: [String: Any] = ["type": "number"], str: [String: Any] = ["type": "string"], bool: [String: Any] = ["type": "boolean"]
func orNull(_ t: [String: Any], _ description: String? = nil) -> [String: Any] {
    var t = t
    t["type"] = [t["type"]!, "null"]
    if let description { t["description"] = description }
    return t
}
func list(_ items: [String: Any], _ description: String? = nil) -> [String: Any] {
    description.map { ["type": "array", "items": items, "description": $0] } ?? ["type": "array", "items": items]
}
let layerOut = obj(["layer": int, "name": str, "atoms": int, "opacity": num, "visible": bool, "rmsd": num, "heavy_rmsd": num, "aligned_on": str,
                    "matched_atoms": int, "problem": str], required: ["layer", "name"])
/// What the tools with structured results return (fields may be added later).
let outputs: [String: [String: Any]] = [
    "vibeview_status": obj([
        "app": str, "version": str, "platform": str, "agent_permission": str, "full_control_ends": str,
        "windows": list(obj([
            "window": int, "title": str, "file": orNull(str), "front": bool, "atoms": int, "formula": str, "charge": int, "multiplicity": int, "smiles": str,
            "selection": list(int, "1-based atom numbers"), "style": str, "layers": list(layerOut),
            "trajectory": obj(["file": str, "frames": int, "frame": int]),
            "calculation": obj(["frames": int, "normal_modes": int, "orbitals": int, "excited_states": int, "final_energy_hartree": orNull(num)]),
            "busy": list(obj(["task": str, "progress": num], required: ["task"]), "Computations still running; progress 0-1"),
        ], required: ["window", "title", "atoms"])),
    ], required: ["app", "version", "agent_permission", "windows"]),
    "vibeview_run_command": obj(["success": bool, "output": str, "finished": bool, "status": str, "still_running": list(str)], required: ["success", "output"]),
    "vibeview_help": obj(["commands": list(obj(["name": str, "usage": str, "summary": str], required: ["usage"]))], required: ["commands"]),
    "vibeview_load_smiles": obj(["built": str, "atoms": int, "where": str, "smiles": str], required: ["atoms", "where"]),
    "vibeview_open_file": obj(["opened": str, "layers": ["type": "integer", "description": "Layers in the window now (as_layer)"]]),
    "vibeview_get_results": obj([
        "name": str, "file": orNull(str), "program": orNull(str), "level_of_theory": orNull(str), "solvation": orNull(str), "formula": str, "charge": int, "multiplicity": int,
        "energy": orNull(num, "Electronic energy, Hartree (of the frequency calculation when there is one)"),
        "normal_termination": bool, "optimization_converged": orNull(bool),
        "missing": list(str, "Values the file does not give"), "notes": list(str, "Read these before using the values"),
        "step_energies": list(orNull(num), "Hartree"),
        "dipole_debye": obj(["vector": list(orNull(num)), "magnitude": orNull(num)]),
        "thermochemistry": obj(["temperature": num, "pressure_atm": num, "frequency_scale": num, "quasi_rrho": bool, "zero_point_energy": orNull(num),
                                "enthalpy": orNull(num), "gibbs_free_energy": orNull(num), "entropy_cal_per_mol_K": orNull(num)]),
        "vibrations": list(obj(["mode": int, "wavenumber": orNull(num, "cm-1, unscaled; negative: imaginary"), "ir_intensity": orNull(num),
                                "raman_activity": orNull(num), "symmetry": orNull(str)], required: ["mode", "wavenumber"])),
        "frontier_orbitals": list(obj(["spin": str, "homo_eV": orNull(num), "lumo_eV": orNull(num), "gap_eV": orNull(num)], required: ["spin"])),
        "excited_states": list(obj(["state": int, "energy_eV": orNull(num), "wavelength_nm": orNull(num), "oscillator_strength": orNull(num), "multiplicity": orNull(str)],
                                   required: ["state", "energy_eV"])),
        "atomic_charges": ["type": "object", "description": "Per scheme, one charge per atom", "additionalProperties": list(orNull(num))],
    ], required: ["name", "energy", "missing", "notes"]),
    "vibeview_compare_structures": obj(["added": int, "output": str, "layers": list(layerOut)], required: ["added", "layers"]),
]

/// Hints for clients: which tools only look, and which can change or write something.
func hints(_ tool: String) -> [String: Any] {
    switch tool {
    case "vibeview_run_command": ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": true]
    case "vibeview_load_smiles", "vibeview_open_file", "vibeview_compare_structures": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]
    default: ["readOnlyHint": true, "openWorldHint": false]
    }
}

// MARK: - JSON-RPC loop

let output = NSLock()
func send(_ o: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
    d.append(0x0A)
    output.withLock { FileHandle.standardOutput.write(d) }
}

var protocolVersion = protocolVersions[0]
/// Structured results came with protocol 2025-06-18.
var structured: Bool { protocolVersion >= "2025-06-18" }

func handle(_ msg: [String: Any], _ context: CallContext?) {
    let id = msg["id"]
    let method = msg["method"] as? String ?? ""
    let params = msg["params"] as? [String: Any] ?? [:]
    func reply(_ result: [String: Any]) { if let id { send(["jsonrpc": "2.0", "id": id, "result": result]) } }
    func fail(_ code: Int, _ message: String) { if let id { send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]) } }

    switch method {
    case "initialize":
        let asked = params["protocolVersion"] as? String ?? protocolVersions[0]
        protocolVersion = protocolVersions.contains(asked) ? asked : protocolVersions[0]
        reply([
            "protocolVersion": protocolVersion,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "vibeview", "title": "VibeView", "version": serverVersion],
            "instructions": """
                VibeView is a macOS molecular viewer/builder. Start with vibeview_status. Build molecules with vibeview_load_smiles, \
                look with vibeview_screenshot or vibeview_draw_2d, compare conformers with vibeview_compare_structures, and do anything \
                else with vibeview_run_command (vibeview_help lists the commands). Atom numbers are 1-based.
                """,
        ])
    case "notifications/initialized":
        break
    case "ping":
        reply([:])
    case "tools/list":
        reply(["tools": tools.map { t -> [String: Any] in
            var d: [String: Any] = ["name": t.name, "description": t.description, "inputSchema": t.schema, "annotations": hints(t.name)]
            if structured, let o = outputs[t.name] { d["outputSchema"] = o }
            return d
        }])
    case "tools/call":
        guard let name = params["name"] as? String, let tool = tools.first(where: { $0.name == name }) else {
            fail(-32602, "unknown tool"); return
        }
        let ctx = context ?? CallContext(params: params)
        func finish(_ result: [String: Any]) { if !ctx.cancelled { reply(result) } }   // a cancelled call gets no answer
        do {
            let r = try tool.run(params["arguments"] as? [String: Any] ?? [:], ctx)
            var out: [String: Any] = ["content": r.content, "isError": false]
            if structured, outputs[name] != nil, let s = r.structured { out["structuredContent"] = s }
            finish(out)
        } catch is Cancelled {
        } catch let e as BridgeError {
            finish(["content": [text(e.message)], "isError": true])
        } catch {
            finish(["content": [text("\(error)")], "isError": true])
        }
    default:
        if id != nil { fail(-32601, "method not found: \(method)") }
    }
}

if CommandLine.arguments.contains("--version") { print("vibeview-mcp \(serverVersion)"); exit(0) }
if CommandLine.arguments.contains("--help") {
    print("""
    vibeview-mcp \(serverVersion): MCP server (stdio) for the VibeView app.
    Configure your MCP client to run this program; turn on VibeView ▸ Settings ▸ Agents.
    Socket: \(AppBridge.socketPath) (override with VIBEVIEW_SOCKET).
    """)
    exit(0)
}

/// Tool calls that are waiting or running, by JSON-RPC id. They run one after the other, while stdin is read on.
let worker = DispatchQueue(label: "vibeview-mcp.calls")
let callsLock = NSLock()
var calls: [(id: NSObject, context: CallContext)] = []

/// Takes a message as it arrives: a cancellation acts at once, the rest waits for its turn.
func accept(_ m: [String: Any]) {
    if m["method"] as? String == "notifications/cancelled" {
        let id = (m["params"] as? [String: Any])?["requestId"] as? NSObject
        callsLock.withLock { calls.first { $0.id == id }?.context }?.cancel()
        return
    }
    var context: CallContext?
    if m["method"] as? String == "tools/call", let id = m["id"] as? NSObject {
        let c = CallContext(params: m["params"] as? [String: Any] ?? [:])
        context = c
        callsLock.withLock { calls.append((id, c)) }
    }
    nonisolated(unsafe) let message = m
    let ctx = context
    worker.async {
        handle(message, ctx)
        if let ctx { callsLock.withLock { calls.removeAll { $0.context === ctx } } }
    }
}

signal(SIGPIPE, SIG_IGN)
log("ready (socket \(AppBridge.socketPath))")
while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let data = line.data(using: .utf8) else { continue }
    guard let msg = try? JSONSerialization.jsonObject(with: data) else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]]); continue
    }
    if let batch = msg as? [[String: Any]] { batch.forEach(accept) } else if let m = msg as? [String: Any] { accept(m) }
}
worker.sync {}   // stdin is closed: answer what is left
