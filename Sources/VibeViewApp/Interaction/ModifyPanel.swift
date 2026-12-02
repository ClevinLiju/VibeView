import SwiftUI
import AppKit
import MolCore
import MolBuild

/// Which atoms move when a bond length, angle or dihedral is changed (GaussView's per-end choice, simplified).
typealias ModifyMove = GeometryModify.Moving
extension GeometryModify.Moving: Identifiable {
    public var id: String { rawValue }
    /// Menu text naming the actual end atoms, e.g. "H6 and its attached atoms".
    func title(first: String, last: String) -> String {
        switch self {
        case .smaller: "Auto: whichever end is smaller"
        case .last: "\(last) and its attached atoms"
        case .first: "\(first) and its attached atoms"
        case .both: "Both ends, half each"
        }
    }
}

/// A right-click "Modify Bond / Angle / Dihedral" session. While `atoms` is short the user picks the
/// rest in the viewport; once complete, edits are previewed live from `base` and committed as one undo step.
struct ModifySession {
    var kind: MeasureMode
    var atoms: [Int]
    var base: Molecule? = nil          // structure when editing started (nil while picking)
    var value: Double = 0
    var move: ModifyMove = .smaller
    var previousTool: EditorTool
    var previousSelection: Set<Int> = []
    /// Keep the measurement on screen (as a monitor) after OK.
    var keepMonitor = false
    var isPicking: Bool { atoms.count < kind.atomCount }
}

extension ModifySession {
    static func measure(_ kind: MeasureMode, _ a: [Int], in m: Molecule) -> Double { GeometryModify.value(m, a) }
    static func set(_ kind: MeasureMode, _ a: [Int], to v: Double, move: ModifyMove, in m: inout Molecule) {
        GeometryModify.set(&m, a, to: v, moving: move)
    }
    static func chain(_ sel: Set<Int>, in m: Molecule) -> [Int]? { GeometryModify.chain(sel, in: m) }
}

extension EditorModel {
    /// Start Modify Bond / Angle / Dihedral with `atoms` already chosen (any shortfall is picked in the view).
    func beginModify(_ kind: MeasureMode, atoms: [Int]) {
        guard frameIndex == nil else { statusMessage = "Leave frame browsing to modify the structure"; NSSound.beep(); return }
        if modify != nil { cancelModify() }
        let prefill = Array(atoms.prefix(kind.atomCount))
        modify = ModifySession(kind: kind, atoms: prefill, previousTool: tool, previousSelection: selection)
        if modify!.isPicking {
            tool = .measure
            measureMode = kind
            measurePicks = prefill
        } else {
            startModifyEditing()
        }
    }

    /// Viewport click while a Modify session is picking atoms.
    func modifyPick(_ i: Int) {
        guard var s = modify, s.isPicking, !s.atoms.contains(i) else { return }
        s.atoms.append(i)
        modify = s
        measurePicks = s.atoms
        if !s.isPicking { startModifyEditing() }
    }

    private func startModifyEditing() {
        guard var s = modify else { return }
        s.base = molecule
        s.value = ModifySession.measure(s.kind, s.atoms, in: molecule)
        modify = s
        measurePicks = s.atoms
        showModifyMovingAtoms()
        tool = s.previousTool == .measure ? .rotate : s.previousTool
    }

    /// Highlight (select) the atoms the current Move choice will move.
    func showModifyMovingAtoms() {
        guard let s = modify, let base = s.base else { return }
        selection = GeometryModify.movingAtoms(base, s.atoms, moving: s.move)
        selectedBond = nil
    }

    /// Live preview (not an undo step): recompute from the starting structure.
    func previewModify(_ v: Double) {
        guard var s = modify, let base = s.base else { return }
        s.value = v
        modify = s
        var m = base
        ModifySession.set(s.kind, s.atoms, to: v, move: s.move, in: &m)
        molecule = m
    }

    func commitModify() {
        guard let s = modify else { return }
        defer { endModify() }
        guard let base = s.base else { return }
        let edited = molecule
        molecule = base
        let name = switch s.kind { case .distance: "Modify Bond"; case .angle: "Modify Angle"; case .dihedral: "Modify Dihedral" }
        apply(name) { $0 = edited }
        if s.keepMonitor { addMonitor(for: s.atoms) }
    }

    func cancelModify() {
        if let base = modify?.base { molecule = base }
        endModify()
    }

    private func endModify() {
        guard let s = modify else { return }
        modify = nil
        measurePicks = []
        selection = s.previousSelection.filter { $0 < molecule.atoms.count }
        if tool == .measure && s.isPicking { tool = s.previousTool == .measure ? .rotate : s.previousTool }
    }
}

/// GaussView-style Modify Bond / Angle / Dihedral panel shown over the viewport.
struct ModifyPanel: View {
    @ObservedObject var editor: EditorModel
    @State private var text = ""

    var body: some View {
        if let s = editor.modify {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(title(s.kind), systemImage: symbol(s.kind)).font(.headline)
                    Spacer()
                    Button { editor.cancelModify() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Cancel (Esc)")
                }
                Text(atomLabel(s)).font(.caption.monospaced()).foregroundStyle(.secondary)
                if s.isPicking {
                    Text("Click \(s.kind.atomCount - s.atoms.count) more atom\(s.kind.atomCount - s.atoms.count == 1 ? "" : "s") in the view.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack { Spacer(); Button("Cancel") { editor.cancelModify() }.keyboardShortcut(.cancelAction) }
                } else {
                    editing(s)
                }
            }
            .padding(10)
            .frame(width: 300)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(10)
            .onAppear { text = format(s) }
            .onChange(of: editor.modify?.value) { _, _ in if let s = editor.modify { text = format(s) } }
            .onChange(of: editor.modify?.isPicking) { _, _ in if let s = editor.modify { text = format(s) } }
        }
    }

    @ViewBuilder private func editing(_ s: ModifySession) -> some View {
        let r = range(s)
        HStack(spacing: 6) {
            Slider(value: Binding(get: { min(max(s.value, r.lowerBound), r.upperBound) }, set: { editor.previewModify($0) }), in: r)
            TextField("", text: $text)
                .textFieldStyle(.roundedBorder).frame(width: 72).multilineTextAlignment(.trailing)
                .onSubmit { submitText(s) }
            Text(s.kind == .distance ? "Å" : "°").frame(width: 14, alignment: .leading)
        }
        Picker("Move", selection: Binding(get: { s.move }, set: { m in
            guard var cur = editor.modify else { return }
            cur.move = m
            editor.modify = cur
            editor.previewModify(cur.value)
            editor.showModifyMovingAtoms()
        })) {
            ForEach(ModifyMove.allCases) { Text($0.title(first: name(s.atoms.first), last: name(s.atoms.last))).tag($0) }
        }
        .controlSize(.small)
        Text("Highlighted atoms move; the rest stay fixed.")
            .font(.caption).foregroundStyle(.secondary)
        Toggle("Keep measurement on screen", isOn: Binding(get: { s.keepMonitor }, set: { k in
            guard var cur = editor.modify else { return }
            cur.keepMonitor = k
            editor.modify = cur
        }))
        .controlSize(.small)
        .help("After OK, the value stays labelled in the view and is listed in the measurement panel")
        HStack {
            Spacer()
            Button("Cancel") { editor.cancelModify() }.keyboardShortcut(.cancelAction)
            Button("OK") { submitText(s); editor.commitModify() }.keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
    }

    private func submitText(_ s: ModifySession) {
        guard let v = Double(text.trimmingCharacters(in: .whitespaces)) else { text = format(s); return }
        switch s.kind {
        case .distance: guard v > 0.3 else { editor.statusMessage = "Distance must be above 0.3 Å"; text = format(s); return }
        case .angle: guard v > 0, v < 180 else { editor.statusMessage = "Angle must be between 0° and 180°"; text = format(s); return }
        case .dihedral: break
        }
        editor.previewModify(v)
    }

    private func range(_ s: ModifySession) -> ClosedRange<Double> {
        switch s.kind {
        case .distance:
            let start = s.base.map { ModifySession.measure(.distance, s.atoms, in: $0) } ?? s.value
            return 0.5...max(5, start * 2)
        case .angle: return 1...179
        case .dihedral: return -180...180
        }
    }

    private func format(_ s: ModifySession) -> String {
        s.isPicking ? "" : String(format: s.kind == .distance ? "%.4f" : "%.2f", s.value)
    }

    /// "1 O3  ·  2 C1  ·  3 ?" — the numbers match the badges drawn on the atoms in the view.
    private func atomLabel(_ s: ModifySession) -> String {
        (0..<s.kind.atomCount).map { k in "\(k + 1) " + (k < s.atoms.count ? name(s.atoms[k]) : "?") }.joined(separator: "  ·  ")
    }

    private func name(_ i: Int?) -> String {
        let m = editor.molecule
        guard let i, m.atoms.indices.contains(i) else { return "?" }
        return "\(ElementInfo.symbol(m.atoms[i].atomicNumber))\(i + 1)"
    }

    private func title(_ k: MeasureMode) -> String {
        switch k { case .distance: "Modify Bond"; case .angle: "Modify Angle"; case .dihedral: "Modify Dihedral" }
    }
    private func symbol(_ k: MeasureMode) -> String {
        switch k { case .distance: "ruler"; case .angle: "angle"; case .dihedral: "rotate.3d" }
    }
}
