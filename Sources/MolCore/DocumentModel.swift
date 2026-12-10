import Foundation

/// Plain value-type document state: molecule + selection + snapshot-based undo/redo.
public struct MoleculeDocumentModel: Sendable {
    private struct Snapshot: Sendable {
        var name: String
        var molecule: Molecule
        var selection: AtomSelection
        var revision: Int
    }

    public private(set) var molecule: Molecule
    public var selection: AtomSelection {
        didSet { if selection != oldValue { changeCount += 1 } }
    }
    /// Increments on every change (edit, selection, undo, redo, replace) for UI refresh.
    public private(set) var changeCount: Int = 0
    public var undoLimit: Int = 100 { didSet { trim() } }

    private var undoStack: [Snapshot] = []   // states BEFORE each action
    private var redoStack: [Snapshot] = []   // states AFTER each undone action
    private var revision = 0
    private var nextRevision = 1
    private var savedRevision = 0
    private var groupDepth = 0
    private var groupStart: Snapshot? = nil
    /// The revision made by the last `performCoalescing` (the next one may merge into it while it is current).
    private var coalescedRevision: Int? = nil

    public init(molecule: Molecule = Molecule()) {
        self.molecule = molecule
        self.selection = AtomSelection()
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoName: String? { undoStack.last?.name }
    public var redoName: String? { redoStack.last?.name }
    public var isDirty: Bool { revision != savedRevision }
    public var isGrouping: Bool { groupDepth > 0 }

    public mutating func markSaved() { savedRevision = revision }

    /// About this many bytes of undo snapshots are kept; only very large structures reach it, and they still keep
    /// at least `undoMinimumSteps` steps (or `undoLimit`, when lower).
    public var undoByteBudget: Int = 256 << 20 { didSet { trim() } }
    public static let undoMinimumSteps = 20

    /// Upper estimate of one snapshot's storage (unchanged arrays are shared copy-on-write between snapshots).
    public static func snapshotBytes(_ m: Molecule) -> Int {
        m.atoms.count * MemoryLayout<Atom>.stride + m.bonds.count * MemoryLayout<Bond>.stride
    }

    private mutating func trim() {
        let lim = max(undoLimit, 0)
        if undoStack.count > lim { undoStack.removeFirst(undoStack.count - lim) }
        let keep = min(Self.undoMinimumSteps, lim)
        guard undoStack.count > keep else { return }
        var total = 0
        for s in undoStack { total += Self.snapshotBytes(s.molecule) }
        var drop = 0
        while total > undoByteBudget && undoStack.count - drop > keep {
            total -= Self.snapshotBytes(undoStack[drop].molecule)
            drop += 1
        }
        if drop > 0 { undoStack.removeFirst(drop) }
    }

    private func snapshot(_ name: String) -> Snapshot {
        Snapshot(name: name, molecule: molecule, selection: selection, revision: revision)
    }

    /// Runs `edit`; if it changes the molecule, records one undo step. Selection is clamped to valid indices.
    public mutating func perform(_ name: String, _ edit: (inout Molecule) -> Void) {
        performRemapping(name) { m in edit(&m); return nil }
    }

    /// Like `perform`, but `edit` may return an old->new index map (from `Molecule.removeAtoms`)
    /// which is applied to the selection.
    public mutating func performRemapping(_ name: String, _ edit: (inout Molecule) -> [Int?]?) {
        var m = molecule
        let before = snapshot(name)
        let map = edit(&m)
        guard m != molecule else { return }
        molecule = m
        if let map { selection.remap(map) }
        selection.clamp(count: molecule.atoms.count)
        changeCount += 1
        if groupDepth > 0 { return }
        undoStack.append(before)
        redoStack.removeAll()
        revision = nextRevision; nextRevision += 1
        trim()
    }

    /// Like `perform`, but merges into the previous undo step when that step was the last coalescing `name` edit and
    /// nothing has happened to the molecule since (auto-optimise: one relaxation is one undo step, however many bursts).
    public mutating func performCoalescing(_ name: String, _ edit: (inout Molecule) -> Void) {
        if groupDepth == 0, let r = coalescedRevision, r == revision, undoStack.last?.name == name, redoStack.isEmpty {
            var m = molecule
            edit(&m)
            guard m != molecule else { return }
            molecule = m
            selection.clamp(count: molecule.atoms.count)
            changeCount += 1
            revision = nextRevision; nextRevision += 1
            coalescedRevision = revision
            return
        }
        let before = revision
        perform(name, edit)
        if revision != before { coalescedRevision = revision }
    }

    public mutating func beginGroup(_ name: String) {
        if groupDepth == 0 { groupStart = snapshot(name) }
        groupDepth += 1
    }

    /// Ends a group; all edits made inside become one undo step (none if nothing changed).
    public mutating func endGroup() {
        guard groupDepth > 0 else { return }
        groupDepth -= 1
        guard groupDepth == 0, let start = groupStart else { return }
        groupStart = nil
        guard start.molecule != molecule else { return }
        undoStack.append(start)
        redoStack.removeAll()
        revision = nextRevision; nextRevision += 1
        trim()
    }

    public mutating func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(Snapshot(name: s.name, molecule: molecule, selection: selection, revision: revision))
        restore(s)
    }

    public mutating func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(Snapshot(name: s.name, molecule: molecule, selection: selection, revision: revision))
        restore(s)
    }

    private mutating func restore(_ s: Snapshot) {
        molecule = s.molecule
        var sel = s.selection
        sel.clamp(count: molecule.atoms.count)
        selection = sel
        revision = s.revision
        changeCount += 1
    }

    /// Replaces the molecule. `actionName == nil`: not undoable, clears history, marks clean (e.g. file load).
    /// Otherwise it is one undoable step.
    public mutating func replaceMolecule(_ m: Molecule, actionName: String?) {
        if let name = actionName {
            let before = snapshot(name)
            molecule = m
            selection.clamp(count: m.atoms.count)
            changeCount += 1
            if groupDepth > 0 { return }
            undoStack.append(before); redoStack.removeAll()
            revision = nextRevision; nextRevision += 1
            trim()
        } else {
            molecule = m
            selection = AtomSelection()
            undoStack.removeAll(); redoStack.removeAll()
            groupDepth = 0; groupStart = nil
            revision = nextRevision; nextRevision += 1
            savedRevision = revision
            changeCount += 1
        }
    }
}
