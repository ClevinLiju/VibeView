import Foundation
import MolCore
import MolIO
import MolCompute
import MolCommand
import MolSIMD
import enum MolBuild.Cleanup

// Auto-optimise while editing (macOS 6dae04d/18e2754 AutoOptimize.swift) and the calculations folder (CalcFolders).
// The front end (renderer/src/auto-optimise.js) runs the loop: UFF bursts through `autoopt.uff` (ordered with the
// edits, committed here), or one ORCA 7 SURFF run per edit through `autoopt.surff` (not ordered: edits keep coming
// while ORCA runs, and an edit stops the run) whose result the front end animates in and commits with
// `autoopt.apply`. Every commit merges into one "Auto-Optimise" undo step (MoleculeDocumentModel.performCoalescing).
// Also here: `calc.orcaVersion`, `calc.setFolder`, `command.agentRefusal` and the `autoopt` console command.

/// Where calculations are written: one root for every program, %USERPROFILE%\calcs\vibeview unless Settings ▸
/// Calculations names another (`calc.setFolder`). Folder names VibeView makes use "_" instead of spaces.
enum CalcFolders {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var custom: URL?

    static var defaultRoot: URL {
        UserFolders.home.appendingPathComponent("calcs", isDirectory: true)
            .appendingPathComponent("vibeview", isDirectory: true)
    }
    static var root: URL {
        #if DEBUG
        // Trying the app with the made-up cluster (FakeCluster): its jobs don't go into the user's folder.
        if let f = ProcessInfo.processInfo.environment["VIBEVIEW_FAKE_SSH"], !f.isEmpty { return URL(fileURLWithPath: f, isDirectory: true).appendingPathComponent("calcs", isDirectory: true) }
        #endif
        return lock.withLock { custom ?? defaultRoot }
    }
    static func set(_ path: String?) {
        let u = path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        lock.withLock { custom = u }
    }

    /// A folder-safe name: letters, digits, '.', '-' and '_' ("aspirin 2.xyz" → "aspirin_2").
    static func safeName(_ name: String) -> String {
        var base = name
        if let dot = base.lastIndex(of: "."), base.distance(from: dot, to: base.endIndex) <= 6, dot != base.startIndex { base = String(base[..<dot]) }
        let mapped = base.unicodeScalars.map { c -> Character in
            CharacterSet.alphanumerics.contains(c) && c.isASCII || c == "-" || c == "_" ? Character(c) : "_"
        }
        var s = String(mapped)
        while s.contains("__") { s = s.replacingOccurrences(of: "__", with: "_") }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return s.isEmpty ? "structure" : String(s.prefix(60))
    }

    /// yyyyMMdd-HHmmss
    static func stamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
}

/// The structure each document's SURFF run started from, so `autoopt.apply` only commits onto that structure.
final class AutoOptimizeRuns: @unchecked Sendable {
    static let shared = AutoOptimizeRuns()
    private let lock = NSLock()
    private var from: [String: Molecule] = [:]
    func set(_ docId: String, _ m: Molecule?) { lock.withLock { from[docId] = m } }
    func get(_ docId: String) -> Molecule? { lock.withLock { from[docId] } }
}

extension EngineCommandContext: AutoOptimizeCommandHost {
    func setAutoOptimize(_ on: Bool?, forceField: String?) throws -> String {
        let now = on ?? !autoOptimizeOn
        let ff = forceField ?? autoOptimizeForceField
        if now, molecule.atoms.count > CommandRegistry.autoOptimizeAtomLimit {
            throw CommandError("auto-optimise runs for up to \(CommandRegistry.autoOptimizeAtomLimit) atoms")
        }
        autoOptimizeChange = obj(["on": now, "forceField": forceField])
        return now ? "auto-optimise on (\(ff == "uff" ? "UFF" : "SURFF with ORCA 7, else UFF"))" : "auto-optimise off"
    }
}

extension Engine {
    /// `calc.orcaVersion {}` → `{path, version, major}` of the ORCA jobs would run (nulls when none is found).
    func calcOrcaVersion(_ p: Params) async throws -> JSON {
        guard let orca = programs.locate(.orca) else { return obj(["path": JSON.null, "version": JSON.null, "major": JSON.null]) }
        let v = await OrcaVersion.detect(orca: orca)
        return obj(["path": ProgramPaths.nativePath(orca), "version": v, "major": v.flatMap(OrcaVersion.major)])
    }

    /// `calc.setFolder {path|null}`: the calculations folder (Settings ▸ Calculations); null = the default.
    func calcSetFolder(_ p: Params) throws -> JSON {
        CalcFolders.set(p.optString("path"))
        return obj(["path": ProgramPaths.nativePath(CalcFolders.root), "default": ProgramPaths.nativePath(CalcFolders.defaultRoot)])
    }

    /// `command.agentRefusal {line}` → `{refusal, networkPath}`: why an AI agent may not run `line` in View & Build mode
    /// (MolCommand AgentCommandPolicy over this engine's registry, so aliases and prefixes count), or null; and a path on
    /// another computer in it, or null.
    func commandAgentRefusal(_ p: Params) throws -> JSON {
        let line = try p.string("line")
        return obj(["refusal": AgentCommandPolicy.viewAndBuildRefusal(line, registry: .standard), "networkPath": AgentCommandPolicy.networkPath(line)])
    }

    /// `autoopt.uff {docId, steps?, tolerance?, frozen?}`: a few UFF steps on the document, merged into the
    /// "Auto-Optimise" undo step → `{moved, converged, energy, rmsGradient, summary, molecule?}`.
    func autooptUFF(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let m = try await store.get(id).molecule
        let steps = max(1, min(p.optInt("steps") ?? 8, 200))
        let tol = p.optDouble("tolerance") ?? 5e-3
        let frozen = Set(try p.optInts("frozen") ?? [])
        try checkAtoms(Array(frozen), in: m, name: "frozen")
        guard m.atoms.count > 1, m.atoms.count <= CommandRegistry.autoOptimizeAtomLimit else {
            return obj(["moved": false, "converged": true, "energy": JSON.null, "rmsGradient": JSON.null, "summary": JSON.null])
        }
        let r = Cleanup.minimize(m, frozen: frozen, maxSteps: steps, gradientTolerance: tol, keepMetals: true)
        try Task.checkCancellation()
        let moved = zip(r.molecule.atoms, m.atoms).contains { a, b in
            let d = a.position - b.position
            return d.x * d.x + d.y * d.y + d.z * d.z > 1e-10
        }
        var o: [String: JSON] = ["moved": .bool(moved), "converged": .bool(r.converged), "energy": .number(r.energy),
                                 "rmsGradient": .number(r.rmsGradient)]
        if moved {
            let relaxed = r.molecule
            let d = try await store.mutate(id) { doc -> EngineDocument in
                doc.model.performCoalescing("Auto-Optimise") { $0.positions = relaxed.positions }
                return doc
            }
            o["summary"] = d.summary()
            o["molecule"] = JSONShapes.molecule(d.molecule)
        }
        return .object(o)
    }

    /// `autoopt.surff {docId, optimizer?, convergence?, maxIterations?, folder?, name?, deleteConverged?}`: one SURFF
    /// run (ORCA 7) on the document as it is now. Stops (`{stopped: true}`) when the structure changes meanwhile or the
    /// request is cancelled; otherwise `{positions, energy, seconds, converged, directory}` for `autoopt.apply`.
    func autooptSURFF(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let m = try await store.get(id).molecule
        guard let orca = programs.locate(.orca) else { throw RPCError.notInstalled("SURFF needs ORCA 7 or later; ORCA was not found") }
        let version = await OrcaVersion.detect(orca: orca)
        guard let v = version, (OrcaVersion.major(v) ?? 0) >= 7 else {
            throw RPCError.notInstalled("SURFF needs ORCA 7 or later" + (version.map { "; ORCA \($0) found" } ?? ""))
        }
        var options = SURFFRelax.Options()
        if let o = p.optString("optimizer"), let x = SURFFRelax.Optimizer(rawValue: o) { options.optimizer = x }
        if let c = p.optString("convergence"), let x = SURFFRelax.Convergence(rawValue: c) { options.convergence = x }
        if let n = p.optInt("maxIterations") { options.maxIterations = n > 0 ? min(n, 20000) : nil }
        // <calculations folder>\surff_runs\<name>-surff-<stamp>-<4 hex>; converged runs are deleted unless asked not to.
        let base = p.optString("folder").flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? CalcFolders.root.appendingPathComponent("surff_runs", isDirectory: true)
        let dir = base.appendingPathComponent("\(CalcFolders.safeName(p.optString("name") ?? "molecule"))-surff-\(CalcFolders.stamp())-\(UUID().uuidString.prefix(4).lowercased())", isDirectory: true)
        let deleteConverged = p.bool("deleteConverged", default: true)
        AutoOptimizeRuns.shared.set(id, m)
        let box = AsyncCapture((m, orca, dir, options))
        let store = self.store
        let outcome = try await InterruptibleWork.run(stopWhen: {
            guard let now = try? await store.get(id).molecule else { return true }
            return now != box.value.0
        }) {
            let (m, orca, dir, options) = box.value
            return try await SURFFRelax.relax(m, orca: orca, directory: dir, deleteIfConverged: deleteConverged, options: options)
        }
        guard let r = outcome else {
            try? FileManager.default.removeItem(at: dir)   // a stopped run leaves nothing behind
            return obj(["stopped": true])
        }
        return obj(["stopped": false, "positions": JSON.array(r.molecule.atoms.map { JSONShapes.vec3($0.position) }),
                    "energy": r.energy, "seconds": r.seconds, "converged": r.converged,
                    "directory": r.directory.map { ProgramPaths.nativePath($0) }])
    }

    /// `autoopt.apply {docId, positions}`: commits a SURFF result, merged into the "Auto-Optimise" undo step, when the
    /// document still holds the structure the run started from → `{applied, summary?, molecule?}`.
    func autooptApply(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        guard let arr = p["positions"]?.arrayValue else { throw RPCError.badRequest("give 'positions'") }
        let count = try await store.get(id).molecule.atoms.count
        guard let from = AutoOptimizeRuns.shared.get(id), arr.count == count else { return obj(["applied": false]) }
        var pos: [Vec3] = []
        for (i, pj) in arr.enumerated() { pos.append(try JSONShapes.vec3(pj, name: "positions[\(i)]")) }
        AutoOptimizeRuns.shared.set(id, nil)
        let positions = pos
        // Compared inside the commit: an xtb job may change the document in between.
        let done = try await store.mutate(id) { doc -> EngineDocument? in
            guard doc.molecule == from else { return nil }
            doc.model.performCoalescing("Auto-Optimise") { $0.positions = positions }
            return doc
        }
        guard let d = done else { return obj(["applied": false]) }
        return obj(["applied": true, "summary": d.summary(), "molecule": JSONShapes.molecule(d.molecule)])
    }
}
