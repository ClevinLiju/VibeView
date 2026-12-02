import Foundation
import CGtk
import MolCore
import MolIO

/// Calculation Setup without a molecule (Windows 0.5.1): the geometry is typed or pasted (XYZ, "El x y z" lines with
/// an optional "charge multiplicity" line, a Z-matrix, or a whole Gaussian / ORCA / Q-Chem input) or imported from a
/// file. It is checked as you type; Continue puts it in the window and opens the Calculation Setup (filled in from the
/// text when it is a whole input file).
@MainActor final class GeometryEntrySheet {
    private static var open: [GeometryEntrySheet] = []
    /// The text of the last sheet (kept for this session).
    static var lastText = ""

    private let editor: EditorModel
    private let sheet: SheetWindow
    private let text: Ptr
    private let status = Gtk.label("", xalign: 0, wrap: true, css: "vv-caption")
    private let electrons = Gtk.label("", xalign: 0, wrap: true, css: "vv-caption")
    private var continueButton: Ptr!
    private var parsed: CalcGeometryText?
    private var fileName: String?
    private var importedText: String?
    private var pending = false
    private let then: (CalcGeometryText) -> Void

    static func present(editor: EditorModel, parent: Ptr, then: @escaping (CalcGeometryText) -> Void) {
        let s = GeometryEntrySheet(editor: editor, parent: parent, then: then)
        s.sheet.present()
        open.append(s)
    }

    private init(editor: EditorModel, parent: Ptr, then: @escaping (CalcGeometryText) -> Void) {
        self.editor = editor
        self.then = then
        sheet = SheetWindow(parent: parent, title: "Calculation Setup — Geometry", width: 620, height: 520)
        text = Gtk.textView(monospace: true, editable: true)
        sheet.onClose = { [weak self] in
            guard let self else { return }
            Self.lastText = Gtk.textViewText(self.text)
            Self.open.removeAll { $0 === self }
        }
        let intro = Gtk.label("There is no structure in this window. Paste or type the geometry for the calculation, or import a file.",
                              xalign: 0, wrap: true)
        Gtk.append(sheet.content, intro)
        let scroll = Gtk.scrolled(text)
        W(scroll).vexpand().hexpand().css("frame")
        Gtk.append(sheet.content, scroll)
        let hint = Gtk.label("For example:\n0 1\nO   0.000   0.000   0.117\nH   0.000   0.757  -0.469\nH   0.000  -0.757  -0.469\n"
                             + "XYZ files, Z-matrices (with variables) and whole Gaussian / ORCA / Q-Chem inputs work too.",
                             xalign: 0, wrap: true, css: "vv-caption")
        W(hint).css("dim-label")
        Gtk.append(sheet.content, hint)
        Gtk.append(sheet.content, status)
        Gtk.append(sheet.content, electrons)

        let importB = sheet.addButton("Import…") { [weak self] in self?.importFile() }
        W(importB).tooltip("Read a geometry from .xyz, .txt, a Gaussian / ORCA / Q-Chem input, or any structure file")
        sheet.addButton("Cancel") { [weak self] in self?.sheet.close() }
        continueButton = sheet.addButton("Continue", suggested: true) { [weak self] in self?.commit() }
        sheet.setDefault(continueButton)

        Gtk.setTextViewText(text, Self.lastText)
        Signal.void(raw(Gtk.buffer(text))!, "changed") { [weak self] in
            guard let self else { return }
            if self.fileName != nil, Gtk.textViewText(self.text) != self.importedText { self.fileName = nil }
            self.parseSoon()
        }
        parse()
    }

    /// Self-test hook: Continue on the newest sheet.
    static func testContinue() { open.last?.commit() }

    private func parseSoon() {
        guard !pending else { return }
        pending = true
        MainLoop.after(0.25) { [weak self] in self?.pending = false; self?.parse() }
    }

    private func parse() {
        let t = Gtk.textViewText(text)
        W(status).css("error", false).css("success", false)
        Gtk.setLabel(electrons, "")
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            parsed = nil
            Gtk.setLabel(status, "No geometry yet. Paste or type one above, or import a file.")
            W(continueButton).sensitive(false)
            return
        }
        do {
            let g = try CalcGeometryText.parse(t, fileName: fileName)
            parsed = g
            let n = g.molecule.atoms.count
            var s = "\(n) atom\(n == 1 ? "" : "s") · \(g.molecule.formula) · \(g.formatLabel)"
            for w in g.warnings { s += " · \(w)" }
            Gtk.setLabel(status, s)
            W(status).css("success", true)
            // Charge / multiplicity consistency.
            let m = g.molecule
            let e = m.atoms.reduce(0) { $0 + $1.atomicNumber } - m.charge
            if e < 0 {
                Gtk.setLabel(electrons, "Charge \(m.charge) is more than the nuclear charge.")
            } else if (e + m.multiplicity - 1) % 2 != 0 {
                Gtk.setLabel(electrons, "\(e) electrons with charge \(m.charge): multiplicity \(m.multiplicity) is impossible (\(e % 2 == 1 ? "odd" : "even") electron count). You can fix it in the Calculation Setup.")
            } else {
                Gtk.setLabel(electrons, "\(e) electrons, charge \(m.charge), multiplicity \(m.multiplicity)\(m.multiplicity > 1 ? " (\(m.multiplicity - 1) unpaired)" : ""): consistent.\(g.chargeGiven ? "" : " (Charge and multiplicity can be set in the Calculation Setup, or on a \"0 1\" first line.)")")
            }
            W(continueButton).sensitive(true)
        } catch {
            parsed = nil
            Gtk.setLabel(status, (error.line.map { "Line \($0): " } ?? "") + error.message)
            W(status).css("error", true)
            W(continueButton).sensitive(false)
        }
    }

    private func importFile() {
        Dialogs.open(window: sheet.window, title: "Import Geometry") { [weak self] url in
            guard let self, let url else { return }
            guard let t = try? String(contentsOf: url, encoding: .utf8) ?? String(contentsOf: url, encoding: .isoLatin1) else {
                Gtk.setLabel(self.status, "Could not read \(url.lastPathComponent)"); W(self.status).css("error", true); return
            }
            self.fileName = url.lastPathComponent
            self.importedText = t
            Gtk.setTextViewText(self.text, t)
            self.fileName = url.lastPathComponent   // the "changed" handler cleared it
            self.parse()
        }
    }

    private func commit() {
        guard let g = parsed else { return }
        var m = g.molecule
        if m.title.isEmpty || m.title == "Untitled" {
            m.title = g.title.isEmpty ? (fileName.map { ($0 as NSString).deletingPathExtension } ?? "geometry") : g.title
        }
        Self.lastText = Gtk.textViewText(text)
        editor.replaceMolecule(m, actionName: "Geometry for Calculation")
        editor.viewport.renderer.fitToView(animated: false)
        sheet.close()
        // A whole Gaussian / ORCA / Q-Chem input fills in the setup (program, task, method, basis, solvent).
        var source = g
        source.sourceName = fileName
        then(source)
    }
}
