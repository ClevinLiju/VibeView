import Foundation
import AppKit
import MolCore
import MolBuild
import MolRender
import MolCommand
import enum MolCompute.PrivateFolder

// Local control endpoint for AI agents. The `vibeview-mcp` program (an MCP server that Claude, Gemini CLI, Codex,
// LM Studio and other MCP clients launch) talks to the running app through a Unix-domain socket that only this
// user can open (mode 0600, inside ~/Library/Application Support/VibeView). Off until the user turns on
// Settings ▸ Agents.
//
// Wire format: one JSON object per line. Request {"id": 1, "method": "run", "params": {...}};
// reply {"id": 1, "result": {...}} or {"id": 1, "error": {"code": "...", "message": "..."}}.

enum AgentSettings {
    static let enabledKey = "vibeview.agents.enabled"
    /// "safe" (default): agents can look, open and build, but not write files or run programs. "full": everything.
    static let permissionKey = "vibeview.agents.permission"
    static var fullControl: Bool { UserDefaults.standard.string(forKey: permissionKey) == "full" }

    /// Why a command line isn't allowed in safe mode (nil = allowed). The rules are in MolCommand's AgentCommandPolicy.
    static func safeModeRefusal(_ line: String, registry: CommandRegistry) -> String? {
        guard !fullControl else { return nil }
        return AgentCommandPolicy.viewAndBuildRefusal(line, registry: registry)
    }
    /// The setting, or VIBEVIEW_AGENTS=1 in the environment (development, CI).
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["VIBEVIEW_AGENTS"] == "1" || UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Must match `vibeview-mcp`'s default (VIBEVIEW_SOCKET overrides both).
    static var socketPath: String {
        if let p = ProcessInfo.processInfo.environment["VIBEVIEW_SOCKET"], !p.isEmpty { return p }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppInfo.name, isDirectory: true)
        try? PrivateFolder.ensure(dir)   // 0700 even if it already existed
        return dir.appendingPathComponent("agent.sock").path
    }

    /// The bundled MCP program (next to the app binary), or the development build.
    static var mcpExecutablePath: String {
        // Override (custom installs, documentation screenshots).
        if let p = ProcessInfo.processInfo.environment["VIBEVIEW_MCP_PATH"], !p.isEmpty { return p }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/vibeview-mcp").path
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        let sibling = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("vibeview-mcp").path
        return FileManager.default.isExecutableFile(atPath: sibling) ? sibling : bundled
    }
}

final class AgentServer: @unchecked Sendable {
    static let shared = AgentServer()
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    /// Bumped on every start: an accept thread left over from an earlier start (after stop/start) sees a different
    /// value and exits instead of spinning on its closed socket.
    private var generation = 0
    private(set) var isRunning = false
    private(set) var lastError: String?

    /// Start or stop to match the setting.
    func sync() {
        if AgentSettings.enabled { start() } else { stop() }
    }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard !isRunning else { return }
        let path = AgentSettings.socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { lastError = "socket() failed"; return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); lastError = "socket path too long"; return }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        guard ok == 0 else { close(fd); lastError = "bind failed (\(String(cString: strerror(errno))))"; return }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { close(fd); lastError = "listen failed"; return }
        listenFD = fd
        isRunning = true
        lastError = nil
        generation += 1
        let gen = generation
        let t = Thread { [weak self] in self?.acceptLoop(fd, generation: gen) }
        t.name = "VibeView agent socket"
        t.start()
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        guard isRunning else { return }
        isRunning = false
        shutdown(listenFD, SHUT_RDWR)
        close(listenFD)
        listenFD = -1
        unlink(AgentSettings.socketPath)
    }

    private func acceptLoop(_ fd: Int32, generation gen: Int) {
        while true {
            let client = accept(fd, nil, nil)
            lock.lock(); let current = isRunning && generation == gen; lock.unlock()
            guard current else { if client >= 0 { close(client) }; return }
            if client < 0 {
                // Interrupted, or out of descriptors for a moment: try again without spinning.
                if errno != EINTR { usleep(100_000) }
                continue
            }
            // Only the same user may talk to us (the socket is 0600 already; this double-checks).
            var uid: uid_t = 0, gid: gid_t = 0
            if getpeereid(client, &uid, &gid) != 0 || uid != getuid() { close(client); continue }
            let t = Thread { [weak self] in self?.serve(client) }
            t.start()
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(contentsOf: chunk[0..<n])
            // Requests are small JSON lines: a client that sends this much without a newline is not speaking the protocol.
            if buffer.count > 64 << 20, buffer.firstIndex(of: 0x0A) == nil { return }
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                guard !line.isEmpty else { continue }
                let reply = DispatchQueue.main.sync { MainActor.assumeIsolated { AgentHandler.reply(to: Data(line)) } }
                var out = reply
                out.append(0x0A)
                out.withUnsafeBytes { p in
                    var off = 0
                    while off < out.count {
                        let w = write(fd, p.baseAddress! + off, out.count - off)
                        if w <= 0 { return }
                        off += w
                    }
                }
            }
        }
    }
}

struct AgentFailure: Error { let code: String; let message: String }

/// Executes agent requests against the open windows (main actor).
@MainActor
enum AgentHandler {
    static func reply(to data: Data) -> Data {
        var id: Any = NSNull()
        let body: [String: Any]
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let method = obj["method"] as? String else {
                throw AgentFailure(code: "bad_request", message: "expected {\"id\", \"method\", \"params\"}")
            }
            id = obj["id"] ?? NSNull()
            let params = obj["params"] as? [String: Any] ?? [:]
            body = ["id": id, "result": try handle(method, params)]
        } catch let f as AgentFailure {
            body = ["id": id, "error": ["code": f.code, "message": f.message]]
        } catch {
            body = ["id": id, "error": ["code": "internal", "message": "\(error)"]]
        }
        return (try? JSONSerialization.data(withJSONObject: jsonSafe(body))) ?? Data("{\"error\":{\"code\":\"internal\",\"message\":\"encode\"}}".utf8)
    }

    /// JSON has no NaN or infinity (a calculation that blew up can print them): those become null instead of making
    /// the whole reply fail to encode.
    static func jsonSafe(_ v: Any) -> Any {
        switch v {
        case let d as Double: return d.isFinite ? d : NSNull()
        case let f as Float: return f.isFinite ? Double(f) : NSNull()
        case let a as [Any]: return a.map(jsonSafe)
        case let o as [String: Any]: return o.mapValues(jsonSafe)
        default: return v
        }
    }

    /// Open windows in the order they were opened, so a window keeps its number while it stays open (numbering by focus
    /// changed whenever the user clicked another window, or the app went to the background, between an agent's calls).
    static var editors: [EditorModel] {
        EditorRegistry.live.filter { $0.viewport.renderer.view.window?.isVisible == true }.sorted { $0.uid < $1.uid }
    }

    /// The window calls without a `window` go to: the key (or main) window, else the most recently opened one.
    static func frontEditor(_ eds: [EditorModel]) -> EditorModel? {
        if let key = NSApp.keyWindow ?? NSApp.mainWindow, let e = eds.first(where: { $0.viewport.renderer.view.window == key }) { return e }
        return eds.last
    }

    static func editor(_ params: [String: Any]) throws -> EditorModel {
        let eds = editors
        if let w = params["window"] as? Int {
            guard eds.indices.contains(w) else { throw AgentFailure(code: "no_window", message: "no window \(w); see vibeview_status") }
            return eds[w]
        }
        guard let e = frontEditor(eds) else {
            NSDocumentController.shared.newDocument(nil)
            throw AgentFailure(code: "no_window", message: "no document window was open; a new one is opening, retry in a moment")
        }
        return e
    }

    static func handle(_ method: String, _ p: [String: Any]) throws -> Any {
        switch method {
        case "ping":
            return ["app": AppInfo.name, "version": AppInfo.version]
        case "state":
            return ["app": AppInfo.name, "version": AppInfo.version,
                    "agent_permission": AgentSettings.fullControl ? "full control" : "view & build (no saving files, exports, calculations, auto-optimise, folder listings or closing windows)",
                    "windows": { let eds = editors, front = frontEditor(eds)
                        return eds.enumerated().map { k, e -> [String: Any] in var d = summary(e, index: k); d["front"] = e === front; return d } }()]
        case "commands":
            let r = CommandRegistryAccess.app
            return ["commands": r.commands.sorted { $0.name < $1.name }.map { ["name": $0.name, "usage": $0.usage, "summary": $0.summary] }]
        case "run":
            guard let line = p["command"] as? String, !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw AgentFailure(code: "bad_request", message: "give a command, e.g. \"layer list\"")
            }
            let e = try editor(p)
            if let refusal = AgentSettings.safeModeRefusal(line, registry: e.console.executor.registry) {
                note(e, "blocked: " + line)
                e.console.append(.input, "agent › " + line)
                e.console.append(.warning, refusal)
                throw AgentFailure(code: "not_allowed", message: refusal)
            }
            return run(line, in: e)
        case "load_smiles":
            guard let smi = p["smiles"] as? String, !smi.isEmpty else { throw AgentFailure(code: "bad_request", message: "give a SMILES") }
            let target = (p["target"] as? String) ?? "replace"
            let m: Molecule
            do { m = try SMILES3D.build(smi) } catch { throw AgentFailure(code: "bad_smiles", message: "not a valid SMILES: \(error)") }
            if target == "new" { DrawingExport.openInNewWindow(m); return ["built": m.formula, "atoms": m.atoms.count, "where": "new window"] }
            let e = try editor(p)
            note(e, "load SMILES \(smi)")
            if target == "layer" { e.addLayer(m, name: smi) } else { e.replaceMolecule(m, actionName: "Structure from SMILES"); e.fitView() }
            return ["built": m.formula, "atoms": m.atoms.count, "where": target, "smiles": SMILES.write(m)]
        case "open":
            guard let path = p["path"] as? String else { throw AgentFailure(code: "bad_request", message: "give a path") }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentFailure(code: "not_found", message: "no such file: \(url.path)") }
            if p["as_layer"] as? Bool == true {
                let e = try editor(p)
                note(e, "add layer \(url.lastPathComponent)")
                do { try e.addLayers(from: [url]) } catch { throw AgentFailure(code: "read_failed", message: error.localizedDescription) }
                return ["layers": e.layers.count]
            }
            DocumentOpener.open(url)
            return ["opened": url.path]
        case "screenshot":
            let e = try editor(p)
            let r = e.viewport.renderer
            let view = r.view.bounds.size
            let w = min(max((p["width"] as? Int) ?? 1200, 64), 4096)
            let aspect = view.width > 0 && view.height > 0 ? Double(view.width / view.height) : 4.0 / 3
            let h = min(max((p["height"] as? Int) ?? Int(Double(w) / aspect), 64), 4096)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-agent-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            do { try r.exportImage(to: url, options: .pixels(width: w, height: h, dpi: 144)) }
            catch { throw AgentFailure(code: "render_failed", message: "\(error)") }
            let data = try Data(contentsOf: url)
            return ["png_base64": data.base64EncodedString(), "width": w, "height": h]
        case "draw":
            let d: Depiction
            let smiles: String
            if let smi = p["smiles"] as? String, !smi.isEmpty {
                do { d = try Depictor.depict(smiles: smi) } catch { throw AgentFailure(code: "bad_smiles", message: "not a valid SMILES: \(error)") }
                smiles = smi
            } else {
                let e = try editor(p)
                guard !e.molecule.atoms.isEmpty else { throw AgentFailure(code: "empty", message: "the window has no structure") }
                d = Depictor.depict(e.molecule)
                smiles = SMILES.write(e.molecule)
            }
            let drawing = StructureDrawing(d, options: .init(atomNumbers: p["atom_numbers"] as? Bool ?? false))
            var out: [String: Any] = ["svg": DrawingExport.svg(drawing, colorByElement: true), "smiles": smiles]
            if let png = DrawingExport.pngData(drawing, style: DrawingStyle(), scale: 2) { out["png_base64"] = png.base64EncodedString() }
            return out
        case "structure":
            let e = try editor(p)
            let fmt = ((p["format"] as? String) ?? "xyz").lowercased()
            guard !e.displayedMolecule.atoms.isEmpty else { throw AgentFailure(code: "empty", message: "the window has no structure") }
            switch fmt {
            case "smiles": return ["format": fmt, "text": SMILES.write(e.displayedMolecule)]
            case "cdxml", "chemdraw": return ["format": "cdxml", "text": Depictor.depict(e.displayedMolecule).cdxml()]
            case "mol2d": return ["format": fmt, "text": Depictor.depict(e.displayedMolecule).molfile2D()]
            case "xyz", "mol", "sdf", "pdb", "cml", "gjf", "com": break
            default: throw AgentFailure(code: "bad_format", message: "formats: xyz, mol, sdf, pdb, cml, com (Gaussian input; gjf also works), smiles, cdxml, mol2d")
            }
            do {
                let text = String(decoding: try IOBridge.write(e.displayedMolecule, ext: fmt), as: UTF8.self)
                return ["format": fmt, "text": text]
            } catch { throw AgentFailure(code: "bad_format", message: "can't write .\(fmt): \(error.localizedDescription)") }
        default:
            throw AgentFailure(code: "unknown_method", message: "unknown method \(method)")
        }
    }

    /// Run console commands in a window; they also appear in that window's command line.
    static func run(_ line: String, in e: EditorModel) -> [String: Any] {
        note(e, line)
        let console = e.console
        console.append(.input, "agent › " + line)
        var ok = true
        var output: [String] = []
        for r in console.executor.execute(line) {
            ok = ok && r.success
            for m in r.messages {
                console.append(m.level == .error ? .error : m.level == .warning ? .warning : .info, m.text)
                output.append((m.level == .error ? "error: " : m.level == .warning ? "warning: " : "") + m.text)
            }
        }
        return ["success": ok, "output": output.joined(separator: "\n")]
    }

    static func note(_ e: EditorModel, _ what: String) {
        e.statusMessage = "Agent: " + (what.count > 80 ? String(what.prefix(77)) + "…" : what)
    }

    static func summary(_ e: EditorModel, index: Int) -> [String: Any] {
        let m = e.molecule
        var s: [String: Any] = [
            "window": index,
            "title": e.viewport.renderer.view.window?.title ?? "",
            "file": e.fileURL?.path ?? NSNull(),
            "atoms": m.atoms.count,
            "formula": m.atoms.isEmpty ? "" : m.formula,
            "charge": m.charge, "multiplicity": m.multiplicity,
            "selection": e.selection.sorted().map { $0 + 1 },
            "style": e.renderOptions.style.rawValue,
            "panels": ["drawing": e.showDrawing, "layers": e.showLayers, "console": e.showConsole],
        ]
        let heavy = m.atoms.filter { $0.atomicNumber != 1 }.count
        if !m.atoms.isEmpty && heavy <= 300 { s["smiles"] = SMILES.write(m) }
        s["layers"] = e.layers.enumerated().map { k, l -> [String: Any] in
            var d: [String: Any] = ["layer": k + 1, "name": l.name, "atoms": l.molecule.atoms.count, "opacity": l.opacity, "visible": l.visible]
            if let f = l.fit { d["rmsd"] = f.rmsd; d["heavy_rmsd"] = f.heavyRMSD; d["aligned_on"] = f.atoms.rawValue; d["matched_atoms"] = f.matched }
            if let pr = l.problem { d["problem"] = pr }
            return d
        }
        if let r = e.result {
            var calc: [String: Any] = ["frames": r.steps.count, "normal_modes": r.normalModes.count, "orbitals": r.orbitals.count,
                                       "excited_states": r.excitedStates.count]
            if let en = r.energies.last { calc["final_energy_hartree"] = en }
            let schemes = e.chargeSchemes
            if !schemes.isEmpty { calc["charge_schemes"] = schemes; calc["charge_scheme"] = e.activeChargeScheme ?? "" }
            s["calculation"] = calc
        }
        if let t = e.md {
            var md: [String: Any] = ["frames": t.frameCount, "frame": (e.mdFrame ?? 0) + 1, "stride": t.stride]
            if let p = t.sourcePath { md["file"] = p }
            s["trajectory"] = md
        }
        if let ms = e.molSurface { s["surface"] = ["type": ms.kind.rawValue, "colouring": ms.colouring.rawValue, "summary": e.molSurfaceInfo] }
        if let d = e.densityView { s["density"] = d.title }
        if !e.activities.isEmpty {
            s["busy"] = e.activities.map { a -> [String: Any] in
                var d: [String: Any] = ["task": a.title]
                if let f = a.progress.fraction { d["progress"] = (f * 100).rounded() / 100 }
                return d
            }
        }
        return s
    }
}

/// The app's command set, for listing to agents.
@MainActor enum CommandRegistryAccess {
    static let app = CommandRegistry.app()
}
