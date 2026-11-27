import Foundation
import CGtk
import MolCore
import MolIO
import MolBuild

// Z-Matrix tab (results panel, any document with atoms) and Structure ▸ From Z-Matrix….
// Linux port of VibeViewApp/Results/ZMatrixView.swift. The table lists the atoms in a connectivity-following order
// (MolIO `ZMatrixTable`). Hovering a row marks the atom and its reference atoms in the viewport, clicking selects the
// atom, and editing a distance / angle / dihedral moves the structure as one undo step, moving the smaller side.
// The text view shows the same Z-matrix as Gaussian (with or without variables) or ORCA `* int` input; it can be
// edited and applied (atom indices kept when the atoms match the table order) or opened as a new document.

enum ZMatrixField: String { case bond, angle, dihedral }

extension EditorModel {
    /// Set one internal coordinate of a Z-matrix row, moving the smaller side. Returns an error message or nil.
    @discardableResult
    func setZMatrixValue(_ row: ZMatrixTable.Row, _ field: ZMatrixField, to v: Double) -> String? {
        let n = molecule.atoms.count
        guard row.atoms.allSatisfy({ $0 < n }), v.isFinite else { return "That row no longer matches the structure." }
        switch field {
        case .bond:
            guard let a = row.bondAtom else { return "Row has no distance." }
            guard v > 0.3 else { return "Distance must be above 0.3 Å" }
            apply("Edit Z-Matrix Distance") { GeometryEdit.setDistanceMovingSmaller(&$0, a, row.atom, to: v) }
        case .angle:
            guard let a = row.bondAtom, let b = row.angleAtom else { return "Row has no angle." }
            guard v > 0, v <= 180 else { return "Angle must be between 0° and 180°" }
            apply("Edit Z-Matrix Angle") { GeometryEdit.setAngleMovingSmaller(&$0, b, a, row.atom, to: v) }
        case .dihedral:
            guard let a = row.bondAtom, let b = row.angleAtom, let c = row.dihedralAtom else { return "Row has no dihedral." }
            apply("Edit Z-Matrix Dihedral") { GeometryEdit.setDihedralMovingSmaller(&$0, c, b, a, row.atom, to: v) }
        }
        return nil
    }

    /// Apply Z-matrix text to this document (one undo step). Returns a status line.
    func applyZMatrixText(_ text: String, order: [Int]?) throws -> String {
        let parsed = try ZMatrixText.parse(text)
        let (m, mode) = ZMatrixText.apply(parsed, onto: molecule, order: order)
        replaceMolecule(m, actionName: mode == .positions ? "Edit Z-Matrix" : "Replace from Z-Matrix")
        return mode == .positions ? "Applied: \(m.atoms.count) atoms moved, indices kept"
                                  : "Replaced the structure: \(m.atoms.count) atoms from the Z-matrix"
    }

    static func openZMatrixAsNewDocument(_ text: String, title: String = "Z-Matrix") throws {
        var m = try ZMatrixText.parse(text).molecule
        if m.title.isEmpty { m.title = title }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VibeView-ZMatrix", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(title.replacingOccurrences(of: "/", with: "-").prefix(60))-\(Int(Date().timeIntervalSince1970) % 100000).mol")
        try IOBridge.write(m, ext: "mol").write(to: url)
        DocumentOpener.open(url)
    }
}

private func errorText(_ e: Error) -> String { (e as? LocalizedError)?.errorDescription ?? "\(e)" }

@MainActor final class ZMatrixView: ResultsTabContent {
    let root: Ptr
    private let editor: EditorModel
    private var observers: [Int] = []
    private var showText = false
    private var style: ZMatrixTable.TextStyle = .gaussian
    private var table: ZMatrixTable?

    private let message = ResL.caption("")
    private let body = Gtk.vbox(0)
    private var styleDropdown: Ptr!
    // Table pane
    private var list: Ptr?
    private var rowWidgets: [Ptr] = []
    private var hoveredRow: Int?
    private var savedPicks: [Int]?
    // Text pane
    private var textView: Ptr?
    private var generated = ""
    private var draft: String?
    private var settingText = false
    private var editedBox: Ptr?
    private var applyButton: Ptr?
    private var textFrame: Ptr?

    /// Rows above this count are shown read-only (labels instead of entries) to keep the table responsive.
    private static let editableRowLimit = 800

    init(editor: EditorModel) {
        self.editor = editor
        root = Gtk.vbox(0)
        let bar = Gtk.hbox(8)
        W(bar).margins(top: 5, bottom: 5, start: 10, end: 10)
        let mode = ResSegmented(["Table", "Text"], selected: 0) { [weak self] i in
            guard let self else { return }
            self.showText = i == 1
            W(self.styleDropdown).visible(self.showText)
            self.rebuild()
        }
        Gtk.append(bar, mode.root)
        let styles = ZMatrixTable.TextStyle.allCases
        styleDropdown = Gtk.dropdown(styles.map(\.title), selected: 0) { [weak self] i in
            guard let self, styles.indices.contains(i) else { return }
            self.style = styles[i]
            self.draft = nil
            self.rebuild()
        }
        W(styleDropdown).visible(false)
        Gtk.append(bar, styleDropdown)
        W(message).hexpand().halign(GTK_ALIGN_END)
        Gtk.ellipsize(message)
        Gtk.append(bar, message)
        Gtk.append(root, bar)
        Gtk.append(root, Gtk.separator())
        W(body).vexpand().hexpand()
        Gtk.append(root, body)
        observers.append(editor.observe([.molecule]) { [weak self] _ in self?.rebuild() })
        observers.append(editor.observe([.selection]) { [weak self] _ in self?.syncSelection() })
        rebuild()
    }

    func teardown() {
        endHover()
        for o in observers { editor.removeObserver(o) }
        observers = []
    }

    private func setMessage(_ s: String, bell: Bool = false) {
        Gtk.setLabel(message, s)
        if bell { gtk_widget_error_bell(cast(root)) }
    }

    private func rebuild() {
        endHover()
        table = ZMatrixTable.make(editor.molecule)
        Gtk.clear(body)
        list = nil; rowWidgets = []; textView = nil; editedBox = nil; applyButton = nil; textFrame = nil
        guard let t = table else {
            let l = Gtk.label(editor.molecule.atoms.isEmpty ? "No atoms." : "The Z-matrix view is limited to \(ZMatrixTable.maxAtoms) atoms.", xalign: 0.5)
            W(l).css("vv-res-dim").vexpand().hexpand()
            Gtk.append(body, l)
            return
        }
        Gtk.append(body, showText ? textPane(t) : tablePane(t))
    }

    // MARK: Table

    private static let w = (row: Int32(34), atom: Int32(56), ref: Int32(60), val: Int32(86))

    private func atomName(_ i: Int?) -> String {
        guard let i, editor.molecule.atoms.indices.contains(i) else { return "" }
        return Elements.symbol(editor.molecule.atoms[i].atomicNumber) + "\(i + 1)"
    }

    private func tablePane(_ t: ZMatrixTable) -> Ptr {
        let header = Gtk.hbox(4)
        W(header).margins(top: 4, bottom: 3, start: 14, end: 10)
        let w = Self.w
        for (s, wd, xa) in [("#", w.row, Float(1)), ("Atom", w.atom, 0), ("Bond to", w.ref, 0), ("Distance Å", w.val, 1),
                            ("Angle to", w.ref, 0), ("Angle °", w.val, 1), ("Dihedral to", w.ref + 10, 0), ("Dihedral °", w.val, 1)] {
            Gtk.append(header, ResL.header(s, width: wd, xalign: xa))
        }
        let l = Gtk.listBox(selection: GTK_SELECTION_NONE)
        W(l).css("vv-res-table")
        list = l
        let editable = t.rows.count <= Self.editableRowLimit
        for (r, row) in t.rows.enumerated() {
            let h = rowView(r, row, editable: editable)
            Gtk.listAppend(l, h)
            let lbRow = Gtk.listRow(l, r)!
            rowWidgets.append(lbRow)
            ResInput.onEnterLeave(lbRow, enter: { [weak self] in self?.beginHover(r, row) },
                               leave: { [weak self] in if self?.hoveredRow == r { self?.endHover() } })
        }
        Signal.pointer(l, "row-activated") { [weak self] p in
            guard let self, let t = self.table else { return }
            let i = Gtk.listRowIndex(p)
            guard t.rows.indices.contains(i) else { return }
            self.editor.selection = [t.rows[i].atom]
            self.editor.selectedBond = nil
        }
        let sc = Gtk.scrolled(l)
        W(sc).vexpand().hexpand()
        syncSelection()
        let v = Gtk.vbox(0, [header, sc])
        if !editable {
            let note = ResL.caption("Large structure: edit values in the Text view.")
            W(note).margins(top: 2, bottom: 4, start: 12, end: 12)
            Gtk.append(v, note)
        }
        return v
    }

    private func rowView(_ r: Int, _ row: ZMatrixTable.Row, editable: Bool) -> Ptr {
        let w = Self.w
        let h = Gtk.hbox(4)
        W(h).margins(top: 1, bottom: 1, start: 4, end: 4).css("vv-res-mono")
        Gtk.append(h, ResL.cell("\(r + 1)", width: w.row, xalign: 1, classes: ["vv-res-dim"]))
        Gtk.append(h, ResL.cell(atomName(row.atom), width: w.atom, classes: ["vv-res-bold"]))
        let bondTo = ResL.cell(atomName(row.bondAtom), width: w.ref, classes: row.bonded || row.bondAtom == nil ? [] : ["vv-res-orange"])
        if row.bondAtom != nil && !row.bonded { W(bondTo).tooltip("Not a bond: the reference atom is not bonded to this atom") }
        Gtk.append(h, bondTo)
        Gtk.append(h, valueCell(row.bond, "%.4f", editable: editable) { [weak self] v in self?.commit(row, .bond, v) })
        Gtk.append(h, ResL.cell(atomName(row.angleAtom), width: w.ref))
        Gtk.append(h, valueCell(row.angle, "%.2f", editable: editable) { [weak self] v in self?.commit(row, .angle, v) })
        Gtk.append(h, ResL.cell(atomName(row.dihedralAtom), width: w.ref + 10))
        Gtk.append(h, valueCell(row.dihedral, "%.2f", editable: editable) { [weak self] v in self?.commit(row, .dihedral, v) })
        return h
    }

    /// A number that edits in place: shows the value, commits a typed value on Return.
    private func valueCell(_ value: Double?, _ format: String, editable: Bool, _ onCommit: @escaping (Double) -> Void) -> Ptr {
        guard let v = value else { return ResL.cell("", width: Self.w.val) }
        let shown = String(format: format, v)
        guard editable else { return ResL.cell(shown, width: Self.w.val, xalign: 1) }
        let e = Gtk.entry(shown)
        gtk_entry_set_has_frame(cast(e), 0)
        gtk_entry_set_alignment(cast(e), 1)
        gtk_editable_set_width_chars(cast(e), 6)
        W(e).size(Self.w.val, -1).css("vv-res-cell").tooltip("Type a new value and press Return; the smaller side of the structure moves")
        Signal.void(e, "activate") {
            if let d = resParseNumber(Gtk.text(e)), abs(d - v) > 1e-9 { onCommit(d) } else { Gtk.setText(e, shown) }
        }
        let focus = raw(gtk_event_controller_focus_new())!
        Signal.void(focus, "leave") { Gtk.setText(e, shown) }
        W(e).addController(focus)
        return e
    }

    private func commit(_ row: ZMatrixTable.Row, _ f: ZMatrixField, _ v: Double) {
        // Defer: the edit rebuilds the table, which destroys the entry that is emitting the signal.
        MainLoop.idle { [weak self] in
            guard let self else { return }
            if let e = self.editor.setZMatrixValue(row, f, to: v) { self.setMessage(e, bell: true) } else { self.setMessage("") }
        }
    }

    private func syncSelection() {
        guard let t = table else { return }
        for (r, w) in rowWidgets.enumerated() where t.rows.indices.contains(r) {
            if editor.selection.contains(t.rows[r].atom) { W(w).css("vv-res-zrow-sel") } else { W(w).uncss("vv-res-zrow-sel") }
        }
    }

    /// Marks the row's atom and its reference atoms with the Gauge pick markers while hovered.
    private func beginHover(_ r: Int, _ row: ZMatrixTable.Row) {
        if savedPicks == nil { savedPicks = editor.measurePicks }
        if let h = hoveredRow, rowWidgets.indices.contains(h) { W(rowWidgets[h]).uncss("vv-res-zrow-hover") }
        hoveredRow = r
        if rowWidgets.indices.contains(r) { W(rowWidgets[r]).css("vv-res-zrow-hover") }
        editor.measurePicks = row.atoms.filter { $0 < editor.molecule.atoms.count }
    }
    private func endHover() {
        if let h = hoveredRow, rowWidgets.indices.contains(h) { W(rowWidgets[h]).uncss("vv-res-zrow-hover") }
        hoveredRow = nil
        if let s = savedPicks { editor.measurePicks = s.filter { $0 < editor.molecule.atoms.count }; savedPicks = nil }
    }

    // MARK: Text

    private func textPane(_ t: ZMatrixTable) -> Ptr {
        generated = t.text(style)
        let tv = Gtk.textView(monospace: true, editable: true)
        textView = tv
        settingText = true
        Gtk.setTextViewText(tv, draft ?? generated)
        settingText = false
        Signal.void(raw(Gtk.buffer(tv))!, "changed") { [weak self] in
            guard let self, !self.settingText, let tv = self.textView else { return }
            let s = Gtk.textViewText(tv)
            self.draft = s == self.generated ? nil : s
            self.syncDraft()
        }
        let sc = Gtk.scrolled(tv)
        W(sc).vexpand().hexpand()
        let fr = Gtk.frame(nil, sc)
        textFrame = fr
        let buttons = Gtk.hbox(8)
        let edited = Gtk.hbox(6)
        let el = Gtk.label("✎ Edited"); W(el).css("vv-res-orange").css("vv-res-caption")
        Gtk.append(edited, el)
        Gtk.append(edited, Gtk.button("Revert") { [weak self] in
            guard let self, let tv = self.textView else { return }
            self.draft = nil
            self.settingText = true
            Gtk.setTextViewText(tv, self.generated)
            self.settingText = false
            self.syncDraft()
        })
        editedBox = edited
        Gtk.append(buttons, edited)
        let spacer = Gtk.hbox(0); W(spacer).hexpand()
        Gtk.append(buttons, spacer)
        Gtk.append(buttons, Gtk.button("Copy") { [weak self] in
            guard let self else { return }
            Clipboard.setText(self.root, self.draft ?? self.generated)
            self.setMessage("Copied")
        })
        Gtk.append(buttons, Gtk.button("Open as New Document") { [weak self] in
            guard let self else { return }
            do {
                try EditorModel.openZMatrixAsNewDocument(self.draft ?? self.generated,
                                                         title: self.editor.molecule.title.isEmpty ? "Z-Matrix" : self.editor.molecule.title)
            } catch { self.setMessage(errorText(error), bell: true) }
        })
        let apply = Gtk.button("Apply") { [weak self] in
            guard let self, let t = self.table else { return }
            let text = self.draft ?? self.generated
            do {
                self.draft = nil
                let m = try self.editor.applyZMatrixText(text, order: t.order)
                self.setMessage(m)
            } catch { self.draft = text; self.setMessage(errorText(error), bell: true) }
        }
        W(apply).css("suggested-action").tooltip("Rebuild the structure from this Z-matrix; atom numbers are kept when the atoms match the table order")
        applyButton = apply
        Gtk.append(buttons, apply)
        let v = Gtk.vbox(6, [fr, buttons])
        W(v).margin(8)
        syncDraft()
        return v
    }

    private func syncDraft() {
        if let e = editedBox { W(e).visible(draft != nil) }
        if let a = applyButton { W(a).sensitive(draft != nil) }
        if let f = textFrame { if draft != nil { W(f).css("vv-res-edited") } else { W(f).uncss("vv-res-edited") } }
    }
}

// MARK: - From Z-Matrix sheet

/// Structure ▸ From Z-Matrix…: paste a Gaussian / ORCA Z-matrix and replace the structure or open it in a new window.
@MainActor enum FromZMatrixSheet {
    static let example = """
    0 1
    O
    H  1  0.96
    H  1  0.96  2  104.5
    """

    static func present(editor: EditorModel, parent: Ptr) {
        ResultsStyle.install()
        let sheet = SheetWindow(parent: parent, title: "From Z-Matrix", width: 600, height: 440)
        let title = Gtk.label("From Z-Matrix"); W(title).css("vv-res-bold")
        let help = Gtk.label("Paste a Gaussian Z-matrix (optionally with a “charge multiplicity” line and a variables section), a whole Gaussian or ORCA input, or ORCA “* int” rows.", wrap: true)
        W(help).css("vv-res-dim")
        let tv = Gtk.textView(monospace: true, editable: true)
        Gtk.setTextViewText(tv, example)
        let sc = Gtk.scrolled(tv)
        W(sc).vexpand().hexpand().size(-1, 220)
        let preview = Gtk.label("", wrap: true)
        let message = ResL.caption("")
        for x in [title, help, Gtk.frame(nil, sc), preview, message] { Gtk.append(sheet.content, x) }

        var parsed: ZMatrixText.Parsed?
        let openButton = sheet.addButton("Cancel") { sheet.close() }
        _ = openButton
        let newDoc = sheet.addButton("Open as New Document") {
            do { try EditorModel.openZMatrixAsNewDocument(Gtk.textViewText(tv)); sheet.close() }
            catch { Gtk.setLabel(message, errorText(error)) }
        }
        let build = sheet.addButton(editor.molecule.atoms.isEmpty ? "Build" : "Replace Structure", suggested: true) {
            guard let p = parsed else { return }
            var m = p.molecule
            if !p.chargeGiven { m.charge = editor.molecule.charge; m.multiplicity = editor.molecule.multiplicity }
            m.title = editor.molecule.title
            editor.replaceMolecule(m, actionName: "Build from Z-Matrix")
            editor.statusMessage = "Built \(m.atoms.count) atoms from the Z-matrix"
            sheet.close()
        }
        sheet.setDefault(build)

        let update = {
            do {
                let p = try ZMatrixText.parse(Gtk.textViewText(tv))
                parsed = p
                let f = Dictionary(p.molecule.atoms.map { ($0.atomicNumber, 1) }, uniquingKeysWith: +)
                let formula = f.keys.sorted { ($0 == 6 ? 0 : $0 == 1 ? 1 : 2, $0) < ($1 == 6 ? 0 : $1 == 1 ? 1 : 2, $1) }
                    .map { Elements.symbol($0) + (f[$0]! > 1 ? "\(f[$0]!)" : "") }.joined()
                Gtk.setLabel(preview, "✓ \(p.molecule.atoms.count) atoms (\(formula)), charge \(p.molecule.charge), multiplicity \(p.molecule.multiplicity)"
                             + (p.dummyCount > 0 ? ", \(p.dummyCount) dummy atoms dropped" : ""))
                W(preview).uncss("vv-res-red").css("vv-res-green")
            } catch {
                parsed = nil
                Gtk.setLabel(preview, "⚠ " + errorText(error))
                W(preview).uncss("vv-res-green").css("vv-res-red")
            }
            W(newDoc).sensitive(parsed != nil)
            W(build).sensitive(parsed != nil)
        }
        Signal.void(raw(Gtk.buffer(tv))!, "changed", update)
        update()
        sheet.present()
        W(tv).grabFocus()
    }
}
