// Right-click Modify Bond / Angle / Dihedral (GaussView style) and custom atom colours.
// Linux port of VibeViewApp/Interaction/ModifyPanel.swift and AtomColors.swift; the geometry itself is MolBuild
// GeometryModify, shared with macOS.
import Foundation
import CGtk
import MolCore
import MolBuild
import MolRender

/// Which atoms move when a bond length, angle or dihedral is changed.
typealias ModifyMove = GeometryModify.Moving
extension GeometryModify.Moving {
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

/// A Modify session. While `atoms` is short the user picks the rest in the viewport; once complete, edits are
/// previewed live from `base` and committed as one undo step.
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

    var title: String {
        switch kind { case .distance: "Modify Bond"; case .angle: "Modify Angle"; case .dihedral: "Modify Dihedral" }
    }
}

extension EditorModel {
    /// Start Modify Bond / Angle / Dihedral with `atoms` already chosen (any shortfall is picked in the view).
    func beginModify(_ kind: MeasureMode, atoms: [Int]) {
        guard frameIndex == nil else { statusMessage = "Leave frame browsing to modify the structure"; return }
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
        s.value = GeometryModify.value(molecule, s.atoms)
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
        GeometryModify.set(&m, s.atoms, to: v, moving: s.move)
        molecule = m
    }

    func commitModify() {
        guard let s = modify else { return }
        defer { endModify() }
        guard let base = s.base else { return }
        let edited = molecule
        molecule = base
        apply(s.title) { $0 = edited }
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

    /// "O3" style name of atom `i`.
    func atomName(_ i: Int?) -> String {
        guard let i, molecule.atoms.indices.contains(i) else { return "?" }
        return "\(ElementInfo.symbol(molecule.atoms[i].atomicNumber))\(i + 1)"
    }

    // MARK: Atom colours

    /// Swatches offered in the right-click Colour menu.
    static let colorPresets: [(String, SIMD3<Double>)] = [
        ("Red", SIMD3(0.90, 0.16, 0.16)), ("Orange", SIMD3(1.00, 0.55, 0.10)), ("Yellow", SIMD3(1.00, 0.85, 0.15)),
        ("Green", SIMD3(0.25, 0.75, 0.30)), ("Teal", SIMD3(0.15, 0.70, 0.70)), ("Blue", SIMD3(0.20, 0.45, 0.95)),
        ("Purple", SIMD3(0.60, 0.35, 0.85)), ("Pink", SIMD3(1.00, 0.50, 0.75)), ("White", SIMD3(0.97, 0.97, 0.97)),
        ("Grey", SIMD3(0.55, 0.55, 0.58)), ("Black", SIMD3(0.12, 0.12, 0.13)),
    ]

    /// Give `atoms` a custom colour (nil = back to the element colour). Successive changes within a second
    /// (adjusting the colour chooser) are one undo step.
    func setAtomColor(_ atoms: Set<Int>, _ color: SIMD3<Double>?) {
        let valid = atoms.filter { molecule.atoms.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let name = color == nil ? "Reset Atom Colour" : "Colour Atoms"
        apply(name, coalesce: true) { m in for i in valid { m.atoms[i].customColor = color } }
    }

    /// The colour an atom is drawn with now (custom or element).
    func displayColor(of i: Int) -> SIMD3<Double> {
        guard molecule.atoms.indices.contains(i) else { return SIMD3(0.5, 0.5, 0.5) }
        if let c = molecule.atoms[i].customColor { return c }
        let e = ElementPalette.color(molecule.atoms[i].atomicNumber)
        return SIMD3(e.r, e.g, e.b)
    }

    func atomsOfElement(_ z: Int) -> Set<Int> { Set(molecule.atoms.indices.filter { molecule.atoms[$0].atomicNumber == z }) }

    /// Atoms for a Modify item of the context menu: a bonded selection of the right size, the right-clicked bond,
    /// or the right-clicked atom (the rest are picked in the view).
    func modifyAtoms(_ kind: MeasureMode, hit: PickTarget) -> [Int] {
        let mol = molecule
        if let c = GeometryModify.chain(selection, in: mol), c.count == kind.atomCount { return c }
        if kind == .distance, case .bond(let k) = hit, mol.bonds.indices.contains(k) { return [mol.bonds[k].a, mol.bonds[k].b] }
        if case .atom(let a) = hit { return [a] }
        return []
    }
}

/// The Modify panel shown over the viewport (top right) while a session is active.
@MainActor
final class ModifyPanel {
    let root: Ptr
    private weak var editor: EditorModel?
    private let title: Ptr
    private let atomsLabel: Ptr
    private let prompt: Ptr
    private let editBox: Ptr
    private let slider: Ptr
    private let entry: Ptr
    private let unit: Ptr
    private let moveBox: Ptr
    private var move: Ptr?
    private let keep: Ptr
    private var sliderSignal: UInt = 0
    private var updating = false
    private var moveTitles: [String] = []

    init(editor: EditorModel) {
        self.editor = editor
        title = Gtk.label("", css: "vv-heading")
        W(title).hexpand()
        let close = Gtk.button("", icon: "window-close-symbolic", flat: true) { [weak editor] in editor?.cancelModify() }
        W(close).tooltip("Cancel (Esc)")
        let head = Gtk.hbox(6, [Gtk.image("document-edit-symbolic"), title, close])
        atomsLabel = Gtk.label("", css: "vv-caption")
        gtk_widget_add_css_class(cast(atomsLabel), "monospace")
        prompt = Gtk.label("", css: "vv-caption")

        slider = Gtk.scale(0, 0, 1, step: 0.01) { _ in }
        entry = Gtk.entry()
        gtk_editable_set_width_chars(cast(entry), 8)
        gtk_entry_set_alignment(cast(entry), 1)
        unit = Gtk.label("Å")
        let valueRow = Gtk.hbox(6, [slider, entry, unit])
        moveBox = Gtk.hbox(6, [Gtk.label("Move")])
        let note = Gtk.label("Highlighted atoms move; the rest stay fixed.", wrap: true, css: "vv-caption")
        keep = Gtk.check("Keep measurement on screen") { [weak editor] on in editor?.modify?.keepMonitor = on }
        W(keep).tooltip("After OK, the value stays labelled in the view and is listed in the Gauge panel")
        let cancel = Gtk.button("Cancel") { [weak editor] in editor?.cancelModify() }
        let ok = Gtk.button("OK") { }
        gtk_widget_add_css_class(cast(ok), "suggested-action")
        let buttons = Gtk.hbox(6, [cancel, ok])
        W(buttons).halign(GTK_ALIGN_END)
        editBox = Gtk.vbox(8, [valueRow, moveBox, note, keep])
        root = Gtk.vbox(8, [head, atomsLabel, prompt, editBox, buttons])
        W(root).css("vv-card").size(320, -1)

        sliderSignal = Signal.void(slider, "value-changed") { [weak self] in
            guard let self, !self.updating else { return }
            self.editor?.previewModify(gtk_range_get_value(cast(self.slider)))
        }
        Signal.void(entry, "activate") { [weak self] in self?.submitText() }
        Signal.void(ok, "clicked") { [weak self] in
            guard let self, let e = self.editor else { return }
            if e.modify?.isPicking == false { self.submitText() }
            e.commitModify()
        }
        W(ok).sensitive(true)
        editor.observe([.modify, .molecule]) { [weak self] c in self?.refresh(c) }
        refresh(.modify)
    }

    private func refresh(_ change: EditorChange) {
        guard let e = editor else { return }
        guard let s = e.modify else { W(root).visible(false); return }
        W(root).visible(true)
        Gtk.setLabel(title, s.title)
        Gtk.setLabel(atomsLabel, (0..<s.kind.atomCount).map { k in
            "\(k + 1) " + (k < s.atoms.count ? e.atomName(s.atoms[k]) : "?")
        }.joined(separator: "  ·  "))
        let left = s.kind.atomCount - s.atoms.count
        Gtk.setLabel(prompt, "Click \(left) more atom\(left == 1 ? "" : "s") in the view.")
        W(prompt).visible(s.isPicking)
        W(editBox).visible(!s.isPicking)
        guard !s.isPicking else { return }

        updating = true
        defer { updating = false }
        let r = range(s)
        gtk_range_set_range(cast(slider), r.lowerBound, r.upperBound)
        gtk_range_set_value(cast(slider), min(max(s.value, r.lowerBound), r.upperBound))
        if gtk_widget_has_focus(cast(entry)) == 0 || change == .modify { Gtk.setText(entry, format(s)) }
        Gtk.setLabel(unit, s.kind == .distance ? "Å" : "°")
        Gtk.setCheck(keep, s.keepMonitor)

        // Move choices name the actual end atoms, so rebuild the drop-down when they change.
        let titles = ModifyMove.allCases.map { $0.title(first: e.atomName(s.atoms.first), last: e.atomName(s.atoms.last)) }
        if titles != moveTitles {
            moveTitles = titles
            if let move { Gtk.remove(moveBox, move) }
            let d = Gtk.dropdown(titles, selected: ModifyMove.allCases.firstIndex(of: s.move) ?? 0) { [weak self] i in
                guard let self, !self.updating, let e = self.editor, var cur = e.modify else { return }
                cur.move = ModifyMove.allCases[i]
                e.modify = cur
                e.previewModify(cur.value)
                e.showModifyMovingAtoms()
            }
            W(d).hexpand()
            Gtk.append(moveBox, d)
            move = d
        } else if let move {
            Gtk.setDropdown(move, ModifyMove.allCases.firstIndex(of: s.move) ?? 0)
        }
    }

    private func submitText() {
        guard let e = editor, let s = e.modify, !s.isPicking else { return }
        guard let v = resParseNumber(Gtk.text(entry)) else { Gtk.setText(entry, format(s)); return }
        switch s.kind {
        case .distance: guard v > 0.3 else { e.statusMessage = "Distance must be above 0.3 Å"; Gtk.setText(entry, format(s)); return }
        case .angle: guard v > 0, v < 180 else { e.statusMessage = "Angle must be between 0° and 180°"; Gtk.setText(entry, format(s)); return }
        case .dihedral: break
        }
        e.previewModify(v)
    }

    private func range(_ s: ModifySession) -> ClosedRange<Double> {
        switch s.kind {
        case .distance:
            let start = s.base.map { GeometryModify.value($0, s.atoms) } ?? s.value
            return 0.5...max(5, start * 2)
        case .angle: return 1...179
        case .dihedral: return -180...180
        }
    }

    private func format(_ s: ModifySession) -> String {
        s.isPicking ? "" : String(format: s.kind == .distance ? "%.4f" : "%.2f", s.value)
    }
}
