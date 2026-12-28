import MolCompute
import Foundation
import MolCore
import MolBuild
import enum MolCompute.SURFFRelax
import struct MolCompute.SURFFRetry
import enum MolCompute.InterruptibleWork
import enum MolCompute.OrcaVersion
import simd

/// Force field used by Auto-Optimise. SURFF is the default; without ORCA 7 (or if a run fails) UFF is used instead.
enum AutoOptimizeEngine: String, CaseIterable, Identifiable {
    /// VibeView's built-in UFF: relaxes in small bursts (~30 a second), so the structure visibly settles.
    case uff
    /// ORCA 7's SURFF (Simple, Universal and Robust Force Field): one `! SURFF L-Opt` run per edit (~0.15 s for small
    /// molecules), animated in. Needs ORCA 7 or later.
    case surff
    var id: String { rawValue }
    var title: String { switch self { case .uff: "UFF (built in)"; case .surff: "SURFF (ORCA 7)" } }
    static let key = "vibeview.autoOptimize.engine"
    static var saved: AutoOptimizeEngine {
        get { UserDefaults.standard.string(forKey: key).flatMap(AutoOptimizeEngine.init(rawValue:)) ?? .surff }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// Auto-Optimise: while on, the structure relaxes as you edit. UFF runs a few steps at a time (about 30 bursts a
/// second); SURFF runs ORCA once per edit and animates to the result. Atoms being moved with the Shift tool stay put
/// (that burst uses UFF, which can hold atoms fixed); the run idles once relaxed and wakes on the next edit. Every
/// change merges into one undo step ("Auto-Optimise").
extension EditorModel {
    /// UFF steps per burst and the gradient (kcal/mol/Å, RMS) below which the structure counts as relaxed.
    nonisolated static let autoOptimizeSteps = 8
    nonisolated static let autoOptimizeTolerance = 5e-3

    /// ORCA 7+ for SURFF, or nil.
    nonisolated static func surffORCA() async -> URL? {
        guard let orca = ProgramLocator.locate(.orca), let v = await OrcaVersion.detect(orca: orca), (OrcaVersion.major(v) ?? 0) >= 7 else { return nil }
        return orca
    }

    func startAutoOptimize() {
        autoOptimizeTask?.cancel()
        autoOptimizeTask = Task { @MainActor [weak self] in
            var relaxed: Molecule? = nil
            var surffORCA: URL?? = nil          // looked up once per run
            var surffRetry = SURFFRetry()       // after a failure: UFF for that structure, SURFF again after the next edit
            var uffNote = ""                    // why UFF is relaxing while SURFF is the chosen force field
            while !Task.isCancelled {
                guard let self, self.autoOptimize else { return }
                let m = self.molecule
                let busy = self.frameIndex != nil || self.mdFrame != nil || self.isPlayingFrames || self.busyMessage != nil || self.gauge?.drag != nil
                if busy || m.atoms.count < 2 || m.atoms.count > Self.cleanUpAtomLimit || m == relaxed {
                    try? await Task.sleep(nanoseconds: 150_000_000); continue
                }
                let frozen: Set<Int> = self.tool == .move ? self.selection : []
                if AutoOptimizeEngine.saved == .surff && frozen.isEmpty {
                    if surffORCA == nil { surffORCA = .some(await Self.surffORCA()) }
                    if let orca = surffORCA ?? nil {
                        if surffRetry.shouldTry(m) {
                            // Let a burst of edits finish before starting ORCA.
                            try? await Task.sleep(nanoseconds: 150_000_000)
                            guard self.molecule == m, self.autoOptimize else { continue }
                            do {
                                guard let r = try await self.surffRelax(m, orca: orca) else { continue }   // an edit stopped it
                                guard self.molecule == m, self.autoOptimize, !Task.isCancelled else { continue }
                                surffRetry.succeeded(); uffNote = ""
                                await self.animateAutoOptimize(from: m, to: r.molecule)
                                relaxed = self.molecule
                                self.statusMessage = String(format: "Auto-optimise (SURFF): %@ in %.2f s", r.converged ? "relaxed" : "not converged", r.seconds)
                                    + (r.directory.map { " · run kept in \($0.lastPathComponent)" } ?? "")
                                continue
                            } catch {
                                if Task.isCancelled { return }
                                // This structure is relaxed with UFF below (the saved choice stays SURFF).
                                surffRetry.failed(m)
                                uffNote = surffRetry.gaveUp
                                    ? " · SURFF failed \(SURFFRetry.limit) times in a row (\(error.localizedDescription)), so UFF until auto-optimise is turned on again"
                                    : " · SURFF failed (\(error.localizedDescription)); it is tried again after the next edit"
                            }
                        }
                    } else if !self.statusMessage.hasPrefix("SURFF") {
                        self.statusMessage = "SURFF needs ORCA 7 or later; using UFF"
                    }
                }
                let r = await Task.detached(priority: .userInitiated) {
                    Cleanup.minimize(m, frozen: frozen, maxSteps: Self.autoOptimizeSteps, gradientTolerance: Self.autoOptimizeTolerance)
                }.value
                if Task.isCancelled || !self.autoOptimize { return }
                // An edit arrived meanwhile: start again from the new structure.
                guard self.molecule == m else { relaxed = nil; continue }
                let moved = zip(r.molecule.atoms, m.atoms).contains { simd_length($0.position - $1.position) > 1e-5 }
                if moved { self.apply("Auto-Optimise", coalesce: true) { $0.positions = r.molecule.positions } }
                let note = AutoOptimizeEngine.saved == .surff ? uffNote : ""
                if r.converged || !moved {
                    relaxed = self.molecule
                    self.statusMessage = String(format: "Auto-optimise: relaxed (UFF %.1f kcal/mol)", r.energy) + note
                } else {
                    self.statusMessage = String(format: "Auto-optimise: UFF %.1f kcal/mol, RMS gradient %.3f", r.energy, r.rmsGradient) + note
                }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }

    /// One SURFF run on `m`, or nil when an edit (or switching auto-optimise off) stopped it first: a long run (Opt,
    /// Tight, a large molecule) would otherwise hold up the relaxation of the new structure. A stopped run's folder
    /// is removed.
    func surffRelax(_ m: Molecule, orca: URL) async throws -> SURFFRelax.Outcome? {
        let dir = SURFFOutputOptions.runDirectory(name: fileURL?.deletingPathExtension().lastPathComponent ?? "molecule")
        let deleteConverged = SURFFOutputOptions.deleteConverged, options = SURFFOutputOptions.relaxOptions
        return try await InterruptibleWork.run(stopWhen: { @MainActor [weak self] in
            guard let self else { return true }
            return self.molecule != m || !self.autoOptimize
        }) {
            try await SURFFRelax.relax(m, orca: orca, directory: dir, deleteIfConverged: deleteConverged, options: options)
        }
    }

    /// Moves the atoms from `a` to `b` over ~0.25 s (ease-out), merging into one undo step. Stops if the user edits.
    func animateAutoOptimize(from a: Molecule, to b: Molecule) async {
        let frames = 10
        for k in 1...frames {
            let t = Double(k) / Double(frames), e = 1 - (1 - t) * (1 - t)
            let pos = a.atoms.indices.map { a.atoms[$0].position + (b.atoms[$0].position - a.atoms[$0].position) * e }
            apply("Auto-Optimise", coalesce: true) { $0.positions = pos }
            let shown = molecule
            try? await Task.sleep(nanoseconds: 25_000_000)
            if molecule != shown || !autoOptimize { return }
        }
    }

    func stopAutoOptimize() {
        autoOptimizeTask?.cancel()
        autoOptimizeTask = nil
    }
}
