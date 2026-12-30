import Foundation
import MolCore
import MolIO
import MolAnalysis

/// One open document: the editable molecule (with undo/redo) plus whatever the source file carried.
struct EngineDocument {
    let id: String
    var model: MoleculeDocumentModel
    /// Geometry frames from the file (opt/scan/IRC steps, trajectory frames). Prepared lazily by `frame(_:)`.
    var frames: [Molecule] {
        get {
            // The file was in other units and the structure has been converted (doc.convertUnits); undo takes both back.
            guard let f = molecule.lengthScale else { return fileFrames }
            return fileFrames.map { m in
                var m = m
                for i in m.atoms.indices { m.atoms[i].position *= f }
                if let c = m.cell { m.cell = UnitCell(origin: c.origin * f, a: c.a * f, b: c.b * f, c: c.c * f) }
                m.bonds = []
                return m
            }
        }
        set { fileFrames = newValue }
    }
    private(set) var fileFrames: [Molecule] = []
    var result: CalculationResult?
    var wavefunction: Wavefunction?
    /// Named volume grids (cube files and companion cubes).
    var volumes: [(name: String, grid: VolumeGrid)]
    var path: String?
    var format: MoleculeFileFormat?
    var program: QCProgram?
    var companions: [CompanionFile]
    /// One orbital-surface service per wavefunction (caches evaluated grids).
    var surfaces: OrbitalSurfaceService?
    /// Console working directory (`cd`).
    var cwd: URL
    var displayTitle: String
    /// A background formchk conversion is running for this document's `.chk` companion (see Formchk.swift).
    var formchkPending = false
    /// Bond orders of the opened structure by atom pair (`Preparation.pairKey`), copied onto frames with the same
    /// connectivity, so optimization / scan / trajectory frames keep double and aromatic bonds (`frame(_:)`).
    var frameBondOrders: [Int64: BondOrder]?
    /// Frames come from a format that never states bond orders (calculation outputs, XYZ): frames whose
    /// connectivity differs from the opened structure get their orders perceived on their own when small.
    var framesNeedOrders = false
    /// The jobs of an opened Gaussian input. Written again, it keeps their route, Link 0 lines, sections and further
    /// (Link1) steps; only the structure is new (`text(as:)`).
    var gaussianJobs: [GaussianJob]?

    var molecule: Molecule { model.molecule }

    init(id: String, molecule: Molecule, title: String) {
        self.id = id
        model = MoleculeDocumentModel(molecule: molecule)
        volumes = []
        companions = []
        cwd = UserFolders.home
        displayTitle = title
    }

    /// Frame `k` with connectivity (same topology rules as the macOS app's IOBridge).
    func frame(_ k: Int) -> Molecule? {
        guard frames.indices.contains(k) else { return nil }
        return preparedFrame(frames[k])
    }

    /// A frame with connectivity and, when it only has single bonds, the opened structure's bond orders (same
    /// connectivity) or perceived ones (small frames of order-less formats).
    func preparedFrame(_ f: Molecule) -> Molecule {
        var m = Preparation.prepared(f, perceiveOrders: false)
        guard m.atoms.count > 1, !m.bonds.isEmpty, m.bonds.allSatisfy({ $0.order == .single }) else { return m }
        if let orders = frameBondOrders, orders.count == m.bonds.count,
           m.bonds.allSatisfy({ orders[Preparation.pairKey($0)] != nil }) {
            for i in m.bonds.indices { m.bonds[i].order = orders[Preparation.pairKey(m.bonds[i])]! }
        } else if framesNeedOrders && m.atoms.count < 300 {
            m.perceiveBondOrders()
        }
        return m
    }

    /// The document's structure as a `format` file. An opened Gaussian input keeps its own setup; anything else is written
    /// with the Calculation Setup's remembered settings.
    func text(as format: MoleculeFileFormat, molecule: Molecule? = nil) throws -> String {
        let m = molecule ?? self.molecule
        if format == .gaussianInput, let jobs = gaussianJobs, let text = EngineDocument.gaussianText(jobs, structure: m) { return text }
        return try MolecularFileLoader.write(m, format: format)
    }

    /// `jobs` with the edited structure. The document shows the last geometry of the file; steps that spelled out that same
    /// geometry are updated with it, steps with another one (or reading it from the checkpoint) stay as they are.
    static func gaussianText(_ jobs: [GaussianJob], structure m: Molecule) -> String? {
        guard let shown = jobs.last(where: { !$0.molecule.atoms.isEmpty })?.molecule else { return nil }
        func same(_ a: Molecule) -> Bool {
            a.atoms.count == shown.atoms.count && zip(a.atoms, shown.atoms).allSatisfy { x, y in
                let d = x.position - y.position
                return x.atomicNumber == y.atomicNumber && d.x * d.x + d.y * d.y + d.z * d.z < 1e-8
            }
        }
        return GaussianInputWriter.write(jobs.map { same($0.molecule) ? $0.replacingStructure(with: m) : $0 })
    }

    var orbitalCount: Int {
        if let wf = wavefunction { return wf.alpha.orbitalCount }
        return result?.orbitals.filter { $0.spin != .beta }.count ?? 0
    }

    /// The geometry the result's modes refer to (the final structure when its atom count matches).
    var resultGeometry: Molecule {
        if let f = result?.steps.last, f.atoms.count == molecule.atoms.count { return preparedFrame(f) }
        return molecule
    }

    func summary() -> JSON {
        let m = model.molecule
        return obj([
            "docId": id, "title": displayTitle, "path": path, "format": format?.rawValue, "program": program?.rawValue,
            "formula": m.atoms.isEmpty ? "" : m.formula, "atomCount": m.atoms.count, "bondCount": m.bonds.count,
            "frameCount": max(frames.count, 1),
            "canUndo": model.canUndo, "canRedo": model.canRedo, "undoName": model.undoName, "redoName": model.redoName,
            "isDirty": model.isDirty,
            "charge": m.charge, "multiplicity": m.multiplicity,
            "hasWavefunction": wavefunction != nil, "isUnrestricted": wavefunction?.isUnrestricted ?? false,
            "volumeNames": volumes.map { $0.name },
            "modeCount": result?.normalModes.count ?? 0, "orbitalCount": orbitalCount,
            "excitedStateCount": result?.excitedStates.count ?? 0,
            "nmrNucleusCount": result?.nmr?.shieldings.count ?? 0,
            "hasVCD": result?.normalModes.contains { abs($0.rotationalStrength ?? 0) >= 0.01 } ?? false,
            "hasECD": result?.excitedStates.contains { max(abs($0.rotatoryLength ?? 0), abs($0.rotatoryVelocity ?? 0)) >= 0.01 } ?? false,   // an achiral molecule prints numerical noise
            // Relaxed scan / IRC energy profile (Methods+Profile.swift): its points and "scan" or "irc".
            "profilePointCount": (result?.extras?.profile?.points.count ?? 0) > 1 ? result!.extras!.profile!.points.count : 0,
            "profileKind": result?.extras?.profile?.kind.rawValue,
            "hasResult": result != nil, "formchkPending": formchkPending,
            "levelOfTheory": result?.extras?.info?.levelOfTheory,
            "selection": model.selection.sorted,
            "companions": JSON.array(companions.map {
                obj(["fileName": $0.fileName, "role": $0.role.rawValue, "used": $0.used, "note": $0.note, "path": $0.url.path])
            }),
        ])
    }
}

/// Molecule preparation shared with the macOS app (IOBridge.prepared): make sure connectivity exists.
enum Preparation {
    static func prepared(_ m: Molecule, perceiveOrders: Bool = true) -> Molecule {
        var m = m
        m.renumberAtomIDs()
        guard m.atoms.count > 1 && m.atoms.count < 200_000 else { return m }
        if m.bonds.isEmpty {
            m.perceiveBonds()
            if perceiveOrders && m.atoms.count < 2000 && m.cell == nil { m.perceiveBondOrders() }   // crystals: no orders
        } else if hasUnbondedHeavyAtoms(m) {
            var stated = Set(m.bonds.map { Int64($0.a) << 32 | Int64($0.b) })
            // Only for atoms without a bond: those of a ligand with CONECT records have all of theirs.
            var bonded = [Bool](repeating: false, count: m.atoms.count)
            for b in m.bonds where b.a < bonded.count && b.b < bonded.count { bonded[b.a] = true; bonded[b.b] = true }
            for b in m.perceivedBonds() where !(bonded[b.a] && bonded[b.b]) && stated.insert(Int64(b.a) << 32 | Int64(b.b)).inserted {
                m.bonds.append(b)
            }
        }
        return m
    }

    /// Order-independent key of a bond's atom pair.
    static func pairKey(_ b: Bond) -> Int64 { Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b)) }

    static func hasUnbondedHeavyAtoms(_ m: Molecule) -> Bool {
        var bonded = [Bool](repeating: false, count: m.atoms.count)
        for b in m.bonds where b.a >= 0 && b.a < bonded.count && b.b < bonded.count { bonded[b.a] = true; bonded[b.b] = true }
        return m.atoms.indices.contains { !bonded[$0] && m.atoms[$0].atomicNumber > 1 }
    }

    /// Formats whose bonds come with orders written in the file (CONECT multiplicity, MDL/CML bond types, Gaussian
    /// connectivity). Their bonds are kept as written.
    static let formatsWithBondOrders: Set<MoleculeFileFormat> = [.pdb, .mol, .sdf, .mol2, .cml, .gaussianInput]
    /// Files whose first model is the one to show: NMR ensembles (like RCSB/Mol*), docked poses (best first), MOL2 sets.
    /// The others stay available as frames.
    static let opensOnFirst: Set<MoleculeFileFormat> = [.pdb, .pdbqt, .mol2]

    /// Builds a document from a loaded file (no store access; pure).
    /// `text`: the file's text, needed only for Gaussian inputs (`EngineDocument.gaussianJobs`).
    /// The ensemble of ORCA's conformer search (GOAT's <base>.finalensemble.xyz): every frame with its energy, the lowest
    /// first. The name decides, since an optimisation or a scan has the same layout.
    static func isEnsemble(_ frames: [Molecule], format: MoleculeFileFormat?, fileName: String?) -> Bool {
        guard format == .xyz, fileName?.lowercased().contains("finalensemble") == true,
              let e = XYZFormat.frameEnergies(frames) else { return false }
        return e[0] == e.min()
    }

    static func document(id: String, file: LoadedMolecularFile, path: String?, fileName: String?, text: String? = nil) -> EngineDocument {
        var shown = prepared(opensOnFirst.contains(file.format) || isEnsemble(file.molecules, format: file.format, fileName: fileName) ? (file.molecules.first ?? file.molecule) : file.molecule)
        // Calculation outputs (ORCA, Q-Chem, …) arrive with connectivity perceived by the parser but every bond
        // single, so `prepared` would skip order perception. Perceive orders for formats that never state them.
        if !formatsWithBondOrders.contains(file.format), shown.cell == nil, shown.atoms.count > 1, shown.atoms.count < 2000,
           !shown.bonds.isEmpty, shown.bonds.allSatisfy({ $0.order == .single }) {
            shown.perceiveBondOrders()
        }
        var title = fileName.map { ($0 as NSString).lastPathComponent } ?? ""
        if title.isEmpty { title = shown.title.isEmpty ? "Untitled" : shown.title }
        var d = EngineDocument(id: id, molecule: shown, title: title)
        d.frames = file.molecules.count > 1 ? file.molecules : []
        if let r = file.result {
            if d.frames.isEmpty, r.steps.count > 1 { d.frames = r.steps }
            d.result = r
        }
        // Frames (optimization steps, scans, trajectories, extra models) take the opened structure's bond orders
        // when their connectivity matches; macOS IOBridge.preparedSteps does the same.
        let framesSource = d.frames.isEmpty ? (d.result?.steps ?? []) : d.frames
        if !framesSource.isEmpty, shown.bonds.contains(where: { $0.order != .single }),
           framesSource.contains(where: { $0.atoms.count == shown.atoms.count }) {
            d.frameBondOrders = Dictionary(shown.bonds.map { (pairKey($0), $0.order) }, uniquingKeysWith: { a, _ in a })
        }
        d.framesNeedOrders = !formatsWithBondOrders.contains(file.format)
        d.wavefunction = file.wavefunction
        if let wf = file.wavefunction { d.surfaces = OrbitalSurfaceService(wavefunction: wf) }
        var vols: [(String, VolumeGrid)] = []
        if let rv = file.result?.volumes, !rv.isEmpty {
            vols = rv.keys.sorted().map { ($0, rv[$0]!) }
        } else {
            for (k, g) in file.volumes.enumerated() { vols.append((file.volumes.count == 1 ? "cube" : "cube \(k + 1)", g)) }
        }
        d.volumes = vols.map { (name: $0.0, grid: $0.1) }
        d.path = path
        d.format = file.format
        d.program = file.program
        d.companions = file.companions
        if file.format == .gaussianInput, let t = text, let jobs = try? GaussianInputReader.parse(t), !jobs.isEmpty { d.gaussianJobs = jobs }
        if let p = path { d.cwd = URL(fileURLWithPath: p).deletingLastPathComponent() }
        return d
    }
}

/// All open documents. Heavy work is done by callers on snapshots; the actor only stores and commits.
actor DocumentStore {
    private var docs: [String: EngineDocument] = [:]
    private var order: [String] = []
    private var next = 1

    func newId() -> String {
        defer { next += 1 }
        return "d\(next)"
    }

    func insert(_ d: EngineDocument) {
        docs[d.id] = d
        order.append(d.id)
    }

    func get(_ id: String) throws -> EngineDocument {
        guard let d = docs[id] else { throw RPCError.notFound("no document '\(id)'") }
        return d
    }

    func all() -> [EngineDocument] { order.compactMap { docs[$0] } }

    func remove(_ id: String) throws {
        guard docs.removeValue(forKey: id) != nil else { throw RPCError.notFound("no document '\(id)'") }
        order.removeAll { $0 == id }
    }

    /// Mutates a document in place (synchronously, inside the actor).
    func mutate<T>(_ id: String, _ body: (inout EngineDocument) throws -> T) throws -> T {
        guard var d = docs[id] else { throw RPCError.notFound("no document '\(id)'") }
        let r = try body(&d)
        docs[id] = d
        return r
    }

    func summary(_ id: String) throws -> JSON { try get(id).summary() }

    /// Commits a molecule computed outside the actor as one undo step. An edit that throws atoms out to absurd (or
    /// undefined) positions is refused.
    func commit(_ id: String, name: String, molecule m: Molecule) throws -> EngineDocument {
        return try mutate(id) { d in
            if m.firstMisplacedAtom != nil, d.molecule.firstMisplacedAtom == nil {
                throw RPCError.badRequest("the edit puts atoms out of range (coordinates up to ±\(Int(Molecule.coordinateLimit)) Å)")
            }
            d.model.perform(name) { $0 = m }
            return d
        }
    }
}

/// Per-document FIFO ordering. `handleLine` draws a ticket synchronously, in arrival order, for every request
/// that reads or changes one document's editable state (edit.apply, command.execute, undo/redo, …). The request
/// task waits for its turn, so edits sent back to back apply in the order sent and never overwrite each other
/// (they compute on a snapshot and commit). Different documents don't block each other.
final class DocumentQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var next: [String: Int] = [:]
    private var serving: [String: Int] = [:]
    private var waiters: [String: [Int: CheckedContinuation<Void, Never>]] = [:]

    /// Methods that are ordered per document.
    static let orderedMethods: Set<String> = [
        "doc.close", "doc.save", "doc.export", "doc.molecule", "doc.summary", "doc.undo", "doc.redo",
        "doc.setSelection", "edit.apply", "command.execute",
        "structure.fromSMILES", "structure.fromSketch",   // Methods+SMILES.swift
        "structure.build",   // Methods+Build.swift
        "edit.copyFragment", "edit.pasteFragment",   // Methods+Clipboard.swift
        "doc.exportAs",
        "zmatrix.get", "zmatrix.edit", "zmatrix.apply", "zmatrix.addAtom",
        "xyztext.get", "xyztext.apply",   // Methods+XYZText.swift
        "crystal.supercell", "crystal.wrap",   // Methods+Crystal.swift
        "crystal.setDisorder", "doc.unitHint", "doc.convertUnits",   // Methods+Disorder.swift
        "protein.setAssembly",   // Methods+ProteinAssembly.swift
        "autoopt.uff", "autoopt.apply",   // Methods+AutoOptimize.swift (autoopt.surff is not ordered: edits go on while ORCA runs)
    ]

    func ticket(_ id: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        let t = next[id, default: 0]
        next[id] = t + 1
        return t
    }

    func wait(_ id: String, _ t: Int) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if serving[id, default: 0] == t { lock.unlock(); c.resume(); return }
            waiters[id, default: [:]][t] = c
            lock.unlock()
        }
    }

    /// Must be called exactly once per ticket, after the request finished (or failed).
    func done(_ id: String) {
        lock.lock()
        let s = serving[id, default: 0] + 1
        serving[id] = s
        let c = waiters[id]?.removeValue(forKey: s)
        if waiters[id]?.isEmpty == true { waiters[id] = nil }
        if next[id] == s { next[id] = nil; serving[id] = nil }   // nobody holds a ticket: start over at 0
        lock.unlock()
        c?.resume()
    }
}
