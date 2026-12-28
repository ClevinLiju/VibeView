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
                LabeledContent("Atom size") { HStack { Slider(value: lookBinding(\.atomScale), in: 0.12...0.5)
                    SliderValueField(value: lookBinding(\.atomScale), format: "%.2f", range: 0.05...1, width: 46) } }
                LabeledContent("Bond thickness") { HStack { Slider(value: lookBinding(\.bondRadius), in: 0.05...0.3)
                    SliderValueField(value: lookBinding(\.bondRadius), format: "%.2f", range: 0.02...0.6, width: 46) } }
                Toggle("Bond orders", isOn: $editor.renderOptions.showBondOrders)
                Picker("Aromatic bonds", selection: $editor.renderOptions.aromaticStyle) {
                    Text("Kekulé").tag(AromaticBondStyle.kekule)
                    Text("Dashed").tag(AromaticBondStyle.dashed)
                    Text("Ring").tag(AromaticBondStyle.circle)
                    Text("Ring + dashes").tag(AromaticBondStyle.circleDashed)
                }
            }
            if editor.renderOptions.style == .cartoon {
                Section("Proteins") {
                    Picker("Cartoon colours", selection: $editor.renderOptions.cartoonColoring) {
                        Text("Auto (chains)").tag(CartoonColoring.auto)
                        Text("By chain").tag(CartoonColoring.chain)
                        Text("Secondary structure").tag(CartoonColoring.secondaryStructure)
                        Text("B factor").tag(CartoonColoring.bFactor)
                        Text("Confidence (pLDDT)").tag(CartoonColoring.confidence)
                    }
                    CartoonColourKey(editor: editor)
                    Toggle("Show water", isOn: Binding(get: { !editor.renderOptions.cartoonHidesWater }, set: { editor.renderOptions.cartoonHidesWater = !$0 }))
                }
            }
            Section("Effects") {
                let o = editor.renderOptions
                Toggle("Ambient occlusion", isOn: Binding(get: { o.ambientOcclusion }, set: { _ in editor.toggleAmbientOcclusion() }))
                if o.ambientOcclusion {
                    slider("Strength", \.ambientOcclusionIntensity, 0...3)
                    slider("Radius", \.ambientOcclusionRadius, 0.5...3, help: "How far (Å) crevices reach")
                }
                Toggle("Shadows", isOn: lookBinding(\.shadows))
                Toggle("Depth cueing (fog)", isOn: Binding(get: { o.depthCueing }, set: { _ in editor.toggleDepthCue() }))
                if o.depthCueing {
                    slider("Strength", \.fogStrength, 0.1...1, help: "How fully the back of the molecule fades")
                    slider("Start", \.fogPosition, 0...1, help: "Where the fog begins: front of the molecule … back")
                }
                Toggle("Depth blur", isOn: lookBinding(\.depthOfField))
                if o.depthOfField {
                    slider("Strength", \.depthBlurStrength, 0...1, help: "Atoms in front of and behind the rotation centre blur")
                }
                Toggle("Outline", isOn: lookBinding(\.outline))
                if o.outline {
                    slider("Width", \.outlineWidth, 0.5...4)
                    LabeledContent("Colour") {
                        HStack {
                            ColorPicker("", selection: Binding(
                                get: { let c = editor.renderOptions.resolvedOutlineColor; return Color(red: c.r, green: c.g, blue: c.b) },
                                set: { c in
                                    let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
                                    editor.renderOptions.outlineColor = RGBA(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
                                    editor.saveLook()
                                }), supportsOpacity: false).labelsHidden()
                            if o.outlineColor != nil { Button("Auto") { editor.renderOptions.outlineColor = nil; editor.saveLook() } }
                        }
                    }
                }
                Toggle("Orthographic", isOn: Binding(get: { o.projection == .orthographic }, set: { _ in editor.toggleProjection() }))
                HStack {
                    Spacer()
                    Button("Reset Look") { editor.resetLook() }
                        .disabled(LookSettings(from: o) == .default)
                        .help("Atom size, bond thickness, effect strengths, shadows, outline and depth blur back to their defaults")
                }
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
        .frame(width: 330, height: 600)
    }

    /// A look value that is remembered for new windows when changed.
    private func lookBinding<V>(_ kp: WritableKeyPath<RenderOptions, V>) -> Binding<V> {
        Binding(get: { editor.renderOptions[keyPath: kp] }, set: { editor.renderOptions[keyPath: kp] = $0; editor.saveLook() })
    }

    private func slider(_ title: String, _ kp: WritableKeyPath<RenderOptions, Double>, _ range: ClosedRange<Double>, help: String = "") -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { editor.renderOptions[keyPath: kp] }, set: { editor.renderOptions[keyPath: kp] = $0 }),
                       in: range, onEditingChanged: { if !$0 { editor.saveLook() } })
                SliderValueField(value: Binding(get: { editor.renderOptions[keyPath: kp] },
                                                set: { editor.renderOptions[keyPath: kp] = $0; editor.saveLook() }),
                                 format: "%.2f", range: range, width: 46)
            }
        }
        .padding(.leading, 12)
        .help(help)
    }
}
