// Layers in the window: actions (File ▸ Add Layer…, View ▸ Layers), palette entries and file drops.
import Foundation
import MolCore

extension MainWindow {
    func installLayerActions(_ a: ActionSet) {
        let e = editor
        a.add("add-layer") { e.chooseLayerFiles() }
        a.toggle("show-layers", get: { e.showLayers }) { on in e.showLayers = on }
    }

    /// Files dropped while the Layers panel is open (and there is a structure) become layers. True when handled.
    func dropAsLayers(_ urls: [URL]) -> Bool {
        let e = editor
        guard e.showLayers, !e.molecule.atoms.isEmpty, !urls.isEmpty else { return false }
        do {
            let n = try e.addLayers(from: urls)
            if n > 0 { e.statusMessage = "Added \(n) layer\(n == 1 ? "" : "s")" }
        } catch {
            e.statusMessage = "Could not add the layer: \((error as? LocalizedError)?.errorDescription ?? "\(error)")"
        }
        return true
    }

    /// Command palette entries for layers.
    func layerPaletteCommands() -> [PaletteCommand] {
        let e = editor
        let has = !e.molecule.atoms.isEmpty
        func c(_ id: String, _ title: String, _ action: String? = nil, kw: [String] = [], enabled: Bool = true,
               _ run: @escaping @MainActor () -> Void) -> PaletteCommand {
            PaletteCommand(id: "action.layers." + id, title: title, icon: "view-dual-symbolic", category: "Layers",
                           keywords: ["layer", "overlay", "compare", "superpose"] + kw,
                           shortcut: action.flatMap { AppMenus.label(for: $0) }, isEnabled: enabled, perform: run)
        }
        var out = [
            c("show", e.showLayers ? "Hide Layers" : "Show Layers", "win.show-layers") { e.showLayers.toggle() },
            c("add", "Add Layer…", "win.add-layer", kw: ["conformer", "file"]) { e.chooseLayerFiles() },
            c("snapshot", "Add Snapshot of Structure as Layer", kw: ["copy", "before"], enabled: has) { e.addSnapshotLayer() },
        ]
        if let n = e.result?.steps.count, n > 1 {
            out.append(c("frames", "Add First and Last Frames as Layers", kw: ["optimization", "trajectory"]) { e.addFrameLayers([0, n - 1]) })
        }
        for w in MainWindow.windows where w !== self && !w.editor.displayedMolecule.atoms.isEmpty {
            let name = LayersPanel.windowName(w.editor)
            out.append(c("window." + name, "Add Layer from Window “\(name)”", kw: ["window"]) { [weak w] in
                if let w { e.addLayer(fromWindowOf: w.editor, name: name) }
            })
        }
        if !e.layers.isEmpty {
            out.append(c("align", "Align All Layers (RMSD)", kw: ["rmsd", "kabsch", "fit"]) { e.alignAllLayers() })
            out.append(c("heavy", "Align Layers on Heavy Atoms", kw: ["rmsd"]) { e.layerAlignAtoms = .heavy; e.alignAllLayers() })
            out.append(c("all", "Align Layers on All Atoms", kw: ["rmsd", "hydrogens"]) { e.layerAlignAtoms = .all; e.alignAllLayers() })
            out.append(c("clear", "Remove All Layers") { e.clearLayers() })
        }
        return out
    }
}
