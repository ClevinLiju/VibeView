import Foundation
import MolCore
import MolIO
import MolRender
import MolAnalysis

// INTEGRATION BRIDGE (Lead C): orbital surfaces via MolAnalysis (Lead D).

@MainActor
final class OrbitalSurfaceCache {
    static let shared = OrbitalSurfaceCache()
    /// Grids kept for quick orbital switching: least recently used first out, at most `countLimit` grids and
    /// `byteBudget` bytes of values (a fine grid of a large molecule is tens of MB; small ones stay at 12).
    static let countLimit = 12
    static let byteBudget = 256 << 20
    private var grids: [String: VolumeGrid] = [:]   // key: object id + MO
    private var order: [String] = []
    private(set) var bytes = 0
    /// Generation counters per window and kind ("orbital", "density", "kept"): a newer request makes older work in
    /// flight drop its result. Per window, so opening or changing another window never discards this one's surface;
    /// per kind, so a density refresh never discards an orbital still being drawn.
    private var counters: [String: Int] = [:]
    func nextGeneration(_ kind: String, _ owner: Int) -> Int {
        let k = "\(kind)-\(owner)"; counters[k, default: 0] += 1; return counters[k]!
    }
    func generation(_ kind: String, _ owner: Int) -> Int { counters["\(kind)-\(owner)"] ?? 0 }

    /// The orbital surface currently on screen per editor: the grid it came from and how it was drawn.
    struct Shown {
        var grid: VolumeGrid
        var iso: Double
        var look: OrbitalLook
        var occupied: Bool
        func matches(_ g: VolumeGrid, iso: Double, look: OrbitalLook, occupied: Bool) -> Bool {
            iso == self.iso && look == self.look && occupied == self.occupied && Self.sameStorage(g, grid)
        }
        /// Same grid object: equal geometry and the very same value storage (the cache keeps it alive).
        static func sameStorage(_ a: VolumeGrid, _ b: VolumeGrid) -> Bool {
            a.counts == b.counts && a.origin == b.origin && a.axes == b.axes
                && a.values.withUnsafeBufferPointer { pa in b.values.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress } }
        }
    }
    var shown: [Int: Shown] = [:]

    /// Kept orbitals (`KeptOrbitals.swift`): what each surface was drawn from, so unchanged ones aren't rebuilt.
    struct KeptSignature: Equatable { var look: OrbitalLook; var fixedIso: Double; var color: RGBA }
    struct KeptShown { var key: String; var sig: KeptSignature }
    var keptShown: [Int: [String: KeptShown]] = [:]

    static func size(_ g: VolumeGrid) -> Int { g.values.count * MemoryLayout<Float>.size }

    func grid(_ key: String) -> VolumeGrid? {
        guard let g = grids[key] else { return nil }
        if order.last != key, let i = order.firstIndex(of: key) { order.remove(at: i); order.append(key) }
        return g
    }
    /// Drops everything kept for a window that closed: its grids, what it drew and its counters.
    func forget(_ owner: Int) {
        shown[owner] = nil
        keptShown[owner] = nil
        let prefix = "\(owner)-"
        for k in order where k.hasPrefix(prefix) { if let g = grids.removeValue(forKey: k) { bytes -= Self.size(g) } }
        order.removeAll { $0.hasPrefix(prefix) }
        for k in counters.keys where k.hasSuffix("-\(owner)") { counters[k] = nil }
    }

    func store(_ key: String, _ g: VolumeGrid) {
        if let old = grids[key] { bytes -= Self.size(old); order.removeAll { $0 == key } }
        grids[key] = g; order.append(key); bytes += Self.size(g)
        while order.count > Self.countLimit || (bytes > Self.byteBudget && order.count > 1) {
            let k = order.removeFirst()
            if let old = grids.removeValue(forKey: k) { bytes -= Self.size(old) }
        }
    }
}

extension EditorModel {
    /// Localised orbitals for a spin set (IBOs or Pipek–Mezey, computed once per wavefunction in the background),
    /// then redraw. IBOs need the STO-3G minimal basis (H–Kr); past that Pipek–Mezey is used and the status says so.
    func ensureLocalizedOrbitals(beta: Bool) {
        guard localizedOrbitals[beta] == nil, let wf = wavefunction,
              !activities.contains(where: { $0.key == "localize" }) else { refreshOrbitalSurface(); return }
        let method = localizationMethod
        let prog = beginActivity("Localising orbitals (\(method.title))…", key: "localize")
        Task.detached(priority: .userInitiated) {
            let spin: WavefunctionSurfaces.Spin = beta ? .beta : .alpha
            var used = method, note: String? = nil
            var r: OrbitalLocalization.Result? = nil
            if method == .ibo {
                switch IntrinsicOrbitals.intrinsicBondOrbitals(wf, spin: spin, isCancelled: { prog.isCancelled }) {
                case .success(let x): r = x
                case .failure(let f):
                    if !prog.isCancelled {
                        note = "Pipek–Mezey orbitals shown: \(f.description)."
                        used = .pipekMezey
                        r = OrbitalLocalization.pipekMezey(wf, spin: spin, isCancelled: { prog.isCancelled })
                    }
                }
            } else {
                r = OrbitalLocalization.pipekMezey(wf, spin: spin, isCancelled: { prog.isCancelled })
            }
            let (result, usedMethod, message) = (r, used, note)
            await MainActor.run {
                self.endActivity(prog)
                let r = result, used = usedMethod, note = message
                if let r, self.wavefunction == wf, self.localizationMethod == method {
                    self.localizedOrbitals[beta] = r; self.localizedMethodUsed[beta] = used
                    if let note { self.statusMessage = note }
                    self.refreshOrbitalSurface(); self.refreshKeptOrbitals()
                } else if r == nil, !prog.isCancelled { self.statusMessage = "These orbitals could not be localised." }
            }
        }
    }

    /// Recompute (or clear) the isosurface for `activeOrbitalIndex` (1-based) at `orbitalIsovalue`.
    func refreshOrbitalSurface() {
        let r = viewport.renderer
        guard let mo = activeOrbitalIndex else {
            // A grid or mesh still being built must not put the surface back once it finishes.
            _ = OrbitalSurfaceCache.shared.nextGeneration("orbital", uid)
            OrbitalSurfaceCache.shared.shown[uid] = nil
            for a in activities where a.key == "orbital" { a.progress.cancel(); endActivity(a.progress) }
            r.removeIsosurface(id: "orbital"); orbitalStatus = ""; return
        }
        let iso = orbitalIsovalue
        PerfProbe.log("orbital \(mo) requested")
        let cache = OrbitalSurfaceCache.shared
        let gen = cache.nextGeneration("orbital", uid)
        let spinBeta = result?.orbitals.first { $0.index == mo && $0.spin == .beta } != nil
            && result?.orbitals.first { $0.index == mo && $0.spin != .beta } == nil

        // 1. A cube file that contains this MO (or a single-grid cube).
        if let vols = result?.volumes, !vols.isEmpty {
            let g = vols["MO \(mo)"] ?? (vols.count == 1 ? vols.values.first : nil)
            if let g { show(grid: g, iso: iso, gen: gen, label: "MO \(mo)"); return }
        }
        // 2. Evaluate from the basis set + MO coefficients.
        guard let fileWF = wavefunction else {
            r.removeIsosurface(id: "orbital")
            orbitalStatus = "Open the formatted checkpoint (.fchk), Molden file or a cube file to draw orbital surfaces."
            return
        }
        guard mo >= 1, mo <= fileWF.alpha.orbitalCount else { orbitalStatus = "Orbital \(mo) is not in the wavefunction."; return }
        let quality = orbitalLook.quality
        // Localised mode: occupied orbitals come from the Pipek–Mezey wavefunction (virtuals are the same).
        let loc = showLocalizedOrbitals ? localizedOrbitals[spinBeta] : nil
        let useLocal = loc.map { mo <= $0.orbitals.count } ?? false
        let wf = useLocal ? loc!.wavefunction : fileWF
        let key = "\(uid)-\(spinBeta ? "b" : "a")\(useLocal ? "L" : "")\(mo)-\(quality.rawValue)"
        if let g = cache.grid(key) { show(grid: g, iso: iso, gen: gen, label: "MO \(mo)"); return }
        orbitalStatus = "Computing orbital \(mo) (\(quality.title.lowercased()) grid)…"
        let prog = beginActivity("Computing orbital \(mo) (\(quality.title.lowercased()) grid)…", key: "orbital")
        Task.detached(priority: .userInitiated) {
            let t0 = CFAbsoluteTimeGetCurrent()
            let g0 = WavefunctionSurfaces.orbitalGrid(wf, mo: mo - 1, spin: spinBeta ? .beta : .alpha,
                                                      grid: GridSpec.adaptive(wf, quality: quality), progress: prog)
            let took = CFAbsoluteTimeGetCurrent() - t0
            await MainActor.run {
                self.endActivity(prog)
                guard let g = g0 else { return }
                PerfProbe.log("orbital \(mo) grid \(g.counts.map(String.init).joined(separator: "x")) in \(String(format: "%.1f ms", took * 1000))")
                cache.store(key, g)
                guard cache.generation("orbital", self.uid) == gen else { return }
                self.show(grid: g, iso: self.orbitalIsovalue, gen: gen, label: "MO \(mo)")
            }
        }
    }

    private func show(grid g: VolumeGrid, iso fixedIso: Double, gen: Int, label: String) {
        // "% density": the isovalue whose lobes hold that share of the orbital (one pass over the grid).
        let fraction = orbitalLook.enclosedFraction
        let iso = fraction.flatMap { g.isovalueEnclosing(fraction: $0) } ?? fixedIso
        // Re-selecting what is already drawn (same grid, isovalue and look) would only rebuild the same mesh.
        let me = uid
        let occupied = result?.orbitals.first { $0.index == activeOrbitalIndex }?.occupied ?? true
        if viewport.renderer.isosurfaces["orbital"] != nil,
           OrbitalSurfaceCache.shared.shown[me]?.matches(g, iso: iso, look: orbitalLook, occupied: occupied) == true {
            PerfProbe.log("\(label) surface already shown")
            return
        }
        let prog = beginActivity("Building the \(label) surface…", key: "orbital")
        Task.detached(priority: .userInitiated) {
            let t0 = CFAbsoluteTimeGetCurrent()
            let lobes = MarchingCubes.orbitalLobes(grid: g, isovalue: iso)
            let smooth = IsosurfaceSmoothing.smoothed(lobes, iterations: 4)   // here, not on the main thread
            let took = CFAbsoluteTimeGetCurrent() - t0
            await MainActor.run {
                self.endActivity(prog)
                guard !prog.isCancelled else { return }
                guard OrbitalSurfaceCache.shared.generation("orbital", self.uid) == gen else { return }
                PerfProbe.log("\(label) surface (marching cubes + post) in \(String(format: "%.1f ms", took * 1000))")
                let occ = self.result?.orbitals.first { $0.index == self.activeOrbitalIndex }?.occupied ?? true
                var s = Isosurface(id: "orbital", meshes: smooth, colors: self.orbitalLook.scheme(occupied: occ))
                s.smoothingIterations = 0
                s.mode = self.orbitalLook.mode
                s.opacity = self.orbitalLook.mode.isSeeThrough ? 1 : 0.95
                s.transparentOpacity = self.orbitalLook.seeThroughOpacity
                self.viewport.renderer.setIsosurface(s)
                OrbitalSurfaceCache.shared.shown[self.uid] = .init(grid: g, iso: iso, look: self.orbitalLook, occupied: occ)
                MoleculeRenderer.releaseFreedMemory()   // grid evaluation and marching-cubes temporaries
                if PerfProbe.enabled { self.viewport.renderer.onNextFrame { _ in PerfProbe.log("\(label) surface on screen") } }
                let tri = lobes.reduce(0) { $0 + $1.indices.count / 3 }
                let at = fraction.map { String(format: "%.0f %% of the density (±%.3g a.u.)", $0 * 100, iso) }
                    ?? String(format: "±%.3g a.u.", iso)
                let mo = self.activeOrbitalIndex ?? 0
                let src = self.orbitalSource(mo)
                let makeup = src.localized ? nil : self.orbitalMakeupText(mo, beta: src.beta).map { " · \($0)" }
                self.orbitalStatus = tri == 0 ? "\(label): no surface at ±\(iso) — try a smaller isovalue"
                                              : "\(label) at \(at)\(makeup ?? "")"
            }
        }
    }
}
