import SwiftUI
import MolCore
import MolAnalysis

struct OrbitalsView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    @State private var spin: OrbitalInfo.Spin = .alpha

    private var isBeta: Bool { unrestricted && spin == .beta }
    private var localized: OrbitalLocalization.Result? { editor.showLocalizedOrbitals ? editor.localizedOrbitals[isBeta] : nil }

    private func localizeIfNeeded() { if editor.showLocalizedOrbitals { editor.ensureLocalizedOrbitals(beta: isBeta) } }
    private var localizing: Bool { editor.activities.contains { $0.key == "localize" } }

    private var levelDiagram: OrbitalLevelDiagram { OrbitalLevelDiagram(orbitals: result.orbitals) }

    private var unrestricted: Bool { result.orbitals.contains { $0.spin == .beta } }

    /// Orbitals of the shown spin set, highest energy first.
    private var shown: [OrbitalInfo] {
        let list = unrestricted ? result.orbitals.filter { $0.spin == spin } : result.orbitals
        return list.sorted { $0.index > $1.index }
    }
    private var homo: OrbitalInfo? { shown.filter(\.occupied).max { $0.index < $1.index } }
    private var lumo: OrbitalInfo? { shown.filter { !$0.occupied }.min { $0.index < $1.index } }

    private func label(_ o: OrbitalInfo, homo: Int?) -> String {
        guard let h = homo else { return "#\(o.index)" }
        let d = o.index - h
        if d == 0 { return "HOMO" }
        if d < 0 { return "HOMO\(d)" }
        return d == 1 ? "LUMO" : "LUMO+\(d - 1)"
    }

    var body: some View {
        SplitRow(fixed: .leading, key: "vibeview.panel.orbitalWidth", width: 390, range: 320...480) {
            // When the panel is short, the controls scroll instead of pushing the tab bar out of view.
            ViewThatFits(in: .vertical) {
                controls(fill: true)
                ScrollView(.vertical) { controls(fill: false) }
            }
            .padding(10)
        } trailing: {
            orbitalList.frame(minWidth: 260)
        }
    }

    @ViewBuilder private func controls(fill: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
                if unrestricted {
                    Picker("", selection: $spin) {
                        Text("Alpha").tag(OrbitalInfo.Spin.alpha); Text("Beta").tag(OrbitalInfo.Spin.beta)
                    }.pickerStyle(.segmented).labelsHidden()
                    .onChange(of: spin) { _, _ in localizeIfNeeded(); editor.refreshOrbitalSurface() }
                }
                if editor.wavefunction != nil {
                    Picker("", selection: Binding(get: { editor.showLocalizedOrbitals }, set: { v in
                        editor.showLocalizedOrbitals = v; localizeIfNeeded(); editor.refreshOrbitalSurface()
                    })) {
                        Text("Canonical").tag(false); Text("Localised").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .help("Localised: the occupied orbitals rotated into bonds, lone pairs and cores (Pipek–Mezey). They span the same space, so the density is unchanged; empty orbitals stay canonical.")
                    if let l = localized {
                        Text("\(l.orbitals.count) localised occupied orbitals (\(l.sweeps) sweeps). Energies are ⟨F⟩ from the canonical ones.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if localizing { ProgressView().controlSize(.small) }
                }
                if let h = homo, let l = lumo {
                    let gap = (l.energy - h.energy) * SpectrumMath.hartreeToEV
                    Label(String(format: "HOMO–LUMO gap  %.3f eV", gap), systemImage: "arrow.up.and.down")
                        .font(.callout.weight(.medium)).monospacedDigit()
                }
                HStack {
                    Button("HOMO") { if let h = homo { editor.activeOrbitalIndex = h.index } }.disabled(homo == nil)
                    Button("LUMO") { if let l = lumo { editor.activeOrbitalIndex = l.index } }.disabled(lumo == nil)
                    Button("Hide") { editor.activeOrbitalIndex = nil }.disabled(editor.activeOrbitalIndex == nil)
                }
                .controlSize(.small)
                HStack {
                    Text("Isovalue").font(.caption).foregroundStyle(.secondary)
                    Slider(value: isoSlider, in: 0...1)
                    Text(String(format: "%.3f", editor.orbitalIsovalue)).monospacedDigit().font(.caption)
                        .frame(width: 40, alignment: .trailing)
                }
                OrbitalLookControls(editor: editor)
                DensityControls(editor: editor)
                if !editor.orbitalStatus.isEmpty {
                    Text(editor.orbitalStatus).font(.caption).foregroundStyle(.secondary)
                }
                OrbitalLevelDiagramView(diagram: levelDiagram, selected: editor.activeOrbitalIndex,
                                        selectedSpin: unrestricted ? (spin == .beta ? .beta : .alpha) : nil) { idx, colSpin in
                    if colSpin == .beta { spin = .beta } else if colSpin == .alpha { spin = .alpha }
                    editor.activeOrbitalIndex = idx
                }
                .frame(minHeight: 180, maxHeight: fill ? .infinity : 180)
        }
    }

    /// Log-scaled isovalue slider, 0.005 ... 0.1.
    private var isoSlider: Binding<Double> {
        Binding(get: { log(max(editor.orbitalIsovalue, 0.005) / 0.005) / log(20) },
                set: { editor.orbitalIsovalue = 0.005 * pow(20, $0) })
    }

    @ViewBuilder private var orbitalList: some View {
        if let l = localized { localizedList(l) } else { canonicalList }
    }

    /// Localised occupied orbitals (named by where they sit) above the canonical empty ones.
    private func localizedList(_ l: OrbitalLocalization.Result) -> some View {
        let virtuals = shown.filter { !$0.occupied }
        let homoIndex = homo?.index
        let occ = Array(l.orbitals.enumerated()).reversed()
        return List(selection: Binding<Int?>(get: { editor.activeOrbitalIndex }, set: { editor.activeOrbitalIndex = $0 })) {
            ForEach(virtuals, id: \.index) { o in
                HStack(spacing: 8) {
                    Image(systemName: "circle").font(.system(size: 8)).foregroundStyle(.secondary)
                    Text(label(o, homo: homoIndex)).frame(width: 150, alignment: .leading)
                    Spacer()
                    Text(String(format: "%.3f eV", o.energy * SpectrumMath.hartreeToEV))
                }
                .monospacedDigit().font(.callout).tag(Optional(o.index))
            }
            ForEach(occ, id: \.offset) { k, o in
                HStack(spacing: 8) {
                    Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(Color.accentColor)
                    Text(o.label).frame(minWidth: 150, alignment: .leading)
                        .help(o.atoms.prefix(3).map { String(format: "atom %d: %.2f e", $0.atom + 1, $0.population) }.joined(separator: ", "))
                    Spacer()
                    Text(String(format: "%.3f eV", o.energy * SpectrumMath.hartreeToEV))
                }
                .monospacedDigit().font(.callout).tag(Optional(k + 1))
            }
        }
    }

    private var canonicalList: some View {
        // Worked out once: per row they cost a filter and sort of every orbital (seconds with 1000+ orbitals).
        let shown = shown
        let homoIndex = shown.filter(\.occupied).map(\.index).max()
        let lumoIndex = shown.filter { !$0.occupied }.map(\.index).min()
        return ScrollViewReader { sp in
            List(shown, id: \.index, selection: Binding<Int?>(get: { editor.activeOrbitalIndex }, set: { editor.activeOrbitalIndex = $0 })) { o in
                HStack(spacing: 8) {
                    Image(systemName: o.occupied ? "circle.fill" : "circle")
                        .font(.system(size: 8)).foregroundStyle(o.occupied ? Color.accentColor : .secondary)
                    Text(label(o, homo: homoIndex)).fontWeight(o.index == homoIndex || o.index == lumoIndex ? .semibold : .regular)
                        .frame(width: 64, alignment: .leading)
                    Text("#\(o.index)").foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
                    Spacer()
                    Text(String(format: "%.3f eV", o.energy * SpectrumMath.hartreeToEV))
                    Text(String(format: "%.4f Ha", o.energy)).foregroundStyle(.secondary)
                }
                .monospacedDigit().font(.callout)
                .id(o.index)
            }
            .onAppear { if let l = lumoIndex { sp.scrollTo(l, anchor: .center) } }
        }
    }
}
