import Foundation
import MolCore
import MolIO
import MolCompute

// MARK: - Output

/// The single, serialized writer for stdout. One JSON object per line; nothing else may print to stdout.
final class OutputWriter: @unchecked Sendable {
    static let shared = OutputWriter()
    private let lock = NSLock()
    /// Replaced by `--selftest` to capture messages in process.
    private var sink: ((String) -> Void)?
    /// Set by the stdio server: called when stdout can't be written any more (the front end is gone).
    private var onBroken: (@Sendable () -> Void)?

    func setSink(_ s: ((String) -> Void)?) { lock.lock(); sink = s; lock.unlock() }
    func setBrokenHandler(_ f: @escaping @Sendable () -> Void) { lock.lock(); onBroken = f; lock.unlock() }

    /// An empty line, which readers skip: tells whether anyone still reads stdout.
    func probe() { writeOut(Data("\n".utf8)) }

    private func writeOut(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        do { try FileHandle.standardOutput.write(contentsOf: data) } catch {
            Log.error("stdout write failed: \(error)")
            onBroken?()
        }
    }

    func send(_ message: JSON) {
        let line = message.serialized()
        lock.lock()
        if let sink { defer { lock.unlock() }; sink(line); return }
        lock.unlock()
        writeOut(Data((line + "\n").utf8))
    }
}

/// stderr diagnostics (free-form; the front end only logs them).
enum Log {
    static let verbose = ProcessInfo.processInfo.environment["VIBEVIEW_ENGINE_VERBOSE"] != nil
    private static let lock = NSLock()
    static func write(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        try? FileHandle.standardError.write(contentsOf: Data(("[engine] " + s + "\n").utf8))
    }
    static func info(_ s: String) { if verbose { write(s) } }
    static func error(_ s: String) { write("error: " + s) }
}

// MARK: - Request tracking (for `cancel`)

final class RequestTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Int: Task<Void, Never>] = [:]

    /// Starts `body` in a detached task registered under `id`. Registration happens under the lock, so a
    /// fast task cannot deregister before it is registered.
    func start(_ id: Int, _ body: @escaping @Sendable () async -> Void) {
        lock.lock()
        let t = Task.detached { [weak self] in
            await body()
            self?.finish(id)
        }
        tasks[id] = t
        lock.unlock()
    }

    private func finish(_ id: Int) { lock.lock(); tasks[id] = nil; lock.unlock() }

    @discardableResult
    func cancel(_ id: Int) -> Bool {
        lock.lock(); let t = tasks[id]; lock.unlock()
        t?.cancel()
        return t != nil
    }

    var isBusy: Bool { lock.lock(); defer { lock.unlock() }; return !tasks.isEmpty }

    private func snapshot() -> [Task<Void, Never>] { lock.lock(); defer { lock.unlock() }; return Array(tasks.values) }

    func waitAll() async {
        while true {
            let ts = snapshot()
            if ts.isEmpty { return }
            for t in ts { await t.value }
        }
    }
}

// MARK: - Response gate

/// Opened right after a request's response has been written. Jobs started by the request (calc.run, xtb.run,
/// console `xtb opt`) wait for it, so `job.started`/`job.log`/`job.finished` never arrive before the response
/// that tells the front end the job id.
final class ResponseGate: @unchecked Sendable {
    @TaskLocal static var current: ResponseGate?
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        lock.lock(); isOpen = true; let w = waiters; waiters = []; lock.unlock()
        for c in w { c.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if isOpen { lock.unlock(); c.resume(); return }
            waiters.append(c)
            lock.unlock()
        }
    }
}

// MARK: - Engine

final class Engine: @unchecked Sendable {
    let store = DocumentStore()
    let docQueue = DocumentQueue()
    let jobs = JobRegistry()
    let tracker = RequestTracker()
    let programs = ProgramPaths()
    /// PubChem, RCSB PDB, ChEMBL, DrugBank (via PubChem) and NCI CACTUS lookups (Methods+Lookup.swift).
    let sources = StructureLookup()
    /// Overlay layers per document (Methods+Layers.swift).
    let layers = LayerStore()
    /// Computing clusters and their jobs (ClusterService.swift).
    let clusters = ClusterService()
    let out: OutputWriter

    init(out: OutputWriter = .shared) { self.out = out }

    func notify(_ event: String, _ params: JSON) {
        out.send(["event": .string(event), "params": params])
    }

    func log(_ level: String, _ text: String) {
        notify("engine.log", ["level": .string(level), "text": .string(text)])
    }

    /// Handles one input line: parse, then run the request in its own task.
    func handleLine(_ line: String) {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let msg: JSON
        do { msg = try JSON.parse(t) } catch {
            out.send(["id": .null, "error": RPCError.parse("invalid JSON: \(error)").json])
            return
        }
        guard let id = msg["id"]?.intValue else {
            out.send(["id": msg["id"] ?? .null, "error": RPCError.badRequest("request needs an integer 'id'").json])
            return
        }
        guard let method = msg["method"]?.stringValue else {
            out.send(["id": .number(Double(id)), "error": RPCError.badRequest("request needs a 'method'").json])
            return
        }
        let params = Params(msg["params"])
        if method == "cancel" {
            let target = params.optInt("id") ?? -1
            let found = tracker.cancel(target)
            if target >= 0, !found { Log.info("cancel: request \(target) not running") }
            out.send(["id": .number(Double(id)), "result": ["cancelled": .bool(found)]])
            return
        }
        Log.info("-> \(id) \(method)")
        // Per-document ordering: the ticket is drawn here, in arrival order (see DocumentQueue).
        let orderedDoc = DocumentQueue.orderedMethods.contains(method) ? try? params.docId() : nil
        let ordered = orderedDoc.map { (doc: $0, ticket: docQueue.ticket($0)) }
        tracker.start(id) { [self] in
            if let o = ordered { await docQueue.wait(o.doc, o.ticket) }
            defer { if let o = ordered { docQueue.done(o.doc) } }
            let response: JSON
            let gate = ResponseGate()
            do {
                // RequestProgress.requestId: long methods report `request.progress` under this id (RequestProgress.swift).
                try Task.checkCancellation()   // cancelled while it waited for its turn
                let r = try await RequestProgress.$requestId.withValue(id) {
                    try await ResponseGate.$current.withValue(gate) { try await dispatch(method, params) }
                }
                // Cancelled at the last moment, with the work done: what changed the engine's state is reported (the
                // front end would otherwise show something else than the engine holds); a new document is dropped.
                if Task.isCancelled, !Engine.reportsAfterCancel(method) {
                    if Engine.openingMethods.contains(method) { await discardDocuments(of: r) }
                    throw RPCError.cancelled
                }
                response = ["id": .number(Double(id)), "result": r]
            } catch {
                let e = Task.isCancelled && (error is CancellationError || !Engine.reportsAfterCancel(method)) ? RPCError.cancelled : RPCError.from(error)
                if e.code == "internal" { Log.error("\(method) failed: \(error)") }
                response = ["id": .number(Double(id)), "error": e.json]
            }
            out.send(response)
            gate.open()
        }
    }

    /// Methods whose result is sent even when the request was cancelled after its work was done.
    static func reportsAfterCancel(_ method: String) -> Bool {
        if DocumentQueue.orderedMethods.contains(method) { return true }
        if method.hasPrefix("layer.") || method.hasPrefix("fragments.") { return true }
        return ["calc.run", "xtb.run", "md.load", "md.close", "session.save", "files.convert", "collection.open", "collection.close",
                "drawing.export", "command.writeExport", "cube.save", "cube.combine", "cluster.submit", "cluster.cancel", "cluster.save", "cluster.delete"].contains(method)
    }

    static let openingMethods: Set<String> = ["doc.new", "doc.open", "doc.openText", "session.load", "collection.entry", "calc.parseGeometry"]

    /// Closes the documents a cancelled request had just opened: nobody would ever learn their ids.
    private func discardDocuments(of result: JSON) async {
        let docs = [result] + (result["docs"]?.arrayValue ?? [])
        for id in Set(docs.compactMap { ($0["docId"] ?? $0["summary"]?["docId"])?.stringValue }) {
            try? await store.remove(id)
            await releaseDocument(id)
        }
    }

    /// Method table. Every method lives in a `Methods+*.swift` extension.
    func dispatch(_ method: String, _ p: Params) async throws -> JSON {
        try p.checkPaths()
        switch method {
        case "engine.info": return engineInfo()
        case "engine.ping": return ["pong": true]
        // documents
        case "doc.new": return try await docNew(p)
        case "doc.open": return try await docOpen(p)
        case "doc.attachCheckpoint": return try await docAttachCheckpoint(p)
        case "doc.openText": return try await docOpenText(p)
        case "doc.close": return try await docClose(p)
        case "doc.list": return await docList()
        case "doc.save": return try await docSave(p)
        case "doc.export": return try await docExport(p)
        case "doc.exportAs": return try await docExportAs(p)          // Methods+Export.swift
        case "doc.exportFormats": return try await docExportFormats(p)
        case "doc.molecule": return try await docMolecule(p)
        case "doc.summary": return try await store.summary(try p.docId())
        case "doc.undo": return try await docUndo(p, redo: false)
        case "doc.redo": return try await docUndo(p, redo: true)
        case "doc.result": return try await docResult(p)
        case "doc.frames": return try await docFrames(p)
        case "doc.frameCoordinates": return try await docFrameCoordinates(p)
        case "doc.profile": return try await docProfile(p)                          // Methods+Profile.swift (scan / IRC)
        case "doc.profileCoordinates": return try await docProfileCoordinates(p)
        case "doc.profileMolecule": return try await docProfileMolecule(p)
        case "doc.setSelection": return try await docSetSelection(p)
        // editing / building
        case "edit.apply": return try await editApply(p)
        case "edit.copyFragment": return try await editCopyFragment(p)     // Methods+Clipboard.swift
        case "edit.pasteFragment": return try await editPasteFragment(p)
        case "edit.parseFragment": return try await editParseFragment(p)
        case "geometry.modifyPreview": return try await geometryModifyPreview(p)   // Methods+Modify.swift
        case "geometry.chain": return try await geometryChain(p)
        case "selection.grow": return try await selectionGrow(p)   // Methods+Manipulate.swift (tool cards)
        case "selection.fragments": return try await selectionFragments(p)
        case "selection.parse": return try await selectionParse(p)
        // overlay layers + alignment / RMSD (Methods+Layers.swift)
        case "layer.load": return try await layerLoad(p)
        case "layer.add": return try await layerAdd(p)
        case "layer.addFrames": return try await layerAddFrames(p)
        case "layer.list": return try await layerList(p)
        case "layer.remove": return try await layerRemove(p)
        case "layer.align": return try await layerAlign(p)
        case "layer.reset": return try await layerReset(p)
        case "layer.rmsd": return try await layerRMSD(p)
        // MD trajectories (Methods+MD.swift)
        case "md.probe": return try await mdProbe(p)
        case "md.load": return try await mdLoad(p)
        case "md.info": return try await mdInfo(p)
        case "md.frames": return try await mdFrames(p)
        case "md.series": return try await mdSeries(p)
        case "md.frameMolecule": return try await mdFrameMolecule(p)
        case "md.close": return try await mdClose(p)
        case "build.fragments": return buildFragments()
        case "build.groups": return buildGroups(p)            // Methods+Groups.swift
        case "fragments.list": return fragmentsList()                 // Methods+MyFragments.swift (My Fragments)
        case "fragments.save": return try await fragmentsSave(p)
        case "fragments.fromSmiles": return try fragmentsFromSmiles(p)
        case "fragments.rename": return try fragmentsRename(p)
        case "fragments.setAnchor": return try fragmentsSetAnchor(p)
        case "fragments.delete": return try fragmentsDelete(p)
        case "zmatrix.get": return try await zmatrixGet(p)              // Methods+ZMatrix.swift
        case "zmatrix.edit": return try await zmatrixEdit(p)
        case "zmatrix.parse": return try await zmatrixParse(p)
        case "zmatrix.apply": return try await zmatrixApply(p)
        case "zmatrix.addAtom": return try await zmatrixAddAtom(p)
        case "xyztext.get": return try await xyztextGet(p)              // Methods+XYZText.swift (Coordinates tab ▸ XYZ)
        case "xyztext.parse": return try await xyztextParse(p)
        case "xyztext.apply": return try await xyztextApply(p)
        // analysis
        case "analysis.measure": return try await analysisMeasure(p)
        case "analysis.identity": return try await analysisIdentity(p)   // Methods+Identity.swift
        case "analysis.symmetry": return try await analysisSymmetry(p)
        case "analysis.symmetryElements": return try await analysisSymmetryElements(p)   // Methods+Symmetry.swift
        case "analysis.orbitals": return try await analysisOrbitals(p)
        case "analysis.orbitalSurface": return try await analysisOrbitalSurface(p)
        case "analysis.localizedOrbitals": return try await analysisLocalizedOrbitals(p)   // Methods+Localization.swift
        case "analysis.orbitalMakeup": return try await analysisOrbitalMakeup(p)           // Methods+OrbitalMakeup.swift
        case "analysis.pathOrbitals": return try await analysisPathOrbitals(p)             // Methods+OrbitalPath.swift
        case "analysis.pathOrbitalSettings": return try await analysisPathOrbitalSettings(p)
        case "analysis.clearPathOrbitals": return try await analysisClearPathOrbitals(p)
        case "analysis.densitySurface": return try await analysisDensitySurface(p)
        case "analysis.excitedStates": return try await analysisExcitedStates(p)     // Methods+Density.swift
        case "analysis.excitedDensity": return try await analysisExcitedDensity(p)
        case "analysis.wavefunction": return try await analysisWavefunction(p)     // Methods+WfnAnalysis.swift
        case "analysis.nmr": return try await analysisNMR(p)                       // Methods+NMR.swift
        case "analysis.nmrReference": return try await analysisNMRReference(p)
        case "analysis.nmrCompare": return try await analysisNMRCompare(p)
        case "analysis.dipole": return try await analysisDipole(p)                 // Methods+Dipole.swift
        case "analysis.espExtrema": return try await analysisESPExtrema(p)         // Methods+ESPExtrema.swift
        case "analysis.dos": return try await analysisDOS(p)                       // Methods+DOS.swift
        case "cube.save": return try await cubeSave(p)                             // Methods+Cube.swift
        case "cube.combine": return try await cubeCombine(p)
        case "analysis.volumeSurface": return try await analysisVolumeSurface(p)
        case "analysis.modes": return try await analysisModes(p)
        case "analysis.spectrum": return try await analysisSpectrum(p)
        case "analysis.thermo": return try await analysisThermo(p)
        case "analysis.populations": return try await analysisPopulations(p)       // Methods+Ensemble.swift
        case "analysis.secondaryStructure": return try await analysisSecondaryStructure(p)
        case "protein.sequence": return try await proteinSequence(p)       // Methods+ProteinSequence.swift
        case "protein.ligandDiagram": return try await proteinLigandDiagram(p)   // Methods+ProteinLigand.swift
        case "protein.ramachandran": return try await proteinRamachandran(p)   // Methods+Ramachandran.swift
        case "protein.assemblies": return try await proteinAssemblies(p)   // Methods+ProteinAssembly.swift
        case "protein.setAssembly": return try await proteinSetAssembly(p)
        case "analysis.molecularSurface": return try await analysisMolecularSurface(p)   // Methods+Surface.swift
        // calculations
        case "calc.orcaVersion": return try await calcOrcaVersion(p)   // Methods+AutoOptimize.swift
        case "calc.setFolder": return try calcSetFolder(p)
        case "autoopt.uff": return try await autooptUFF(p)
        case "autoopt.surff": return try await autooptSURFF(p)
        case "autoopt.apply": return try await autooptApply(p)
        case "command.agentRefusal": return try commandAgentRefusal(p)
        case "calc.programs": return programs.json()
        case "calc.setProgramPath": return try calcSetProgramPath(p)
        case "calc.setDefaults": return try calcSetDefaults(p)         // CalcDefaults.swift
        case "calc.preview": return try await calcPreview(p)
        case "calc.checkInput": return try await calcCheckInput(p)
        case "calc.solvents": return try Engine.calcSolvents(p)
        case "calc.parseGeometry": return try await calcParseGeometry(p)   // Methods+Calc.swift
        case "calc.run": return try await calcRun(p)
        case "calc.cancel": return try await calcCancel(p)
        case "xtb.run": return try await xtbRun(p)
        case "jobs.list": return await jobs.list()
        case "calc.preflight": return try await calcPreflight(p)       // Methods+Jobs.swift
        case "job.files": return try await jobFiles(p)
        case "job.readFile": return try await jobReadFile(p)
        // clusters (Methods+Clusters.swift)
        case "cluster.list": return try await clusterList()
        case "cluster.hosts": return await clusterHosts()
        case "cluster.templates": return try clusterTemplates(p)
        case "cluster.save": return try await clusterSave(p)
        case "cluster.delete": return try await clusterDelete(p)
        case "cluster.test": return try await clusterTest(p)
        case "cluster.acceptHostKey": return try await clusterAcceptHostKey(p)
        case "cluster.forgetHostKey": return try await clusterForgetHostKey(p)
        case "cluster.browse": return try await clusterBrowse(p)
        case "cluster.prepare": return try await clusterPrepare(p)
        case "cluster.submit": return try await clusterSubmit(p)
        case "cluster.poll": return try await clusterPoll(p)
        case "cluster.cancel": return try await clusterCancel(p)
        case "cluster.fetch": return try await clusterFetch(p)
        case "cluster.forget": return try await clusterForget(p)
        // lookup
        case "lookup.suggest": return try await lookupSuggest(p)
        case "lookup.structure": return try await lookupStructure(p)
        case "lookup.download": return try await lookupDownload(p)
        case "lookup.sources": return lookupSources()
        case "lookup.identify": return try await lookupIdentify(p)   // Methods+Naming.swift
        case "drawing.depict": return try await drawingDepict(p)     // Methods+Drawing.swift (2D structure)
        case "drawing.export": return try await drawingExport(p)
        case "structure.build": return try await structureBuild(p)         // Methods+Build.swift
        case "structure.buildOptions": return StructureBuild.options
        case "structure.fromSMILES": return try await structureFromSMILES(p)   // Methods+SMILES.swift (offline SMILES → 3D)
        case "structure.fromSketch": return try await structureFromSketch(p)   // 2D sketch editor
        // collections + energy diagram (Methods+Collections.swift)
        case "collection.open": return try await collectionOpen(p)
        case "collection.rows": return try await collectionRows(p)
        case "collection.depict": return try await collectionDepict(p)
        case "collection.filter": return try await collectionFilter(p)
        case "collection.entry": return try await collectionEntry(p)
        case "collection.close": return try await collectionClose(p)
        case "energy.read": return try await energyRead(p)
        case "energy.diagram": return try await energyDiagramRender(p)
        case "crystal.supercell": return try await crystalSupercell(p)   // Methods+Crystal.swift
        case "crystal.wrap": return try await crystalWrap(p)
        case "crystal.setDisorder": return try await crystalSetDisorder(p)   // Methods+Disorder.swift
        case "doc.unitHint": return try await docUnitHint(p)
        case "doc.convertUnits": return try await docConvertUnits(p)
        case "render.rayTrace": return try await renderRayTrace(p)       // Methods+RayTrace.swift (ray-traced export)
        // console
        case "command.execute": return try await commandExecute(p)
        case "command.complete": return try await commandComplete(p)
        case "command.writeExport": return try await commandWriteExport(p)   // Methods+ConsoleExport.swift
        // sessions
        case "session.save": return try await sessionSave(p)
        case "session.load": return try await sessionLoad(p)
        case "files.list": return try await filesList(p)           // Methods+Files.swift (Files browser)
        case "files.convert": return try await filesConvert(p)     // Methods+Files.swift (Convert To, `convert`)
        default:
            throw RPCError.badRequest("unknown method '\(method)'")
        }
    }

    func engineInfo() -> JSON {
        let read: [JSON] = MoleculeFileFormat.allCases.map {
            ["id": .string($0.rawValue), "name": .string($0.displayName), "extensions": $0.fileExtensions.json]
        }
        let write: [JSON] = MolecularFileLoader.writableFormats.map {
            ["id": .string($0.rawValue), "name": .string($0.displayName), "extensions": $0.fileExtensions.json]
        }
        return [
            "version": .string(engineVersion), "protocol": .number(Double(protocolVersion)), "platform": .string(platformName),
            "formats": ["read": .array(read), "write": .array(write)],
            "programs": programs.json(),
            "pid": .number(Double(ProcessInfo.processInfo.processIdentifier)),
        ]
    }
}

// MARK: - stdio main loop

enum StdioServer {
    /// Reads stdin lines on a background thread and dispatches each request; returns at EOF once in-flight
    /// requests have answered (running jobs are cancelled).
    static func run(waitForJobs: Bool = false) async {
        let engine = Engine()
        CalcDefaults.install(engine.programs)
        // The front end died: exiting closes the job objects, which ends the programs it had started.
        OutputWriter.shared.setBrokenHandler { exit(1) }
        Log.info("vibeview-engine \(engineVersion) ready (protocol \(protocolVersion), \(platformName))")
        // Lines are handled on the reading thread, so `cancel` gets through even when long requests occupy every
        // thread of the concurrency pool.
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let reader = Thread {
                while let line = readLine(strippingNewline: true) { engine.handleLine(line) }
                c.resume()
            }
            reader.stackSize = 16 << 20
            reader.start()
        }
        Log.info("stdin closed; finishing in-flight requests")
        // Requests still running after 5 s: check now and then that someone is waiting for them.
        let watch = Thread {
            Thread.sleep(forTimeInterval: 5)
            while true { OutputWriter.shared.probe(); Thread.sleep(forTimeInterval: 2) }
        }
        watch.start()
        await engine.tracker.waitAll()
        if waitForJobs { await engine.jobs.waitAll() } else { await engine.jobs.cancelAll() }
    }
}
