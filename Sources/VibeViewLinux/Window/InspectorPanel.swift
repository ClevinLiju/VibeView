// Right-hand inspector: selected atom / bond / atoms or the molecule summary, its point group, and display options.
// Linux port of VibeViewApp/Window/InspectorView.swift.
import Foundation
import CGtk
import CCairo
import MolCore
import MolBuild
import MolRender
import simd

/// True while the widget (or a child, e.g. a GtkEntry's text) has keyboard focus.
@MainActor func hasFocusWithin(_ p: Ptr) -> Bool {
    (gtk_widget_get_state_flags(cast(p)).rawValue & GTK_STATE_FLAG_FOCUS_WITHIN.rawValue) != 0
}

/// A labelled two-column form built on GtkGrid.
@MainActor
final class Form {
    let grid: Ptr
    private var row: Int32 = 0
    init() {
        grid = Gtk.grid(rowSpacing: 6, columnSpacing: 10)
        W(grid).hexpand()
    }
    @discardableResult
    func row(_ title: String, _ widget: Ptr) -> Ptr {
        let l = Gtk.label(title, css: "dim-label")
        W(l).valign(GTK_ALIGN_CENTER)
        Gtk.attach(grid, l, 0, row)
        W(widget).hexpand()
        Gtk.attach(grid, widget, 1, row)
        row += 1
        return l
    }
    func full(_ widget: Ptr) { Gtk.attach(grid, widget, 0, row, 2); row += 1 }
    /// A read-only value label.
    @discardableResult
    func value(_ title: String, _ text: String) -> Ptr {
        let v = Gtk.label(text, xalign: 1, selectable: true)
        Gtk.ellipsize(v)
        row(title, v)
        return v
    }
}

/// A text field holding a number: Return commits, leaving the field restores the current value.
@MainActor
final class NumberField {
    let entry: Ptr
    private let format: String
    private var value: Double
    init(_ value: Double, format: String = "%.5f", commit: @escaping (Double) -> Void) {
        self.value = value
        self.format = format
        entry = Gtk.entry(String(format: format, value))
        gtk_editable_set_width_chars(cast(entry), 8)
        gtk_entry_set_alignment(cast(entry), 1)
        Signal.void(entry, "activate") { [weak self] in
            guard let self else { return }
            let t = Gtk.text(self.entry).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            if let v = Double(t) { commit(v) }
            Gtk.setText(self.entry, String(format: self.format, self.value))
        }
        let focus = raw(gtk_event_controller_focus_new())!
        Signal.void(focus, "leave") { [weak self] in
            guard let self else { return }
            Gtk.setText(self.entry, String(format: self.format, self.value))
        }
        W(entry).addController(focus)
    }
    func update(_ v: Double) {
        value = v
        if !hasFocusWithin(entry) { Gtk.setText(entry, String(format: format, v)) }
    }
}

@MainActor
final class InspectorPanel {
    let root: Ptr
    private weak var editor: EditorModel?
    private let selectionHolder: Ptr
    private let symmetryHolder: Ptr
    private var selectionKey = ""
    private var updateSelection: (() -> Void)?
    private var display: DisplaySection!
    private var symmetry: SymmetrySection!
    private var naming: NamingSection!

    init(editor: EditorModel, window: MainWindow) {
        self.editor = editor
        selectionHolder = Gtk.vbox(8)
        symmetryHolder = Gtk.vbox(8)
        let content = Gtk.vbox(10)
        W(content).margin(12)
        Gtk.append(content, selectionHolder)
        naming = NamingSection(editor: editor, window: window)
        Gtk.append(content, Gtk.separator())
        Gtk.append(content, naming.root)
        Gtk.append(content, symmetryHolder)
        display = DisplaySection(editor: editor)
        Gtk.append(content, Gtk.separator())
        Gtk.append(content, display.root)
        symmetry = SymmetrySection(editor: editor)
        Gtk.append(symmetryHolder, Gtk.separator())
        Gtk.append(symmetryHolder, symmetry.root)
        let scroller = Gtk.scrolled(content, hpolicy: GTK_POLICY_NEVER)
        W(scroller).vexpand()
        root = scroller
        W(root).size(260, -1)
        editor.observe([.molecule, .selection, .undo]) { [weak self] _ in self?.refreshSelection() }
        editor.observe([.molecule]) { [weak self] _ in self?.symmetry.schedule() }
        editor.observe([.symmetryElements, .panels]) { [weak self] _ in self?.symmetry.selectionChanged() }
        editor.observe([.renderOptions]) { [weak self] _ in self?.display.refresh() }
        refreshSelection()
        symmetry.schedule()
    }

    // MARK: Selection-dependent section

    private enum Kind { case atom(Int), bond(Int, Int), multi, summary }

    private func kind(_ e: EditorModel) -> Kind {
        let m = e.molecule
        if let b = e.selectedBond, m.bond(between: b.a, and: b.b) != nil { return .bond(b.a, b.b) }
        if e.selection.count == 1, let i = e.selection.first, m.atoms.indices.contains(i) { return .atom(i) }
        if e.selection.count == 2, let a = e.selection.min(), let b = e.selection.max(), m.atoms.indices.contains(b),
           m.bond(between: a, and: b) != nil { return .bond(a, b) }
        if e.selection.count > 1 { return .multi }
        return .summary
    }

    private func refreshSelection() {
        guard let e = editor else { return }
        W(symmetryHolder).visible(!e.molecule.atoms.isEmpty)
        let k = kind(e)
        let key: String
        switch k {
        case .atom(let i): key = "atom\(i)-\(e.molecule.atoms[i].atomicNumber)"
        case .bond(let a, let b): key = "bond\(a)-\(b)"
        case .multi: key = "multi"
        case .summary: key = "summary"
        }
        if key == selectionKey, let u = updateSelection { u(); return }
        selectionKey = key
        Gtk.clear(selectionHolder)
        switch k {
        case .atom(let i): updateSelection = buildAtom(e, i)
        case .bond(let a, let b): updateSelection = buildBond(e, a, b)
        case .multi: updateSelection = buildMulti(e)
        case .summary: updateSelection = buildSummary(e)
        }
    }

    private func heading(_ t: String) -> Ptr {
        let l = Gtk.label(t, css: "vv-heading")
        Gtk.append(selectionHolder, l)
        return l
    }

    private func buildAtom(_ e: EditorModel, _ index: Int) -> () -> Void {
        _ = heading("Atom \(index + 1)")
        let form = Form()
        let a = e.molecule.atoms[index]
        let names = (1...118).map { "\(ElementInfo.symbol($0))  \($0)" }
        let dd = Gtk.dropdown(names, selected: max(0, a.atomicNumber - 1)) { [weak e] i in
            guard let e, e.molecule.atoms.indices.contains(index), e.molecule.atoms[index].atomicNumber != i + 1 else { return }
            e.apply("Change Element") { BuildOps.setElement(&$0, atom: index, to: i + 1) }
        }
        gtk_drop_down_set_enable_search(cast(dd), 1)
        form.row("Element", dd)
        if let tag = e.viewport.renderer.residueTag(of: index) { form.value("Residue", ResidueFocusMath.residueDescription(tag)) }
        Gtk.append(selectionHolder, form.grid)

        Gtk.append(selectionHolder, Gtk.label("Position (Å)", css: "vv-section-title"))
        let pos = Form()
        var fields: [NumberField] = []
        for k in 0..<3 {
            let f = NumberField(a.position[k]) { [weak e] v in
                guard let e, e.molecule.atoms.indices.contains(index) else { return }
                e.apply("Move Atom") { $0.atoms[index].position[k] = v }
            }
            fields.append(f)
            pos.row(["x", "y", "z"][k], f.entry)
        }
        Gtk.append(selectionHolder, pos.grid)
        let info = Form()
        let hyb = info.value("Hybridization", "")
        let nb = info.value("Neighbours", "")
        let q = info.value("Partial charge", "")
        Gtk.append(selectionHolder, info.grid)
        let colour = atomColorRow(e, [index])
        let update = { [weak e] in
            guard let e, e.molecule.atoms.indices.contains(index) else { return }
            colour()
            let m = e.molecule, a = m.atoms[index]
            for k in 0..<3 { fields[k].update(a.position[k]) }
            Gtk.setLabel(hyb, BuildOps.hybridization(m, atom: index))
            Gtk.setLabel(nb, "\(m.neighbors(of: index).count)")
            Gtk.setLabel(q, String(format: "%+.4f", a.charge))
        }
        update()
        return update
    }

    /// Colour chooser for `atoms`, Reset, and (one atom) "Apply to All <El> Atoms". Returns its refresher.
    private func atomColorRow(_ e: EditorModel, _ atoms: Set<Int>) -> () -> Void {
        let first = atoms.min() ?? 0
        let tuple = { (v: SIMD3<Double>) in (v.x, v.y, v.z) }
        var updating = false
        let button = ResColorButton.make(tuple(e.displayColor(of: first)),
                                         tooltip: atoms.count == 1 ? "Colour of this atom" : "Colour of the \(atoms.count) selected atoms") { [weak e] r, g, b in
            guard !updating, let e else { return }
            let c = SIMD3(r, g, b)
            if simd_length(c - e.displayColor(of: first)) < 1e-4 { return }
            e.setAtomColor(atoms, c)
        }
        let reset = Gtk.button("Reset", flat: true) { [weak e] in e?.setAtomColor(atoms, nil) }
        W(reset).tooltip("Back to the element colour")
        let row = Gtk.hbox(6, [button, reset])
        let form = Form()
        form.row("Colour", row)
        Gtk.append(selectionHolder, form.grid)
        var applyAll: Ptr? = nil
        if atoms.count == 1, e.molecule.atoms.indices.contains(first) {
            let z = e.molecule.atoms[first].atomicNumber
            let b = Gtk.button("Apply to All \(ElementInfo.symbol(z)) Atoms") { [weak e] in
                guard let e, e.molecule.atoms.indices.contains(first) else { return }
                e.setAtomColor(e.atomsOfElement(z), e.molecule.atoms[first].customColor)
            }
            W(b).halign(GTK_ALIGN_START).tooltip("Give every \(Elements.element(z).name) atom this colour")
            Gtk.append(selectionHolder, b)
            applyAll = b
        }
        return { [weak e] in
            guard let e else { return }
            let anyCustom = atoms.contains { e.molecule.atoms.indices.contains($0) && e.molecule.atoms[$0].customColor != nil }
            updating = true
            ResColorButton.set(button, tuple(e.displayColor(of: first)))
            updating = false
            W(reset).visible(anyCustom)
            if let applyAll { W(applyAll).sensitive(e.molecule.atoms.indices.contains(first) && e.molecule.atoms[first].customColor != nil) }
        }
    }

    private func buildBond(_ e: EditorModel, _ a: Int, _ b: Int) -> () -> Void {
        _ = heading("Bond \(a + 1) – \(b + 1)")
        let form = Form()
        let d = NumberField(e.molecule.distance(a, b), format: "%.4f") { [weak e] v in
            guard let e, v > 0.2 else { return }
            e.apply("Set Distance") { $0.setDistance(a, b, to: v) }
        }
        form.row("Length (Å)", d.entry)
        let orders: [(String, BondOrder)] = [("Single", .single), ("Aromatic", .aromatic), ("Double", .double), ("Triple", .triple)]
        var updating = false
        let current = { (e: EditorModel) in e.molecule.bond(between: a, and: b)?.order ?? .single }
        let dd = Gtk.dropdown(orders.map(\.0), selected: orders.firstIndex { $0.1 == current(e) } ?? 0) { [weak e] i in
            guard let e, !updating, orders.indices.contains(i), current(e) != orders[i].1 else { return }
            e.apply("Change Bond Order") { BuildOps.setBondOrder(&$0, a, b, orders[i].1) }
            e.selectedBond = e.molecule.bond(between: a, and: b)
        }
        form.row("Order", dd)
        Gtk.append(selectionHolder, form.grid)
        let update = { [weak e] in
            guard let e, e.molecule.atoms.indices.contains(max(a, b)) else { return }
            d.update(e.molecule.distance(a, b))
            updating = true
            Gtk.setDropdown(dd, orders.firstIndex { $0.1 == current(e) } ?? 0)
            updating = false
        }
        return update
    }

    private func buildMulti(_ e: EditorModel) -> () -> Void {
        let h = heading("")
        let form = Form()
        let cx = form.value("Centroid x", ""), cy = form.value("Centroid y", ""), cz = form.value("Centroid z", "")
        Gtk.append(selectionHolder, form.grid)
        let colour = atomColorRow(e, e.selection)
        let del = Gtk.button("Delete Selection", icon: "user-trash-symbolic") { [weak e] in e?.deleteSelection() }
        W(del).halign(GTK_ALIGN_START)
        Gtk.append(selectionHolder, del)
        let update = { [weak e] in
            guard let e else { return }
            colour()
            let m = e.molecule
            let pts = e.selection.filter { m.atoms.indices.contains($0) }.map { m.atoms[$0].position }
            let c = pts.isEmpty ? Vec3.zero : Geometry.centroid(pts)
            Gtk.setLabel(h, "\(e.selection.count) atoms selected")
            Gtk.setLabel(cx, String(format: "%.4f", c.x)); Gtk.setLabel(cy, String(format: "%.4f", c.y)); Gtk.setLabel(cz, String(format: "%.4f", c.z))
        }
        update()
        return update
    }

    private func buildSummary(_ e: EditorModel) -> () -> Void {
        _ = heading("Molecule")
        let title = Gtk.entry(e.molecule.title, placeholder: "Title")
        let commitTitle = { [weak e] in
            guard let e else { return }
            let t = Gtk.text(title)
            if t != e.molecule.title { e.apply("Edit Title") { $0.title = t } }
        }
        Signal.void(title, "activate") { commitTitle() }
        let focus = raw(gtk_event_controller_focus_new())!
        Signal.void(focus, "leave") { commitTitle() }
        W(title).addController(focus)
        Gtk.append(selectionHolder, title)
        let form = Form()
        let formula = form.value("Formula", "")
        let atoms = form.value("Atoms", "")
        let bonds = form.value("Bonds", "")
        var updating = false
        let charge = Gtk.spin(Double(e.molecule.charge), -10, 10) { [weak e] v in
            guard let e, !updating, Int(v) != e.molecule.charge else { return }
            e.apply("Set Charge") { $0.charge = Int(v) }
        }
        form.row("Charge", charge)
        let mult = Gtk.spin(Double(e.molecule.multiplicity), 1, 10) { [weak e] v in
            guard let e, !updating, Int(v) != e.molecule.multiplicity else { return }
            e.apply("Set Multiplicity") { $0.multiplicity = Int(v) }
        }
        form.row("Multiplicity", mult)
        Gtk.append(selectionHolder, form.grid)
        let update = { [weak e] in
            guard let e else { return }
            let m = e.molecule
            if !hasFocusWithin(title) && Gtk.text(title) != m.title { Gtk.setText(title, m.title) }
            Gtk.setLabel(formula, hillFormula(m))
            Gtk.setLabel(atoms, "\(m.atoms.count)")
            Gtk.setLabel(bonds, "\(m.bonds.count)")
            updating = true
            Gtk.setSpin(charge, Double(m.charge)); Gtk.setSpin(mult, Double(m.multiplicity))
            updating = false
        }
        update()
        return update
    }
}

// MARK: - Symmetry

/// Point group of the current structure (detected off the main thread), with a one-click symmetrize.
@MainActor
final class SymmetrySection {
    let root: Ptr
    private weak var editor: EditorModel?
    private let groupLabel: Ptr
    private var generation = 0
    static let toleranceKey = "vibeview.symmetry.tolerance"
    private static let tolerances: [(String, Double)] = [("Tight 0.01 Å", 0.01), ("Normal 0.1 Å", 0.1), ("Loose 0.3 Å", 0.3)]
    private var tolerance: Double {
        get { UserDefaults.standard.object(forKey: Self.toleranceKey) as? Double ?? 0.1 }
        set { UserDefaults.standard.set(newValue, forKey: Self.toleranceKey) }
    }

    init(editor: EditorModel) {
        self.editor = editor
        root = Gtk.vbox(8)
        Gtk.append(root, Gtk.label("Symmetry", css: "vv-heading"))
        let form = Form()
        groupLabel = Gtk.markup("…", xalign: 1)
        form.row("Point group", groupLabel)
        let tol = tolerance
        let dd = Gtk.dropdown(Self.tolerances.map(\.0), selected: Self.tolerances.firstIndex { abs($0.1 - tol) < 1e-9 } ?? 1) { _ in }
        form.row("Tolerance", dd)
        Signal.pointer(dd, "notify::selected") { [weak self] _ in
            guard let self else { return }
            let i = Gtk.dropdownSelected(dd)
            if Self.tolerances.indices.contains(i) { self.tolerance = Self.tolerances[i].1; self.schedule() }
        }
        Gtk.append(root, form.grid)
        let sym = Gtk.button("Symmetrize") { [weak self] in
            guard let self, let e = self.editor else { return }
            let t = self.tolerance
            e.apply("Symmetrize") { $0 = Symmetry.symmetrize($0, tolerance: t) }
            e.statusMessage = "Symmetrized to \(Symmetry.detect(e.molecule, tolerance: 0.01).schoenflies)"
        }
        W(sym).halign(GTK_ALIGN_START).tooltip("Snap the coordinates to the exact point group found at this tolerance")
        Gtk.append(root, sym)
        elementsBox = Gtk.vbox(2)
        Gtk.append(root, elementsBox)
    }

    // MARK: Elements (0.5.2): list with checkboxes; ticked elements are drawn in the 3-D view.

    private var elementsBox: Ptr!
    private(set) var result: PointGroupResult?
    private var checks: [(index: Int, check: Ptr)] = []
    private var updatingChecks = false

    private func showResult(_ r: PointGroupResult) {
        guard let e = editor else { return }
        // A different structure/point group: the old ticks no longer mean anything (first detection keeps them).
        if let old = result, old.elements != r.elements { e.symmetrySelection = [] }
        let rebuild = result?.elements != r.elements || checks.isEmpty
        result = r
        if rebuild { buildElementList(r) }
        selectionChanged()
    }

    private func buildElementList(_ r: PointGroupResult) {
        Gtk.clear(elementsBox)
        checks = []
        let list = SymmetryOverlay.listed(r.elements)
        guard !list.isEmpty, let e = editor else { return }
        let title = Gtk.label("Elements", css: "vv-section-title")
        W(title).hexpand()
        let all = Gtk.button("All", flat: true) { [weak e] in e?.symmetrySelection = Set(list.map(\.index)) }
        W(all).tooltip("Draw every symmetry element")
        let none = Gtk.button("None", flat: true) { [weak e] in e?.symmetrySelection = [] }
        Gtk.append(elementsBox, Gtk.hbox(4, [title, all, none]))
        for (k, el) in list {
            let col = SymmetryOverlay.color(of: el)
            let swatch = Gtk.drawingArea { cr, w, h in
                cairo_arc(cr, Double(w) / 2, Double(h) / 2, min(Double(w), Double(h)) / 2 - 1, 0, 2 * .pi)
                cairo_set_source_rgba(cr, col.r, col.g, col.b, 1)
                cairo_fill(cr)
            }
            W(swatch).size(12, 12).valign(GTK_ALIGN_CENTER)
            let c = Gtk.check(el.title(principal: r.principalAxis), active: e.symmetrySelection.contains(k)) { [weak self] on in
                guard let self, !self.updatingChecks, let e = self.editor else { return }
                if on { e.symmetrySelection.insert(k) } else { e.symmetrySelection.remove(k) }
            }
            W(c).tooltip("Show this element in the view (tick several to compare)").hexpand()
            Gtk.append(elementsBox, Gtk.hbox(6, [swatch, c]))
            checks.append((k, c))
        }
    }

    /// Ticks changed (or the inspector was shown/hidden): update the boxes and the 3-D view.
    func selectionChanged() {
        guard let e = editor else { return }
        updatingChecks = true
        for (k, c) in checks { Gtk.setCheck(c, e.symmetrySelection.contains(k)) }
        updatingChecks = false
        let renderer = e.viewport.renderer
        guard e.showInspector, let r = result else { renderer.symmetryOverlay = nil; return }
        renderer.symmetryOverlay = SymmetryOverlay.make(molecule: e.molecule, result: r, shown: e.symmetrySelection)
    }

    func schedule() {
        guard let e = editor else { return }
        generation += 1
        let gen = generation
        let m = e.molecule, t = tolerance
        guard !m.atoms.isEmpty else { result = nil; checks = []; Gtk.clear(elementsBox); selectionChanged(); return }
        guard m.atoms.count <= 400 else {
            Gtk.setMarkup(groupLabel, "<span alpha='60%'>large structure</span>")
            result = nil; checks = []; Gtk.clear(elementsBox); selectionChanged()
            return
        }
        Gtk.setMarkup(groupLabel, "<span alpha='60%'>…</span>")
        MainLoop.after(0.15) { [weak self] in
            guard let self, gen == self.generation else { return }
            Task.detached(priority: .utility) {
                let r = Symmetry.detect(m, tolerance: t)
                await MainActor.run { [weak self] in
                    guard let self, gen == self.generation else { return }
                    Gtk.setMarkup(self.groupLabel, "<b>\(esc(r.schoenflies))</b>  <span alpha='60%'>order \(r.order)</span>")
                    self.showResult(r)
                }
            }
        }
    }
}

// MARK: - Display options

@MainActor
final class DisplaySection {
    let root: Ptr
    private weak var editor: EditorModel?
    private var updating = false
    private var refreshers: [() -> Void] = []
    private var cartoonRows: [Ptr] = []
    private var slabRow: [Ptr] = []
    private var scaleUnitRow: [Ptr] = []

    init(editor: EditorModel) {
        self.editor = editor
        root = Gtk.vbox(8)
        Gtk.append(root, Gtk.label("Display", css: "vv-heading"))
        let form = Form()
        let e = editor

        func dropdown<T: Equatable>(_ title: String, _ items: [(String, T)], get: @escaping () -> T, set: @escaping (T) -> Void) -> [Ptr] {
            let dd = Gtk.dropdown(items.map(\.0), selected: items.firstIndex { $0.1 == get() } ?? 0) { [weak self] i in
                guard let self, !self.updating, items.indices.contains(i), items[i].1 != get() else { return }
                set(items[i].1)
            }
            let l = form.row(title, dd)
            refreshers.append { Gtk.setDropdown(dd, items.firstIndex { $0.1 == get() } ?? 0) }
            return [l, dd]
        }
        func check(_ title: String, tooltip: String? = nil, get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> Ptr {
            let c = Gtk.check(title, active: get()) { [weak self] on in
                guard let self, !self.updating, on != get() else { return }
                set(on)
            }
            W(c).tooltip(tooltip)
            form.full(c)
            refreshers.append { Gtk.setCheck(c, get()) }
            return c
        }

        _ = dropdown("Style", RenderStyle.allCases.map { ($0.title, $0) }, get: { e.renderOptions.style }, set: { e.setStyle($0) })
        cartoonRows += dropdown("Cartoon", [("Auto", CartoonColoring.auto), ("Secondary structure", .secondaryStructure), ("Chain", .chain)],
                                get: { e.renderOptions.cartoonColoring }, set: { e.renderOptions.cartoonColoring = $0 })
        cartoonRows.append(check("Hide water", tooltip: "Otherwise each water is drawn as a small oxygen sphere", get: { e.renderOptions.cartoonHidesWater }, set: { e.renderOptions.cartoonHidesWater = $0 }))
        _ = dropdown("Labels", LabelMode.menuCases.map { ($0.title, $0) }, get: { e.renderOptions.labelMode }, set: { e.setLabels($0) })
        _ = dropdown("Material", MaterialPreset.allCases.map { ($0.rawValue.capitalized, $0) }, get: { e.renderOptions.material }, set: { e.setMaterial($0) })
        _ = check("Hydrogens", get: { e.renderOptions.showHydrogens }, set: { _ in e.toggleHydrogens() })
        _ = check("Bond orders", get: { e.renderOptions.showBondOrders }, set: { e.renderOptions.showBondOrders = $0 })
        _ = check("Ambient occlusion", get: { e.renderOptions.ambientOcclusion }, set: { _ in e.toggleAmbientOcclusion() })
        _ = check("Shadows", get: { e.renderOptions.shadows }, set: { e.renderOptions.shadows = $0 })
        _ = check("Depth cueing", get: { e.renderOptions.depthCueing }, set: { _ in e.toggleDepthCue() })
        _ = check("Orthographic", get: { e.renderOptions.projection == .orthographic }, set: { _ in e.toggleProjection() })

        let size = Gtk.scale(e.renderOptions.atomScale, 0.12, 0.5) { [weak self] v in
            guard let self, !self.updating else { return }
            e.renderOptions.atomScale = v
        }
        form.row("Atom size", size)
        refreshers.append { Gtk.setScale(size, e.renderOptions.atomScale) }
        let arom = dropdown("Aromatic", [("Kekulé", AromaticBondStyle.kekule), ("Dashed", .dashed), ("Ring", .circle)],
                            get: { e.renderOptions.aromaticStyle }, set: { e.renderOptions.aromaticStyle = $0 })
        W(arom[1]).tooltip("How aromatic bonds are drawn")
        _ = check("Axes", get: { e.renderOptions.showAxes }, set: {
            e.renderOptions.showAxes = $0
            UserDefaults.standard.set($0, forKey: ViewKeys.showAxes)   // remembered for new windows (0.5.4)
        })
        _ = check("Scale bar", get: { e.renderOptions.showScaleBar }, set: { e.renderOptions.showScaleBar = $0 })
        scaleUnitRow = dropdown("Scale unit", ScaleBarUnit.allCases.map { ($0.symbol, $0) },
                                get: { e.renderOptions.scaleBarUnit }, set: { e.renderOptions.scaleBarUnit = $0 })
        _ = check("Hydrogen bonds", tooltip: String(format: "Dashed lines for X–H···Y contacts (H···Y up to %.1f Å)", e.renderOptions.hydrogenBondMaxDistance),
                  get: { e.renderOptions.showHydrogenBonds }, set: { e.renderOptions.showHydrogenBonds = $0 })
        let radius = { max(e.viewport.renderer.boundingSphere().radius, 2) }
        _ = check("Clipping slab", tooltip: "Hide everything outside a slab around the view center",
                  get: { e.renderOptions.slabNear != nil }, set: { on in
                      let r = radius()
                      e.renderOptions.slabNear = on ? r * 0.5 : nil
                      e.renderOptions.slabFar = on ? r * 0.5 : nil
                  })
        let slab = Gtk.scale(1, 0.3, 10) { [weak self] v in
            guard let self, !self.updating, e.renderOptions.slabNear != nil else { return }
            e.renderOptions.slabNear = v; e.renderOptions.slabFar = v
        }
        let slabLabel = form.row("Slab", slab)
        slabRow = [slabLabel, slab]
        refreshers.append {
            let r = max(radius() * 1.2, 0.6)
            gtk_range_set_range(cast(slab), 0.3, r)
            if let n = e.renderOptions.slabNear {
                Gtk.setScale(slab, n)
                W(slab).tooltip(String(format: "Half-thickness %.1f Å in front of and behind the view center", n))
            }
        }
        // Viewer background (nil = follow the light/dark theme); also used for exported images.
        let bgTuple = { (c: RGBA) in (c.r, c.g, c.b) }
        let bg = ResColorButton.make(bgTuple(e.renderOptions.resolvedBackground), tooltip: "Viewer background colour (also used for exported images)") { [weak self] r, g, b in
            guard let self, !self.updating else { return }
            let cur = e.renderOptions.resolvedBackground
            if abs(cur.r - r) + abs(cur.g - g) + abs(cur.b - b) < 1e-4 { return }
            e.renderOptions.backgroundColor = RGBA(r, g, b)
        }
        let theme = Gtk.button("Theme", flat: true) { e.renderOptions.backgroundColor = nil }
        W(theme).tooltip("Follow the light or dark appearance again")
        form.row("Background", Gtk.hbox(6, [bg, theme]))
        refreshers.append {
            ResColorButton.set(bg, bgTuple(e.renderOptions.resolvedBackground))
            W(theme).visible(e.renderOptions.backgroundColor != nil)
        }
        Gtk.append(root, form.grid)
        refresh()
    }

    func refresh() {
        guard let e = editor else { return }
        updating = true
        for r in refreshers { r() }
        for w in cartoonRows { W(w).visible(e.renderOptions.style == .cartoon) }
        for w in slabRow { W(w).visible(e.renderOptions.slabNear != nil) }
        for w in scaleUnitRow { W(w).visible(e.renderOptions.showScaleBar) }
        updating = false
    }
}
