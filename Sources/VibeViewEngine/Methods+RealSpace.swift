import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// ELF and NCI surfaces (macOS 6dae04d Results/DensityActions.swift), as analysis.densitySurface kinds:
//
//   analysis.densitySurface {docId, kind: elf|nci, isovalue?, quality?}
//       -> {meshes, isovalue, info, source: "orbitals"}
//
// ELF: the isosurface ELF = isovalue (0…1, default 0.8; slider 0.5–0.98). NCI: the reduced density gradient s =
// isovalue (default 0.5; slider 0.2–1.0) around the low-density pockets, each vertex coloured by sign(λ₂)ρ (blue
// attractive, green van der Waals, red steric clash) and carrying it as its scalar. macOS computes ρ, ∇ρ and τ on the
// GPU; here RealSpaceAnalysis.fields runs on every CPU core (MolAnalysis/DensityFields.swift). The grids are kept in
// DensityGridCache, so a new isovalue only re-runs marching cubes.

extension Engine {
    /// Grid for ELF / NCI: finer than the orbital grids (both need the density's shape between atoms).
    static func realSpaceGrid(_ wf: Wavefunction, _ q: OrbitalGridQuality, nci: Bool = false) -> GridSpec {
        let spacing: Double
        switch q { case .draft: spacing = 0.2; case .normal: spacing = 0.12; case .high: spacing = 0.09; case .ultra: spacing = 0.07 }
        return GridSpec.automatic(around: WavefunctionSurfaces.atomPositions(wf), padding: nci ? 2.5 : 3.0,
                                  spacing: spacing, maxPoints: q == .ultra ? 12_000_000 : 6_000_000)
    }

    func analysisRealSpaceSurface(_ p: Params, docId: String, wavefunction wf: Wavefunction, kind: String) async throws -> JSON {
        let nci = kind == "nci"
        let iso = p.optDouble("isovalue") ?? (nci ? 0.5 : 0.8)
        guard iso > 0, iso < (nci ? 2 : 1) else { throw RPCError.badRequest("isovalue: a number between 0 and \(nci ? 2 : 1)") }
        let quality = try Engine.quality(p.optString("quality"))
        let key = DensityGridCache.prefix(docId, wf) + "\(quality.rawValue)|"
        // GridSpec / VolumeGrid hold SIMD3<Double> inline: created and consumed inside the worker (see MolSIMD/AsyncCapture.swift).
        let meshes = try await withProgress { prog in
            try await Offload.run(AsyncCapture((wf, nci, iso, quality, key, prog))) { input, cancelled -> [IsoSurfaceMesh]? in
                let (wf, nci, iso, quality, key, prog) = input.value
                let stop: @Sendable () -> Bool = { cancelled() || prog.isCancelled }
                if nci {
                    var s = DensityGridCache.shared.grid(key + "nci-s"), l = DensityGridCache.shared.grid(key + "nci-l")
                    if s == nil || l == nil {
                        guard let f = RealSpaceAnalysis.fields(wf, grid: Engine.realSpaceGrid(wf, quality, nci: true), isCancelled: stop, progress: prog),
                              !stop() else { return nil }
                        let (s0, l0) = RealSpaceAnalysis.nci(f)
                        DensityGridCache.shared.store(key + "nci-s", s0); DensityGridCache.shared.store(key + "nci-l", l0)
                        s = s0; l = l0
                    }
                    guard let s, let l, !stop() else { return nil }
                    return [RealSpaceAnalysis.nciSurface(s: s, signedRho: l, isovalue: iso)]
                }
                guard let g = DensityGridCache.shared.grid(key + "elf", {
                    RealSpaceAnalysis.fields(wf, grid: Engine.realSpaceGrid(wf, quality), isCancelled: stop, progress: prog).map { RealSpaceAnalysis.elf($0) }
                }), !stop() else { return nil }
                var m = MarchingCubes.extract(grid: g, isovalue: iso)
                m.sign = .positive
                return [m]
            }
        }
        try Task.checkCancellation()
        let tri = meshes.reduce(0) { $0 + $1.indices.count / 3 }
        let title = nci ? "NCI" : "ELF"
        let info: String
        if tri == 0 {
            info = "\(title): nothing at \(String(format: "%.4g", iso)) — try \(nci ? "a larger" : "a smaller") isovalue"
        } else if nci {
            info = String(format: "NCI at s = %.2f", iso) + " · blue attractive (H-bonds), green van der Waals, red steric clash; sign(λ₂)ρ −0.035…0.02 a.u."
        } else {
            info = String(format: "ELF at %.2f", iso) + " · high in bonds, lone pairs and atomic shells"
        }
        return obj(["meshes": JSON.array(meshes.map(JSONShapes.mesh)), "isovalue": iso, "info": info, "source": "orbitals"])
    }
}
