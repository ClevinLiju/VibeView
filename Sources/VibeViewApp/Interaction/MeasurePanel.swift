import SwiftUI
import MolCore
import MolBuild
import MolRender

/// Gauge floating in the 3D view (only while the inspector is hidden; otherwise the inspector's tool card shows it).
struct MeasurePanel: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Gauge", systemImage: "ruler").font(.headline)
            MeasureControls(editor: editor)
        }
        .padding(10)
        .frame(width: 290)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(10)
    }
}

/// The Gauge card: choose distance / angle / dihedral, click 2–4 atoms, and the measurement is kept as a row. Type a
/// value into any row, or open one for a slider and the choice of which end moves (`GaugeSession.swift`).
struct MeasureControls: View {
    @ObservedObject var editor: EditorModel
    @StateObject private var drafts = StateBox<[Int: String]>([:])

    private var browsing: Bool { editor.frameIndex != nil || editor.mdFrame != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Measure", selection: Binding(get: { editor.measureMode }, set: { m in
                guard m != editor.measureMode else { return }
                editor.closeGauge()
                editor.measureMode = m
            })) {
                ForEach(MeasureMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            if editor.tool == .measure {
                let need = editor.measureMode.atomCount
                let have = editor.measurePicks.count % (need + 1)
                Text(have == 0 || have == need ? "Click \(need) atoms." : "\(have) of \(need) atoms picked…")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !editor.monitors.isEmpty {
                Divider()
                ForEach(Array(editor.monitors.enumerated()), id: \.offset) { idx, mon in row(idx, mon) }
            }
            if !(editor.monitors.isEmpty && editor.measurePicks.isEmpty) {
                Button("Clear All") { editor.monitors = []; editor.closeGauge(); drafts.value = [:] }.controlSize(.small)
            }
        }
        .onDisappear { editor.commitGaugeDrag() }
    }

    private func name(_ i: Int?) -> String {
        guard let i, editor.molecule.atoms.indices.contains(i) else { return "?" }
        return "\(ElementInfo.symbol(editor.molecule.atoms[i].atomicNumber))\(i + 1)"
    }

    @ViewBuilder private func row(_ idx: Int, _ mon: Monitor) -> some View {
        let m = editor.displayedMolecule
        if mon.atoms.allSatisfy({ m.atoms.indices.contains($0) }) {
            let v = GeometryModify.value(m, mon.atoms)
            let unit = mon.atoms.count == 2 ? "Å" : "°"
            let session = editor.gauge.flatMap { $0.atoms == mon.atoms ? $0 : nil }
            HStack(spacing: 6) {
                Button { session == nil ? editor.openGauge(mon.atoms) : editor.closeGauge() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(session == nil ? 0 : 90))
                        Text(mon.atoms.map { name($0) }.joined(separator: "–")).font(.caption.monospaced()).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(session == nil ? "Show the slider and choose which end moves" : "Hide the slider")
                TextField("", text: Binding(get: { drafts.value[idx] ?? String(format: unit == "Å" ? "%.3f" : "%.1f", v) },
                                            set: { drafts.value[idx] = $0 }))
                    .textFieldStyle(.roundedBorder).frame(width: 70).multilineTextAlignment(.trailing)
                    .onSubmit { commit(idx, mon) }
                    .help("Type a new value and press Return")
                Text(unit).frame(width: 14, alignment: .leading)
                Button { editor.monitors.remove(at: idx); drafts.value = [:] } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove this measurement")
            }
            if let session { controls(session, idx, v) }
        }
    }

    /// The open row's slider and Move choice.
    @ViewBuilder private func controls(_ s: GaugeSession, _ idx: Int, _ measured: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Slider(value: Binding(get: { min(max(s.drag?.value ?? measured, s.range.lowerBound), s.range.upperBound) }, set: { v in
                drafts.value[idx] = nil
                editor.dragGauge(to: v)
                // Arrow keys and VoiceOver change the value without a drag to wait for the end of.
                if NSEvent.pressedMouseButtons & 1 == 0 { editor.commitGaugeDrag(coalesce: true) }
            }), in: s.range) { editing in
                if !editing { editor.commitGaugeDrag() }
            }
            .labelsHidden()
            .accessibilityLabel(s.atoms.count == 2 ? "Distance" : s.atoms.count == 3 ? "Angle" : "Dihedral")
            Picker("Move", selection: Binding(get: { s.move }, set: { editor.setGaugeMove($0) })) {
                ForEach(GaugeMove.allCases) { Text($0.title(first: name(s.atoms.first), last: name(s.atoms.last))).tag($0) }
            }
            Text(browsing ? "Leave frame browsing to change the structure." : "Highlighted atoms move; the rest stay fixed.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .controlSize(.small)
        .disabled(browsing)
        .padding(.leading, 14)
    }

    private func commit(_ idx: Int, _ mon: Monitor) {
        defer { drafts.value[idx] = nil }
        guard let s = drafts.value[idx], let v = Double(s.trimmingCharacters(in: .whitespaces)) else { return }
        editor.setMonitor(mon, to: v)
    }
}

/// Link tool panel: bond order for new bonds and a reminder of the gestures.
struct LinkPanel: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Link", systemImage: "link").font(.headline)
            LinkControls(editor: editor)
        }
        .padding(10)
        .frame(width: 260)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(10)
    }
}

struct LinkControls: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Order", selection: $editor.bondOrder) {
                Text("Single").tag(BondOrder.single)
                Text("Double").tag(BondOrder.double)
                Text("Triple").tag(BondOrder.triple)
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(editor.bondPick.map { "Atom \($0 + 1) picked: click the second atom." }
                 ?? "Click two atoms to bond them, even across fragments. Click a bond to set its order; ⌥-click a bond to delete it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
