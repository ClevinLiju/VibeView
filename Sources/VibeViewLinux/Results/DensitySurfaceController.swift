import Foundation
import MolCore
import MolIO
import MolRender
import MolAnalysis

/// A density surface on screen: what it is, how it was drawn, and (ESP) its colour range.
struct DensitySurfaceShown: Equatable {
    var kind: DensitySurface.Kind
    var isovalue: Double
    /// Symmetric ESP colour range (Hartree/e) and the extremes found on the surface.
    var espRange: ClosedRange<Double>?
    var espMin: Double?, espMax: Double?
    var triangles: Int
    /// Renderer id of the surface ("density" or "esp").
    var id: String { kind == .esp ? "esp" : "density" }
}

/// The last density grid per editor (total or spin, per grid quality), so changing the isovalue only re-runs
/// marching cubes (and the ESP for the mapped surface).
@MainActor final class DensityGridCache {
    static let shared = DensityGridCache()
    private struct Entry { var key: String; var grid: VolumeGrid }
    private var entries: [ObjectIdentifier: [Entry]] = [:]

    static func key(_ kind: DensitySurface.Kind, _ q: OrbitalGridQuality) -> String { "\(kind == .spin ? "spin" : "total")-\(q.rawValue)" }
    func grid(_ e: EditorModel, _ key: String) -> VolumeGrid? { entries[ObjectIdentifier(e)]?.first { $0.key == key }?.grid }
    func store(_ e: EditorModel, _ key: String, _ g: VolumeGrid) {
        var list = (entries[ObjectIdentifier(e)] ?? []).filter { $0.key != key }
        list.append(Entry(key: key, grid: g))
        entries[ObjectIdentifier(e)] = Array(list.suffix(2))   // total and spin
    }
    func forget(_ e: EditorModel) { entries[ObjectIdentifier(e)] = nil }
}

/// Stale-request flag for the detached work (read from worker threads).
final class DensityCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

extension EditorModel {
    static let surfaceOpacityKey = "vibeview.surfaces.opacity"
    static func loadSurfaceOpacity() -> Double {
        let v = UserDefaults.standard.double(forKey: surfaceOpacityKey)
        return v > 0 ? max(0.1, min(1, v)) : 1
    }

    private static var densityCancel: [ObjectIdentifier: DensityCancelFlag] = [:]

    /// True when the open file can draw a spin density (open shell or unrestricted).
    var canShowSpinDensity: Bool {
        if let wf = wavefunction { return DensitySurface.hasSpin(wf) }
        return (result?.extras?.info?.multiplicity ?? molecule.multiplicity) > 1 || result?.orbitals.contains { $0.spin == .beta } == true
    }

    /// Computes and shows a density surface (replacing any orbital or density surface). A newer request, Clear or
    /// picking an orbital make a running computation stale: its result is dropped.
    func showDensitySurface(_ kind: DensitySurface.Kind) {
        guard let wf = wavefunction else {
            densityStatus = "Densities need the wavefunction: open a .fchk, Molden or .wfn file."
            return
        }
        do { try DensitySurface.check(wf, kind: kind) } catch {
            densityStatus = "\(kind.title) unavailable: \(error)."
            return
        }
        if activeOrbitalIndex != nil { activeOrbitalIndex = nil }   // removes the orbital surface
        let me = ObjectIdentifier(self)
        Self.densityCancel[me]?.cancel()
        let flag = DensityCancelFlag()
        Self.densityCancel[me] = flag
        densityGeneration += 1
        let gen = densityGeneration
        let iso = densityIsovalue, quality = orbitalLook.quality
        let key = DensityGridCache.key(kind, quality)
        let cached = DensityGridCache.shared.grid(self, key)
        densityPending = kind
        densityStatus = cached == nil ? "Computing \(kind.title.lowercased()) (\(quality.title.lowercased()) grid)…"
                                      : (kind == .esp ? "Computing the electrostatic potential on the surface…" : "Computing \(kind.title.lowercased())…")
        let t0 = CFAbsoluteTimeGetCurrent()
        Task.detached(priority: .userInitiated) {
            let stale: @Sendable () -> Bool = { flag.isCancelled }
            let grid = cached ?? DensitySurface.densityGrid(wf, kind: kind, quality: quality, isCancelled: stale)
            let out = grid.flatMap { DensitySurface.surface(wf, kind: kind, density: $0, isovalue: iso, isCancelled: stale) }
            let took = CFAbsoluteTimeGetCurrent() - t0
            await MainActor.run {
                if cached == nil, let grid { DensityGridCache.shared.store(self, key, grid) }
                guard gen == self.densityGeneration, !flag.isCancelled, let out else { return }
                self.densityPending = nil
                self.present(out, kind: kind, isovalue: iso, seconds: took)
            }
        }
    }

    private func present(_ out: DensitySurface.Output, kind: DensitySurface.Kind, isovalue iso: Double, seconds: Double) {
        let r = viewport.renderer
        r.removeIsosurface(id: "density"); r.removeIsosurface(id: "esp")
        let shown = DensitySurfaceShown(kind: kind, isovalue: iso, espRange: out.espRange, espMin: out.espMin,
                                        espMax: out.espMax, triangles: out.triangleCount)
        var s = Isosurface(id: shown.id, meshes: out.meshes)
        switch kind {
        case .total: s.positiveColor = RGBA(0.56, 0.66, 0.84)
        case .esp: s.positiveColor = RGBA(1, 1, 1)                                  // vertex colours
        case .spin: s.positiveColor = RGBA(0.17, 0.40, 0.90); s.negativeColor = RGBA(0.96, 0.62, 0.14)   // excess α / β
        }
        s.mode = orbitalLook.mode
        s.opacity = 1
        r.setIsosurface(s)
        MoleculeRenderer.releaseFreedMemory()
        densitySurface = shown
        if out.triangleCount == 0 {
            densityStatus = "\(kind.title): no surface at \(String(format: "%.4g", iso)) e/Bohr³ — try a smaller isovalue"
        } else {
            densityStatus = String(format: "%@ at %.4g e/Bohr³ · %d triangles · %.1f s", kind.title, iso, out.triangleCount, seconds)
        }
    }

    /// Recomputes the shown density surface (isovalue, grid quality or display mode changed).
    func refreshDensitySurface() {
        guard let k = densityPending ?? densitySurface?.kind else { return }
        showDensitySurface(k)
    }

    /// Re-applies the display mode to the shown density surface without recomputing it.
    func restyleDensitySurface() {
        guard let d = densitySurface, var s = viewport.renderer.isosurfaces[d.id], s.mode != orbitalLook.mode else { return }
        s.mode = orbitalLook.mode
        viewport.renderer.setIsosurface(s)
    }

    /// Removes density surfaces and drops a running computation.
    func clearDensitySurface() {
        Self.densityCancel[ObjectIdentifier(self)]?.cancel()
        densityGeneration += 1
        densityPending = nil
        viewport.renderer.removeIsosurface(id: "density")
        viewport.renderer.removeIsosurface(id: "esp")
        if densitySurface != nil { densitySurface = nil }
        densityStatus = ""
    }

    /// Clear Surfaces: density and orbital surfaces.
    func clearAllSurfaces() {
        clearDensitySurface()
        activeOrbitalIndex = nil
        viewport.renderer.removeIsosurface(id: "orbital")
        densityStatus = "Surfaces cleared."
    }
}
