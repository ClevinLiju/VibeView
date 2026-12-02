import SwiftUI
import UniformTypeIdentifiers
import MolCore
import MolRender

/// Floating panel over the 3D view: the structure plus its overlaid layers, with opacity, colour,
/// alignment and RMSD. Files dropped on it are added as layers.
struct LayersPanel: View {
    @ObservedObject var editor: EditorModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Layers", systemImage: "square.3.layers.3d").font(.headline)
                Spacer()
                addMenu
                Button { editor.showLayers = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Hide the layers panel (layers stay visible)")
            }
            referenceRow
            if editor.layers.isEmpty {
                Text("Drop structure files here, or use + to add files, a snapshot of this structure, or optimisation frames. Layers are aligned on the structure and their RMSD is shown.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(editor.layers) { l in LayerRow(editor: editor, layer: l) }
                    }
                }
                .frame(height: min(CGFloat(editor.layers.count) * 84, 270))
                Divider()
                HStack(spacing: 8) {
                    Picker("Align on", selection: $editor.layerAlignAtoms) {
                        Text("Heavy atoms").tag(AlignmentAtoms.heavy)
                        Text("All atoms").tag(AlignmentAtoms.all)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                    .onChange(of: editor.layerAlignAtoms) { _, _ in if editor.layers.contains(where: { $0.fit != nil }) { editor.alignAllLayers() } }
                    Button("Align All") { editor.alignAllLayers() }
                        .help("Superpose every layer on the structure (Kabsch fit) and report the RMSD")
                }
            }
        }
        .padding(12)
        .frame(width: 330)
        .panelCard()
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2) } }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        do { try editor.addLayers(from: [url]) } catch { editor.statusMessage = error.localizedDescription }
                    }
                }
            }
            return true
        }
        .padding(10)
    }

    private var addMenu: some View {
        Menu {
            Button("Add Files…") { editor.chooseLayerFiles() }
            Button("Add Snapshot of Structure") { editor.addSnapshotLayer() }
            if let n = editor.result?.steps.count, n > 1 {
                Button("Add First Frame") { editor.addFrameLayers([0]) }
                Button("Add First and Last Frames") { editor.addFrameLayers([0, n - 1]) }
            }
            if !editor.layers.isEmpty {
                Divider()
                Button("Remove All Layers", role: .destructive) { editor.clearLayers() }
            }
        } label: { Image(systemName: "plus") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Add layers")
    }

    private var referenceRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: "atom").foregroundStyle(.secondary)
                Text(editor.molecule.title.isEmpty ? "Structure" : editor.molecule.title).lineLimit(1)
                Spacer()
                Text("reference").font(.caption).foregroundStyle(.secondary)
            }
            OpacitySlider(value: $editor.referenceOpacity)
        }
    }
}

private struct LayerRow: View {
    @ObservedObject var editor: EditorModel
    let layer: MoleculeLayer

    private var index: Int? { editor.layerIndex(layer.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button { toggleTint() } label: {
                    Circle()
                        .fill(layer.tint.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? Color.clear)
                        .overlay(Circle().strokeBorder(.secondary, lineWidth: layer.tint == nil ? 1 : 0))
                        .overlay { if layer.tint == nil { Text("C").font(.system(size: 8, weight: .bold)) } }
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)
                .help(layer.tint == nil ? "Element colours. Click for a single tint." : "Single tint. Click for element colours.")
                Text(layer.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { set { $0.visible.toggle() } } label: {
                    Image(systemName: layer.visible ? "eye" : "eye.slash").foregroundStyle(layer.visible ? .primary : .secondary)
                }
                .buttonStyle(.plain).help(layer.visible ? "Hide layer" : "Show layer")
                Menu {
                    Button("Align on Structure") { editor.alignLayer(layer.id) }
                    Button("Reset to File Coordinates") { editor.resetLayer(layer.id) }
                    Button("Use as Structure") { editor.makeLayerReference(layer.id) }
                    Divider()
                    Button("Remove", role: .destructive) { editor.removeLayer(layer.id) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            OpacitySlider(value: Binding(get: { layer.opacity }, set: { v in set { $0.opacity = v } }))
            if let f = layer.fit {
                Text("RMSD " + EditorModel.fitSummary(f)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } else if let p = layer.problem {
                Text(p).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Not aligned (file coordinates)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func set(_ change: (inout MoleculeLayer) -> Void) {
        guard let i = index else { return }
        change(&editor.layers[i])
    }

    private func toggleTint() {
        set { l in l.tint = l.tint == nil ? LayerPalette.next(after: editor.layers.filter { $0.id != l.id }) : nil }
    }
}

private struct OpacitySlider: View {
    @Binding var value: Double
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.lefthalf.filled").font(.caption).foregroundStyle(.secondary)
            Slider(value: $value, in: 0.05...1).controlSize(.small)
            Text("\(Int((value * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
        }
        .help("Opacity")
    }
}
