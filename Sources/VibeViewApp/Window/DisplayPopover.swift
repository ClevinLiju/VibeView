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
                Toggle("Axes", isOn: Binding(get: { editor.renderOptions.showAxes }, set: { on in
                    editor.renderOptions.showAxes = on
                    UserDefaults.standard.set(on, forKey: ViewKeys.showAxes)   // remembered for new windows
                }))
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
        }
        .formStyle(.grouped)
        // Switches in the system accent colour (not the interface tint, which is silver in Graphite), so on/off is
        // easy to tell apart.
        .toggleStyle(.switch)
        .tint(Color(nsColor: .controlAccentColor))
        .frame(width: 330, height: 520)
    }
}
