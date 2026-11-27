import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolRender
import MolCommand

/// File ▸ Export: structures, images, animations (GIF/MP4/MOV via ffmpeg) and result tables (CSV).
/// Linux port of VibeViewApp/Interaction/ExportActions.swift (the dialogs are GTK; see ExportDialogs.swift).
extension EditorModel {
    enum ExportFailure: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    var exportBaseName: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? (molecule.title.isEmpty ? "Molecule" : molecule.title)
    }

    var exportFrames: [Molecule] {
        if let steps = result?.steps, steps.count > 1 { return steps }
        return [displayedMolecule]
    }

    func writeStructure(to url: URL, allFrames: Bool, selectedOnly: Bool) throws -> String {
        let ext = url.pathExtension
        guard let fmt = MoleculeFileFormat.format(forExtension: ext), MolecularFileLoader.writableFormats.contains(fmt) else {
            throw ExportFailure.message("can't write “.\(ext)” structure files (use .xyz, .pdb, .sdf, .mol, .cml, .gjf, .inp…)")
        }
        let frames = allFrames ? exportFrames : [displayedMolecule]
        let energies: [Double?]
        if allFrames && frames.count > 1 {
            energies = StructureExport.frameEnergies(result?.energies ?? [], frameCount: frames.count)
        } else if let r = result, !r.energies.isEmpty {
            let all = StructureExport.frameEnergies(r.energies, frameCount: max(r.steps.count, 1))
            let k = frameIndex ?? (all.count - 1)
            energies = [all.indices.contains(k) ? all[k] : nil]
        } else { energies = [] }
        var atoms: [Int]? = nil
        if selectedOnly {
            guard !selection.isEmpty else { throw ExportFailure.message("no atoms are selected") }
            atoms = selection.sorted()
        }
        let out = try StructureExport.text(frames: frames, format: fmt, energies: energies, atoms: atoms, title: exportBaseName)
        try out.text.write(to: url, atomically: true, encoding: .utf8)
        if allFrames && frames.count > 1 && !StructureExport.multiFrameFormats.contains(fmt) {
            return "\(fmt.displayName) holds one structure: wrote the last frame, \(out.atomCount) atoms"
        }
        return "\(out.frameCount) frame\(out.frameCount == 1 ? "" : "s"), \(out.atomCount) atoms"
    }

    func writeTable(_ table: ResultTables.Table, to url: URL) throws {
        guard let r = result else { throw ExportFailure.message("this document has no calculation results") }
        let text = try ResultTables.csv(table, result: r, molecule: molecule)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func look(_ name: String?) -> RenderLook? {
        switch name {
        case "whitepaper"?: .whitePaper
        case "darkstage"?: .darkStage
        case "illustration"?: .illustration
        case "studio"?: .studio
        default: nil
        }
    }

    /// Renders and encodes an animation. Returns "N frames, W×H".
    func runAnimationExport(_ req: AnimationExportRequest, to url: URL) throws -> String {
        let r = renderer
        let viewSize = r.viewSize
        let aspect = viewSize.width > 10 && viewSize.height > 10 ? Double(viewSize.width / viewSize.height) : 4.0 / 3.0
        let w: Int, h: Int
        switch (req.width, req.height) {
        case let (wv?, hv?): (w, h) = (wv, hv)
        case let (wv?, nil): (w, h) = (wv, max(16, Int((Double(wv) / aspect).rounded())))
        case let (nil, hv?): (w, h) = (max(16, Int((Double(hv) * aspect).rounded())), hv)
        case (nil, nil): (w, h) = (800, max(16, Int((800 / aspect).rounded())))
        }
        var o = ImageExportOptions.pixels(width: w, height: h, dpi: 72)
        o.supersampling = req.quality >= 0.7 ? 2 : 1
        o.transparentBackground = req.transparent
        o.look = Self.look(req.look)
        let fmt: AnimationFormat = switch req.format { case .gif: .gif; case .mp4: .mp4; case .mov: .mov }
        let quality = req.format == .gif ? nil : req.quality
        let wasPlaying = isPlayingFrames
        isPlayingFrames = false
        defer { isPlayingFrames = wasPlaying }
        var frames = 0
        do {
            switch req.source {
            case .vibration(let n):
                guard let modes = result?.normalModes, modes.indices.contains(n - 1) else {
                    throw ExportFailure.message("no vibrational mode \(n)" + ((result?.normalModes.isEmpty ?? true) ? "" : " (1–\(result!.normalModes.count))"))
                }
                guard modes[n - 1].displacements.count == r.molecule.atoms.count else {
                    throw ExportFailure.message("mode \(n) has \(modes[n - 1].displacements.count) atoms but the structure has \(r.molecule.atoms.count)")
                }
                let fpc = req.framesPerLoop
                frames = fpc * req.loops
                try AnimationExporter.exportVibration(renderer: r, mode: modes[n - 1], url: url, format: fmt, framesPerCycle: fpc,
                                                      cycles: req.loops, amplitude: req.amplitude, fps: req.fps, options: o,
                                                      loopCount: req.gifLoopCount, quality: quality)
            case .trajectory:
                guard let steps = result?.steps, steps.count > 1 else { throw ExportFailure.message("this document has no trajectory (one structure only)") }
                var ks = Array(stride(from: 0, to: steps.count, by: max(1, req.step)))
                if ks.last != steps.count - 1 { ks.append(steps.count - 1) }
                let fr = ks.map { steps[$0] }
                frames = fr.count * req.loops
                try AnimationExporter.exportTrajectory(renderer: r, frames: fr, url: url, format: fmt, fps: req.fps, passes: req.loops,
                                                       options: o, loopCount: req.gifLoopCount, quality: quality)
            case .spin:
                guard !r.molecule.atoms.isEmpty else { throw ExportFailure.message("nothing to rotate") }
                frames = req.framesPerLoop * req.loops
                try AnimationExporter.exportSpin(renderer: r, url: url, format: fmt, frameCount: frames, fps: req.fps, turns: req.loops,
                                                 axis: req.axis == .x ? .x : .y, options: o, loopCount: req.gifLoopCount, quality: quality)
            }
        } catch let e as ExportFailure { throw e }
        catch { throw ExportFailure.message("animation export failed: \((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
        let mw = fmt == .gif ? w : w & ~1, mh = fmt == .gif ? h : h & ~1
        statusMessage = "Exported \(url.lastPathComponent)"
        return "\(frames) frames, \(mw)×\(mh)"
    }

    /// Image export from the console / dialogs: missing dimensions follow the on-screen view.
    func exportImage(_ request: ImageExportRequest, to url: URL) throws {
        let r = renderer
        if request.fit { r.fitToView(animated: false) }
        let viewSize = r.viewSize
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
        o.look = Self.look(request.look)
        try r.exportImage(to: url, options: o)
    }

    /// Copy the view to the clipboard as a PNG.
    func copyImage(widget: Ptr) {
        var o = ImageExportOptions()
        let size = renderer.viewSize
        o.widthPoints = Double(max(size.width, 64)); o.heightPoints = Double(max(size.height, 64)); o.dpi = 144
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-clipboard.png")
        do {
            try renderer.exportImage(to: tmp, options: o)
            Clipboard.setPNG(widget, file: tmp)
            statusMessage = "Image copied"
        } catch {
            statusMessage = "Copy failed: \((error as? LocalizedError)?.errorDescription ?? "\(error)")"
        }
    }
}

// MARK: - Sessions

/// A saved working session (`.vibeview`, JSON), compatible with the macOS app.
struct VibeViewSession: Codable {
    var format = "vibeview-session"
    var version = 1
    var appVersion: String = AppInfo.version
    var saved = Date()
    var molecule: Molecule
    var sourceFile: String?
    var renderOptions: RenderOptions
    var camera: CameraState?
    var monitors: [Monitor]
    var orbitalLook: OrbitalLook?
    var activeOrbitalIndex: Int?
    var activeModeIndex: Int?
    var orbitalIsovalue: Double?
    var frameIndex: Int?
}

@MainActor
enum SessionStore {
    static func encode(_ e: EditorModel) throws -> Data {
        let s = VibeViewSession(molecule: e.molecule, sourceFile: e.fileURL?.path, renderOptions: e.renderOptions,
                                camera: e.viewport.renderer.camera.state, monitors: e.monitors, orbitalLook: e.orbitalLook,
                                activeOrbitalIndex: e.activeOrbitalIndex, activeModeIndex: e.activeModeIndex,
                                orbitalIsovalue: e.orbitalIsovalue, frameIndex: e.frameIndex)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(s)
    }

    static func decode(_ d: Data) throws -> VibeViewSession {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(VibeViewSession.self, from: d)
    }

    static func save(_ e: EditorModel, window: Ptr?) {
        let name = (e.fileURL?.deletingPathExtension().lastPathComponent ?? (e.molecule.title.isEmpty ? "Session" : e.molecule.title)) + ".vibeview"
        Dialogs.save(window: window, title: "Save Session", folder: e.fileURL?.deletingLastPathComponent(), name: name) { url in
            guard var url else { return }
            if url.pathExtension.lowercased() != "vibeview" { url.appendPathExtension("vibeview") }
            do {
                try encode(e).write(to: url, options: .atomic)
                RecentFiles.add(url)
                e.statusMessage = "Session saved to \(url.lastPathComponent)"
            } catch { Dialogs.error(window: window, "The session could not be saved.", error) }
        }
    }

    static func openPanel(window: Ptr?) {
        Dialogs.open(window: window, title: "Open Session", patterns: ["*.vibeview", "*.json"], filterName: "VibeView sessions") { url in
            if let url { open(url, window: window) }
        }
    }

    /// Restore a session: open its source document (or the saved structure), then apply the state.
    static func open(_ url: URL, window: Ptr?) {
        do {
            let s = try decode(Data(contentsOf: url))
            RecentFiles.add(url)
            let win: MainWindow
            if let src = s.sourceFile, FileManager.default.fileExists(atPath: src) {
                guard let w = DocumentOpener.open(URL(fileURLWithPath: src)) else { return }
                win = w
            } else {
                win = MainWindow.new(molecule: s.molecule, title: url.deletingPathExtension().lastPathComponent)
            }
            MainLoop.after(0.3) { restore(s, into: win.editor) }
        } catch {
            Dialogs.alert(window: window, "“\(url.lastPathComponent)” is not a readable VibeView session.", detail: "\(error)")
        }
    }

    static func restore(_ s: VibeViewSession, into e: EditorModel) {
        if s.molecule != e.molecule, s.molecule.atoms.count > 0 { e.replaceMolecule(s.molecule, actionName: "Restore Session") }
        e.renderOptions = s.renderOptions
        e.monitors = s.monitors.filter { $0.atoms.allSatisfy { $0 < e.molecule.atoms.count } }
        if let l = s.orbitalLook { e.orbitalLook = l }
        if let v = s.orbitalIsovalue { e.orbitalIsovalue = v }
        if let f = s.frameIndex, e.result?.steps.indices.contains(f) == true { e.frameIndex = f }
        e.activeOrbitalIndex = s.activeOrbitalIndex
        e.activeModeIndex = s.activeModeIndex
        if let c = s.camera { e.viewport.renderer.camera.setState(c, animated: false) }
        e.statusMessage = "Session restored"
    }
}

/// Recently opened files (persisted in UserDefaults, newest first).
@MainActor enum RecentFiles {
    static let key = "vibeview.recentFiles"
    static var all: [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    static func add(_ url: URL) {
        var l = UserDefaults.standard.stringArray(forKey: key) ?? []
        l.removeAll { $0 == url.path }
        l.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(l.prefix(12)), forKey: key)
        onChange?()
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key); onChange?() }
    static var onChange: (() -> Void)?
}
