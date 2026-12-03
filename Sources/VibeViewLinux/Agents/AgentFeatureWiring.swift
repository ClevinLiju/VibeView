import Foundation
import MolCore

// Connects the AI agent server (Agents/AgentServer.swift) to the Linux layers and 2D drawing code, which were
// ported on separate branches: layer requests, `compare_structures`, the Cairo drawing for `draw` and the
// panel flags reported by `vibeview_status` (same fields as macOS AgentServer.swift).

@MainActor final class LinuxAgentLayers: AgentLayerSupport {
    func addLayer(_ m: Molecule, name: String, to e: EditorModel) throws {
        e.addLayer(m, name: name)
    }

    func addLayers(from urls: [URL], to e: EditorModel) throws -> Int {
        _ = try e.addLayers(from: urls)
        return e.layers.count
    }

    func summaries(_ e: EditorModel) -> [[String: Any]] {
        e.layers.enumerated().map { k, l -> [String: Any] in
            var d: [String: Any] = ["layer": k + 1, "name": l.name, "atoms": l.molecule.atoms.count, "opacity": l.opacity, "visible": l.visible]
            if let f = l.fit { d["rmsd"] = f.rmsd; d["heavy_rmsd"] = f.heavyRMSD; d["aligned_on"] = f.atoms.rawValue; d["matched_atoms"] = f.matched }
            if let pr = l.problem { d["problem"] = pr }
            return d
        }
    }
}

/// The agent's `draw` PNG with the same Cairo renderer as the 2D panel (no librsvg needed).
@MainActor final class LinuxAgentDrawing: AgentDrawingSupport {
    func png(_ d: StructureDrawing, svg: String) -> Data? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-agent-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        do { try Drawing2DExport.writePNG(d, style: Drawing2DStyle(), to: url, scale: 2) } catch { return nil }
        return try? Data(contentsOf: url)
    }
}

enum AgentFeatureWiring {
    /// Called once at startup, before the agent server can answer requests.
    @MainActor static func install() {
        AgentFeatures.layers = LinuxAgentLayers()
        AgentFeatures.drawing = LinuxAgentDrawing()
        AgentFeatures.panels["drawing"] = { $0.showDrawing }
        AgentFeatures.panels["layers"] = { $0.showLayers }
    }
}
