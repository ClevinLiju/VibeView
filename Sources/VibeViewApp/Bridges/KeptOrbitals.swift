import Foundation
import MolIO
import MolCore
import MolRender
import MolAnalysis

/// An orbital kept on the view next to the selected one, drawn in its own colour (pale + lobe, dark − lobe), so
/// several orbitals can be compared in one picture (a bonding pattern, the orbitals of a reaction centre).
public struct KeptOrbital: Hashable, Sendable, Codable {
    /// 1-based MO number, or the 1-based localised orbital number when `localized`.
    public var index: Int
    public var beta: Bool
    public var localized: Bool
    public var color: RGBA
    /// A followed orbital along the reaction path (`PathOrbitals` track number): drawn at the frame shown.
    public var track: Int? = nil
    var surfaceID: String { track.map { "orbital.kept.path\($0)" } ?? Self.surfaceID(index: index, beta: beta, localized: localized) }
    static func surfaceID(index: Int, beta: Bool, localized: Bool) -> String {
        "orbital.kept.\(beta ? "b" : "a")\(localized ? "L" : "")\(index)"
    }
}

enum KeptOrbitalPalette {
    /// Distinct mid-tone hues; each becomes a pale/dark pair like the glass look.
    static let colors: [RGBA] = [
        RGBA(0.90, 0.58, 0.14),   // amber
        RGBA(0.22, 0.64, 0.34),   // green
        RGBA(0.84, 0.26, 0.26),   // red
        RGBA(0.15, 0.60, 0.66),   // teal
        RGBA(0.58, 0.36, 0.82),   // violet
        RGBA(0.80, 0.30, 0.62),   // magenta
        RGBA(0.30, 0.45, 0.82),   // steel blue
        RGBA(0.55, 0.58, 0.18),   // olive
    ]
    /// The first colour not already used (nor close to `avoid`), else cycling.
    static func next(used: [RGBA], avoid: [RGBA] = []) -> RGBA {
        func near(_ a: RGBA, _ b: RGBA) -> Bool { abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b) < 0.12 }
        return colors.first { c in !used.contains { near($0, c) } && !avoid.contains { near($0, c) } }
            ?? colors[used.count % colors.count]
    }
}

extension EditorModel {
    /// Whether orbital `mo` (1-based, as `activeOrbitalIndex`) is drawn from the beta set and from localised orbitals,
    /// with the same rules as the selected orbital.
    func orbitalSource(_ mo: Int) -> (beta: Bool, localized: Bool) {
        let beta = result?.orbitals.first { $0.index == mo && $0.spin == .beta } != nil
            && result?.orbitals.first { $0.index == mo && $0.spin != .beta } == nil
        guard showLocalizedOrbitals else { return (beta, false) }
        if let loc = localizedOrbitals[beta] { return (beta, mo <= loc.orbitals.count) }
        // Still being localised: the occupied orbitals will be localised ones.
        let occupied = result?.orbitals.first { $0.index == mo && ($0.spin == .beta) == beta }?.occupied ?? false
        return (beta, occupied)
    }

    /// Keeps orbital `mo` on the view in its own colour (no-op when it is already kept).
    @discardableResult
    func keepOrbital(_ mo: Int) -> KeptOrbital {
        let (beta, local) = orbitalSource(mo)
        if let k = keptOrbitals.first(where: { $0.track == nil && $0.index == mo && $0.beta == beta && $0.localized == local }) { return k }
        let occ = result?.orbitals.first { $0.index == mo }?.occupied ?? true
        let activeHue = orbitalLook.mode == .glass ? [occ ? orbitalLook.glassOccupied : orbitalLook.glassVirtual] : []
        let k = KeptOrbital(index: mo, beta: beta, localized: local,
                            color: KeptOrbitalPalette.next(used: keptOrbitals.map(\.color), avoid: activeHue))
        keptOrbitals.append(k)
        return k
    }

    /// Keeps the selected orbital on the view and clears the selection, so the next one picked joins it.
    func keepActiveOrbital() {
        guard let mo = activeOrbitalIndex else { return }
        keepOrbital(mo)
        activeOrbitalIndex = nil
    }

    func removeKeptOrbital(_ k: KeptOrbital) { keptOrbitals.removeAll { $0.surfaceID == k.surfaceID } }

    /// The kept entry for orbital `mo` as it would be drawn now, if any.
    func keptOrbital(for mo: Int) -> KeptOrbital? {
        let (beta, local) = orbitalSource(mo)
        return keptOrbitals.first { $0.track == nil && $0.index == mo && $0.beta == beta && $0.localized == local }
    }

    /// "HOMO−1 (MO 129)", "Localised 12" for a kept orbital.
    func keptOrbitalTitle(_ k: KeptOrbital) -> String {
        if let t = k.track, let p = pathOrbitals, t < p.tracks.count { return p.tracks[t].title }
        return orbitalTitle(k.index, beta: k.beta, localized: k.localized)
    }

    /// "HOMO−1 (MO 129)" for MO `mo` (1-based), or the localised orbital's name ("C1–C2 σ (LMO 12)").
    func orbitalTitle(_ mo: Int, beta: Bool = false, localized: Bool = false) -> String {
        if localized {
            let name = localizedOrbitals[beta]?.orbitals[safe: mo - 1]?.label
            return name.map { "\($0) (LMO \(mo))" } ?? "LMO \(mo)"
        }
        let alpha = result?.orbitals.filter { $0.spin != .beta } ?? []
        guard let h = alpha.filter(\.occupied).map(\.index).max() else { return "MO \(mo)" }
        let d = mo - h
        let name = d == 0 ? "HOMO" : d < 0 ? "HOMO−\(-d)" : d == 1 ? "LUMO" : "LUMO+\(d - 1)"
        return "\(name) (MO \(mo))"
    }

    /// Draws every kept orbital (except one that is also the selected orbital, drawn by `refreshOrbitalSurface`) and
    /// removes surfaces of orbitals no longer kept. Grids come from the shared cache or are computed in the background,
    /// one after another, under one activity.
    func refreshKeptOrbitals() {
        let r = viewport.renderer
        let cache = OrbitalSurfaceCache.shared
        let me = uid
        let gen = cache.nextGeneration("kept", me)
        let activeID = activeOrbitalIndex.map { mo -> String in
            let s = orbitalSource(mo); return KeptOrbital.surfaceID(index: mo, beta: s.beta, localized: s.localized)
        }
        let wanted = keptOrbitals.filter { $0.surfaceID != activeID }
        let wantedIDs = Set(wanted.map(\.surfaceID))
        for id in r.isosurfaces.keys where id.hasPrefix("orbital.kept.") && !wantedIDs.contains(id) {
            r.removeIsosurface(id: id); cache.keptShown[me]?[id] = nil
        }
        for a in activities where a.key == "orbital.kept" { a.progress.cancel(); endActivity(a.progress) }
        guard !wanted.isEmpty else { return }

        struct Job: @unchecked Sendable {
            var kept: KeptOrbital; var sig: OrbitalSurfaceCache.KeptSignature
            var grid: VolumeGrid?; var wf: Wavefunction?; var key: String; var quality: OrbitalGridQuality
            var mo: Int; var beta: Bool
        }
        let look = orbitalLook, fixedIso = orbitalIsovalue, quality = look.quality
        var jobs: [Job] = []
        for k in wanted {
            let sig = OrbitalSurfaceCache.KeptSignature(look: look, fixedIso: fixedIso, color: k.color)
            var grid: VolumeGrid? = nil, wf: Wavefunction? = nil, key: String
            var mo = k.index, beta = k.beta
            if let t = k.track {
                // Followed along the path: this track's orbital in the frame shown.
                guard let p = pathOrbitals, let f = currentPathFrame, t < p.tracks.count else { continue }
                mo = p.tracks[t].orbitalInFrame[f] + 1; beta = false
                wf = p.frames[f].wavefunction
                key = "\(me)-path\(f)-\(mo)-\(quality.rawValue)"
                grid = cache.grid(key)
            } else if let vols = result?.volumes, !vols.isEmpty, !k.localized, let g = vols["MO \(k.index)"] {
                grid = g; key = "cube-\(k.index)"
            } else {
                let loc = k.localized ? localizedOrbitals[k.beta] : nil
                guard let w = loc?.wavefunction ?? (k.localized ? nil : wavefunction),
                      k.index >= 1, k.index <= w.alpha.orbitalCount else { continue }
                key = "\(me)-\(k.beta ? "b" : "a")\(k.localized ? "L" : "")\(k.index)-\(quality.rawValue)"
                grid = cache.grid(key); wf = w
            }
            if r.isosurfaces[k.surfaceID] != nil, let s = cache.keptShown[me]?[k.surfaceID], s.key == key, s.sig == sig { continue }
            jobs.append(Job(kept: k, sig: sig, grid: grid, wf: wf, key: key, quality: quality, mo: mo, beta: beta))
        }
        guard !jobs.isEmpty else { return }
        let prog = beginActivity(jobs.count == 1 ? "Drawing \(keptOrbitalTitle(jobs[0].kept))…"
                                                 : "Drawing \(jobs.count) kept orbitals…", key: "orbital.kept")
        prog.begin(jobs.count)
        Task.detached(priority: .userInitiated) {
            for job in jobs {
                guard !prog.isCancelled else { break }
                var g = job.grid
                if g == nil, let wf = job.wf {
                    g = WavefunctionSurfaces.orbitalGrid(wf, mo: job.mo - 1, spin: job.beta ? .beta : .alpha,
                                                         grid: GridSpec.adaptive(wf, quality: job.quality), progress: GridProgress())
                    if let g { let key = job.key; await MainActor.run { cache.store(key, g) } }
                }
                guard let g, !prog.isCancelled else { prog.step(); continue }
                let iso = job.sig.look.enclosedFraction.flatMap { g.isovalueEnclosing(fraction: $0) } ?? job.sig.fixedIso
                let lobes = IsosurfaceSmoothing.smoothed(MarchingCubes.orbitalLobes(grid: g, isovalue: iso), iterations: 4)
                prog.step()
                await MainActor.run {
                    guard cache.generation("kept", me) == gen, self.keptOrbitals.contains(where: { $0.surfaceID == job.kept.surfaceID }) else { return }
                    var s = Isosurface(id: job.kept.surfaceID, meshes: lobes, colors: OrbitalLook.glassPair(job.kept.color))
                    s.smoothingIterations = 0   // smoothed above, off the main thread
                    s.mode = job.sig.look.mode
                    s.opacity = s.mode.isSeeThrough ? 1 : 0.95
                    s.transparentOpacity = job.sig.look.seeThroughOpacity
                    self.viewport.renderer.setIsosurface(s)
                    cache.keptShown[me, default: [:]][job.kept.surfaceID] = .init(key: job.key, sig: job.sig)
                }
            }
            await MainActor.run {
                self.endActivity(prog)
                MoleculeRenderer.releaseFreedMemory()
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
