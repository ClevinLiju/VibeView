import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolCompute
import MolRender
import MolBuild

/// Orbitals along a reaction path: for the frames of an IRC, scan or optimisation, an xtb (GFN2) single point gives a
/// wavefunction per frame, its intrinsic bond orbitals are matched from frame to frame (`PathOrbitals`), and kept
/// tracks are drawn at whichever frame is shown. Orbitals that change most are the ones taking part in the reaction.
extension EditorModel {
    /// At most this many frames are computed; longer paths are sampled evenly (ends always included).
    static let pathFrameLimit = 60

    /// The geometries to follow: an IRC or scan profile's points when they all have one, else the steps.
    var pathGeometries: (molecules: [Molecule], fromProfile: Bool) {
        if let p = result?.extras?.profile, p.points.count > 1,
           p.points.allSatisfy({ $0.geometry?.atoms.count == molecule.atoms.count }) {
            return (p.points.compactMap(\.geometry), true)
        }
        return (result?.steps ?? [], false)
    }

    /// Whether this document has a path to follow (two or more frames).
    var hasPath: Bool { pathGeometries.molecules.count > 1 }

    /// The path frame nearest the point or frame shown (the profile's peak or the last frame when none is picked).
    var currentPathFrame: Int? {
        guard pathOrbitals != nil, !pathFrameSteps.isEmpty else { return nil }
        let (mols, fromProfile) = pathGeometries
        guard !mols.isEmpty else { return nil }
        let step = fromProfile ? (profilePointIndex ?? result?.extras?.profile?.peakIndex ?? mols.count - 1) : (frameIndex ?? mols.count - 1)
        return pathFrameSteps.indices.min { abs(pathFrameSteps[$0] - step) < abs(pathFrameSteps[$1] - step) }
    }

    /// Step indices to compute: all, or an even sample of `limit` including both ends.
    static func pathSample(count n: Int, limit: Int) -> [Int] {
        guard n > limit, limit >= 2 else { return Array(0..<n) }
        return (0..<limit).map { Int((Double($0) * Double(n - 1) / Double(limit - 1)).rounded()) }
    }

    /// Runs xtb on every (sampled) frame, localises, matches. `then` gets an error message or nil.
    func computePathOrbitals(then: (@MainActor (String?) -> Void)? = nil) {
        let steps = pathGeometries.molecules
        guard steps.count > 1 else { then?("this document has a single geometry"); return }
        guard let exe = XTBAvailability.executable else { then?(XTBAvailability.notInstalled); return }
        guard !activities.contains(where: { $0.key == "path" }) else { then?(nil); return }
        let sample = Self.pathSample(count: steps.count, limit: Self.pathFrameLimit)
        let charge = molecule.charge, uhf = max(0, molecule.multiplicity - 1)
        let prog = beginActivity("Orbitals along the path (xtb, \(sample.count) frames)…", key: "path")
        prog.begin(sample.count + 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-path-\(UUID().uuidString)")
        let source = result
        Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: root) }
            var frames: [OrbitalLocalization.Result] = []
            var failure: String? = nil
            let runner = XTBRunner(executable: exe)
            for (k, s) in sample.enumerated() {
                if prog.isCancelled { break }
                var settings = XTBSettings(method: .gfn2, task: .singlePoint, charge: charge, uhf: uhf, extraArguments: ["--molden"])
                settings.threads = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
                let dir = root.appendingPathComponent("f\(k)")
                do {
                    _ = try await runner.run(steps[s], settings: settings, runDirectory: dir)
                    guard let wf = try MoldenFile.read(url: dir.appendingPathComponent("molden.input")).wavefunction else {
                        failure = "xtb wrote no orbitals for frame \(s + 1)"; break
                    }
                    switch IntrinsicOrbitals.intrinsicBondOrbitals(wf, isCancelled: { prog.isCancelled }) {
                    case .success(let r): frames.append(r)
                    case .failure(let f): failure = "frame \(s + 1): \(f.description)"
                    }
                    if failure != nil { break }
                } catch {
                    failure = "xtb failed at frame \(s + 1): \(error.localizedDescription)"; break
                }
                prog.step()
            }
            let tracked = failure == nil && !prog.isCancelled ? PathOrbitals.track(frames, isCancelled: { prog.isCancelled }) : nil
            let failed = failure
            await MainActor.run {
                let failure = failed
                self.endActivity(prog)
                guard !prog.isCancelled, self.result == source else { return }
                guard let tracked else { then?(failure ?? "the orbitals could not be matched along the path"); return }
                self.pathFrameSteps = sample
                self.pathOrbitals = tracked
                then?(nil)
            }
        }
    }

    /// A single point with ORCA or Gaussian at every (sampled) point, queued in the Job Queue (visible and cancellable
    /// there), orbitals converted after each run (orca_2mkl / formchk), then localised and matched. More accurate than
    /// xtb and slower: one DFT single point per point.
    func computePathOrbitalsWithJobs(_ settings: PathJobSettings, then: (@MainActor (String?) -> Void)? = nil) {
        let steps = pathGeometries.molecules
        guard steps.count > 1 else { then?("this document has a single geometry"); return }
        let queue = JobQueue.shared
        guard queue.resolveExecutable(settings.program) != nil else { then?("\(settings.program.title) not installed"); return }
        guard !activities.contains(where: { $0.key == "path" }) else { then?(nil); return }
        let sample = Self.pathSample(count: steps.count, limit: max(2, settings.maxPoints))
        let prog = beginActivity("Orbitals along the path (\(settings.program.title), \(sample.count) single points)…", key: "path")
        prog.begin(sample.count + 1)
        let source = result
        let name = (fileURL?.deletingPathExtension().lastPathComponent ?? "path") + "-pathorb"
        var setup = CalcSetup(molecule: molecule, program: settings.program)
        setup.jobType = .energy
        setup.method = settings.method
        setup.basis = settings.basis
        setup.nprocs = settings.nprocs
        setup.charge = molecule.charge
        setup.multiplicity = molecule.multiplicity
        if settings.program == .gaussian { setup.checkpoint = "job" }
        let batch = PathJobBatch(count: sample.count)
        var ids: [UUID] = []
        /// Stops the remaining jobs; `message` nil when the user cancelled (nothing to report).
        func fail(_ message: String?) {
            guard !batch.done else { return }
            batch.done = true
            for id in ids { queue.cancel(id) }
            self.endActivity(prog)
            if let message { then?(message) }
        }
        for (k, s) in sample.enumerated() {
            var mol = steps[s]
            mol.charge = molecule.charge; mol.multiplicity = molecule.multiplicity
            do {
                let id = try queue.submit(setup: setup, molecule: mol, name: "\(name)-\(k + 1)", documentURL: fileURL, autoOpen: false,
                                          alwaysConvertOrbitals: true) { [weak self] r in
                    guard let self, !batch.done else { return }
                    if prog.isCancelled { fail(nil); return }
                    guard case .finished(normal: true) = r.status else {
                        fail("\(settings.program.title) did not finish normally at point \(s + 1) (see the Job Queue)"); return
                    }
                    let wf = (try? MolecularFileLoader.loadWithCompanions(url: r.outputURL))?.file.wavefunction
                    guard let wf else {
                        fail(settings.program == .gaussian ? "no orbitals at point \(s + 1): formchk was not found or failed"
                                                           : "no orbitals at point \(s + 1): orca_2mkl was not found or failed")
                        return
                    }
                    batch.wavefunctions[k] = wf
                    prog.step()
                    if batch.wavefunctions.count == sample.count {
                        batch.done = true
                        let wfs = (0..<sample.count).map { batch.wavefunctions[$0]! }
                        self.finishPath(wfs, sample: sample, source: source, prog: prog, then: then)
                    }
                }
                ids.append(id)
            } catch {
                fail("could not queue point \(s + 1): \(error.localizedDescription)"); return
            }
        }
        // Cancelling the activity stops the queued and running single points now, not when the current one ends.
        Task { @MainActor in
            while !batch.done {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if prog.isCancelled { fail(nil) }
            }
        }
    }

    /// Localises each point's wavefunction and matches them (in the background), then shows the result.
    private func finishPath(_ wfs: [Wavefunction], sample: [Int], source: CalculationResult?, prog: GridProgress,
                            then: (@MainActor (String?) -> Void)?) {
        Task.detached(priority: .userInitiated) {
            var frames: [OrbitalLocalization.Result] = [], failure: String? = nil
            for (k, wf) in wfs.enumerated() {
                switch IntrinsicOrbitals.intrinsicBondOrbitals(wf, isCancelled: { prog.isCancelled }) {
                case .success(let r): frames.append(r)
                case .failure(let f): failure = "point \(sample[k] + 1): \(f.description)"
                }
                if failure != nil || prog.isCancelled { break }
            }
            let tracked = failure == nil && !prog.isCancelled ? PathOrbitals.track(frames, isCancelled: { prog.isCancelled }) : nil
            let failed = failure
            await MainActor.run {
                let failure = failed
                self.endActivity(prog)
                guard !prog.isCancelled, self.result == source else { return }
                guard let tracked else { then?(failure ?? "the orbitals could not be matched along the path"); return }
                self.pathFrameSteps = sample
                self.pathOrbitals = tracked
                then?(nil)
            }
        }
    }

    /// Method and basis to start the ORCA / Gaussian path from: the document's own level of theory when it states one.
    func defaultPathJobSettings(_ program: QCProgram) -> PathJobSettings {
        var s = PathJobSettings(program: program)
        // Semi-empirical methods and force fields give no usable orbitals here: keep the DFT default for those.
        if let info = result?.extras?.info, let m = info.method?.replacingOccurrences(of: "²", with: "2"), !m.isEmpty,
           !["xtb", "gfn", "surff", "uff", "mmff", "force field"].contains(where: { m.lowercased().contains($0) }) {
            s.method = m
            s.basis = info.basisSet ?? (m.lowercased().hasSuffix("-3c") ? "" : s.basis)
        }
        return s
    }

    /// Keeps (or lets go of) track `t` on the view.
    func toggleKeptTrack(_ t: Int) {
        if let i = keptOrbitals.firstIndex(where: { $0.track == t }) { keptOrbitals.remove(at: i); return }
        let c = KeptOrbitalPalette.next(used: keptOrbitals.map(\.color))
        keptOrbitals.append(KeptOrbital(index: 0, beta: false, localized: true, color: c, track: t))
    }

    /// Keeps the reacting tracks (populations change by at least `threshold` of an electron pair), at most `limit`.
    @discardableResult
    func keepReactingTracks(threshold: Double = 0.25, limit: Int = 6) -> Int {
        guard let p = pathOrbitals else { return 0 }
        keptOrbitals.removeAll { $0.track != nil }
        var n = 0
        for (t, tr) in p.tracks.enumerated() where tr.change >= threshold && n < limit { toggleKeptTrack(t); n += 1 }
        return n
    }
}

/// Level of theory and size of an ORCA / Gaussian path-orbital run.
struct PathJobSettings: Equatable {
    var program: QCProgram
    var method = "B3LYP"
    var basis = "def2-SVP"
    var nprocs = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    /// Points computed (sampled evenly, ends included).
    var maxPoints = 15
}

/// Wavefunctions arriving from the queued single points.
@MainActor final class PathJobBatch {
    let count: Int
    var wavefunctions: [Int: Wavefunction] = [:]
    var done = false
    init(count: Int) { self.count = count }
}
