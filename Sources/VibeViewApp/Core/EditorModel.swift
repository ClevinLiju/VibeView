import Foundation
import SwiftUI
import MolCore
import MolIO
import MolRender
import MolAnalysis

// SHARED APP CORE (owned by Lead 4). Workers: do not change existing signatures; you may add
// extensions to EditorModel in your own files.

public enum EditorTool: String, CaseIterable, Identifiable, Sendable {
    case rotate, select, move, build, bond, measure
    public var id: String { rawValue }
    public var title: String {
        switch self { case .rotate: "Orbit"; case .select: "Pick"; case .move: "Shift"; case .build: "Sketch"; case .bond: "Link"; case .measure: "Gauge" }
    }
    public var symbol: String {
        switch self {
        case .rotate: "rotate.3d"; case .select: "lasso"; case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .build: "pencil"
        case .bond: "link"; case .measure: "ruler"
        }
    }
}

/// What the Gauge tool measures: the number of atoms to click.
public enum MeasureMode: String, CaseIterable, Identifiable, Sendable {
    case distance, angle, dihedral
    public var id: String { rawValue }
    public var atomCount: Int { switch self { case .distance: 2; case .angle: 3; case .dihedral: 4 } }
    public var title: String { switch self { case .distance: "Distance"; case .angle: "Angle"; case .dihedral: "Dihedral" } }
}

/// What the Sketch (build) tool places when you click.
public enum BuildPayload: Equatable, Sendable {
    case element(Int)          // atomic number
    case fragment(String)      // MolBuild FragmentLibrary id
    case group(String)         // MolBuild GroupLibrary id (element picker: hybridized atom or functional group)
}

/// Per-window editing state. The document holds the persisted molecule; the editor mirrors it.
@MainActor
public final class EditorModel: ObservableObject {
    @Published public var molecule: Molecule
    @Published public var result: CalculationResult? {
        didSet {
            excitationCache = [:]; if result?.nmr == nil { labelOverrides = nil }
            if oldValue?.steps != result?.steps || oldValue?.extras?.profile != result?.extras?.profile {
                pathOrbitals = nil; pathFrameSteps = []; profilePointIndex = nil; keptOrbitals.removeAll { $0.track != nil }
            }
        }
    }
    /// Localised orbitals followed along the frames (`PathOrbitalsBridge.swift`), and the step each path frame is.
    @Published var pathOrbitals: PathOrbitals.Result? = nil
    var pathFrameSteps: [Int] = []
    /// The IRC / scan profile point shown in the Trajectory tab (nil: none picked).
    @Published var profilePointIndex: Int? = nil
    @Published public var selection: Set<Int> = []          // atom indices
    @Published public var selectedBond: Bond? = nil
    @Published public var tool: EditorTool = .rotate {
        didSet { if tool != .measure && gauge != nil { closeGauge(keepPicks: true) } }
    }
    @Published public var payload: BuildPayload = .element(6)
    @Published public var measurePicks: [Int] = []          // up to 4 atom indices
    @Published public var measureMode: MeasureMode = .distance
    /// Measurements kept on screen ("monitors"); they follow edits and are saved in sessions.
    @Published public var monitors: [Monitor] = [] { didSet { monitorsChanged(from: oldValue) } }
    /// The Gauge row that is open for editing (`GaugeSession.swift`), and the atoms its edits will move.
    @Published var gauge: GaugeSession? = nil
    @Published var gaugeHighlight: Set<Int> = []
    /// Link (bond) tool: first picked atom and the order new bonds get.
    @Published public var bondPick: Int? = nil
    @Published public var bondOrder: BondOrder = .single
    @Published public var frameIndex: Int? = nil             // index into result.steps when browsing
    @Published public var activeModeIndex: Int? = nil        // normal mode being animated
    @Published public var vibrationAmplitude: Double = 0.5
    @Published public var activeOrbitalIndex: Int? = nil     // 1-based orbital index for display
    @Published public var orbitalIsovalue: Double = ResultDefaults.orbitalIsovalue      // |isovalue| (a.u.) for orbital surfaces
    @Published public var orbitalStatus: String = ""
    /// Orbitals kept on the view next to the selected one, each in its own colour (`KeptOrbitals.swift`).
    @Published public var keptOrbitals: [KeptOrbital] = []
    /// Orbital surface look (persisted app-wide in UserDefaults by `OrbitalLook`).
    @Published public var orbitalLook: OrbitalLook = .load()          // e.g. "Computing…", "Needs a .fchk file"
    @Published public var showDisplacementArrows: Bool = false // arrows for the active normal mode
    /// Structure ▸ Auto-Optimise (UFF): relax the structure continuously while editing (AutoOptimize.swift).
    @Published var autoOptimize = false { didSet { if autoOptimize != oldValue { autoOptimize ? startAutoOptimize() : stopAutoOptimize() } } }
    var autoOptimizeTask: Task<Void, Never>?
    @Published public var isPlayingFrames: Bool = false        // frame player running (results panel)
    @Published public var statusMessage: String = ""
    @Published public var fileURL: URL? = nil
    /// How the structure is drawn (style, labels, theme…). Synced to the renderer by `ViewportSync`.
    /// Measured spectra laid over the computed ones (Results ▸ Vibrations, UV-Vis).
    @Published var measuredSpectra: [MeasuredSpectrum.Kind: MeasuredOverlay] = [:]
    @Published var showSupportingInfo = false
    /// The running optimisation this window shows (LiveRun.swift).
    @Published var liveRun: LiveRun?
    @Published public var renderOptions: RenderOptions = EditorModel.defaultRenderOptions()
    /// Basis + MO coefficients when the document came from a .fchk (enables orbital surfaces).
    @Published public var wavefunction: Wavefunction? = nil { didSet { excitationCache = [:]; wavefunctionAnalysis = nil; localizedOrbitals = [:]; if oldValue != wavefunction { keptOrbitals = []; orbitalMakeup = [:] } } }
    /// Orbitals tab ▸ Localised: Pipek–Mezey occupied orbitals per spin set (false = alpha/restricted, true = beta).
    @Published var localizedOrbitals: [Bool: OrbitalLocalization.Result] = [:]
    @Published var showLocalizedOrbitals = false
    /// How the occupied orbitals are localised; changing it drops the computed sets (and kept localised orbitals).
    @Published var localizationMethod: LocalizationMethod = .load() {
        didSet {
            guard localizationMethod != oldValue else { return }
            localizationMethod.save()
            localizedOrbitals = [:]; localizedMethodUsed = [:]
            keptOrbitals.removeAll { $0.localized }
        }
    }
    /// "O1 62 % p, H3 21 % s" per orbital (0-based) and spin set, computed once in the background (`OrbitalMakeup.swift`).
    @Published var orbitalMakeup: [Bool: [String]] = [:]
    /// The method each spin set was actually localised with (IBOs fall back to Pipek–Mezey past Kr).
    var localizedMethodUsed: [Bool: LocalizationMethod] = [:]
    /// Long-running background work (xtb, PubChem…) shown in the status bar.
    @Published public var busyMessage: String? = nil
    /// Window chrome toggled from menus / the command palette.
    @Published public var showCommandPalette = false
    @Published public var showCalcSetup = false
    @Published public var showPubChem = false
    @Published public var showXTBSettings = false
    @Published public var showNameLookup = false
    @Published public var showConsole = false
    @Published public var showFromZMatrix = false
    /// Same-named files found next to the document (Molden, fchk, hess…) and merged into the result.
    @Published public var companions: [CompanionFile] = []
    @Published public var showInspector = true { willSet { if newValue != showInspector { refitOnResize = true } } }
    @Published public var showLibrary = true { willSet { if newValue != showLibrary { refitOnResize = true } } }
    @Published public var showResults = true
    /// Selected tab of the results panel (kept here so commands and scripts can switch it).
    @Published var resultsTab: ResultsTab = .trajectory
    /// What the Coordinates tab shows (Table, Z-matrix text or XYZ text).
    @Published var coordinatesMode: CoordinatesMode = .table

    /// Molecules overlaid on the structure as layers (display only; see LayerActions).
    @Published var layers: [MoleculeLayer] = []
    /// Opacity of the document's own structure while layers are shown.
    @Published var referenceOpacity: Double = 1
    /// Atoms used to align layers onto the structure.
    @Published var layerAlignAtoms: AlignmentAtoms = .heavy
    @Published var showLayers = false
    /// Sequence panel under the 3D view.
    @Published var showSequence = false { willSet { if newValue != showSequence { refitOnResize = true } } }
    /// Text for the panel to look for (the `sequence find` command).
    @Published var sequenceFind: String?
    /// Counts up when the residue records of the file have been read.
    @Published var recordsRevision = 0
    @Published var assemblyBusy = false
    var sequenceCache: (key: String, value: StructureSequence)?
    /// Focused residue in the 3D view ("Water · HOH 301 · A"); nil when nothing is focused.
    @Published var focusLabel: String?
    /// Inspector ▸ Symmetry: which detected point-group elements are drawn (indices into the detected elements).
    @Published var symmetrySelection: Set<Int> = []
    /// Atomic-charge scheme shown (colours, labels, hover): a canonical name from `result` ("Mulliken", "Löwdin"…);
    /// nil = the first scheme the output has. Display only: the document's charges are not changed.
    @Published var chargeScheme: String?
    /// Molecular surface on show (nil = none) and its one-line summary (area, volume, or progress).
    @Published var molSurface: MolSurfaceSettings? = nil
    @Published var molSurfaceInfo = ""
    var currentSurfaceCancel: CancelFlag?
    /// Electron/spin density or excited-state picture on show (instead of an orbital), its isovalue and summary.
    @Published var densityView: DensityView? = nil
    @Published var densityIsovalue: Double = 0.02
    @Published var densityInfo = ""
    /// Set when a large density surface (total, ESP) is picked: the view refits once it is drawn.
    var densityNeedsFit = false
    /// Long computations in progress (status bar).
    @Published var activities: [Activity] = []
    /// Population analysis, bond orders and dipole of `wavefunction` (Summary ▸ Wavefunction); nil until computed.
    @Published var wavefunctionAnalysis: WavefunctionAnalysis? = nil
    @Published var wavefunctionAnalysisRunning = false
    /// Structure → name from PubChem (Inspector ▸ Name), valid while `identityKey` matches the structure.
    @Published var identity: StructureIdentity? = nil
    @Published var identifying = false
    var identityKey = ""
    /// Labels shown instead of the atoms' own (e.g. NMR shifts), by atom index; display only, the molecule is not
    /// changed. Set with the label mode `.custom`; cleared when the structure changes size.
    @Published var labelOverrides: [Int: String]? = nil
    /// NTO analyses by excited state (cleared when the result or wavefunction changes).
    var excitationCache: [String: ExcitationAnalysis] = [:]
    /// MD trajectory played over the structure (same atoms), the frame on screen, and how frames are shown.
    @Published var md: MDTrajectory? = nil { didSet { mdFitCache = nil; mdBonds = nil; mdWholeBonds = nil } }
    /// Bonds used to keep molecules whole: the structure's plus those crossing the periodic box.
    var mdWholeBonds: [Bond]?
    /// The MD frame on show. Kept in its own observable object so playing frames only redraws the MD panel and the
    /// 3D view, not every view watching the editor.
    let mdFrameState = MDFrameState()
    var mdFrame: Int? {
        get { mdFrameState.frame }
        set { mdFrameState.frame = newValue }
    }
    @Published var mdWhole = ResultDefaults.bool(ResultDefaults.mdWholeKey, true)
    @Published var mdAlign = ResultDefaults.bool(ResultDefaults.mdAlignKey, false)
    @Published var mdPlaying = false
    /// Drives playback (display link or timer); created on first use.
    lazy var mdPlayback = MDPlayback(editor: self)
    var mdFitCache: [Int]?
    /// Bonds drawn while playing frames: the structure's bonds minus those that come apart during the run.
    var mdBonds: [Bond]?
    /// Frame to show once a trajectory being read arrives (session restore).
    var pendingMDFrame: Int?
    /// Style follows the structure (cartoon for proteins, the default style otherwise) until the user picks one.
    @Published var styleIsAuto = true
    /// Set when a side panel opens or closes; the 3D view refits once its width has changed.
    var refitOnResize = false
    /// The 2D drawing / SMILES panel beside the 3D view.
    @Published var showDrawing = false { willSet { if newValue != showDrawing { refitOnResize = true } } }

    /// The 3-D view for this window (one renderer per document window).
    private(set) lazy var viewport: ViewportSync = ViewportSync(editor: self)

    /// Called after every committed edit so the document can sync (set by the window view).
    public var onCommit: ((Molecule) -> Void)?

    private var undoStack: [(String, Molecule)] = []
    private var lastApply = Date.distantPast
    private var redoStack: [(String, Molecule)] = []
    public var canUndo: Bool { !undoStack.isEmpty }
    var undoCount: Int { undoStack.count }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoActionName: String? { undoStack.last?.0 }
    public var redoActionName: String? { redoStack.last?.0 }

    /// A number no other editor in this run has or will have. Caches and per-window state are keyed by it rather than by
    /// the object's address (ObjectIdentifier), which a later window can reuse once this editor is freed.
    let uid: Int
    private static var lastUID = 0
    /// The console of this window (its command context holds the editor weakly).
    lazy var console: ConsoleModel = ConsoleModel(editor: self)
    /// The 2D panel's state for this window (kept so commands and agents can drive it).
    lazy var drawingModel: DrawingPanelModel = DrawingPanelModel()

    deinit {
        // The window closed: let go of its cached grids and surfaces.
        let id = uid
        Task { @MainActor in OrbitalSurfaceCache.shared.forget(id) }
    }

    public init(molecule: Molecule = Molecule(), result: CalculationResult? = nil, wavefunction: Wavefunction? = nil, trajectory: MDTrajectory? = nil) {
        Self.lastUID += 1
        self.uid = Self.lastUID
        self.molecule = molecule
        self.result = result
        self.wavefunction = wavefunction
        self.md = trajectory
        if trajectory != nil { mdFrame = 0; resultsTab = .md; showResults = true }
        else if let n = result?.nmr, !n.shieldings.isEmpty { resultsTab = .nmr }
        EditorRegistry.all.append(WeakEditor(editor: self))
    }

    static func defaultRenderOptions() -> RenderOptions {
        var o = RenderOptions()
        let d = UserDefaults.standard
        if let s = d.string(forKey: ViewKeys.style), let st = RenderStyle(rawValue: s), st != .cartoon { o.style = st }
        if let m = d.string(forKey: ViewKeys.material), let mt = MaterialPreset(rawValue: m) { o.material = mt }
        o.ambientOcclusion = d.object(forKey: ViewKeys.ambientOcclusion) as? Bool ?? true
        o.showAxes = d.object(forKey: ViewKeys.showAxes) as? Bool ?? true
        o.depthCueing = d.object(forKey: ViewKeys.depthCue) as? Bool ?? false
        o.atomImpostors = d.object(forKey: ViewKeys.atomImpostors) as? Bool ?? true
        if d.bool(forKey: AppSettings.showLabelsKey) { o.labelMode = .elementIndex }
        if let c = d.string(forKey: ViewKeys.cartoonColoring), let cc = CartoonColoring(rawValue: c) { o.cartoonColoring = cc }
        o.cartoonHidesWater = d.bool(forKey: ViewKeys.cartoonHidesWater)
        o.colourSafe = StatusColour.isSafe
        LookSettings.stored.apply(to: &o)
        o.theme = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        // Preferences ▸ General ▸ Background for new windows ("#RRGGBB"; empty = follow the theme).
        if var h = d.string(forKey: AppSettings.backgroundColorKey)?.trimmingCharacters(in: .whitespaces), !h.isEmpty {
            if h.hasPrefix("#") { h.removeFirst() }
            if h.count == 6, let v = UInt32(h, radix: 16) {
                o.backgroundColor = RGBA(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
            }
        }
        return o
    }

    /// The molecule to draw: a browsed frame of the result if one is chosen, else the editable molecule.
    public var displayedMolecule: Molecule {
        if let m = mdMolecule(molecule, frame: mdFrame) { return m }
        if let f = frameIndex, let steps = result?.steps, steps.indices.contains(f) { return steps[f] }
        return molecule
    }

    /// Apply an undoable edit. All mutations of `molecule` should go through here.
    public func apply(_ actionName: String, _ change: (inout Molecule) -> Void) { apply(actionName, coalesce: false, change) }

    /// `coalesce`: a repeat of the previous action within a second replaces it instead of adding an undo step
    /// (continuous controls such as the colour wheel).
    func apply(_ actionName: String, coalesce: Bool, _ change: (inout Molecule) -> Void) {
        commitGaugeDrag()
        var m = molecule
        change(&m)
        guard m != molecule else { return }
        let now = Date()
        let merge = coalesce && undoStack.last?.0 == actionName && now.timeIntervalSince(lastApply) < 1
        lastApply = now
        if !merge { undoStack.append((actionName, molecule)) }
        trimUndo()
        redoStack.removeAll()
        // Trim what refers to atoms first: views observing `molecule` may redraw with the new one at once.
        selection = selection.filter { $0 < m.atoms.count }
        measurePicks = measurePicks.filter { $0 < m.atoms.count }
        if let b = selectedBond, max(b.a, b.b) >= m.atoms.count { selectedBond = nil }
        molecule = m
        pruneMonitors(m)
        frameIndex = nil
        onCommit?(m)
    }

    private func pruneMonitors(_ m: Molecule) {
        if bondPick.map({ $0 >= m.atoms.count }) == true { bondPick = nil }
        let kept = monitors.filter { $0.atoms.allSatisfy { $0 < m.atoms.count } }
        if kept != monitors { monitors = kept }
        refreshGauge()
    }

    /// Replace the whole molecule (e.g. adopt an optimization frame) as one undoable step.
    public func replaceMolecule(_ m: Molecule, actionName: String) { apply(actionName) { $0 = m } }

    /// Undo depth: at most `undoLimit` steps and about `undoByteBudget` bytes of snapshots (only very large
    /// structures reach the byte budget; they still keep at least `undoMinimumSteps` steps).
    static let undoLimit = 200
    static let undoByteBudget = 256 << 20
    static let undoMinimumSteps = 20
    /// Upper estimate of one snapshot's storage (unchanged arrays are shared copy-on-write between snapshots).
    static func snapshotBytes(_ m: Molecule) -> Int {
        m.atoms.count * MemoryLayout<Atom>.stride + m.bonds.count * MemoryLayout<Bond>.stride
    }
    private func trimUndo() {
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
        var total = undoStack.reduce(0) { $0 + Self.snapshotBytes($1.1) }
        while total > Self.undoByteBudget && undoStack.count > Self.undoMinimumSteps {
            total -= Self.snapshotBytes(undoStack.removeFirst().1)
        }
    }

    public func undo() {
        commitGaugeDrag()
        guard let (name, prev) = undoStack.popLast() else { return }
        redoStack.append((name, molecule))
        selection = selection.filter { $0 < prev.atoms.count }
        measurePicks = []
        if let b = selectedBond, max(b.a, b.b) >= prev.atoms.count { selectedBond = nil }
        molecule = prev
        pruneMonitors(prev)
        onCommit?(prev)
    }

    public func redo() {
        commitGaugeDrag()
        guard let (name, next) = redoStack.popLast() else { return }
        undoStack.append((name, molecule))
        selection = selection.filter { $0 < next.atoms.count }
        measurePicks = []
        if let b = selectedBond, max(b.a, b.b) >= next.atoms.count { selectedBond = nil }
        molecule = next
        pruneMonitors(next)
        onCommit?(next)
    }
}

/// Lets menu commands reach the frontmost window's editor.
public struct FocusedEditorKey: FocusedValueKey { public typealias Value = EditorModel }
public extension FocusedValues {
    var editor: EditorModel? {
        get { self[FocusedEditorKey.self] }
        set { self[FocusedEditorKey.self] = newValue }
    }
}

/// App-wide notifications for actions that open sheets/windows from menus.
public extension Notification.Name {
    static let vibeviewShowCalcSetup = Notification.Name("vibeview.showCalcSetup")
    static let vibeviewShowJobQueue = Notification.Name("vibeview.showJobQueue")
    static let vibeviewShowResults = Notification.Name("vibeview.showResults")
    static let vibeviewShowEnergyDiagram = Notification.Name("vibeview.showEnergyDiagram")
}

/// UserDefaults keys for viewport defaults (Lead C; AppSettings belongs to the calc/jobs worker).
enum ViewKeys {
    /// Big structures draw atoms as GPU sphere impostors (on by default).
    static let atomImpostors = "vibeview.view.atomImpostors"
    static let style = "vibeview.view.style"
    static let material = "vibeview.view.material"
    // New key (0.5.4): ambient occlusion now defaults to on, including for people who had it off before.
    static let ambientOcclusion = "vibeview.view.ao"
    static let showAxes = "vibeview.view.showAxes"
    static let depthCue = "vibeview.view.depthCue"
    static let cartoonColoring = "vibeview.view.cartoonColoring"
    static let cartoonHidesWater = "vibeview.view.cartoonHidesWater"
    static let clickToFocus = "vibeview.view.clickToFocus"
    /// ⋯ Display sliders (sizes and effect strengths) as `LookSettings` JSON, for new windows.
    static let look = "vibeview.view.look"
}

extension EditorTool {
    var shortcutDigit: Int { (EditorTool.allCases.firstIndex(of: self) ?? 0) + 1 }
}

/// Weak list of open editors (used by the developer self-test / snapshot hooks).
struct WeakEditor { weak var editor: EditorModel? }
@MainActor final class MDFrameState: ObservableObject {
    @Published var frame: Int? = nil
}

@MainActor enum EditorRegistry { static var all: [WeakEditor] = [] ; static var live: [EditorModel] { all.compactMap(\.editor) } }

/// A measurement kept on screen (MolRender's type; Foundation also has a `Measurement`).
public typealias Monitor = MolRender.Measurement
