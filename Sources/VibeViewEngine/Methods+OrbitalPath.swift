import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolCompute
import MolSIMD

// Orbitals followed along a reaction path (macOS PathOrbitalsBridge.swift, MolAnalysis/PathOrbitals.swift): a single
// point per frame of an IRC, scan or optimisation gives a wavefunction, its intrinsic bond orbitals are matched from
// frame to frame, and a track is drawn at whichever frame is shown.
//
//   analysis.pathOrbitals {docId, program?: xtb|orca|gaussian, method?, basis?, maxPoints?, nprocs?}
//       -> {program, steps: [frame index computed], frameCount, defaultFrame (the one shown before any is picked),
//           fromProfile, reacting: [track],
//           tracks: [{title, startLabel, endLabel, change, orbitals: [0-based localised orbital per computed frame]}]}
//       Long, cancellable (`cancel`), with request.progress. xtb runs GFN2 in a temporary folder. ORCA and Gaussian run
//       as one job of kind "path" in the job list (job.started carries its title; calc.cancel stops it too), each point
//       in its own subfolder. A point that fails stops the rest.
//   analysis.pathOrbitalSettings {docId} -> {frameCount, fromProfile, method, basis, maxPoints, nprocs}
//       the dialog's starting values (the file's own level of theory when it states a usable one)
//   analysis.orbitalSurface {docId, track, pathFrame (index into `steps`), …} draws a track at one frame.
//   analysis.clearPathOrbitals {docId}

/// The followed orbitals of open documents, one result each.
actor PathOrbitalStore {
    static let shared = PathOrbitalStore()
    struct Entry: Sendable {
        var steps: [Int]
        var result: PathOrbitals.Result
        /// One surface service per computed frame; together they stay within a fixed grid budget.
        var services: [OrbitalSurfaceService]
    }
    private var entries: [String: Entry] = [:]
    private var running = Set<String>()

    func get(_ docId: String) -> Entry? { entries[docId] }
    func put(_ docId: String, steps: [Int], result: PathOrbitals.Result) {
        let budget = max(8 << 20, (384 << 20) / max(1, result.frames.count))
        entries[docId] = Entry(steps: steps, result: result,
                               services: result.frames.map { OrbitalSurfaceService(wavefunction: $0.wavefunction, cacheLimit: 8, byteBudget: budget) })
    }
    func remove(_ docId: String) { entries[docId] = nil }
    /// Drops the results of closed documents.
    func prune(open: Set<String>) { entries = entries.filter { open.contains($0.key) } }
    /// False when this document's path is already being computed.
    func begin(_ docId: String) -> Bool { running.insert(docId).inserted }
    func end(_ docId: String) { running.remove(docId) }
}

enum PathOrbitalRun {
    /// At most this many frames are computed with xtb; longer paths are sampled evenly.
    static let frameLimit = 60
    static let reactingChange = 0.25, reactingLimit = 6

    /// Frames to compute: all, or an even sample of `limit` including both ends.
    static func sample(count n: Int, limit: Int) -> [Int] {
        guard n > limit, limit >= 2 else { return Array(0..<n) }
        return (0..<limit).map { Int((Double($0) * Double(n - 1) / Double(limit - 1)).rounded()) }
    }

    /// Method and basis to start from: the file's own level of theory; semi-empirical methods and force fields give no
    /// usable starting point here, so those keep the DFT default.
    static func defaultLevel(_ info: CalculationInfo?) -> (method: String, basis: String) {
        let fallback = ("B3LYP", "def2-SVP")
        guard let m = info?.method?.replacingOccurrences(of: "²", with: "2"), !m.isEmpty,
              !["xtb", "gfn", "surff", "uff", "mmff", "force field"].contains(where: { m.lowercased().contains($0) }) else { return fallback }
        return (m, info?.basisSet ?? (m.lowercased().hasSuffix("-3c") ? "" : fallback.1))
    }

    /// The wavefunction of a finished point. Everything holding inline SIMD values stays inside this synchronous call.
    static func wavefunction(_ plan: CalcJobPlan, directory: URL) throws -> Wavefunction? {
        try CalcJobResults.collect(plan, directory: directory).wavefunction
    }
}

extension Engine {
    func analysisPathOrbitalSettings(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let level = PathOrbitalRun.defaultLevel(d.result?.extras?.info)
        return obj(["frameCount": d.pathGeometries.count, "fromProfile": d.pathIsProfile, "method": level.method, "basis": level.basis,
                    "maxPoints": 15, "nprocs": max(1, ProcessInfo.processInfo.activeProcessorCount / 2)])
    }

    func analysisClearPathOrbitals(_ p: Params) async throws -> JSON {
        await PathOrbitalStore.shared.remove(try p.docId())
        return [:]
    }

    func analysisPathOrbitals(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        guard let program = QCProgram(rawValue: p.optString("program") ?? "xtb"), program != .qchem else {
            throw RPCError.badRequest("program must be xtb, orca or gaussian")
        }
        let d = try await store.get(docId)
        let source = d.pathGeometries
        guard source.count > 1 else { throw RPCError.badRequest("this document has a single geometry") }
        guard let exe = programs.locate(program) else { throw RPCError.notInstalled("\(program.title) not installed") }
        let charge = d.molecule.charge, multiplicity = d.molecule.multiplicity
        let geometries = source.map { g -> Molecule in var m = g; m.charge = charge; m.multiplicity = multiplicity; return m }
        let limit = program == .xtb ? PathOrbitalRun.frameLimit : max(2, p.optInt("maxPoints") ?? 15)
        let steps = PathOrbitalRun.sample(count: geometries.count, limit: limit)
        let threads = max(1, p.optInt("nprocs") ?? ProcessInfo.processInfo.activeProcessorCount / 2)
        var spec: CalcSpec? = nil
        if program != .xtb {
            let level = PathOrbitalRun.defaultLevel(d.result?.extras?.info)
            var s = CalcSpec(program: program, task: .energy, method: p.optString("method") ?? level.method,
                             basis: p.optString("basis") ?? level.basis, molecule: geometries[0])
            s.nprocs = threads
            if program == .gaussian {
                s.checkpointName = "job"
                // The coefficients must refer to the frame's own coordinates, not Gaussian's standard orientation.
                s.extraKeywords = ["nosymm"]
            }
            let errors = s.validationErrors()
            guard errors.isEmpty else { throw RPCError.badRequest(errors.joined(separator: "; ")) }
            _ = Engine.adaptGaussian(&s, profile: program == .gaussian ? programs.gaussianProfile() : nil)
            spec = s
        }
        guard await PathOrbitalStore.shared.begin(docId) else { throw RPCError.badRequest("the orbitals are already being followed along this path") }
        do {
            let json = try await followPath(docId: docId, title: d.displayTitle, program: program, executable: exe, spec: spec,
                                            source: source, geometries: geometries, steps: steps, threads: threads,
                                            defaultFrame: d.pathIsProfile ? d.result?.extras?.profile?.peakIndex : nil, fromProfile: d.pathIsProfile)
            await PathOrbitalStore.shared.end(docId)
            return json
        } catch {
            await PathOrbitalStore.shared.end(docId)
            throw error is CancellationError ? RPCError.cancelled : error
        }
    }

    private func followPath(docId: String, title: String, program: QCProgram, executable exe: URL, spec: CalcSpec?, source: [Molecule],
                            geometries: [Molecule], steps: [Int], threads: Int, defaultFrame: Int?, fromProfile: Bool) async throws -> JSON {
        let isJob = program != .xtb
        let root = isJob ? Engine.defaultJobDirectory(name: CalcFolders.safeName(title) + "-pathorb", program: program.rawValue)
            : FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-path-\(UUID().uuidString)", isDirectory: true)
        defer { if !isJob { try? FileManager.default.removeItem(at: root) } }
        let jobId = isJob ? await jobs.newId() : nil
        return try await withProgress { prog in
            prog.begin(steps.count + 1)   // the last unit is the localisation and matching
            let work = Task.detached { [self] () throws -> [Wavefunction] in
                var out: [Wavefunction] = []
                for (k, s) in steps.enumerated() {
                    try Task.checkCancellation()
                    let dir = root.appendingPathComponent(String(format: "point-%02d", k + 1), isDirectory: true)
                    let wf: Wavefunction
                    if let spec, let jobId {
                        self.pathLog(jobId, "Point \(k + 1) of \(steps.count) (frame \(s + 1))")
                        var one = spec
                        one.molecule = geometries[s]
                        wf = try await self.pathPoint(one, frame: s, executable: exe, directory: dir, jobId: jobId)
                    } else {
                        wf = try await self.xtbPathPoint(geometries[s], frame: s, executable: exe, directory: dir, threads: threads)
                    }
                    out.append(wf)
                    prog.step()
                }
                return out
            }
            if let jobId {
                let cmd = "\(program.title) single points along the path (\(steps.count))"
                await jobs.add(jobId, .init(kind: "path", docId: docId, directory: root.path, task: nil, status: "running",
                                            commandLine: cmd, program: program.rawValue))
                // calc.cancel on the job: stops the running point and, once all points are done, the matching.
                await jobs.setTask(jobId, Task {
                    await withTaskCancellationHandler { _ = try? await work.value } onCancel: { work.cancel(); prog.cancel() }
                })
                notify("job.started", obj(["jobId": jobId, "title": "Orbitals along the path (\(program.title)) · \(title)",
                                           "directory": root.path, "commandLine": cmd, "docId": docId]))
            }
            func finishJob(_ error: Error?) async {
                guard let jobId else { return }
                let cancelled = error is CancellationError || (error as? RPCError)?.code == RPCError.cancelled.code
                await jobs.setStatus(jobId, error == nil ? "finished" : cancelled ? "cancelled" : "failed")
                notify("job.finished", obj(["jobId": jobId, "exitCode": error == nil ? 0 : -1, "ok": error == nil, "cancelled": cancelled,
                                            "error": error.map { cancelled ? "cancelled" : RPCError.from($0).message }, "directory": root.path]))
            }
            do {
                let wfs = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                let tracked = try await Engine.trackOrbitals(wfs, steps: steps, progress: prog)
                prog.step()
                // The document may have been closed, edited or given another path meanwhile.
                guard let now = try? await store.get(docId), now.pathGeometries == source else {
                    throw RPCError.notFound("the path changed while its orbitals were computed")
                }
                await PathOrbitalStore.shared.put(docId, steps: steps, result: tracked)
                await PathOrbitalStore.shared.prune(open: Set(await store.all().map(\.id)))
                await finishJob(nil)
                return Engine.pathJSON(tracked, steps: steps, program: program, frameCount: geometries.count, defaultFrame: defaultFrame, fromProfile: fromProfile)
            } catch {
                await finishJob(error)
                throw error
            }
        }
    }

    private func pathLog(_ jobId: String, _ line: String) {
        notify("job.log", obj(["jobId": jobId, "stream": "stdout", "file": JSON.null, "line": "VibeView: " + line]))
    }

    /// GFN2-xTB single point with `--molden`.
    private func xtbPathPoint(_ m: Molecule, frame: Int, executable: URL, directory: URL, threads: Int) async throws -> Wavefunction {
        let settings = XTBSettings(method: .gfn2, task: .singlePoint, charge: m.charge, uhf: max(0, m.multiplicity - 1),
                                   threads: threads, extraArguments: ["--molden"])
        do { _ = try await XTBRunner(executable: executable).run(m, settings: settings, runDirectory: directory) } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw RPCError.internalError("xtb failed at frame \(frame + 1): \(RPCError.from(error).message)")
        }
        try Task.checkCancellation()
        guard let wf = try? MoldenFile.read(url: directory.appendingPathComponent("molden.input")).wavefunction else {
            throw RPCError.internalError("xtb wrote no orbitals for frame \(frame + 1)")
        }
        return wf
    }

    /// One ORCA or Gaussian single point with its orbitals converted (orca_2mkl / formchk).
    private func pathPoint(_ spec: CalcSpec, frame: Int, executable exe: URL, directory: URL, jobId: String) async throws -> Wavefunction {
        let plan = try CalcJobPlanner.plan(spec, baseName: "job")
        do { try plan.write(to: directory) } catch {
            throw RPCError.io("could not write job files to \(directory.path): \(error.localizedDescription)")
        }
        var env = ProcessInfo.processInfo.environment
        for (k, v) in plan.environment { ProgramLocator.setEnvironmentValue(v, forKey: k, in: &env) }
        if spec.program == .gaussian {
            if (env["GAUSS_EXEDIR"] ?? "").isEmpty { env["GAUSS_EXEDIR"] = ProgramPaths.nativePath(exe.deletingLastPathComponent()) }
            if (env["GAUSS_SCRDIR"] ?? "").isEmpty { env["GAUSS_SCRDIR"] = ProgramPaths.nativePath(directory) }
        }
        let handle = ProgramRunner.stream(executable: exe, arguments: plan.arguments, workingDirectory: directory, environment: env,
                                          stdin: nil, timeout: nil, throwOnFailure: false,
                                          tailFiles: plan.captureStdout ? [] : CalcJobResults.outputFileCandidates(plan),
                                          stdoutFile: plan.captureStdout ? plan.outputFileName : nil)
        await withTaskCancellationHandler {
            for await ev in handle.events {
                if case .started = ev { continue }   // the job keeps its own folder and command line
                await self.forward(jobId, ev)
            }
        } onCancel: { handle.cancel() }
        var exitCode = -1
        do { exitCode = Int(try await handle.value.exitCode) } catch {
            try Task.checkCancellation()
            throw RPCError.internalError("\(spec.program.title) could not run at point \(frame + 1): \(RPCError.from(error).message)")
        }
        try Task.checkCancellation()
        guard exitCode == 0 else {
            throw RPCError.internalError("\(spec.program.title) did not finish normally at point \(frame + 1) (exit code \(exitCode)); see its log")
        }
        var conversion: String? = nil
        if spec.program == .orca {
            (_, conversion) = await moldenAfterOrcaJob(jobId: jobId, baseName: plan.baseName, directory: directory, orca: exe)
            await jobs.setStatus(jobId, "running")
        } else {
            (_, conversion) = await formchkAfterGaussianJob(jobId: jobId, chk: directory.appendingPathComponent("job.chk"))
        }
        try Task.checkCancellation()
        let wf: Wavefunction?
        do { wf = try PathOrbitalRun.wavefunction(plan, directory: directory) } catch {
            throw RPCError.internalError("point \(frame + 1): could not read the results: \(RPCError.from(error).message)")
        }
        guard let wf else {
            throw RPCError.internalError("no orbitals at point \(frame + 1): "
                + (conversion ?? (spec.program == .orca ? "orca_2mkl was not found or failed" : "formchk was not found or failed")))
        }
        return wf
    }

    static func trackOrbitals(_ wfs: [Wavefunction], steps: [Int], progress prog: GridProgress) async throws -> PathOrbitals.Result {
        let r = try await Offload.run(AsyncCapture((wfs, steps, prog))) { input, cancelled -> Result<PathOrbitals.Result, RPCError>? in
            let (wfs, steps, prog) = input.value
            let stop: @Sendable () -> Bool = { cancelled() || prog.isCancelled }
            var frames: [OrbitalLocalization.Result] = []
            for (k, wf) in wfs.enumerated() {
                switch IntrinsicOrbitals.intrinsicBondOrbitals(wf, isCancelled: stop) {
                case .success(let r): frames.append(r)
                case .failure(let f):
                    if stop() { return nil }
                    return .failure(.badRequest("frame \(steps[k] + 1): \(f.description)"))
                }
            }
            if let t = PathOrbitals.track(frames, isCancelled: stop) { return .success(t) }
            return stop() ? nil : .failure(.badRequest("the orbitals could not be matched along the path"))
        }
        return try r.get()
    }

    static func pathJSON(_ r: PathOrbitals.Result, steps: [Int], program: QCProgram, frameCount: Int, defaultFrame: Int?, fromProfile: Bool) -> JSON {
        let reacting = r.tracks.indices.filter { r.tracks[$0].change >= PathOrbitalRun.reactingChange }.prefix(PathOrbitalRun.reactingLimit)
        return obj(["program": program.rawValue, "steps": steps, "frameCount": frameCount, "defaultFrame": defaultFrame ?? frameCount - 1, "fromProfile": fromProfile, "reacting": Array(reacting),
                    "tracks": JSON.array(r.tracks.map { t in
                        obj(["title": t.title, "startLabel": t.startLabel, "endLabel": t.endLabel, "change": t.change, "orbitals": t.orbitalInFrame])
                    })])
    }

    /// The surface service and orbital that draw track `track` at computed frame `frame`.
    func pathOrbital(docId: String, track: Int, frame: Int) async throws -> (OrbitalSurfaceService, Int) {
        guard let e = await PathOrbitalStore.shared.get(docId) else { throw RPCError.notFound("no orbitals are followed along this document's path") }
        guard e.result.tracks.indices.contains(track), e.services.indices.contains(frame) else {
            throw RPCError.badRequest("no track \(track) at path frame \(frame)")
        }
        return (e.services[frame], e.result.tracks[track].orbitalInFrame[frame])
    }
}
