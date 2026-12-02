import Foundation
import CGtk
import CGtkShim
import MolCore
import MolBuild
import MolCompute

// Linux port of VibeViewApp/Lookup/NameLookupSheet.swift: find a structure by name, CAS number, SMILES or database
// ID in PubChem, the RCSB PDB, ChEMBL, DrugBank (through PubChem) or NCI CACTUS (MolCompute `StructureLookup`);
// sketch with the pick, insert it, or open it in a new window. PDB entries open as their own PDB / mmCIF document.

struct LookupFailure: LocalizedError { let message: String; init(_ m: String) { message = m }; var errorDescription: String? { message } }

/// PNG bytes → GtkPicture (via GdkTexture).
@MainActor enum PictureLoader {
    static func picture(_ data: Data?, side: Int32) -> Ptr {
        let pic = raw(gtk_picture_new())!
        gtk_picture_set_content_fit(cast(pic), GTK_CONTENT_FIT_CONTAIN)
        gtk_picture_set_can_shrink(cast(pic), 1)
        W(pic).size(side, side)
        set(pic, data, side: side)
        return pic
    }

    static func set(_ pic: Ptr, _ data: Data?, side: Int32) {
        guard let data, !data.isEmpty else {
            gtk_picture_set_paintable(cast(pic), nil)
            return
        }
        let bytes = data.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(bytes) }
        var err: UnsafeMutablePointer<GError>?
        if let tex = gdk_texture_new_from_bytes(bytes, &err) {
            gtk_picture_set_paintable(cast(pic), tex)
            g_object_unref(raw(tex))
        } else {
            if let err { g_error_free(err) }
            gtk_picture_set_paintable(cast(pic), nil)
        }
    }

    static func image(_ data: Data, side: Int32) -> Ptr {
        let img = raw(gtk_image_new())!
        gtk_image_set_pixel_size(cast(img), side)
        let bytes = data.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
        defer { g_bytes_unref(bytes) }
        var err: UnsafeMutablePointer<GError>?
        if let tex = gdk_texture_new_from_bytes(bytes, &err) {
            gtk_image_set_from_paintable(cast(img), OpaquePointer(UnsafeMutableRawPointer(tex)))
            g_object_unref(raw(tex))
        } else if let err { g_error_free(err) }
        return img
    }

    /// Picture on a white rounded card (PubChem depictions are drawn on white); a placeholder icon when empty.
    static func card(_ data: Data?, side: Int32) -> Ptr {
        if data == nil || data!.isEmpty {
            let i = Gtk.image("image-missing-symbolic", pixelSize: side * 4 / 10)
            W(i).size(side, side).css("dim-label")
            return i
        }
        // Small sides: a GtkImage scales its paintable to the pixel size (a GtkPicture asks for its natural size,
        // which is large for RCSB images).
        let p = side < 100 ? image(data!, side: side) : picture(data, side: side)
        let b = Gtk.vbox(0, [p])
        W(b).css("vv-thumb").size(side, side).valign(GTK_ALIGN_START)
        gtk_widget_set_overflow(cast(b), GTK_OVERFLOW_HIDDEN)
        return b
    }
}

@MainActor
final class NameLookupSheet {
    static func present(editor: EditorModel, parent: Ptr) {
        let s = NameLookupSheet(editor: editor, parent: parent)
        open.append(s)
        s.sheet.present()
        W(s.queryEntry).grabFocus()
    }
    private static var open: [NameLookupSheet] = []
    /// Test hook (UITestHooks): types the query into the newest sheet and searches.
    static var testQuery: String? {
        didSet { if let q = testQuery, let s = open.last { Gtk.setText(s.queryEntry, q); s.search() } }
    }

    let editor: EditorModel
    let sheet: SheetWindow
    private let lookup = StructureLookup()
    private var source: LookupSource = LookupSource(rawValue: UserDefaults.standard.string(forKey: "vibeview.lookup.source") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: "vibeview.lookup.source") }
    }
    private var notice: String?
    private var sourcePicker: Segmented!
    private var noticeLabel: Ptr!
    private var creditLabel: Ptr!
    private var busyLabel: Ptr!
    private var openEntryButton: Ptr!
    private var searchTask: Task<Void, Never>?
    private var candidates: [LookupCandidate] = []
    private var selected: Int?
    private var busy = false
    private var working = false
    private var message: String?

    private var queryEntry: Ptr!
    private var searchButton: Ptr!
    private var list: Ptr!
    private var listStack: Ptr!
    private var listScroll: Ptr!
    private var listPlaceholder: Ptr!
    private var busyBox: Ptr!
    private var detail: Ptr!
    private var messageLabel: Ptr!
    private var errorLabel: Ptr!
    private var spinner: Ptr!
    private var insertButton: Ptr!
    private var newWindowButton: Ptr!
    private var sketchButton: Ptr!
    private var rebuilding = false

    private init(editor: EditorModel, parent: Ptr) {
        self.editor = editor
        sheet = SheetWindow(parent: parent, title: "Find a Structure", width: 780, height: 600)
        CalcUI.installCSS()
        build()
        sheet.onClose = { [weak self] in
            guard let self else { return }
            self.searchTask?.cancel()
            Self.open.removeAll { $0 === self }
        }
    }

    private var selectedCandidate: LookupCandidate? { selected.flatMap { candidates.indices.contains($0) ? candidates[$0] : nil } }

    private func build() {
        let head = Gtk.hbox(10, [Gtk.image("system-search-symbolic", pixelSize: 32),
                                 Gtk.vbox(2, [Gtk.markup("<b>Find a Structure</b>"),
                                              Gtk.label("Search PubChem, the RCSB PDB, ChEMBL, DrugBank or NCI CACTUS by name, CAS number, SMILES or ID.",
                                                        wrap: true, css: "dim-label")])])
        let sources = LookupSource.allCases
        sourcePicker = Segmented(sources.map { $0 == .drugbank ? "DrugBank" : $0.displayName },
                                 selected: sources.firstIndex(of: source) ?? 0) { [weak self] i in
            guard let self else { return }
            self.source = sources[i]
            gtk_entry_set_placeholder_text(cast(self.queryEntry), Self.placeholder(self.source))
            Gtk.setLabel(self.creditLabel, Self.footer(self.source))
            if !Gtk.text(self.queryEntry).trimmingCharacters(in: .whitespaces).isEmpty { self.search() }
        }
        queryEntry = Gtk.entry(placeholder: Self.placeholder(source)) { [weak self] _ in self?.search() }
        W(queryEntry).hexpand()
        Gtk.onChanged(queryEntry) { [weak self] _ in self?.refreshButtons() }
        searchButton = Gtk.button("Search") { [weak self] in self?.search() }
        let row = Gtk.hbox(8, [queryEntry, searchButton])

        list = Gtk.listBox()
        Signal.pointer(list, "row-selected") { [weak self] r in
            guard let self, !self.rebuilding else { return }
            let i = Gtk.listRowIndex(r)
            self.selected = i >= 0 ? i : nil
            self.refreshDetail(); self.refreshButtons()
        }
        Signal.pointer(list, "row-activated") { [weak self] _ in self?.use(.fragment) }
        listScroll = Gtk.scrolled(list, hpolicy: GTK_POLICY_NEVER)
        W(listScroll).vexpand()
        listPlaceholder = Gtk.label("Results appear here.", xalign: 0.5, wrap: true, css: "dim-label")
        W(listPlaceholder).valign(GTK_ALIGN_CENTER).vexpand().margin(12)
        let sp = Gtk.spinner(); Gtk.spin(sp, true)
        busyLabel = Gtk.label("Searching\u{2026}", xalign: 0.5, css: "dim-label")
        busyBox = Gtk.vbox(8, [sp, busyLabel])
        W(busyBox).valign(GTK_ALIGN_CENTER).vexpand()
        listStack = Gtk.vbox(0, [listScroll, listPlaceholder, busyBox])
        let listFrame = Gtk.frame(nil, listStack)
        W(listFrame).size(300, -1)

        detail = Gtk.vbox(8)
        let detailScroll = Gtk.scrolled(detail, hpolicy: GTK_POLICY_NEVER)
        W(detailScroll).hexpand().vexpand()
        let body = Gtk.hbox(12, [listFrame, detailScroll])
        W(body).vexpand()

        messageLabel = Gtk.label("", wrap: true, css: "dim-label"); W(messageLabel).css("caption")
        noticeLabel = Gtk.label("", wrap: true, css: "dim-label"); W(noticeLabel).css("caption").visible(false)
        errorLabel = Gtk.markup("", wrap: true)
        creditLabel = Gtk.label(Self.footer(source), wrap: true, css: "dim-label")
        W(creditLabel).css("caption")
        let credit = creditLabel!

        Gtk.append(sheet.content, head)
        Gtk.append(sheet.content, sourcePicker.root)
        Gtk.append(sheet.content, row)
        Gtk.append(sheet.content, body)
        Gtk.append(sheet.content, messageLabel)
        Gtk.append(sheet.content, noticeLabel)
        Gtk.append(sheet.content, errorLabel)
        Gtk.append(sheet.content, credit)

        spinner = Gtk.spinner()
        Gtk.append(sheet.buttons, spinner)
        sheet.addButton("Cancel") { [weak self] in self?.sheet.close() }
        insertButton = sheet.addButton("Insert") { [weak self] in self?.use(.insert) }
        W(insertButton).tooltip("Insert into this window")
        newWindowButton = sheet.addButton("Open in New Window") { [weak self] in self?.use(.newWindow) }
        openEntryButton = sheet.addButton("Open Entry", suggested: true) { [weak self] in self?.use(.openPDB) }
        W(openEntryButton).tooltip("Download the PDB / mmCIF file and open it in a new window")
        sketchButton = sheet.addButton("Sketch With It", suggested: true) { [weak self] in self?.use(.fragment) }
        W(sketchButton).tooltip("Make it the current fragment: click a hydrogen to attach it, an atom to replace it, or empty space to place it")
        refreshList()
        refreshDetail()
        refreshButtons()
    }

    // MARK: Search

    private func search() {
        let q = Gtk.text(queryEntry).trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !busy else { return }
        searchTask?.cancel()
        busy = true; message = nil; notice = nil; setError(nil)
        Gtk.setLabel(busyLabel, source == .auto ? "Searching\u{2026}" : "Searching \(source.displayName)\u{2026}")
        refreshList(); refreshButtons()
        let lookup = self.lookup, src = source
        searchTask = Task { @MainActor [weak self] in
            let r = await lookup.suggest(q, source: src, limit: 8)
            guard let self, !Task.isCancelled else { return }
            let found = r.candidates
            self.candidates = found
            self.selected = found.isEmpty ? nil : 0
            self.busy = false
            self.notice = r.notice
            if found.isEmpty {
                self.message = r.error?.localizedDescription ?? "Nothing found for \u{201C}\(q)\u{201D}. Check the spelling, or try another database."
            } else if let f = found.first, f.matchKind == .spellingSuggestion {
                self.message = "Showing results for \u{201C}\(f.matchedQuery)\u{201D}."
            } else if r.resolvedSource != src, src == .auto {
                self.message = "Searched \(r.resolvedSource.displayName)."
            }
            self.refreshList(); self.refreshDetail(); self.refreshButtons()
        }
    }

    private func refreshList() {
        rebuilding = true
        Gtk.listClear(list)
        for c in candidates {
            let parts: [String?] = c.source == .pubchem || c.source == .auto
                ? [c.formula, c.casNumber.map { "CAS \($0)" }]
                : [Self.badge(c.source) + " " + c.identifier, c.formula]
            let sub = parts.compactMap { $0 }.joined(separator: " \u{00B7} ")
            let title = Gtk.label(c.title); Gtk.ellipsize(title)
            let subL = Gtk.label(sub, css: "dim-label"); W(subL).css("caption"); Gtk.ellipsize(subL)
            let r = Gtk.hbox(8, [PictureLoader.card(c.thumbnail, side: 44), Gtk.vbox(1, [title, subL])])
            W(r).margins(top: 3, bottom: 3, start: 4, end: 4)
            Gtk.listAppend(list, r)
        }
        Gtk.listSelect(list, selected)
        rebuilding = false
        let empty = candidates.isEmpty
        W(listScroll).visible(!empty && !busy)
        W(busyBox).visible(busy)
        W(listPlaceholder).visible(empty && !busy)
        Gtk.setLabel(listPlaceholder, message ?? "Results appear here.")
        Gtk.setLabel(messageLabel, !empty ? (message ?? "") : "")
        W(messageLabel).visible(!empty && message != nil)
        Gtk.setLabel(noticeLabel, notice ?? "")
        W(noticeLabel).visible(notice != nil)
    }

    private func refreshDetail() {
        Gtk.clear(detail)
        guard let c = selectedCandidate else {
            Gtk.append(detail, Gtk.label("Select a result to see its details.", css: "dim-label"))
            return
        }
        Gtk.append(detail, PictureLoader.card(c.thumbnail, side: 160))
        let t = Gtk.markup("<big><b>\(esc(c.title))</b></big>", wrap: true)
        gtk_label_set_selectable(cast(t), 1)
        Gtk.append(detail, t)
        let grid = Gtk.grid(rowSpacing: 4, columnSpacing: 10)
        var r: Int32 = 0
        func row(_ k: String, _ v: String) {
            Gtk.attach(grid, Gtk.label(k, css: "dim-label"), 0, r)
            let l = Gtk.label(v, wrap: true, selectable: true)
            gtk_label_set_lines(cast(l), 3); Gtk.ellipsize(l)
            W(l).hexpand()
            Gtk.attach(grid, l, 1, r)
            r += 1
        }
        if let f = c.formula { row("Formula", f) }
        if let w = c.molecularWeight { row("Mol. weight", String(format: "%.2f g/mol", w)) }
        if let cas = c.casNumber { row("CAS", cas) }
        if c.source != .pubchem && c.source != .auto { row(Self.badge(c.source), c.identifier) }
        if c.cid > 0 { row("PubChem CID", "\(c.cid)") }
        for d in c.details { row("", d) }
        if let n = c.iupacName, c.source != .pdb { row("IUPAC", n) }
        if let s = c.canonicalSMILES { row("SMILES", s) }
        Gtk.append(detail, grid)
        if let note = c.sourceNote {
            let l = Gtk.label(note, wrap: true, css: "dim-label"); W(l).css("caption")
            Gtk.append(detail, l)
        }
        if let url = c.webURL {
            let link = raw(gtk_link_button_new_with_label(url.absoluteString, "Open the \(Self.badge(c.source)) page"))!
            W(link).halign(GTK_ALIGN_START)
            Gtk.append(detail, link)
        }
        if !c.synonyms.isEmpty {
            let h = Gtk.markup("<small><b>Also known as</b></small>")
            W(h).margins(top: 4, bottom: 0, start: 0, end: 0)
            Gtk.append(detail, h)
            let s = Gtk.label(c.synonyms.joined(separator: " \u{00B7} "), wrap: true, selectable: true, css: "dim-label")
            W(s).css("caption")
            Gtk.append(detail, s)
        }
    }

    private func refreshButtons() {
        let q = Gtk.text(queryEntry).trimmingCharacters(in: .whitespaces)
        W(searchButton).sensitive(!q.isEmpty && !busy)
        let can = selectedCandidate != nil && !working
        for b in [insertButton!, newWindowButton!, sketchButton!, openEntryButton!] { W(b).sensitive(can) }
        // Proteins and nucleic acids open as their own document (cartoon, chains, assemblies).
        let macro = selectedCandidate?.isMacromolecule == true
        W(openEntryButton).visible(macro)
        W(sketchButton).visible(!macro)
        W(newWindowButton).visible(!macro)
        Gtk.spin(spinner, working)
        W(spinner).visible(working)
    }

    private func setError(_ e: String?) {
        Gtk.setMarkup(errorLabel, e.map { "<span foreground='#e01b24'>\u{26A0} \(esc($0))</span>" } ?? "")
        W(errorLabel).visible(e != nil)
    }

    // MARK: Use

    private enum Use { case fragment, insert, newWindow, openPDB }

    private func use(_ how: Use) {
        guard let c = selectedCandidate, !working else { return }
        working = true; setError(nil); refreshButtons()
        let lookup = self.lookup
        Task { @MainActor [weak self] in
            do {
                if how == .openPDB {
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("VibeView-Lookup", isDirectory: true)
                    let f = try await lookup.downloadPDB(id: c.id, directory: dir)
                    guard let self else { return }
                    self.working = false; self.refreshButtons()
                    DocumentOpener.open(f.url)
                    self.sheet.close()
                    return
                }
                var m = try await lookup.structure(id: c.id)
                guard let self else { return }
                defer { self.working = false; self.refreshButtons() }
                m = IOBridge.prepared(m)
                if m.title.isEmpty { m.title = c.title }
                let editor = self.editor
                switch how {
                case .fragment:
                    let id = "lookup:\(c.id)"
                    if let f = FragmentLibrary.makeFragment(id: id, name: c.title, molecule: m) {
                        FragmentLibrary.register(f)
                        editor.payload = .fragment(id)
                        editor.tool = .build
                        editor.statusMessage = "Sketching with \(c.title): click a hydrogen to attach, an atom to replace, or empty space to place."
                    } else if editor.molecule.atoms.isEmpty {
                        editor.replaceMolecule(m, actionName: "Insert \(c.title)")
                    } else {
                        throw LookupFailure("\(c.title) has no hydrogen to attach through; use Insert instead.")
                    }
                case .insert:
                    if editor.molecule.atoms.isEmpty {
                        editor.replaceMolecule(m, actionName: "Insert \(c.title)")
                    } else {
                        let off = (editor.molecule.atoms.map(\.position).map { $0.x }.max() ?? 0) + 4
                        let c0 = m.centroid
                        var moved = m
                        for i in moved.atoms.indices { moved.atoms[i].position += Vec3(off, 0, 0) - c0 }
                        editor.apply("Insert \(c.title)") { $0.buildAppend(moved) }
                    }
                    editor.viewport.renderer.fitToView(animated: true)
                case .newWindow:
                    _ = MainWindow.new(molecule: m, title: c.title)
                case .openPDB:
                    break
                }
                self.sheet.close()
            } catch {
                guard let self else { return }
                self.working = false; self.refreshButtons()
                self.setError(error.localizedDescription)
            }
        }
    }

    static func badge(_ s: LookupSource) -> String {
        switch s { case .pdb: "PDB"; case .chembl: "ChEMBL"; case .drugbank: "DrugBank"; case .cactus: "CACTUS"; case .pubchem, .auto: "PubChem" }
    }

    static func placeholder(_ s: LookupSource) -> String {
        switch s {
        case .auto: "caffeine, 50-78-2, 1CRN, CHEMBL25, DB00945\u{2026}"
        case .pubchem: "caffeine, 50-78-2, c1ccccc1, 2244\u{2026}"
        case .pdb: "1CRN, 4HHB, hemoglobin, lysozyme\u{2026}"
        case .chembl: "CHEMBL25, imatinib\u{2026}"
        case .drugbank: "DB00945, ibuprofen\u{2026}"
        case .cactus: "name, CAS number or SMILES\u{2026}"
        }
    }

    static func footer(_ s: LookupSource) -> String {
        switch s {
        case .auto: "Auto picks the database from what you type: PDB IDs go to the RCSB, CHEMBL\u{2026} IDs to ChEMBL, DB\u{2026} IDs to DrugBank; names search PubChem and the PDB. SciFinder has no public interface, so it isn't searched."
        case .pubchem: "Structures come from PubChem (NIH) 3D conformers."
        case .pdb: "Entries come from the RCSB Protein Data Bank and open as PDB / mmCIF documents."
        case .chembl: "Records come from ChEMBL (EMBL-EBI); 3D coordinates from PubChem by InChIKey, or built from the ChEMBL 2D structure."
        case .drugbank: StructureLookup.drugBankNote
        case .cactus: StructureLookup.cactusNote
        }
    }
}
