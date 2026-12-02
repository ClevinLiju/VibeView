// Naming (port of the Windows 0.5.1 feature): structure → name on PubChem (Identify) and a quick name → structure
// field. Only the structure is sent to PubChem.
import Foundation
import CGtk
import MolCore
import MolBuild
import MolCompute

/// Result of identifying a structure: always the local formula / SMILES, plus PubChem's record when found.
struct StructureIdentity {
    enum Status { case found, notFound, skipped, offline, timeout, error }
    var status: Status
    var formula: String
    var formulaWithCharge: String
    var smiles: String?
    var pubchem: Record?
    var hydrogensAdded = 0
    var completedFormula: String?
    var message: String?
    /// The record came from Name → structure (the structure was not identified).
    var fromLookup = false
    var name: String? { pubchem.map { $0.title ?? $0.iupacName ?? "CID \($0.cid)" } }

    /// PubChem's record (the fields the inspector shows).
    struct Record {
        var cid: Int
        var title, iupacName, formula, smiles, inchi, inchiKey, casNumber: String?
        var synonyms: [String] = []
        var matchedBy: String
        var webURL: String { "https://pubchem.ncbi.nlm.nih.gov/compound/\(cid)" }
        init(cid: Int, title: String?, iupacName: String?, formula: String?, smiles: String?, inchi: String? = nil,
             inchiKey: String? = nil, casNumber: String?, synonyms: [String], matchedBy: String) {
            self.cid = cid; self.title = title; self.iupacName = iupacName; self.formula = formula; self.smiles = smiles
            self.inchi = inchi; self.inchiKey = inchiKey; self.casNumber = casNumber; self.synonyms = synonyms; self.matchedBy = matchedBy
        }
        init(_ p: PubChemIdentity) {
            self.init(cid: p.cid, title: p.title, iupacName: p.iupacName, formula: p.formula, smiles: p.smiles, inchi: p.inchi,
                      inchiKey: p.inchiKey, casNumber: p.casNumber, synonyms: p.synonyms, matchedBy: p.matchedBy)
        }
    }
}

@MainActor enum StructureNaming {
    /// Largest structure sent to PubChem (heavy atoms). Proteins and larger systems are skipped.
    static let heavyAtomLimit = 250

    /// Signature of the structure: an identification stays valid while it does not change.
    static func key(_ m: Molecule) -> String {
        var s = "\(m.charge)|\(m.atoms.count)|"
        for a in m.atoms { s += "\(a.atomicNumber)," }
        for b in m.bonds { s += "\(b.a)-\(b.b)-\(b.order.rawValue);" }
        return s
    }

    /// Local formula and canonical SMILES, then PubChem's record for the structure.
    nonisolated static func identify(_ mol: Molecule, isPDB: Bool, ordersFromFile: Bool) async -> StructureIdentity {
        let heavy = mol.atoms.filter { $0.atomicNumber > 1 }.count
        let residues = mol.atoms.filter { ($0.label ?? "").trimmingCharacters(in: .whitespaces) == "CA" && $0.atomicNumber == 6 }.count
        var r = StructureIdentity(status: .notFound, formula: mol.formula, formulaWithCharge: mol.formula(withCharge: true))
        if heavy > heavyAtomLimit || (isPDB && residues >= 3) {
            r.status = .skipped
            r.message = residues >= 3
                ? "Proteins and nucleic acids are not identified by name; use the PDB ID instead."
                : "The structure is too large to identify (\(heavy) heavy atoms; the limit is \(heavyAtomLimit))."
            return r
        }
        // No hydrogens at all (PDB ligands, heavy-atom sketches): complete the valences on a copy first.
        var work = mol
        if heavy > 0, !mol.atoms.contains(where: { $0.atomicNumber == 1 }) {
            if !ordersFromFile { geometryBondOrders(&work) }
            Editing.addHydrogens(&work)
            let added = work.atoms.count - mol.atoms.count
            if added > 0 { r.hydrogensAdded = added; r.completedFormula = work.formula }
        }
        let prepared = SMILES.identificationCopy(work)
        let fc = prepared.formalCharges()
        let smiles = SMILES.canonical(prepared, prepared: true)
        r.smiles = smiles.isEmpty ? nil : smiles
        let molfile = PubChemIdentify.molfile(prepared, formalCharges: fc)
        do {
            guard let p = try await PubChemIdentify.identify(molfile: molfile, smiles: smiles, timeout: 20) else {
                r.status = .notFound
                r.message = "PubChem has no compound with this structure. It may be new, or the bond orders or charges may be off."
                return r
            }
            r.status = .found
            r.pubchem = StructureIdentity.Record(p)
            if let f = p.formula, f != work.formula {
                r.message = "PubChem's formula (\(f)) differs from the structure's (\(work.formula)): hydrogens may be missing or extra."
            }
        } catch let e as ComputeError {
            r.status = e == .offline ? .offline : e == .timeout ? .timeout : .error
            r.message = e == .offline ? "PubChem could not be reached (offline?). Showing what can be computed locally."
                : e == .timeout ? "PubChem did not answer in time. Showing what can be computed locally."
                : "PubChem could not identify the structure (\(e.errorDescription ?? "\(e)"))."
        } catch {
            r.status = .error
            r.message = "PubChem could not identify the structure (\(error.localizedDescription))."
        }
        return r
    }

    /// Bond orders from bond lengths alone (structures without hydrogens), as in the Windows engine.
    nonisolated static func geometryBondOrders(_ m: inout Molecule) {
        let limits: [String: (Double, Double, Double)] = [
            "6-6": (1.365, 1.26, 1.43), "6-7": (1.315, 1.20, 1.39), "6-8": (1.29, 0, 0), "7-7": (1.30, 1.15, 1.38),
            "7-8": (1.27, 0, 0), "6-16": (1.70, 0, 1.76), "8-16": (1.52, 0, 0), "8-15": (1.53, 0, 0),
        ]
        var aromaticCandidate = [Bool](repeating: false, count: m.bonds.count)
        for k in m.bonds.indices {
            let b = m.bonds[k]
            let za = m.atoms[b.a].atomicNumber, zb = m.atoms[b.b].atomicNumber
            m.bonds[k].order = .single
            guard let l = limits["\(min(za, zb))-\(max(za, zb))"] else { continue }
            let d = VecMath.distance(m.atoms[b.a].position, m.atoms[b.b].position)
            if d < l.1 { m.bonds[k].order = .triple } else if d < l.0 { m.bonds[k].order = .double } else if d < l.2 { aromaticCandidate[k] = true }
        }
        var index: [Int64: Int] = [:]
        for (k, b) in m.bonds.enumerated() { index[Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b))] = k }
        for ring in m.smallestSetOfSmallestRings() where (5...6).contains(ring.count) {
            let ks = ring.indices.compactMap { i -> Int? in
                let a = ring[i], b = ring[(i + 1) % ring.count]
                return index[Int64(min(a, b)) << 32 | Int64(max(a, b))]
            }
            guard ks.count == ring.count, ks.allSatisfy({ aromaticCandidate[$0] || m.bonds[$0].order == .aromatic || m.bonds[$0].order == .double }),
                  ks.contains(where: { aromaticCandidate[$0] }) else { continue }
            for k in ks { m.bonds[k].order = .aromatic }
        }
    }
}

extension EditorModel {
    /// Identifies the structure in the viewer (cached while the structure does not change).
    func identifyStructure(force: Bool = false, announce: Bool = false) {
        guard !molecule.atoms.isEmpty else { statusMessage = "Nothing to identify: the structure is empty."; return }
        let k = StructureNaming.key(molecule)
        if !force, let id = identity, id.key == k, id.result.status == .found, !id.result.fromLookup { return }
        guard !identityPending else { return }
        identityPending = true
        let mol = molecule
        let ext = fileURL?.pathExtension.lowercased() ?? ""
        let isPDB = ["pdb", "ent"].contains(ext)
        let ordersFromFile = fileURL == nil || ["pdb", "ent", "mol", "sdf", "sd", "cml"].contains(ext)
        Task { @MainActor [weak self] in
            let r = await StructureNaming.identify(mol, isPDB: isPDB, ordersFromFile: ordersFromFile)
            guard let self else { return }
            self.identityPending = false
            self.identity = (k, r)
            if let name = r.name {
                self.statusMessage = "Identified: \(name)"
            } else if announce || force {
                self.statusMessage = r.message ?? "Not identified"
            }
        }
    }

    /// Name → structure: the best PubChem match (3D) opens in a new window.
    func openByName(_ query: String, done: ((Bool) -> Void)? = nil) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { done?(false); return }
        busyMessage = "Looking up \u{201C}\(q)\u{201D} on PubChem…"
        Task { @MainActor [weak self] in
            let lookup = StructureLookup()
            let r = await lookup.suggest(q, source: .pubchem, limit: 1)
            guard let self else { return }
            defer { self.busyMessage = nil }
            guard let c = r.candidates.first else {
                self.statusMessage = r.error == .offline ? "You appear to be offline." : "PubChem knows no compound named \u{201C}\(q)\u{201D}."
                done?(false)
                return
            }
            do {
                var m = try await lookup.structure(id: c.id)
                m = IOBridge.prepared(m)
                if m.title.isEmpty || m.title == "Untitled" { m.title = c.title }
                let w = MainWindow.new(molecule: m, title: c.title)
                // The record just opened is the identity of the new window.
                var id = StructureIdentity(status: .found, formula: m.formula, formulaWithCharge: m.formula(withCharge: true))
                id.pubchem = StructureIdentity.Record(cid: c.cid, title: c.title, iupacName: c.iupacName, formula: c.formula,
                                                      smiles: c.canonicalSMILES, casNumber: c.casNumber,
                                                      synonyms: c.synonyms, matchedBy: "name")
                id.fromLookup = true
                w.editor.identity = (StructureNaming.key(w.editor.molecule), id)
                w.editor.statusMessage = "Opened \(c.title) (PubChem CID \(c.cid), \(m.atoms.count) atoms)"
                done?(true)
            } catch {
                self.statusMessage = "Lookup failed: \(error.localizedDescription)"
                done?(false)
            }
        }
    }
}

/// The inspector's "Name" section: Name → structure field, Identify, and the identification.
@MainActor final class NamingSection {
    let root: Ptr
    private weak var editor: EditorModel?
    private let identifyButton: Ptr
    private let body = Gtk.vbox(4)
    private let status = Gtk.label("", xalign: 0, wrap: true, css: "vv-caption")
    private var shownKey = ""

    init(editor: EditorModel, window: MainWindow) {
        self.editor = editor
        root = Gtk.vbox(6)
        let title = Gtk.label("Name", css: "heading")
        W(title).hexpand()
        identifyButton = Gtk.button("Identify") { [weak editor] in editor?.identifyStructure(force: true, announce: true) }
        W(identifyButton).tooltip("Find the name of the structure in the viewer on PubChem (Ctrl+Shift+L)")
        Gtk.append(root, Gtk.hbox(6, [title, identifyButton]))

        let entry = raw(gtk_search_entry_new())!
        gtk_search_entry_set_placeholder_text(cast(entry), "Name → structure")
        W(entry).hexpand().tooltip("Type a name (aspirin, 2-methylpropan-2-ol, caffeine…), CAS number or SMILES and press Enter: the PubChem 3D structure opens in a new window")
        Signal.void(entry, "activate") { [weak editor] in
            let q = Gtk.text(entry)
            editor?.openByName(q) { ok in if ok { Gtk.setText(entry, "") } }
        }
        let more = Gtk.button("More…") { [weak window] in window?.showNameLookup() }
        W(more).tooltip("Search PubChem, the PDB, ChEMBL, DrugBank and CACTUS (Ctrl+L)")
        Gtk.append(root, Gtk.hbox(6, [entry, more]))
        Gtk.append(root, body)
        Gtk.append(root, status)
        editor.observe([.molecule, .identity]) { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func copyRow(_ label: String, _ value: String?, mono: Bool = false, link: String? = nil) -> Ptr? {
        guard let value, !value.isEmpty else { return nil }
        let k = Gtk.label(label, css: "dim-label")
        W(k).size(64, -1).valign(GTK_ALIGN_START)
        gtk_label_set_xalign(cast(k), 0)
        let v: Ptr
        if let link {
            v = raw(gtk_link_button_new_with_label(link, value))!
            W(v).halign(GTK_ALIGN_START).css("vv-link-compact")
        } else {
            v = Gtk.label(value, xalign: 0, wrap: true, selectable: true)
            gtk_label_set_wrap_mode(cast(v), PANGO_WRAP_WORD_CHAR)
            if mono { W(v).css("monospace") }
        }
        W(v).hexpand().tooltip(value)
        let copy = Gtk.button("", icon: "edit-copy-symbolic", flat: true) { [weak self] in
            guard let self else { return }
            Clipboard.setText(self.root, value)
            self.editor?.statusMessage = "\(label) copied"
        }
        W(copy).tooltip("Copy \(label)").valign(GTK_ALIGN_START)
        return Gtk.hbox(6, [k, v, copy])
    }

    private func refresh() {
        guard let e = editor else { return }
        let empty = e.molecule.atoms.isEmpty
        W(identifyButton).sensitive(!empty && !e.identityPending)
        Gtk.setButtonLabel(identifyButton, e.identity != nil ? "Re-identify" : "Identify")
        Gtk.clear(body)
        if e.identityPending { Gtk.setLabel(status, "Asking PubChem…"); W(status).css("warn", false); return }
        guard let id = e.identity else {
            Gtk.setLabel(status, empty ? "" : "Identify finds the IUPAC name, common name, InChIKey and CID on PubChem.")
            W(status).css("warn", false)
            return
        }
        let r = id.result
        let stale = id.key != StructureNaming.key(e.molecule)
        var rows: [Ptr?] = []
        if let p = r.pubchem {
            rows += [copyRow("Name", p.title), copyRow("IUPAC", p.iupacName), copyRow("Formula", p.formula ?? r.formula),
                     copyRow("SMILES", p.smiles ?? r.smiles, mono: true), copyRow("InChIKey", p.inchiKey, mono: true),
                     copyRow("InChI", p.inchi, mono: true), copyRow("CAS", p.casNumber),
                     copyRow("CID", "\(p.cid)", link: p.webURL)]
            let syn = p.synonyms.filter { $0 != p.title }.prefix(5)
            if !syn.isEmpty {
                let l = Gtk.label("Also: " + syn.joined(separator: ", "), xalign: 0, wrap: true, css: "vv-caption")
                W(l).tooltip(p.synonyms.joined(separator: "\n"))
                rows.append(l)
            }
            if let t = p.title, e.molecule.title != t {
                let b = Gtk.button("Use \u{201C}\(t)\u{201D} as the title", flat: true) { [weak e] in
                    e?.apply("Rename") { $0.title = t }
                }
                W(b).halign(GTK_ALIGN_START).css("vv-caption")
                rows.append(b)
            }
        } else {
            rows += [copyRow("Formula", r.formulaWithCharge), copyRow("SMILES", r.smiles, mono: true)]
        }
        for case let w? in rows { Gtk.append(body, w) }
        var notes: [String] = []
        if r.status == .found, r.pubchem?.matchedBy == "smiles" { notes.append("Matched by connectivity only (stereochemistry not checked).") }
        if r.hydrogensAdded > 0 { notes.append("The structure has no hydrogens: \(r.hydrogensAdded) were added for identification (\(r.completedFormula ?? "")).") }
        if let m = r.message { notes.append(m) }
        if r.status != .found, r.smiles != nil { notes.append("The SMILES is computed locally (no stereo).") }
        if stale { notes.append("The structure changed since: press Re-identify.") }
        Gtk.setLabel(status, notes.joined(separator: " "))
        W(status).css("warn", r.status != .found || stale)
    }
}
