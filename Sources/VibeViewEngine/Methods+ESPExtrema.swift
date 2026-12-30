import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// Minima and maxima of the electrostatic potential on the density surface (MolAnalysis/SurfaceExtrema.swift), for the markers of
// windows/renderer/src/esp-extrema.js and the console's `esp extrema`.
//
//   analysis.espExtrema {docId, isovalue? (0.002)}
//       -> {isovalue, points: [{kind: "max"|"min", position: [x,y,z] (Å), value (Hartree/e), kcal, ring, atom (0-based, nearest)}],
//           text: [lines]}
//
// Maxima come first, the highest first; then minima, the lowest first. `ring`: a linear molecule, where the whole circle
// around the axis has this value.

final class ESPExtremaCache: @unchecked Sendable {
    static let shared = ESPExtremaCache()
    private let lock = NSLock()
    private var kept: [(key: String, points: [Found])] = []

    /// `SurfaceExtrema.Point` without SIMD values.
    struct Found: Sendable { var isMaximum: Bool; var position: [Double]; var value: Double; var isRing: Bool; var atom: Int }

    static let kcal = 627.5095   // as analysis.densitySurface

    /// Runs on a worker thread. nil when cancelled.
    func points(_ d: EngineDocument, _ wf: Wavefunction, isovalue: Double, isCancelled: @escaping @Sendable () -> Bool, progress: GridProgress? = nil) -> [Found]? {
        let key = DensityGridCache.prefix(d.id, wf) + "\(isovalue)"
        lock.lock()
        let have = kept.first { $0.key == key }?.points
        lock.unlock()
        if let have { return have }
        guard let found = SurfaceExtrema.find(wf, isovalue: isovalue, isCancelled: isCancelled, progress: progress) else { return nil }
        let nuclei = WavefunctionSurfaces.atomPositions(wf)
        let map = WfnReport.atomMap(wf.atomicNumbers, nuclei: nuclei, molecule: d.molecule)
        let out = found.map { p in
            let near = nuclei.indices.min { simd_distance(nuclei[$0], p.position) < simd_distance(nuclei[$1], p.position) } ?? 0
            return Found(isMaximum: p.isMaximum, position: [p.position.x, p.position.y, p.position.z], value: p.value, isRing: p.isRing,
                         atom: map.indices.contains(near) ? map[near] ?? near : near)
        }
        lock.lock(); defer { lock.unlock() }
        kept.append((key, out))
        if kept.count > 8 { kept.removeFirst() }
        return out
    }

    static func lines(_ points: [Found], isovalue: Double, molecule m: Molecule) -> [String] {
        guard !points.isEmpty else { return [String(format: "no extrema at %.4g e/bohr³", isovalue)] }
        return [String(format: "electrostatic potential on the surface at %.4g e/bohr³", isovalue)] + points.map { p in
            let atom = m.atoms.indices.contains(p.atom) ? " near \(Elements.symbol(m.atoms[p.atom].atomicNumber))\(p.atom + 1)" : ""
            return String(format: "%@ %+.1f kcal/mol (%+.4f a.u.)%@%@", p.isMaximum ? "maximum" : "minimum", p.value * kcal, p.value, atom,
                          p.isRing ? ", a ring around the axis" : "")
        }
    }

    /// The wavefunction, or why there is none to use.
    static func wavefunction(_ d: EngineDocument) throws -> Wavefunction {
        guard let wf = d.wavefunction else {
            throw RPCError.notFound("no wavefunction: " + (WavefunctionDiagnostics.noSurfacesReason(d) ?? "open a .fchk, Molden or .wfn file"))
        }
        let missing = DensitySurface.missingOccupiedOrbitals(wf)
        if missing > 0 { throw RPCError.notFound(DensitySurface.Failure.missingOccupied(missing).description) }
        return wf
    }
}

extension Engine {
    func analysisESPExtrema(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let wf = try ESPExtremaCache.wavefunction(d)
        let iso = p.optDouble("isovalue") ?? 0.002
        guard iso > 0, iso < 1 else { throw RPCError.badRequest("isovalue: a number between 0 and 1") }
        let points = try await withProgress { prog in
            try await Offload.run(AsyncCapture((d, wf, iso, prog))) { input, cancelled -> [ESPExtremaCache.Found]? in
                let (d, wf, iso, prog) = input.value
                return ESPExtremaCache.shared.points(d, wf, isovalue: iso, isCancelled: { cancelled() || prog.isCancelled }, progress: prog)
            }
        }
        return obj(["isovalue": iso, "text": ESPExtremaCache.lines(points, isovalue: iso, molecule: d.molecule),
                    "points": JSON.array(points.map { obj(["kind": $0.isMaximum ? "max" : "min", "position": $0.position, "value": $0.value,
                                                           "kcal": $0.value * ESPExtremaCache.kcal, "ring": $0.isRing, "atom": $0.atom]) })])
    }
}
