import Foundation
import AppKit
import MolCore
import MolIO
import MolRender
import MolCommand
import MolAnalysis

/// `CommandContext` for one document window: commands act on its editor, renderer and file location.
/// Atom indices are 0-based on both sides.
@MainActor
final class AppCommandContext: @preconcurrency CommandContext {
    private weak var editor: EditorModel?
    /// Starts in the document's folder (or the home folder for unsaved documents); `cd` changes it.
    var currentDirectory: URL

    init(editor: EditorModel) {
        self.editor = editor
        currentDirectory = editor.fileURL?.deletingLastPathComponent() ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// An AI agent's command is running: files are only written where `AgentFilePolicy` allows.
    var isAgent = false
    func checkWrite(_ url: URL) throws {
        if isAgent, let why = AgentFilePolicy.refusal(url) { throw CommandError(why) }
    }

    /// The window's editor (nil once the window is closed).
    var editorRef: EditorModel? { editor }

    private var ed: EditorModel {
        get throws {
            guard let e = editor else { throw CommandError("the window is closed") }
            return e
        }
    }

    var molecule: Molecule { editor?.molecule ?? Molecule() }
    var selection: Set<Int> {
        get { editor?.selection ?? [] }
        set { editor?.selection = newValue.filter { $0 < molecule.atoms.count } }
    }

    func open(urls: [URL]) throws {
        for u in urls {
            guard FileManager.default.fileExists(atPath: u.path) else { throw CommandError("no such file: \(u.path)") }
            DocumentOpener.open(u)
        }
    }

    func save(to url: URL, format: MoleculeFileFormat?) throws {
        try checkWrite(url)
        let e = try ed
        let ext = format?.fileExtensions.first ?? url.pathExtension
        guard !ext.isEmpty else { throw CommandError("give the file an extension (.xyz, .pdb, .mol, .sdf, .cml, .com)") }
        do { try IOBridge.write(e.molecule, ext: ext).write(to: url) }
        catch { throw CommandError("could not save \(url.lastPathComponent): \(error.localizedDescription)") }
    }

    func close() { editor?.viewport.renderer.view.window?.performClose(nil) }

    func setMolecule(_ m: Molecule, actionName: String) { editor?.replaceMolecule(m, actionName: actionName) }
    func setHydrogensVisible(_ visible: Bool) { editor?.renderOptions.showHydrogens = visible }

    func setStyle(_ style: DisplayStyleName) {
        let s: RenderStyle = switch style { case .ball: .ballAndStick; case .stick: .tube; case .spacefill: .spaceFilling; case .wire: .wireframe; case .cartoon: .cartoon }
        editor?.setStyle(s)
    }

    func setLabels(_ kind: LabelKind?) {
        let l: LabelMode = switch kind { case .none: .none; case .atoms?: .elementIndex; case .charges?: .charge }
        editor?.setLabels(l)
    }

    func addMeasurement(atoms: [Int]) { editor?.addMonitor(for: atoms) }

    func rotate(axis: Axis, degrees: Double) {
        guard let cam = editor?.viewport.renderer.camera else { return }
        let rad = degrees * .pi / 180
        switch axis {
        case .z: cam.roll(radians: rad)
        case .y: cam.orbit(dx: rad / cam.orbitSensitivity, dy: 0)
        case .x: cam.orbit(dx: 0, dy: rad / cam.orbitSensitivity)
        }
    }

    func fitView() { editor?.fitView() }
    func viewAlong(_ axis: Axis) {
        editor?.standardView(axis == .x ? .alongX : axis == .y ? .alongY : .alongZ)
    }

    func addHydrogens() throws { try ed.addHydrogens() }
    func runXTBOptimization(options: [String]) throws {
        let e = try ed
        guard !e.molecule.atoms.isEmpty else { throw CommandError("nothing to optimise") }
        e.optimizeWithXTB()
    }

    func showOrbital(_ which: OrbitalSelector) throws {
        let e = try ed
        if which == .off { e.activeOrbitalIndex = nil; return }
        e.activeOrbitalIndex = try orbitalIndex(which, in: e)
        e.showResults = true
    }

    /// The 1-based MO number a selector names in this document.
    private func orbitalIndex(_ which: OrbitalSelector, in e: EditorModel) throws -> Int {
        guard let orbs = e.result?.orbitals, !orbs.isEmpty else { throw CommandError("this document has no orbitals") }
        let alpha = orbs.filter { $0.spin != .beta }
        guard let homo = alpha.filter(\.occupied).map(\.index).max() else { throw CommandError("no occupied orbitals") }
        let idx: Int = switch which { case .homo(let k): homo + k; case .lumo(let k): homo + 1 + k; case .index(let n): n; case .off: 0 }
        guard alpha.contains(where: { $0.index == idx }) else { throw CommandError("no orbital \(idx)") }
        return idx
    }

    func setOrbitalLook(_ mode: String) throws {
        let e = try ed
        guard let m = SurfaceDisplayMode(rawValue: mode), OrbitalLook.modes.contains(m) else { throw CommandError("unknown orbital look '\(mode)'") }
        // As in the panel: glass starts at 80 % of the density unless a share is already set.
        if m == .glass && e.orbitalLook.mode != .glass && e.orbitalLook.enclosedFraction == nil { e.orbitalLook.enclosedFraction = 0.8 }
        e.orbitalLook.mode = m
        e.orbitalLook.save()
    }

    func setOrbitalIso(_ iso: OrbitalIsoSetting) throws {
        let e = try ed
        switch iso {
        case .value(let v): e.orbitalLook.enclosedFraction = nil; e.orbitalIsovalue = v
        case .enclosed(let f): e.orbitalLook.enclosedFraction = f
        }
        e.orbitalLook.save()
    }

    func followPathOrbitals(_ mode: String) throws -> String {
        let e = try ed
        guard mode != "off" else { e.keptOrbitals.removeAll { $0.track != nil }; return "path orbitals removed" }
        guard e.hasPath else { throw CommandError("this document has no path (IRC, scan or optimisation frames)") }
        if e.pathOrbitals != nil, mode == "on" { let n = e.keepReactingTracks(); return "\(n) reacting orbitals kept along the path" }
        let done: @MainActor (String?) -> Void = { err in
            if let err { e.statusMessage = err } else { let n = e.keepReactingTracks(); e.statusMessage = "\(n) reacting orbitals kept along the path" }
        }
        e.showResults = true
        e.resultsTab = .trajectory
        switch mode {
        case "orca", "gaussian":
            let program: QCProgram = mode == "orca" ? .orca : .gaussian
            guard JobQueue.shared.isAvailable(program) else { throw CommandError("\(program.title) not installed") }
            let s = e.defaultPathJobSettings(program)
            e.computePathOrbitalsWithJobs(s, then: done)
            return "following orbitals along the path: \(min(s.maxPoints, e.pathGeometries.molecules.count)) \(program.title) single points (\(s.method)\(s.basis.isEmpty ? "" : "/" + s.basis)) queued"
        default:
            guard XTBAvailability.isInstalled else { throw CommandError("xtb not installed") }
            e.computePathOrbitals(then: done)
            return "following orbitals along the path (xtb at each frame)…"
        }
    }

    func keepOrbital(_ which: OrbitalSelector?) throws -> String {
        let e = try ed
        if which == .off { e.keptOrbitals = []; return "" }
        let idx: Int
        if let w = which { idx = try orbitalIndex(w, in: e) }
        else if let a = e.activeOrbitalIndex { idx = a }
        else { throw CommandError("no orbital is shown: name one, e.g. 'orbital keep homo'") }
        let k = e.keepOrbital(idx)
        if e.activeOrbitalIndex == idx { e.activeOrbitalIndex = nil }
        e.showResults = true
        return e.keptOrbitalTitle(k)
    }

    func setLocalizedOrbitals(_ on: Bool, method: String?) throws {
        let e = try ed
        if let m = method { e.localizationMethod = m == "pm" ? .pipekMezey : .ibo }
        guard e.wavefunction != nil else { throw CommandError("localised orbitals need a wavefunction (.fchk, Molden or .wfn file)") }
        e.showLocalizedOrbitals = on
        if on { e.ensureLocalizedOrbitals(beta: false) } else { e.refreshOrbitalSurface() }
        e.showResults = true
    }

    func showVibration(_ mode: Int?) throws {
        let e = try ed
        guard let m = mode, m > 0 else { e.activeModeIndex = nil; return }
        guard let modes = e.result?.normalModes, modes.indices.contains(m - 1) else {
            throw CommandError("no vibrational mode \(m)\(e.result?.normalModes.isEmpty == false ? " (1–\(e.result!.normalModes.count))" : "")")
        }
        e.activeModeIndex = m - 1
        e.showResults = true
    }

    func exportImage(to url: URL, width: Int?, height: Int?) throws {
        try checkWrite(url)
        let e = try ed
        var o = ImageExportOptions()
        if let width { o.widthPoints = Double(width) }
        if let height { o.heightPoints = Double(height) }
        do { try e.viewport.renderer.exportImage(to: url, options: o) }
        catch { throw CommandError("image export failed: \(error.localizedDescription)") }
    }

    func exportImage(_ request: ImageExportRequest, to url: URL) throws {
        try checkWrite(url)
        let e = try ed
        let renderer = e.viewport.renderer
        if request.fit { renderer.fitToView(animated: false) }
        // Missing dimensions follow the on-screen view, so the export frames exactly what is visible.
        let viewSize = renderer.view.bounds.size
        let aspect = viewSize.width > 0 && viewSize.height > 0 ? Double(viewSize.width / viewSize.height) : 4.0 / 3.0
        let w: Int, h: Int
        switch (request.width, request.height) {
        case let (wv?, hv?): (w, h) = (wv, hv)
        case let (wv?, nil): (w, h) = (wv, max(1, Int((Double(wv) / aspect).rounded())))
        case let (nil, hv?): (w, h) = (max(1, Int((Double(hv) * aspect).rounded())), hv)
        case (nil, nil):
            w = max(1, Int((Double(max(viewSize.width, 400)) * request.scale).rounded()))
            h = max(1, Int((Double(w) / aspect).rounded()))
        }
        guard w <= 16384, h <= 16384 else { throw CommandError("image would be \(w)×\(h); the limit is 16384 px per side") }
        var o = ImageExportOptions.pixels(width: w, height: h, dpi: request.dpi)
        o.format = switch request.format { case .png: .png; case .jpeg: .jpeg; case .tiff: .tiff; case .heic: .heic }
        o.transparentBackground = request.transparent && o.format.supportsAlpha
        o.supersampling = request.supersample
        o.compressionQuality = request.quality
        if let l = request.look {
            o.look = switch l { case "whitepaper": .whitePaper; case "darkstage": .darkStage; case "illustration": .illustration; default: .studio }
        }
        if request.raytrace {
            e.rayTraceExport(to: url, options: o, samples: request.samples ?? 16)
            return
        }
        do { try renderer.exportImage(to: url, options: o) }
        catch { throw CommandError("image export failed: \(error.localizedDescription)") }
    }

    func exportAnimation(_ request: AnimationExportRequest, to url: URL) throws -> String {
        try checkWrite(url)
        do { return try ed.runAnimationExport(request, to: url) } catch let e as CommandError { throw e }
        catch { throw CommandError((error as? LocalizedError)?.errorDescription ?? "\(error)") }
    }

    func exportTable(_ table: CSVTableName, to url: URL) throws {
        try checkWrite(url)
        let t: ResultTables.Table = switch table {
        case .frequencies: .frequencies; case .orbitals: .orbitals; case .states: .states; case .energies: .energies; case .charges: .charges
        }
        do { try ed.writeTable(t, to: url) } catch let e as CommandError { throw e }
        catch { throw CommandError((error as? LocalizedError)?.errorDescription ?? "\(error)") }
    }

    func exportStructure(to url: URL, allFrames: Bool, selectedOnly: Bool) throws -> String {
        try checkWrite(url)
        do { return try ed.writeStructure(to: url, allFrames: allFrames, selectedOnly: selectedOnly) } catch let e as CommandError { throw e }
        catch { throw CommandError((error as? LocalizedError)?.errorDescription ?? "\(error)") }
    }

    func undo() -> Bool { guard let e = editor, e.canUndo else { return false }; e.undo(); return true }
    func redo() -> Bool { guard let e = editor, e.canRedo else { return false }; e.redo(); return true }
}
