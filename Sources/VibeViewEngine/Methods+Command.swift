import Foundation
import MolCore
import MolIO
import MolBuild
import MolCompute
import MolCommand
import MolSIMD

/// `CommandContext` over a snapshot of one document. Molecule edits go into the copied undo model (and are
/// committed back after the line runs); display changes are collected into a `ViewChange` for the front end.
final class EngineCommandContext: CommandContext {
    var model: MoleculeDocumentModel
    var currentDirectory: URL
    let doc: EngineDocument
    let xtbAvailable: Bool
    var fromAgent = false   // an AI agent runs the line (command.execute agent)

    // collected view changes
    var style: String?
    var labels: String?
    var fit = false
    var viewAxis: String?
    var orbital: JSON = .null
    var orbitalActions: [JSON] = []   // every `orbital …` command of the line, in order (Methods+OrbitalCommand.swift)
    var shownOrbital: ShownOrbital?   // the orbital the front end shows (command.execute shownOrbital)
    var programAvailable: (QCProgram) -> Bool = { _ in false }
    var pathOrbitalsReady = false   // orbitals are already followed along the path (command.execute pathOrbitals)
    var vibration: JSON?
    var hydrogens: Bool?
    var hidden: [JSON] = []
    var colors: [JSON] = []
    var measurements: [[Int]] = []
    var rotations: [JSON] = []
    var exportRequest: JSON = .null
    var closeRequested = false
    var selectionChanged = false
    var symmetry: JSON?   // `symmetry show|hide` (Methods+Symmetry.swift)
    var chargeDisplay: JSON?   // `charges <scheme>|off` (Methods+Charges.swift)
    var stereoLabelsShown: Bool?   // `stereo labels on|off` (Methods+Identity.swift)
    var unitCellVisible: Bool?   // `cell show|hide` (Methods+Crystal.swift)
    var ellipsoidDisplay: JSON?   // `ellipsoids …` (Methods+Disorder.swift)
    var densityDisplay: JSON?   // `density …` / `excited …` (Methods+Density.swift)
    var surfaceDisplay: JSON?   // `surface …|off` (Methods+Surface.swift)
    var nmrDisplay: JSON?   // `nmr [element] [labels|off]` (Methods+NMR.swift)
    var wfnDisplay: JSON?   // `wfn [charges <scheme>]` (Methods+WfnAnalysis.swift)
    // `dipole`, `esp extrema`, `cube`, `clip` (Methods+Cube.swift)
    var dipoleDisplay: JSON?
    var espExtremaDisplay: JSON?
    var clipDisplay: JSON?
    var volumeDisplay: JSON?
    var volumesAdded: [(name: String, grid: VolumeGrid)] = []
    var shownField: JSON?   // the orbital, density or volume the front end shows (command.execute shownField)
    var assemblyShown: JSON?   // `assembly asu|<id>` (Methods+ProteinAssembly.swift)
    var identifyRequest = false   // `name` (Methods+WfnAnalysis.swift)
    // `autoopt` (Methods+AutoOptimize.swift): the front end's state comes in, the change goes back.
    var autoOptimizeOn = false
    var autoOptimizeForceField = "surff"
    var autoOptimizeChange: JSON?
    var activeChargeSchemeName: String?   // the scheme the front end shows (command.execute chargeScheme)
    // `smiles X new|layer`, `draw` (Methods+SMILES.swift)
    var smilesBuilds: [(molecule: Molecule, target: SMILESBuildTarget, name: String)] = []
    var drawing: JSON?
    var layersAdded: [JSON] = []
    // follow-up work for the engine
    var openURLs: [URL] = []
    var xtbOptions: [String]?

    init(doc: EngineDocument, xtbAvailable: Bool) {
        self.doc = doc
        model = doc.model
        currentDirectory = doc.cwd
        self.xtbAvailable = xtbAvailable
    }

    var molecule: Molecule { model.molecule }
    var selection: Set<Int> {
        get { model.selection.atoms }
        set { model.selection = AtomSelection(newValue.filter { $0 >= 0 && $0 < model.molecule.atoms.count }); selectionChanged = true }
    }

    func open(urls: [URL]) throws {
        for u in urls where !FileManager.default.fileExists(atPath: u.path) { throw CommandError("no such file: \(u.path)") }
        openURLs += urls
    }

    func checkWrite(_ url: URL) throws {
        if fromAgent, let why = AgentFilePolicy.refusal(url, ownFolders: UserFolders.own) { throw CommandError(why) }
    }

    func save(to url: URL, format: MoleculeFileFormat?) throws {
        try checkWrite(url)
        let fmt: MoleculeFileFormat
        do { fmt = try Engine.writableFormat(format?.rawValue, path: url.path) } catch let e as RPCError { throw CommandError(e.message) }
        do { try doc.text(as: fmt, molecule: model.molecule).write(to: url, atomically: true, encoding: .utf8) } catch {
            throw CommandError("could not save \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    func close() { closeRequested = true }

    func setMolecule(_ m: Molecule, actionName: String) { model.perform(actionName) { $0 = m } }
    func setHydrogensVisible(_ visible: Bool) { hydrogens = visible }
    func setHidden(_ atoms: Set<Int>, hidden h: Bool) { hidden.append(obj(["atoms": atoms.sorted(), "hidden": h])) }
    func setStyle(_ s: DisplayStyleName) { style = s.rawValue }
    func setColor(_ c: CommandColor, atoms: Set<Int>) {
        colors.append(obj(["atoms": atoms.sorted(), "rgba": [c.r, c.g, c.b, c.a]]))
    }
    func setLabels(_ kind: LabelKind?) { labels = kind?.rawValue ?? "none" }
    func addMeasurement(atoms: [Int]) { measurements.append(atoms) }
    func rotate(axis: Axis, degrees: Double) { rotations.append(obj(["axis": axis.rawValue, "degrees": degrees])) }
    func fitView() { fit = true }
    func viewAlong(_ axis: Axis) { viewAxis = axis.rawValue }

    func addHydrogens() throws {
        model.perform("Add Hydrogens") { Editing.addHydrogens(&$0, atoms: nil) }
    }

    func cleanGeometry() throws {
        let m = model.molecule
        guard m.atoms.count > 1 else { throw CommandError("nothing to clean") }
        let r = Cleanup.minimize(m, frozen: [], maxSteps: 500, keepMetals: true).molecule
        model.perform("Clean Up") { $0 = r }
    }

    func runXTBOptimization(options: [String]) throws {
        guard !model.molecule.atoms.isEmpty else { throw CommandError("nothing to optimize") }
        guard xtbAvailable else { throw CommandError("xtb is not installed (conda install -c conda-forge xtb), or set its path in Settings") }
        xtbOptions = options
    }

    // showOrbital, keepOrbital, setOrbitalLook, … are in Methods+OrbitalCommand.swift.

    func showVibration(_ mode: Int?) throws {
        guard let m = mode, m > 0 else { vibration = obj(["mode": JSON.null]); return }
        let modes = doc.result?.normalModes ?? []
        guard modes.indices.contains(m - 1) else {
            throw CommandError("no vibrational mode \(m)\(modes.isEmpty ? "" : " (1–\(modes.count))")")
        }
        vibration = obj(["mode": m - 1, "frequency": modes[m - 1].frequency])
    }

    func exportImage(to url: URL, width: Int?, height: Int?) throws {
        exportRequest = obj(["path": url.path, "width": width, "height": height])
    }

    func undo() -> Bool { guard model.canUndo else { return false }; model.undo(); return true }
    func redo() -> Bool { guard model.canRedo else { return false }; model.redo(); return true }

    var viewChange: JSON {
        var o: [String: JSON] = [
            "style": style.json, "labels": labels.json, "fit": .bool(fit), "view": viewAxis.json,
            "orbital": orbital, "background": .null, "exportImage": exportRequest, "close": .bool(closeRequested),
        ]
        if !orbitalActions.isEmpty { o["orbitalActions"] = .array(orbitalActions) }
        if let v = vibration { o["vibration"] = v }
        if let h = hydrogens { o["hydrogens"] = .bool(h) }
        if !hidden.isEmpty { o["hidden"] = .array(hidden) }
        if !colors.isEmpty { o["colors"] = .array(colors) }
        if !measurements.isEmpty { o["measurements"] = measurements.json }
        if !rotations.isEmpty { o["rotate"] = .array(rotations) }
        if selectionChanged { o["selection"] = model.selection.sorted.json }
        if let sym = symmetry { o["symmetry"] = sym }
        if let c = chargeDisplay { o["charges"] = c }
        if let s = stereoLabelsShown { o["stereoLabels"] = .bool(s) }
        if let u = unitCellVisible { o["unitCell"] = .bool(u) }
        if let x = ellipsoidDisplay { o["ellipsoids"] = x }
        if let dd = densityDisplay { o["density"] = dd }
        if let s = surfaceDisplay { o["surface"] = s }
        if let n = nmrDisplay { o["nmr"] = n }
        if let w = wfnDisplay { o["wfn"] = w }
        if let x = dipoleDisplay { o["dipole"] = x }
        if let x = espExtremaDisplay { o["espExtrema"] = x }
        if let x = clipDisplay { o["clip"] = x }
        if let x = volumeDisplay { o["volume"] = x }
        if let a = assemblyShown { o["assembly"] = a }
        if identifyRequest { o["identify"] = .bool(true) }
        if let a = autoOptimizeChange { o["autoOptimise"] = a }
        if let dr = drawing { o["drawing"] = dr }
        if !layersAdded.isEmpty { o["layers"] = obj(["added": JSON.array(layersAdded)]) }
        return .object(o)
    }

    var hasViewChange: Bool {
        style != nil || labels != nil || fit || viewAxis != nil || !orbital.isNull || !orbitalActions.isEmpty || vibration != nil || hydrogens != nil
            || !hidden.isEmpty || !colors.isEmpty || !measurements.isEmpty || !rotations.isEmpty || !exportRequest.isNull
            || closeRequested || selectionChanged || symmetry != nil || drawing != nil || !layersAdded.isEmpty || chargeDisplay != nil
            || unitCellVisible != nil || ellipsoidDisplay != nil || surfaceDisplay != nil || densityDisplay != nil || nmrDisplay != nil || wfnDisplay != nil || identifyRequest
            || autoOptimizeChange != nil || assemblyShown != nil || stereoLabelsShown != nil
            || dipoleDisplay != nil || espExtremaDisplay != nil || clipDisplay != nil || volumeDisplay != nil
    }
}

extension Engine {
    /// `xtb opt` console options: gfn0|gfn1|gfn2|gfnff, crude…extreme, alpb=<solvent>|gbsa=<solvent>, chrg=N, uhf=N, cycles=N.
    static func xtbSettings(fromConsole options: [String], molecule: Molecule) throws -> XTBSettings {
        var s = XTBSettings(task: .optimize)
        for o in options.map({ $0.lowercased() }) {
            let parts = o.split(separator: "=", maxSplits: 1).map(String.init)
            if let m = XTBMethod(rawValue: o) { s.method = m; continue }
            if let l = XTBOptLevel(rawValue: o) { s.optLevel = l; continue }
            if o == "sp" || o == "singlepoint" { s.task = .singlePoint; continue }
            if o == "hess" || o == "hessian" { s.task = .hessian; continue }
            guard parts.count == 2 else { throw CommandError("unknown xtb option '\(o)'") }
            func number() throws -> Int {
                guard let v = boundedInt(parts[1], limit: 1_000_000) else { throw CommandError("xtb option '\(o)': '\(parts[1])' is not a whole number in range") }
                return v
            }
            switch parts[0] {
            case "alpb": s.solvationModel = .alpb; s.solvent = parts[1]
            case "gbsa": s.solvationModel = .gbsa; s.solvent = parts[1]
            case "chrg", "charge": s.charge = try number()
            case "uhf": s.uhf = try number()
            case "cycles": s.maxCycles = try number()
            case "threads": s.threads = try number()
            default: throw CommandError("unknown xtb option '\(o)'")
            }
        }
        return s
    }

    func commandExecute(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let line = try p.string("line")
        // Checked here too, by the parser that runs the line: windows/main/agent-server.js only sees its text.
        let agent = p.optString("agent")
        if let agent, agent != "full", let refusal = AgentCommandPolicy.viewAndBuildRefusal(line, registry: .standard) {
            throw RPCError(code: "not_allowed", message: refusal)
        }
        let snap = try await store.get(id)
        let ctx = EngineCommandContext(doc: snap, xtbAvailable: programs.locate(.xtb) != nil)
        ctx.fromAgent = agent != nil
        ctx.activeChargeSchemeName = p.optString("chargeScheme")
        ctx.shownOrbital = EngineCommandContext.ShownOrbital(p["shownOrbital"])
        ctx.shownField = p["shownField"]
        ctx.pathOrbitalsReady = p.bool("pathOrbitals", default: false)
        let installed = programs
        ctx.programAvailable = { installed.locate($0) != nil }
        ctx.autoOptimizeOn = p.bool("autoOptimise", default: false)
        ctx.autoOptimizeForceField = p.optString("autoOptimiseForceField") ?? "surff"
        // The console runs on a large-stack worker (clean, addh, select on big molecules), so the request stays
        // cancellable; a cancelled line commits nothing.
        let results = try await Offload.run(AsyncCapture(Unchecked((ctx, line)))) { input, _ -> [CommandResult]? in
            let (ctx, line) = input.value.value
            return CommandExecutor(context: ctx).execute(line)
        }
        // Commit molecule/selection/cwd changes back (the console ran on a snapshot).
        let changed = ctx.model.changeCount != snap.model.changeCount
        let moleculeChanged = ctx.model.molecule != snap.molecule
        let cwd = ctx.currentDirectory
        let newModel = ctx.model, newVolumes = AsyncCapture(ctx.volumesAdded)
        let d = try await store.mutate(id) { doc -> EngineDocument in
            if changed { doc.model = newModel }
            doc.cwd = cwd
            doc.volumes += newVolumes.value
            return doc
        }
        var extra: [JSON] = []
        // Follow-up actions: open files as new documents, start xtb.
        var opened: [JSON] = []
        for u in ctx.openURLs {
            do { opened.append(try await openDocument(url: u, companions: true).summary()) } catch {
                extra.append(obj(["command": "open", "success": false,
                                  "messages": [obj(["level": "error", "text": "\(u.lastPathComponent): \(RPCError.from(error).message)"])]]))
            }
        }
        let built = await smilesCommandFollowUps(ctx, docId: id)   // Methods+SMILES.swift
        opened += built.opened; extra += built.errors
        var jobIds: [String] = []
        if let opts = ctx.xtbOptions {
            do {
                let s = try Engine.xtbSettings(fromConsole: opts, molecule: d.molecule)
                let (jid, dir) = try await startXTB(docId: id, settings: s, directory: nil)
                jobIds.append(jid)
                extra.append(obj(["command": "xtb", "success": true,
                                  "messages": [obj(["level": "info", "text": "xtb job \(jid) started in \(dir.path)"])]]))
            } catch {
                let msg = (error as? CommandError)?.message ?? RPCError.from(error).message
                extra.append(obj(["command": "xtb", "success": false, "messages": [obj(["level": "error", "text": msg])]]))
            }
        }
        let rs: [JSON] = results.map { r in
            var o: [String: JSON] = [
                "command": .string(r.command), "success": .bool(r.success),
                "messages": .array(r.messages.map { obj(["level": $0.level.rawValue, "text": $0.text]) }),
            ]
            switch r.value {
            case .number(let v, let unit)?: o["value"] = obj(["number": v, "unit": unit])
            case .text(let t)?: o["value"] = obj(["text": t])
            case .atoms(let a)?: o["value"] = obj(["atoms": a.sorted()])
            case nil: break
            }
            return .object(o)
        }
        return obj([
            "results": JSON.array(rs + extra),
            "molecule": moleculeChanged ? JSONShapes.molecule(d.molecule) : JSON.null,
            "view": ctx.hasViewChange ? ctx.viewChange : JSON.null,
            "summary": d.summary(), "cwd": cwd.path,
            "opened": JSON.array(opened), "jobs": jobIds,
        ])
    }

    func commandComplete(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let line = try p.string("line")
        let utf16 = Array(line.utf16)
        let cursorU16 = max(0, min(p.optInt("cursor") ?? utf16.count, utf16.count))
        // Cursor arrives as a UTF-16 offset (JavaScript string index); convert to a Character offset.
        let prefix = String(decoding: utf16.prefix(cursorU16), as: UTF16.self)
        let cursorChars = prefix.count
        let completions = CommandCompleter.candidates(for: line, cursor: cursorChars, cwd: d.cwd, molecule: d.molecule)
        let from = prefix.prefix(CommandCompleter.wordStart(in: prefix)).utf16.count
        return obj(["completions": completions, "replaceFrom": from, "cwd": d.cwd.path])
    }
}
