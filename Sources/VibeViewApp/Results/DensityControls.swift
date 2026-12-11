import SwiftUI
import MolCore
import MolAnalysis

/// Log-scaled isovalue slider shared by the density pictures.
struct DensityIsovalueSlider: View {
    @ObservedObject var editor: EditorModel
    var lo = 0.0002, hi = 0.1
    var body: some View {
        HStack {
            Text(editor.densityView == .nci ? "s" : "Isovalue").font(.caption).foregroundStyle(.secondary)
            if let r = editor.densityView?.isovalueRange {
                Slider(value: Binding(get: { min(max(editor.densityIsovalue, r.lowerBound), r.upperBound) },
                                      set: { editor.densityIsovalue = $0 }), in: r)
            } else {
            Slider(value: Binding(get: { log(max(editor.densityIsovalue, lo) / lo) / log(hi / lo) },
                                  set: { editor.densityIsovalue = lo * pow(hi / lo, $0) }), in: 0...1)
            }
            SliderValueField(value: $editor.densityIsovalue,
                             format: editor.densityView?.isovalueRange != nil ? "%.3f" : "%.4f",
                             range: editor.densityView?.isovalueRange ?? 0.00001...1, width: 60)
        }
    }
}

/// Electron and spin density (Orbitals tab).
struct DensityControls: View {
    @ObservedObject var editor: EditorModel

    var body: some View {
        let ground: DensityView? = [.total, .spin, .esp, .elf, .nci].contains(editor.densityView) ? editor.densityView : nil
        let spin = editor.wavefunction.map(WavefunctionSurfaces.hasSpin) ?? false
        HStack {
            Text("Density").font(.caption).foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { ground }, set: { editor.showDensity($0) })) {
                Text("None").tag(DensityView?.none)
                Text("Electron density").tag(DensityView?.some(.total))
                Text("ESP on the density").tag(DensityView?.some(.esp))
                if spin { Text("Spin density").tag(DensityView?.some(.spin)) }
                Divider()
                Text("ELF (bonds and lone pairs)").tag(DensityView?.some(.elf))
                Text("NCI (non-covalent interactions)").tag(DensityView?.some(.nci))
            }
            .labelsHidden().fixedSize()
            .disabled(editor.wavefunction == nil)
            .help(editor.wavefunction == nil ? "Needs the .fchk or Molden file of the calculation"
                  : "Draw the total electron density, the density coloured by the electrostatic potential (red negative, blue positive), the spin density (α − β: blue α excess, orange β excess) of an open-shell structure, the electron localisation function (ELF), or non-covalent interactions (NCI: blue hydrogen bonds, green van der Waals, red steric clashes)")
        }
        if ground != nil {
            DensityIsovalueSlider(editor: editor)
            if !editor.densityInfo.isEmpty { Text(editor.densityInfo).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Pictures of the selected excited state (UV-Vis tab).
struct ExcitedStateControls: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult
    let state: Int

    private var homo: Int? { result.orbitals.filter { $0.occupied && $0.spin != .beta }.map(\.index).max() }

    private func name(_ mo: Int) -> String {
        guard let h = homo else { return "\(mo)" }
        let d = mo - h
        if d == 0 { return "HOMO" }
        if d == 1 { return "LUMO" }
        return d < 0 ? "HOMO\(d)" : "LUMO+\(d - 1)"
    }

    var body: some View {
        let st = result.excitedStates[state]
        let amps = (st.amplitudes ?? []).sorted { abs($0.coefficient) > abs($1.coefficient) }
        let total = amps.reduce(0) { $0 + $1.coefficient * $1.coefficient }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("S\(state + 1)").font(.headline)
                Text(String(format: "%.3f eV · %.1f nm · f = %.4f", st.energyEV, st.wavelengthNM, st.oscillatorStrength))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            if !amps.isEmpty {
                ForEach(Array(amps.prefix(3).enumerated()), id: \.offset) { _, a in
                    let spin = a.spin == .beta ? " β" : a.spin == .alpha ? " α" : ""
                    Text("\(name(a.from)) → \(name(a.to))\(spin)   \(String(format: "%.0f%%", total > 0 ? a.coefficient * a.coefficient / total * 100 : 0))")
                        .font(.caption.monospacedDigit())
                }
            }
            let current: ExcitedPicture? = { if case .excited(let k, let p) = editor.densityView, k == state { return p }; return nil }()
            HStack {
                Picker("", selection: Binding(get: { current }, set: { p in editor.showDensity(p.map { .excited(state: state, kind: $0) }) })) {
                    Text("No picture").tag(ExcitedPicture?.none)
                    ForEach(ExcitedPicture.allCases) { Text($0.title).tag(ExcitedPicture?.some($0)) }
                }
                .labelsHidden().fixedSize()
                .disabled(amps.isEmpty || editor.wavefunction == nil)
                .help(current?.help ?? "Draw where the electron goes in this excitation")
            }
            if amps.isEmpty {
                Text("The output doesn't list the orbital pairs of this state.").font(.caption).foregroundStyle(.secondary)
            } else if editor.wavefunction == nil {
                Text("Open the .fchk or Molden file of this calculation to draw the state.").font(.caption).foregroundStyle(.secondary)
            }
            if current != nil {
                DensityIsovalueSlider(editor: editor)
                if !editor.densityInfo.isEmpty { Text(editor.densityInfo).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
