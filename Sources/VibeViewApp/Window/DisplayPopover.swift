import SwiftUI
import MolRender

/// Every display setting for the window, shown from the viewport pill's ⋯ button. (Style and hydrogens are on the
/// pill itself; selection and molecule properties stay in the inspector.)
struct DisplayPopover: View {
    @ObservedObject var editor: EditorModel

    var body: some View {
        Form {
            Section("Look") {
                BackgroundColorRow(editor: editor)
                Picker("Material", selection: Binding(get: { editor.renderOptions.material }, set: { editor.setMaterial($0) })) {
                    ForEach(MaterialPreset.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Picker("Labels", selection: Binding(get: { editor.renderOptions.labelMode }, set: { editor.setLabels($0) })) {
                    ForEach(LabelMode.menuCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledContent("Atom size") { Slider(value: $editor.renderOptions.atomScale, in: 0.12...0.5) }
                Toggle("Bond orders", isOn: $editor.renderOptions.showBondOrders)
                Picker("Aromatic bonds", selection: $editor.renderOptions.aromaticStyle) {
                    Text("Kekulé").tag(AromaticBondStyle.kekule)
                    Text("Dashed").tag(AromaticBondStyle.dashed)
                    Text("Ring").tag(AromaticBondStyle.circle)
                }
            }
            if editor.renderOptions.style == .cartoon {
                Section("Proteins") {
                    Picker("Cartoon colours", selection: $editor.renderOptions.cartoonColoring) {
                        Text("Auto (chains)").tag(CartoonColoring.auto)
                        Text("By chain").tag(CartoonColoring.chain)
                        Text("Secondary structure").tag(CartoonColoring.secondaryStructure)
                    }
                    Toggle("Show water", isOn: Binding(get: { !editor.renderOptions.cartoonHidesWater }, set: { editor.renderOptions.cartoonHidesWater = !$0 }))
                }
            }
            Section("Effects") {
                Toggle("Ambient occlusion", isOn: Binding(get: { editor.renderOptions.ambientOcclusion }, set: { _ in editor.toggleAmbientOcclusion() }))
                Toggle("Depth cueing", isOn: Binding(get: { editor.renderOptions.depthCueing }, set: { _ in editor.toggleDepthCue() }))
                Toggle("Orthographic", isOn: Binding(get: { editor.renderOptions.projection == .orthographic }, set: { _ in editor.toggleProjection() }))
            }
            Section("Guides") {
                Toggle("Axes", isOn: $editor.renderOptions.showAxes)
                Toggle("Scale bar", isOn: $editor.renderOptions.showScaleBar)
                if editor.renderOptions.showScaleBar {
                    Picker("Unit", selection: $editor.renderOptions.scaleBarUnit) {
                        ForEach(ScaleBarUnit.allCases, id: \.self) { Text($0.symbol).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Toggle("Hydrogen bonds", isOn: $editor.renderOptions.showHydrogenBonds)
                    .help("Dashed lines for X–H···Y contacts (H···Y up to \(String(format: "%.1f", editor.renderOptions.hydrogenBondMaxDistance)) Å)")
            }
            Section {
                Toggle("Depth clipping (see inside)", isOn: Binding(get: { editor.renderOptions.slabNear != nil },
                                                      set: { on in
                                                          let r = max(editor.viewport.renderer.boundingSphere().radius, 2)
                                                          editor.renderOptions.slabNear = on ? r * 0.5 : nil
                                                          editor.renderOptions.slabFar = on ? r * 0.5 : nil }))
                if let near = editor.renderOptions.slabNear {
                    let r = max(editor.viewport.renderer.boundingSphere().radius, 2) * 1.2
                    LabeledContent("Slice") {
                        HStack {
                            Slider(value: Binding(get: { near }, set: { editor.renderOptions.slabNear = $0; editor.renderOptions.slabFar = $0 }),
                                   in: 0.3...max(r, 0.6))
                            Text(String(format: "%.0f Å", 2 * near)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                        }
                    }
                }
            } footer: {
                Text("Shows only a slice around the centre of rotation, to see into a pocket. Double-click an atom to centre it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 330, height: 520)
    }
}
