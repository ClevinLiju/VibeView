import Foundation
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolRender

/// One molecule overlaid on the document's structure.
struct MoleculeLayer: Identifiable, Equatable {
    struct Fit: Equatable {
        var atoms: AlignmentAtoms
        var rmsd: Double
        var heavyRMSD: Double
        var matched: Int
        var reordered: Bool
    }
    let id: UUID
    var name: String
    /// Coordinates as loaded (alignment is applied on top of these; Reset restores them).
    var source: Molecule
    /// What's drawn: the source, or the source superposed on the structure.
    var molecule: Molecule
    var opacity: Double = 0.55
    /// nil: element colours.
    var tint: RGBA?
    var visible = true
    var fit: Fit?
    var problem: String?

    init(name: String, molecule: Molecule, tint: RGBA?) {
        id = UUID(); self.name = name; source = molecule; self.molecule = molecule; self.tint = tint
    }

    var overlay: OverlayLayer { OverlayLayer(id: id, molecule: molecule, opacity: opacity, tint: tint, visible: visible) }
}

/// Distinct layer tints (teal, orange, violet, pink, green, blue, gold).
enum LayerPalette {
    static let colors: [RGBA] = [
        RGBA(0.10, 0.65, 0.70), RGBA(0.95, 0.55, 0.15), RGBA(0.55, 0.35, 0.85), RGBA(0.90, 0.30, 0.55),
        RGBA(0.30, 0.70, 0.30), RGBA(0.25, 0.50, 0.90), RGBA(0.80, 0.65, 0.10),
    ]
    static func next(after layers: [MoleculeLayer]) -> RGBA {
        let used = Set(layers.compactMap(\.tint))
        return colors.first { !used.contains($0) } ?? colors[layers.count % colors.count]
    }
}

enum LayerError: LocalizedError {
    case unknown(String)
    var errorDescription: String? { if case .unknown(let s) = self { return s }; return nil }
}

extension EditorModel {
    /// Most frames a single file adds as separate layers (conformer ensembles).
    static let maxLayerFrames = 60

    @discardableResult
    func addLayer(_ m: Molecule, name: String, align: Bool = true) -> MoleculeLayer {
        var layer = MoleculeLayer(name: name, molecule: m, tint: LayerPalette.next(after: layers))
        if align && !molecule.atoms.isEmpty { realign(&layer) }
        layers.append(layer)
        showLayers = true
        return layer
    }

    /// Load files as layers. Plain multi-structure files (XYZ/SDF ensembles) add one layer per structure;
    /// calculation outputs add their final geometry. Returns how many layers were added.
    @discardableResult
    func addLayers(from urls: [URL]) throws -> Int {
        var added = 0
        for url in urls {
            let loaded = try IOBridge.read(url: url)
            let base = url.deletingPathExtension().lastPathComponent
            let ensembleExt = ["xyz", "sdf", "mol2", "pdb"].contains(url.pathExtension.lowercased())
            if ensembleExt, let steps = loaded.result?.steps, steps.count > 1 {
                for (k, s) in steps.prefix(Self.maxLayerFrames).enumerated() { addLayer(s, name: "\(base) #\(k + 1)"); added += 1 }
            } else {
                // The document becomes the reference if it's empty.
                if molecule.atoms.isEmpty && layers.isEmpty {
                    replaceMolecule(loaded.molecule, actionName: "Open \(base)")
                } else {
                    addLayer(loaded.molecule, name: base); added += 1
                }
            }
        }
        return added
    }

    /// The current structure (or browsed frame) copied into a layer, to compare against later edits.
    func addSnapshotLayer() {
        let n = layers.filter { $0.name.hasPrefix("Snapshot") }.count + 1
        let name = frameIndex.map { "Frame \($0 + 1)" } ?? "Snapshot \(n)"
        addLayer(displayedMolecule, name: name, align: false)
    }

    /// First and last optimisation frames as layers.
    func addFrameLayers(_ which: [Int]) {
        guard let steps = result?.steps else { return }
        for i in which where steps.indices.contains(i) { addLayer(steps[i], name: "Frame \(i + 1)") }
    }

    func layerIndex(_ id: UUID) -> Int? { layers.firstIndex { $0.id == id } }

    /// Superpose a layer on the structure with the current atom choice.
    func realign(_ layer: inout MoleculeLayer) {
        do {
            let r = try MoleculeAlignment.align(layer.source, onto: displayedMolecule, atoms: layerAlignAtoms)
            layer.molecule = r.transformed(layer.source)
            layer.fit = .init(atoms: layerAlignAtoms, rmsd: r.rmsd, heavyRMSD: r.heavyRMSD, matched: r.matchedAtoms,
                              reordered: r.method == .connectivity && !r.mapping.allSatisfy { $0.key == $0.value })
            layer.problem = nil
        } catch {
            layer.fit = nil
            layer.problem = "\(error)"
        }
    }

    func alignLayer(_ id: UUID) {
        guard let i = layerIndex(id) else { return }
        realign(&layers[i])
    }

    func alignAllLayers() {
        for i in layers.indices { realign(&layers[i]) }
        let ok = layers.compactMap(\.fit)
        if !ok.isEmpty { statusMessage = "Aligned \(ok.count) layer\(ok.count == 1 ? "" : "s") on \(layerAlignAtoms.title.lowercased())" }
    }

    func resetLayer(_ id: UUID) {
        guard let i = layerIndex(id) else { return }
        layers[i].molecule = layers[i].source
        layers[i].fit = nil; layers[i].problem = nil
    }

    func removeLayer(_ id: UUID) {
        layers.removeAll { $0.id == id }
        if layers.isEmpty { referenceOpacity = 1 }
    }

    func clearLayers() { layers.removeAll(); referenceOpacity = 1 }

    /// Swap a layer with the document's structure (the old structure becomes a layer).
    func makeLayerReference(_ id: UUID) {
        guard let i = layerIndex(id) else { return }
        let old = molecule
        let l = layers[i]
        replaceMolecule(l.molecule, actionName: "Use Layer as Structure")
        layers[i] = MoleculeLayer(name: molecule.title.isEmpty ? "Previous structure" : molecule.title, molecule: old, tint: l.tint)
        layers[i].opacity = l.opacity
        alignAllLayers()
    }

    /// File ▸ Add Layer…: pick structure files to overlay.
    func chooseLayerFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose structures to overlay on this one as layers"
        panel.prompt = "Add Layers"
        if let dir = fileURL?.deletingLastPathComponent() { panel.directoryURL = dir }
        guard panel.runModal() == .OK else { return }
        do {
            let n = try addLayers(from: panel.urls)
            if n > 0 { statusMessage = "Added \(n) layer\(n == 1 ? "" : "s")" }
        } catch {
            let a = NSAlert(error: error)
            a.messageText = "The layer could not be added."
            a.runModal()
        }
    }

    /// One-line RMSD summary for a layer ("0.214 Å over 12 heavy atoms").
    static func fitSummary(_ f: MoleculeLayer.Fit) -> String {
        let what = f.atoms == .heavy ? "heavy atoms" : "atoms"
        var s = String(format: "%.3f Å over %d %@", f.rmsd, f.matched, what)
        if f.atoms == .all { s += String(format: " (heavy %.3f Å)", f.heavyRMSD) }
        if f.reordered { s += ", atoms matched by bonds" }
        return s
    }
}
