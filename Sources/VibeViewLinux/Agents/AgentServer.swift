import Foundation
import CGtk
import AgentKit
import MolCore
import MolIO
import MolBuild
import MolCommand
import MolRender

// Linux port of VibeViewApp/Agents/AgentServer.swift: the local control endpoint for AI agents. `vibeview-mcp`
// (the MCP server that Claude Code, Gemini CLI, Codex, LM Studio… launch) talks to the running app through a
// Unix-domain socket that only this user can open: mode 0600 inside a 0700 folder, peer uid checked
// ($XDG_RUNTIME_DIR/VibeView/agent.sock, else ~/.local/share/VibeView/agent.sock; VIBEVIEW_SOCKET overrides).
// Off until the user turns on Preferences ▸ Agents. Socket plumbing and request parsing live in AgentKit.

enum AgentSettings {
    static let enabledKey = "vibeview.agents.enabled"
    /// The setting, or VIBEVIEW_AGENTS=1 in the environment (development, tests).
    static var enabled: Bool {
        ProcessInfo.processInfo.environment["VIBEVIEW_AGENTS"] == "1" || UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// Must match `vibeview-mcp` (both use AgentSocketPath).
    static var socketPath: String { AgentSocketPath.resolve() }

    /// `vibeview-mcp`: VIBEVIEW_MCP_PATH, else next to the app binary (install layout lib/vibeview/, or the build
    /// folder), else on PATH; falls back to the expected path next to the app.
    static var mcpExecutablePath: String {
        let env = ProcessInfo.processInfo.environment
        if let p = env["VIBEVIEW_MCP_PATH"], !p.isEmpty { return p }
        let exe = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]
        let sibling = URL(fileURLWithPath: exe).deletingLastPathComponent().appendingPathComponent("vibeview-mcp").path
        if FileManager.default.isExecutableFile(atPath: sibling) { return sibling }
        for dir in (env["PATH"] ?? "").split(separator: ":") where FileManager.default.isExecutableFile(atPath: "\(dir)/vibeview-mcp") {
            return "\(dir)/vibeview-mcp"
        }
        return sibling
    }
}

nonisolated(unsafe) private var agentSocketPathForExit: String?

@MainActor
final class AgentServer {
    static let shared = AgentServer()
    private var server: AgentSocketServer?
    private(set) var lastError: String?
    var isRunning: Bool { server?.isRunning == true }

    /// Start or stop to match the setting.
    func sync() {
        if AgentSettings.enabled { start() } else { stop() }
    }

    func start() {
        guard !isRunning else { return }
        let s = AgentSocketServer(path: AgentSettings.socketPath) { line in
            // Connection threads hop to the GTK main loop (the main queue is bridged into it).
            DispatchQueue.main.sync { MainActor.assumeIsolated { AgentWire.reply(to: line) { try AgentHandler.handle($0) } } }
        }
        do {
            try s.start()
            server = s
            lastError = nil
            // Remove the socket file on exit() too (GApplication's shutdown signal covers the normal quit).
            agentSocketPathForExit = s.path
            if !Self.atexitInstalled {
                Self.atexitInstalled = true
                atexit { if let p = agentSocketPathForExit { unlink(p) } }
            }
        } catch {
            lastError = "\(error)"
            server = nil
        }
    }

    func stop() {
        server?.stop()
        server = nil
        agentSocketPathForExit = nil
    }
    private static var atexitInstalled = false
}

// MARK: - Features ported by other work (wired after merge)

/// Layers (overlay structures with RMSD). The Linux layers work sets `AgentFeatures.layers`; until then
/// layer requests answer `unavailable`.
@MainActor protocol AgentLayerSupport: AnyObject {
    func addLayer(_ m: Molecule, name: String, to e: EditorModel) throws
    /// Returns the number of layers afterwards.
    func addLayers(from urls: [URL], to e: EditorModel) throws -> Int
    /// One entry per layer, as in macOS `vibeview_status` (layer, name, atoms, opacity, visible, rmsd…).
    func summaries(_ e: EditorModel) -> [[String: Any]]
}

/// 2D drawings. The default draws the MolCore SVG and rasterises it with gdk-pixbuf; the 2D drawing work can
/// install a Cairo renderer (same look as its panel) and report its panel state.
@MainActor protocol AgentDrawingSupport: AnyObject {
    func png(_ d: StructureDrawing, svg: String) -> Data?
}

@MainActor enum AgentFeatures {
    static var layers: AgentLayerSupport?
    static var drawing: AgentDrawingSupport = PixbufDrawing()
    /// Extra panel flags reported by `vibeview_status` ("drawing", "layers"), set by the features that add them.
    static var panels: [String: (EditorModel) -> Bool] = [:]
}

@MainActor final class PixbufDrawing: AgentDrawingSupport {
    func png(_ d: StructureDrawing, svg: String) -> Data? {
        // 2× the SVG's pixel size, rasterised by the librsvg pixbuf loader when installed.
        guard let loader = gdk_pixbuf_loader_new_with_type("svg", nil) else { return nil }
        defer { g_object_unref(UnsafeMutableRawPointer(loader)) }
        let bytes = Array(svg.utf8)
        var size: (w: Int32, h: Int32) = (0, 0)
        if let m = svg.range(of: #"width="([0-9.]+)" height="([0-9.]+)""#, options: .regularExpression) {
            let nums = svg[m].split(separator: "\"").compactMap { Double($0) }
            if nums.count == 2 { size = (Int32(nums[0] * 2), Int32(nums[1] * 2)) }
        }
        if size.w > 0 { gdk_pixbuf_loader_set_size(loader, size.w, size.h) }
        let ok = bytes.withUnsafeBufferPointer { gdk_pixbuf_loader_write(loader, $0.baseAddress, gsize($0.count), nil) }
        guard ok != 0, gdk_pixbuf_loader_close(loader, nil) != 0, let pix = gdk_pixbuf_loader_get_pixbuf(loader) else { return nil }
        var buf: UnsafeMutablePointer<gchar>?
        var len: gsize = 0
        guard gdk_pixbuf_save_to_bufferv(pix, &buf, &len, "png", nil, nil, nil) != 0, let b = buf else { return nil }
        defer { g_free(b) }
        return Data(bytes: b, count: Int(len))
    }
}

// MARK: - Requests

/// Executes agent requests against the open windows (main thread).
@MainActor
enum AgentHandler {
    /// Open windows, front-most first.
    static var windows: [MainWindow] {
        let all = MainWindow.windows
        guard let f = MainWindow.focused, all.contains(where: { $0 === f }) else { return all }
        return [f] + all.filter { $0 !== f }
    }

    static func window(_ index: Int?) throws -> MainWindow {
        let ws = windows
        if let i = index {
            guard ws.indices.contains(i) else { throw AgentFailure(code: "no_window", message: "no window \(i); see vibeview_status") }
            return ws[i]
        }
        guard let w = ws.first else {
            MainWindow.new()
            throw AgentFailure(code: "no_window", message: "no document window was open; a new one is opening, retry in a moment")
        }
        return w
    }

    static func handle(_ request: AgentRequest) throws -> Any {
        switch request {
        case .ping:
            return ["app": AppInfo.name, "version": AppInfo.version]
        case .state:
            return ["app": AppInfo.name, "version": AppInfo.version, "windows": windows.enumerated().map { summary($1, index: $0) }]
        case .commands:
            let r = CommandRegistry.app()
            return ["commands": r.commands.sorted { $0.name < $1.name }.map { ["name": $0.name, "usage": $0.usage, "summary": $0.summary] }]
        case .run(let line, let w):
            return run(line, in: try window(w))
        case .loadSmiles(let smi, let target, let w):
            let m: Molecule
            do { m = try SMILES3D.build(smi) } catch { throw AgentFailure(code: "bad_smiles", message: "not a valid SMILES: \(error)") }
            if target == .new {
                let nw = MainWindow.new(molecule: m)
                note(nw.editor, "load SMILES \(smi)")
                return ["built": m.formula, "atoms": m.atoms.count, "where": "new window"]
            }
            let e = try window(w).editor
            note(e, "load SMILES \(smi)")
            if target == .layer {
                guard let layers = AgentFeatures.layers else { throw unavailable("layers") }
                try layers.addLayer(m, name: smi, to: e)
            } else {
                e.replaceMolecule(m, actionName: "Structure from SMILES")
                e.fitView()
            }
            return ["built": m.formula, "atoms": m.atoms.count, "where": target.rawValue, "smiles": SMILES.write(m)]
        case .open(let path, let asLayer, let w):
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentFailure(code: "not_found", message: "no such file: \(url.path)") }
            if asLayer {
                guard let layers = AgentFeatures.layers else { throw unavailable("layers") }
                let e = try window(w).editor
                note(e, "add layer \(url.lastPathComponent)")
                do { return ["layers": try layers.addLayers(from: [url], to: e)] }
                catch let f as AgentFailure { throw f }
                catch { throw AgentFailure(code: "read_failed", message: (error as? LocalizedError)?.errorDescription ?? "\(error)") }
            }
            // Read first so a bad file is reported to the agent rather than in a dialog.
            if url.pathExtension.lowercased() != "vibeview" {
                do { _ = try IOBridge.read(url: url) }
                catch { throw AgentFailure(code: "read_failed", message: (error as? LocalizedError)?.errorDescription ?? "\(error)") }
            }
            DocumentOpener.openOrSession(url)
            return ["opened": url.path]
        case .screenshot(let width, let height, let w):
            let e = try window(w).editor
            return try screenshot(e, width: width, height: height)
        case .draw(let smiles, let numbers, let w):
            let d: Depiction
            let smi: String
            if let s = smiles {
                do { d = try Depictor.depict(smiles: s) } catch { throw AgentFailure(code: "bad_smiles", message: "not a valid SMILES: \(error)") }
                smi = s
            } else {
                let e = try window(w).editor
                guard !e.molecule.atoms.isEmpty else { throw AgentFailure(code: "empty", message: "the window has no structure") }
                d = Depictor.depict(e.molecule)
                smi = SMILES.write(e.molecule)
            }
            let drawing = StructureDrawing(d, options: .init(atomNumbers: numbers))
            var o = StructureDrawing.SVGOptions()
            o.colorByElement = true
            let svg = drawing.svg(o)
            var out: [String: Any] = ["svg": svg, "smiles": smi]
            if let png = AgentFeatures.drawing.png(drawing, svg: svg) { out["png_base64"] = png.base64EncodedString() }
            return out
        case .structure(let fmt, let w):
            let m = displayedMolecule(try window(w).editor)
            guard !m.atoms.isEmpty else { throw AgentFailure(code: "empty", message: "the window has no structure") }
            switch fmt {
            case "smiles": return ["format": fmt, "text": SMILES.write(m)]
            case "cdxml": return ["format": fmt, "text": Depictor.depict(m).cdxml()]
            case "mol2d": return ["format": fmt, "text": Depictor.depict(m).molfile2D()]
            default:
                do { return ["format": fmt, "text": String(decoding: try IOBridge.write(m, ext: fmt), as: UTF8.self)] }
                catch { throw AgentFailure(code: "bad_format", message: "can't write .\(fmt): \(error.localizedDescription)") }
            }
        }
    }

    static func unavailable(_ what: String) -> AgentFailure {
        AgentFailure(code: "unavailable", message: "\(what) are not available in this Linux build yet")
    }

    /// The structure on screen: the browsed trajectory frame, else the document's molecule.
    static func displayedMolecule(_ e: EditorModel) -> Molecule {
        if let f = e.frameIndex, let steps = e.result?.steps, steps.indices.contains(f) { return steps[f] }
        return e.molecule
    }

    /// Run console commands in a window; they are echoed in its command line as "agent › …".
    static func run(_ line: String, in w: MainWindow) -> [String: Any] {
        note(w.editor, line)
        let console = w.ensureConsole()
        console.append(.input, "agent \u{203A} " + line)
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

    /// PNG of the 3D view through the GL offscreen exporter (same path as File ▸ Export Image).
    static func screenshot(_ e: EditorModel, width w: Int, height: Int?) throws -> [String: Any] {
        let r = e.renderer
        let view = r.viewSize
        let aspect = view.width > 0 && view.height > 0 ? Double(view.width / view.height) : 4.0 / 3
        let h = height ?? max(64, Int(Double(w) / aspect))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-agent-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        do { try r.exportImage(to: url, options: .pixels(width: w, height: h, dpi: 144)) }
        catch { throw AgentFailure(code: "render_failed", message: "\(error)") }
        guard let data = try? Data(contentsOf: url) else { throw AgentFailure(code: "render_failed", message: "no image was written") }
        return ["png_base64": data.base64EncodedString(), "width": w, "height": h]
    }

    static func note(_ e: EditorModel, _ what: String) {
        e.statusMessage = "Agent: " + (what.count > 80 ? String(what.prefix(77)) + "\u{2026}" : what)
    }

    static func summary(_ w: MainWindow, index: Int) -> [String: Any] {
        let e = w.editor
        let m = e.molecule
        var panels: [String: Any] = ["console": e.showConsole, "results": e.showResults, "inspector": e.showInspector]
        for (k, f) in AgentFeatures.panels { panels[k] = f(e) }
        var s: [String: Any] = [
            "window": index,
            "title": gtk_window_get_title(cast(w.window)).map { String(cString: $0) } ?? "",
            "file": e.fileURL?.path ?? NSNull(),
            "atoms": m.atoms.count,
            "formula": m.atoms.isEmpty ? "" : m.formula,
            "charge": m.charge, "multiplicity": m.multiplicity,
            "selection": e.selection.sorted().map { $0 + 1 },
            "style": e.renderOptions.style.rawValue,
            "panels": panels,
        ]
        let heavy = m.atoms.filter { $0.atomicNumber != 1 }.count
        if !m.atoms.isEmpty && heavy <= 300 { s["smiles"] = SMILES.write(m) }
        s["layers"] = AgentFeatures.layers?.summaries(e) ?? []
        if let r = e.result {
            var calc: [String: Any] = ["frames": r.steps.count, "normal_modes": r.normalModes.count, "orbitals": r.orbitals.count,
                                       "excited_states": r.excitedStates.count]
            if let en = r.energies.last { calc["final_energy_hartree"] = en }
            s["calculation"] = calc
        }
        return s
    }
}
