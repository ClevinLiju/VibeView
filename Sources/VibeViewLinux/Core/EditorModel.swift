import Foundation
import MolCore
import MolIO
import MolRender
import MolAnalysis

// Linux port of VibeViewApp/Core/EditorModel.swift. Same state and undo semantics; SwiftUI's @Published is replaced
// by explicit change notifications (`observe`), which the GTK views use to refresh themselves.

public enum EditorTool: String, CaseIterable, Identifiable, Sendable {
    case rotate, select, move, build, bond, measure
    public var id: String { rawValue }
    public var title: String {
        switch self { case .rotate: "Orbit"; case .select: "Pick"; case .move: "Shift"; case .build: "Sketch"; case .bond: "Link"; case .measure: "Gauge" }
    }
    /// Freedesktop/Adwaita icon names.
    public var icon: String {
        switch self {
        case .rotate: "object-rotate-right-symbolic"; case .select: "edit-select-all-symbolic"; case .move: "view-fullscreen-symbolic"
        case .build: "document-edit-symbolic"; case .bond: "insert-link-symbolic"; case .measure: "view-continuous-symbolic"
        }
    }
    var shortcutDigit: Int { (EditorTool.allCases.firstIndex(of: self) ?? 0) + 1 }
}

public enum MeasureMode: String, CaseIterable, Identifiable, Sendable {
    case distance, angle, dihedral
    public var id: String { rawValue }
    public var atomCount: Int { switch self { case .distance: 2; case .angle: 3; case .dihedral: 4 } }
    public var title: String { switch self { case .distance: "Distance"; case .angle: "Angle"; case .dihedral: "Dihedral" } }
}

public enum BuildPayload: Equatable, Sendable {
    case element(Int)
    case fragment(String)
    case group(String)
}

/// What changed in an editor (views refresh the parts that depend on it).
enum EditorChange: Hashable {
    case molecule, result, selection, tool, payload, measure, monitors, bondPick, frame, vibration, orbital, status, busy
    case renderOptions, panels, companions, fileURL, wavefunction, resultsTab, undo, modify, identity, surfaces
    /// Overlay layers, their opacity/alignment, the structure's opacity, the Layers panel (Layers/LayerActions.swift).
    case layers
    case focus, symmetryElements   // 0.5.2: protein residue focus, symmetry elements drawn in 3D
}

/// Per-window editing state. The document holds the persisted molecule; the editor mirrors it.
@MainActor
public final class EditorModel {
    var molecule: Molecule { didSet { emit(.molecule) } }
    var result: CalculationResult? { didSet { emit(.result) } }
    var selection: Set<Int> = [] { didSet { if selection != oldValue { emit(.selection) } } }
    var selectedBond: Bond? = nil { didSet { if selectedBond != oldValue { emit(.selection) } } }
    var tool: EditorTool = .rotate { didSet { if tool != oldValue { emit(.tool) } } }
    var payload: BuildPayload = .element(6) { didSet { if payload != oldValue { emit(.payload) } } }
    var measurePicks: [Int] = [] { didSet { if measurePicks != oldValue { emit(.measure) } } }
    var measureMode: MeasureMode = .distance { didSet { if measureMode != oldValue { emit(.measure) } } }
    var monitors: [Monitor] = [] { didSet { if monitors != oldValue { emit(.monitors) } } }
    /// Right-click Modify Bond / Angle / Dihedral session (Interaction/ModifyPanel.swift).
    var modify: ModifySession? = nil { didSet { emit(.modify) } }
    /// Structure → name (Inspector ▸ Name): the last identification and the structure key it belongs to.
    var identity: (key: String, result: StructureIdentity)? = nil { didSet { emit(.identity) } }
    var identityPending = false { didSet { if identityPending != oldValue { emit(.identity) } } }
    var bondPick: Int? = nil { didSet { if bondPick != oldValue { emit(.bondPick) } } }
    var bondOrder: BondOrder = .single { didSet { if bondOrder != oldValue { emit(.bondPick) } } }
    var frameIndex: Int? = nil { didSet { if frameIndex != oldValue { emit(.frame) } } }
    var activeModeIndex: Int? = nil { didSet { if activeModeIndex != oldValue { emit(.vibration) } } }
    var vibrationAmplitude: Double = 0.5 { didSet { if vibrationAmplitude != oldValue { emit(.vibration) } } }
    var activeOrbitalIndex: Int? = nil {
        didSet {
            guard activeOrbitalIndex != oldValue else { return }
            // One kind of surface at a time: picking an orbital replaces a density surface.
            if activeOrbitalIndex != nil, densitySurface != nil || densityPending != nil { clearDensitySurface() }
            emit(.orbital)
        }
    }
    /// Density surface on screen (Orbitals tab ▸ Total / ESP-mapped / Spin density), the one being computed and its
    /// status line, the density isovalue (e/Bohr³). Results/DensitySurfaceController.swift.
    var densitySurface: DensitySurfaceShown? = nil { didSet { emit(.surfaces) } }
    var densityPending: DensitySurface.Kind? = nil { didSet { if densityPending != oldValue { emit(.surfaces) } } }
    var densityStatus: String = "" { didSet { if densityStatus != oldValue { emit(.surfaces) } } }
    var densityIsovalue: Double = DensitySurface.defaultIsovalue { didSet { if densityIsovalue != oldValue { emit(.surfaces) } } }
    var densityGeneration = 0
    /// Opacity factor of every surface in the 3-D view (remembered app-wide).
    var surfaceOpacity: Double = EditorModel.loadSurfaceOpacity() {
        didSet {
            guard surfaceOpacity != oldValue else { return }
            UserDefaults.standard.set(surfaceOpacity, forKey: Self.surfaceOpacityKey)
            viewport.renderer.isoOpacityScale = surfaceOpacity
            emit(.surfaces)
        }
    }
    var orbitalIsovalue: Double = 0.03 { didSet { if orbitalIsovalue != oldValue { emit(.orbital) } } }
    var orbitalStatus: String = "" { didSet { if orbitalStatus != oldValue { emit(.status) } } }
    var orbitalLook: OrbitalLook = .load() {
        didSet {
            guard orbitalLook != oldValue else { return }
            orbitalLook.save()
            if densitySurface != nil || densityPending != nil {
                if orbitalLook.quality != oldValue.quality { refreshDensitySurface() } else { restyleDensitySurface() }
            }
            emit(.orbital)
        }
    }
    var showDisplacementArrows: Bool = false { didSet { if showDisplacementArrows != oldValue { emit(.vibration) } } }
    var isPlayingFrames: Bool = false { didSet { if isPlayingFrames != oldValue { emit(.frame) } } }
    var statusMessage: String = "" {
        didSet {
            guard statusMessage != oldValue else { return }
            emit(.status)
            AppNotifications.shared.record(statusMessage, kind: Self.notificationKind(statusMessage))
        }
    }
    /// Rough kind of a status message for the notification centre.
    static func notificationKind(_ m: String) -> AppNotifications.Kind {
        let l = m.lowercased()
        if ["failed", "could not", "couldn't", "cannot", "can't", "error", "invalid", "not found"].contains(where: l.contains) { return .error }
        if ["must be", "leave ", "no ", "nothing"].contains(where: l.hasPrefix) || l.contains("must be") { return .warn }
        return .info
    }
    var fileURL: URL? = nil { didSet { if fileURL != oldValue { emit(.fileURL) } } }
    var renderOptions: RenderOptions = EditorModel.defaultRenderOptions() { didSet { if renderOptions != oldValue { emit(.renderOptions) } } }
    var wavefunction: Wavefunction? = nil {
        didSet {
            if densitySurface != nil || densityPending != nil { clearDensitySurface() }
            DensityGridCache.shared.forget(self)
            emit(.wavefunction)
        }
    }
    var busyMessage: String? = nil { didSet { if busyMessage != oldValue { emit(.busy) } } }
    var showCommandPalette = false { didSet { if showCommandPalette != oldValue { emit(.panels) } } }
    var showCalcSetup = false { didSet { if showCalcSetup { showCalcSetup = false; actions?.showCalcSetup() } } }
    var showPubChem = false { didSet { if showPubChem { showPubChem = false; actions?.showNameLookup() } } }
    var showXTBSettings = false { didSet { if showXTBSettings { showXTBSettings = false; actions?.showXTBSettings() } } }
    var showNameLookup = false { didSet { if showNameLookup { showNameLookup = false; actions?.showNameLookup() } } }
    var showConsole = false { didSet { if showConsole != oldValue { emit(.panels) } } }
    /// The 2D drawing / SMILES / 2D editor panel beside the 3D view (Drawing/DrawingPanel.swift).
    var showDrawing = false { didSet { if showDrawing != oldValue { emit(.panels) } } }
    var showFromZMatrix = false { didSet { if showFromZMatrix { showFromZMatrix = false; actions?.showFromZMatrix() } } }
    var companions: [CompanionFile] = [] { didSet { emit(.companions) } }
    var showInspector = true { didSet { if showInspector != oldValue { emit(.panels) } } }
    var showLibrary = true { didSet { if showLibrary != oldValue { emit(.panels) } } }
    var showResults = true { didSet { if showResults != oldValue { emit(.panels) } } }
    /// Molecules overlaid on the structure as layers (display only; Layers/LayerActions.swift).
    var layers: [MoleculeLayer] = [] { didSet { if layers != oldValue { layersChanged(); emit(.layers) } } }
    /// Opacity of the document's own structure while layers are shown.
    var referenceOpacity: Double = 1 { didSet { if referenceOpacity != oldValue { layersChanged(); emit(.layers) } } }
    /// Atoms used to align layers onto the structure.
    var layerAlignAtoms: AlignmentAtoms = .heavy { didSet { if layerAlignAtoms != oldValue { emit(.layers) } } }
    var showLayers = false { didSet { if showLayers != oldValue { emit(.layers) } } }
    /// Focused residue ("GLU 43 · A · 2 contacts"), shown in a pill over the viewport (0.5.2).
    var focusLabel: String? = nil { didSet { if focusLabel != oldValue { emit(.focus) } } }
    /// Indices into the detected point group's elements drawn in the 3-D view (inspector ▸ Symmetry, 0.5.2).
    var symmetrySelection: Set<Int> = [] { didSet { if symmetrySelection != oldValue { emit(.symmetryElements) } } }
    /// An opened calculation output shows its Summary first (Windows 0.5.1).
    var resultsTab: ResultsTab = .summary { didSet { if resultsTab != oldValue { emit(.resultsTab) } } }
    /// Style: Auto: the style follows the structure (cartoon for proteins, the default style otherwise) until the
    /// user picks one (Core/AutoStyle.swift).
    var styleIsAuto = true { didSet { if styleIsAuto != oldValue { emit(.renderOptions) } } }

    /// The 3-D view of this window.
    private(set) lazy var viewport: ViewportSync = ViewportSync(editor: self)
    /// Window-level actions the model can trigger (sheets, dialogs). Set by the window.
    weak var actions: EditorWindowActions?

    public var onCommit: ((Molecule) -> Void)?

    private var undoStack: [(String, Molecule)] = []
    private var lastApply = Date.distantPast
    private var redoStack: [(String, Molecule)] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoActionName: String? { undoStack.last?.0 }
    var redoActionName: String? { redoStack.last?.0 }
    /// True after an edit since the last save.
    private(set) var isEdited = false

    public init(molecule: Molecule = Molecule(), result: CalculationResult? = nil, wavefunction: Wavefunction? = nil) {
        self.molecule = molecule
        self.result = result
        self.wavefunction = wavefunction
        EditorRegistry.all.append(WeakEditor(editor: self))
    }

    // MARK: Change notifications

    private var observers: [(id: Int, keys: Set<EditorChange>?, f: (EditorChange) -> Void)] = []
    private var nextObserver = 0

    /// Calls `f` after each change in `keys` (nil = every change). Returns a token for `removeObserver`.
    @discardableResult
    func observe(_ keys: Set<EditorChange>? = nil, _ f: @escaping (EditorChange) -> Void) -> Int {
        nextObserver += 1
        observers.append((nextObserver, keys, f))
        return nextObserver
    }
    func removeObserver(_ id: Int) { observers.removeAll { $0.id == id } }

    private func emit(_ c: EditorChange) {
        for o in observers where o.keys == nil || o.keys!.contains(c) { o.f(c) }
    }

    static func defaultRenderOptions() -> RenderOptions {
        var o = RenderOptions()
        let d = UserDefaults.standard
        // Cartoon only suits proteins: never a default (Style: Auto picks it for proteins).
        if let s = d.string(forKey: ViewKeys.style), let st = RenderStyle(rawValue: s), st != .cartoon { o.style = st }
        if let m = d.string(forKey: ViewKeys.material), let mt = MaterialPreset(rawValue: m) { o.material = mt }
        o.ambientOcclusion = d.object(forKey: ViewKeys.ambientOcclusion) as? Bool ?? true
        o.showAxes = d.object(forKey: ViewKeys.showAxes) as? Bool ?? true
        if let c = d.string(forKey: ViewKeys.cartoonColoring), let cc = CartoonColoring(rawValue: c) { o.cartoonColoring = cc }
        o.cartoonHidesWater = d.bool(forKey: ViewKeys.cartoonHidesWater)
        o.depthCueing = d.object(forKey: ViewKeys.depthCue) as? Bool ?? false
        if d.bool(forKey: AppSettings.showLabelsKey) { o.labelMode = .elementIndex }   // Preferences ▸ Viewer ▸ Atom labels
        o.theme = AppTheme.prefersDark ? .dark : .light
        // Preferences ▸ General ▸ Background for new windows ("#RRGGBB"; empty = follow the theme).
        if var h = d.string(forKey: AppSettings.backgroundColorKey)?.trimmingCharacters(in: .whitespaces), !h.isEmpty {
            if h.hasPrefix("#") { h.removeFirst() }
            if h.count == 6, let v = UInt32(h, radix: 16) {
                o.backgroundColor = RGBA(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
            }
        }
        return o
    }

    public var displayedMolecule: Molecule {
        if let f = frameIndex, let steps = result?.steps, steps.indices.contains(f) { return steps[f] }
        return molecule
    }

    /// Apply an undoable edit. All mutations of `molecule` should go through here.
    public func apply(_ actionName: String, _ change: (inout Molecule) -> Void) { apply(actionName, coalesce: false, change) }

    /// `coalesce`: a repeat of the previous action within a second replaces it instead of adding an undo step
    /// (continuous controls such as the colour chooser).
    func apply(_ actionName: String, coalesce: Bool, _ change: (inout Molecule) -> Void) {
        var m = molecule
        change(&m)
        guard m != molecule else { return }
        let now = Date()
        let merge = coalesce && undoStack.last?.0 == actionName && now.timeIntervalSince(lastApply) < 1
        lastApply = now
        if !merge { undoStack.append((actionName, molecule)) }
        trimUndo()
        redoStack.removeAll()
        molecule = m
        selection = selection.filter { $0 < m.atoms.count }
        measurePicks = measurePicks.filter { $0 < m.atoms.count }
        pruneMonitors(m)
        frameIndex = nil
        isEdited = true
        onCommit?(m)
        emit(.undo)
    }

    private func pruneMonitors(_ m: Molecule) {
        if bondPick.map({ $0 >= m.atoms.count }) == true { bondPick = nil }
        let kept = monitors.filter { $0.atoms.allSatisfy { $0 < m.atoms.count } }
        if kept != monitors { monitors = kept }
    }

    public func replaceMolecule(_ m: Molecule, actionName: String) { apply(actionName) { $0 = m } }

    static let undoLimit = 200
    static let undoByteBudget = 256 << 20
    static let undoMinimumSteps = 20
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
        if modify != nil { cancelModify() }
        guard let (name, prev) = undoStack.popLast() else { return }
        redoStack.append((name, molecule))
        molecule = prev
        selection = selection.filter { $0 < prev.atoms.count }
        measurePicks = []
        pruneMonitors(prev)
        isEdited = true
        onCommit?(prev)
        emit(.undo)
    }

    public func redo() {
        if modify != nil { cancelModify() }
        guard let (name, next) = redoStack.popLast() else { return }
        undoStack.append((name, molecule))
        molecule = next
        selection = selection.filter { $0 < next.atoms.count }
        measurePicks = []
        pruneMonitors(next)
        isEdited = true
        onCommit?(next)
        emit(.undo)
    }

    func markSaved() { isEdited = false; emit(.undo) }
}

/// Window-level presentation hooks (implemented by the GTK window).
@MainActor protocol EditorWindowActions: AnyObject {
    func showCalcSetup()
    func showNameLookup()
    func showXTBSettings()
    func showFromZMatrix()
    func showJobQueue()
}

enum ViewKeys {
    static let style = "vibeview.view.style"
    static let material = "vibeview.view.material"
    // New key (0.5.4): ambient occlusion now defaults to on, including for people who had it off before.
    static let ambientOcclusion = "vibeview.view.ao"
    static let showAxes = "vibeview.view.showAxes"
    static let cartoonColoring = "vibeview.view.cartoonColoring"
    static let cartoonHidesWater = "vibeview.view.cartoonHidesWater"
    static let clickToFocus = "vibeview.view.clickToFocus"
    static let depthCue = "vibeview.view.depthCue"
}

struct WeakEditor { weak var editor: EditorModel? }
@MainActor enum EditorRegistry { static var all: [WeakEditor] = []; static var live: [EditorModel] { all.compactMap(\.editor) } }

public typealias Monitor = MolRender.Measurement

/// Developer switches from `VIBEVIEW_<NAME>` environment variables.
enum AppEnv {
    static func value(_ name: String) -> String? {
        guard let v = ProcessInfo.processInfo.environment["VIBEVIEW_" + name], !v.isEmpty else { return nil }
        return v
    }
    static func isSet(_ name: String) -> Bool { value(name) != nil }
}

enum AppInfo {
    static let name = "VibeView"
    static let applicationID = "io.github.clevinliju.VibeView"
    /// From the bundled VERSION file (copied from the repository root at build time).
    static var version: String {
        let candidates = [Bundle.module.url(forResource: "VERSION", withExtension: nil, subdirectory: "Resources"),
                          Bundle.module.bundleURL.appendingPathComponent("Resources/VERSION")]
        for case let u? in candidates {
            if let s = try? String(contentsOf: u, encoding: .utf8) { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return "dev"
    }
}

/// Lightweight timing log (VIBEVIEW_PERF=1), as on macOS.
@MainActor enum PerfProbe {
    static let enabled = AppEnv.isSet("PERF")
    static func log(_ s: String, at: Date = Date()) {
        guard enabled else { return }
        FileHandle.standardError.write(Data("[perf] \(s)\n".utf8))
    }
}

func debugLog(_ s: String) {
    if AppEnv.isSet("DEBUG_IO") { FileHandle.standardError.write(Data((s + "\n").utf8)) }
}

/// Element display data for the app shell.
enum ElementInfo {
    static func symbol(_ z: Int) -> String { Elements.symbol(z) }
    static func name(_ z: Int) -> String { Elements.element(z).name }
    static func rgb(_ z: Int) -> (r: Double, g: Double, b: Double) {
        let c = Elements.element(z).color
        return (c.x, c.y, c.z)
    }
    /// Periodic-table category, used to tint the table (same groups and colours as the Windows and macOS apps).
    enum Category: String, CaseIterable {
        case nonmetal, halogen, noble, alkali, alkaline, metalloid, transition, post, lanthanide, actinide
        /// Soft pastel tile colour.
        var hex: String {
            switch self {
            case .nonmetal: "#6fdc5a"; case .halogen: "#ffd83d"; case .noble: "#b79bff"; case .alkali: "#ff7b6e"
            case .alkaline: "#ffad4d"; case .metalloid: "#4fd6c8"; case .transition: "#79a7ff"; case .post: "#b5bdc9"
            case .lanthanide: "#ff8fd2"; case .actinide: "#e08ae8"
            }
        }
    }

    static func category(_ z: Int) -> Category {
        switch z {
        case 1, 6, 7, 8, 15, 16, 34: return .nonmetal
        case 9, 17, 35, 53, 85, 117: return .halogen
        case 2, 10, 18, 36, 54, 86, 118: return .noble
        case 3, 11, 19, 37, 55, 87: return .alkali
        case 4, 12, 20, 38, 56, 88: return .alkaline
        case 5, 14, 32, 33, 51, 52: return .metalloid
        case 57...71: return .lanthanide
        case 89...103: return .actinide
        case 21...30, 39...48, 72...80, 104...112: return .transition
        default: return .post
        }
    }

    static func gridPosition(_ z: Int) -> (row: Int, col: Int)? {
        switch z {
        case 1: return (0, 0)
        case 2: return (0, 17)
        case 3...4: return (1, z - 3)
        case 5...10: return (1, z - 5 + 12)
        case 11...12: return (2, z - 11)
        case 13...18: return (2, z - 13 + 12)
        case 19...36: return (3, z - 19)
        case 37...54: return (4, z - 37)
        case 55...56: return (5, z - 55)
        case 57...70: return (8, z - 57 + 2)
        case 71...86: return (5, z - 71 + 2)
        case 87...88: return (6, z - 87)
        case 89...102: return (9, z - 89 + 2)
        case 103...118: return (6, z - 103 + 2)
        default: return nil
        }
    }
}

func hillFormula(_ m: Molecule) -> String { m.atoms.isEmpty ? "—" : m.formula }

/// How orbital surfaces are drawn (persisted app-wide), as on macOS.
public struct OrbitalLook: Codable, Equatable, Sendable {
    public var occupied: OrbitalColorScheme = .occupied
    public var virtual: OrbitalColorScheme = .virtual
    public var mode: SurfaceDisplayMode = .transparent
    public var quality: OrbitalGridQuality = .normal

    static let key = "vibeview.orbital.look"
    public static func load() -> OrbitalLook {
        guard let d = UserDefaults.standard.data(forKey: key), let l = try? JSONDecoder().decode(OrbitalLook.self, from: d) else { return OrbitalLook() }
        return l
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
    func scheme(occupied o: Bool) -> OrbitalColorScheme { o ? occupied : virtual }
    static let modes: [SurfaceDisplayMode] = [.solid, .transparent, .wireframe, .points]
}

extension SurfaceDisplayMode {
    var title: String {
        switch self { case .solid: "Solid"; case .transparent: "Transparent"; case .wireframe, .mesh: "Wireframe"; case .points: "Points" }
    }
}

extension OrbitalGridQuality {
    var title: String { switch self { case .draft: "Draft"; case .normal: "Normal"; case .high: "High"; case .ultra: "Ultra" } }
}

extension RenderStyle {
    var title: String {
        switch self { case .ballAndStick: "Ball and Stick"; case .tube: "Tubes"; case .wireframe: "Wireframe"; case .spaceFilling: "Space Filling"; case .cartoon: "Cartoon" }
    }
    var shortcut: String {
        switch self { case .ballAndStick: "1"; case .tube: "2"; case .wireframe: "3"; case .spaceFilling: "4"; case .cartoon: "5" }
    }
}

extension LabelMode {
    static let menuCases: [LabelMode] = [.none, .element, .index, .elementIndex, .charge, .custom]
    var title: String {
        switch self {
        case .none: "None"; case .element: "Element"; case .index: "Atom Number"; case .elementIndex: "Element + Number"
        case .charge: "Partial Charge"; case .custom: "Custom"
        }
    }
}

/// System dark-mode preference (GTK / GNOME color scheme).
enum AppTheme {
    nonisolated(unsafe) static var prefersDark = false
}
