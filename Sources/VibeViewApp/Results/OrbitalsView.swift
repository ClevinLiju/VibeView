import SwiftUI
import AppKit
import MolRender
import MolCore
import MolAnalysis

struct OrbitalsView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    @State private var spin: OrbitalInfo.Spin = .alpha
    @FocusState private var listFocused: Bool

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
                    // Canonical, or the occupied orbitals localised by one of two methods.
                    Picker("", selection: Binding<LocalizationMethod?>(
                        get: { editor.showLocalizedOrbitals ? editor.localizationMethod : nil },
                        set: { v in
                            if let v { editor.localizationMethod = v }
                            editor.showLocalizedOrbitals = v != nil; localizeIfNeeded(); editor.refreshOrbitalSurface()
                        })) {
                        Text("Canonical").tag(LocalizationMethod?.none)
                        ForEach(LocalizationMethod.allCases, id: \.self) { Text($0.title).tag(LocalizationMethod?.some($0)) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .help("Localised orbitals: the occupied orbitals rotated into bonds, lone pairs and cores. They span the same space, so the density is unchanged; empty orbitals stay canonical.\n\n" + LocalizationMethod.allCases.map(\.detail).joined(separator: "\n\n"))
                    if let l = localized {
                        let m = editor.localizedMethodUsed[isBeta] ?? editor.localizationMethod
                        Text("\(l.orbitals.count) \(m == .ibo ? "intrinsic bond orbitals" : "Pipek–Mezey orbitals") (\(l.sweeps) sweeps). Energies are ⟨F⟩ from the canonical ones.")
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
                        .help("Remove the orbital surface (also: click the orbital again, Esc in the list, or the ✕ on the view)")
                    Button("Keep") { editor.keepActiveOrbital() }.disabled(editor.activeOrbitalIndex == nil)
                        .help("Keep this orbital on the view in its own colour, then pick another to show beside it (⌘-click in the list does the same)")
                }
                .controlSize(.small)
                if !editor.keptOrbitals.isEmpty { keptList }
                HStack {
                    Picker("", selection: Binding(get: { editor.orbitalLook.enclosedFraction != nil },
                                                  set: { editor.orbitalLook.enclosedFraction = $0 ? 0.8 : nil })) {
                        Text("Isovalue").tag(false); Text("% density").tag(true)
                    }
                    .labelsHidden().fixedSize().controlSize(.small)
                    .help("Isovalue: a fixed |ψ|. % density: the lobes enclose that share of the orbital's electron (80 % is a common choice), so diffuse and compact orbitals look alike in size.")
                    if let f = editor.orbitalLook.enclosedFraction {
                        let b = Binding(get: { f }, set: { editor.orbitalLook.enclosedFraction = min(max($0, 0.3), 0.98) })
                        Slider(value: b, in: 0.3...0.98)
                        SliderValueField(value: b, format: "%.0f", range: 0.3...0.98, scale: 100, suffix: "%", width: 52)
                    } else {
                        Slider(value: isoSlider, in: 0...1)
                        SliderValueField(value: $editor.orbitalIsovalue, format: "%.3f", range: 0.0005...0.5, width: 56)
                    }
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

    /// Orbitals kept on the view: colour (editable), name, remove.
    private var keptList: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Kept on the view").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Remove All") { editor.keptOrbitals = [] }.controlSize(.mini)
            }
            ForEach(editor.keptOrbitals, id: \.surfaceID) { k in
                HStack(spacing: 6) {
                    ColorPicker("", selection: Binding(get: { k.color.color }, set: { c in
                        if let i = editor.keptOrbitals.firstIndex(of: k) { editor.keptOrbitals[i].color = RGBA(c) }
                    }), supportsOpacity: false)
                    .labelsHidden().controlSize(.mini).frame(width: 26, height: 16)
                    .help("Colour of this orbital: a pale tint for the + lobe, a dark shade for the − lobe")
                    Text(editor.keptOrbitalTitle(k)).font(.caption).monospacedDigit().lineLimit(1)
                    Spacer()
                    Button { editor.removeKeptOrbital(k) } label: { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                        .buttonStyle(.plain).help("Remove this orbital from the view")
                }
            }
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
        let occ = Array(Array(l.orbitals.enumerated()).reversed())
        // Selection ids as before: canonical index for the virtuals, 1-based localised number for the occupied ones.
        let order = virtuals.map(\.index) + occ.map { $0.offset + 1 }
        // A lazy stack rather than a List, for the same reason as the canonical list (1000+ virtual orbitals).
        return ScrollViewReader { sp in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(virtuals, id: \.index) { o in
                        selectableRow(o.index) { sel in
                            Image(systemName: "circle").font(.system(size: 8)).foregroundStyle(sel ? Color.white : .secondary)
                            Text(label(o, homo: homoIndex)).frame(width: 150, alignment: .leading)
                            Spacer()
                            Text(String(format: "%.3f eV", o.energy * SpectrumMath.hartreeToEV))
                        }
                    }
                    ForEach(occ, id: \.offset) { k, o in
                        selectableRow(k + 1) { sel in
                            Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(sel ? Color.white : Color.accentColor)
                            Text(o.label).frame(minWidth: 150, alignment: .leading)
                                .help(o.atoms.prefix(3).map { String(format: "atom %d: %.2f e", $0.atom + 1, $0.population) }.joined(separator: ", "))
                            Spacer()
                            Text(String(format: "%.3f eV", o.energy * SpectrumMath.hartreeToEV))
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveSelection(-1, in: order, proxy: sp) }
            .onKeyPress(.downArrow) { moveSelection(1, in: order, proxy: sp) }
        }
    }

    /// One list row with the selection highlight; a click selects it (`id` is the orbital selection id).
    private func selectableRow<C: View>(_ id: Int, @ViewBuilder content: (Bool) -> C) -> some View {
        let selected = editor.activeOrbitalIndex == id
        let kept = editor.keptOrbital(for: id)
        return HStack(spacing: 8) {
            content(selected)
            // Kept orbitals: their colour at the end of the row.
            Circle().fill(kept?.color.color ?? .clear).frame(width: 8, height: 8)
                .help(kept == nil ? "" : "Kept on the view (⌘-click to remove)")
        }
            .monospacedDigit().font(.callout)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 10).frame(height: 24)
            .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(.horizontal, 6)
            .id(id)
            .contentShape(Rectangle())
            // Clicking the orbital that is drawn hides it again; ⌘-click keeps it on the view (or lets it go).
            .onTapGesture {
                if NSEvent.modifierFlags.contains(.command) {
                    if let k = kept { editor.removeKeptOrbital(k) } else { editor.keepOrbital(id); if selected { editor.activeOrbitalIndex = nil } }
                } else {
                    editor.activeOrbitalIndex = selected ? nil : id
                }
                listFocused = true
            }
    }

    private var canonicalList: some View {
        // Worked out once: per row they cost a filter and sort of every orbital (seconds with 1000+ orbitals).
        let shown = shown
        let homoIndex = shown.filter(\.occupied).map(\.index).max()
        let lumoIndex = shown.filter { !$0.occupied }.map(\.index).min()
        // A lazy stack, not a List: with 1000+ orbitals AppKit's table re-entered its own row-height cache while the
        // window loaded ("reentrant operation in its NSTableView delegate", to become an assert), and it built every
        // row's height up front. Click selects; ↑/↓ move the selection.
        return ScrollViewReader { sp in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(shown, id: \.index) { o in
                        selectableRow(o.index) { sel in canonicalRowContent(o, homo: homoIndex, lumo: lumoIndex, selected: sel) }
                            .help(editor.orbitalMakeupText(o.index, beta: isBeta).map { "Made of \($0) (Mulliken shares)" } ?? "")
                    }
                }
                .padding(.vertical, 4)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveSelection(-1, in: shown.map(\.index), proxy: sp) }
            .onKeyPress(.downArrow) { moveSelection(1, in: shown.map(\.index), proxy: sp) }
            .onKeyPress(.escape) { guard editor.activeOrbitalIndex != nil else { return .ignored }; editor.activeOrbitalIndex = nil; return .handled }
            .onAppear {
                if let l = editor.activeOrbitalIndex ?? lumoIndex { sp.scrollTo(l, anchor: .center) }
                editor.ensureOrbitalMakeup(beta: isBeta)
            }
            .onChange(of: spin) { _, _ in editor.ensureOrbitalMakeup(beta: isBeta) }
        }
    }

    @ViewBuilder
    private func canonicalRowContent(_ o: OrbitalInfo, homo: Int?, lumo: Int?, selected: Bool) -> some View {
        Image(systemName: o.occupied ? "circle.fill" : "circle")
            .font(.system(size: 8)).foregroundStyle(selected ? Color.white : (o.occupied ? Color.accentColor : .secondary))
        Text(label(o, homo: homo)).fontWeight(o.index == homo || o.index == lumo ? .semibold : .regular)
            .frame(width: 64, alignment: .leading)
        Text("#\(o.index)").foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary).frame(width: 40, alignment: .leading)
        Spacer()
        Text(String(format: "%.3f eV", o.energy * SpectrumMath.hartreeToEV))
        Text(String(format: "%.4f Ha", o.energy)).foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
    }

    private func moveSelection(_ delta: Int, in ids: [Int], proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !ids.isEmpty else { return .ignored }
        let k = ids.firstIndex { $0 == editor.activeOrbitalIndex }.map { min(max($0 + delta, 0), ids.count - 1) } ?? 0
        editor.activeOrbitalIndex = ids[k]
        proxy.scrollTo(ids[k])
        return .handled
    }
}
