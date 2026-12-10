import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// Pipek–Mezey localised orbitals (macOS 6dae04d OrbitalsView / AnalysisBridge.ensureLocalizedOrbitals): the occupied
// orbitals of one spin set rotated into bonds, lone pairs and cores (MolAnalysis/OrbitalLocalization.swift). The
// virtual orbitals stay canonical.
//
//   analysis.localizedOrbitals {docId, spin?: alpha|beta}
//       -> {spin, orbitals: [{index (0-based, the localised wavefunction's orbital), label, energy, energyEV,
//            atoms: [{atom (0-based), population}]}], sweeps, converged, objectiveBefore, objectiveAfter, occupiedCount}
//   analysis.orbitalSurface {…, localized: true} draws occupied orbital `orbital` of the localised set (virtuals are the
//       canonical ones).
//
// Computed once per document wavefunction and spin (cancellable, with request.progress), then cached.
// Console: `orbital localised [on|off]`, `orbital canonical` (StandardCommands.swift) send the view change
// `orbital: {localized: bool}`.

final class LocalizedOrbitalStore: @unchecked Sendable {
    static let shared = LocalizedOrbitalStore()
    struct Entry { var result: OrbitalLocalization.Result; var service: OrbitalSurfaceService }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    func get(_ key: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return entries[key] }

    func put(_ key: String, _ e: Entry) {
        lock.lock(); defer { lock.unlock() }
        if entries[key] == nil { order.append(key) }
        entries[key] = e
        while order.count > 8 { entries[order.removeFirst()] = nil }
    }

    static func key(_ docId: String, _ wf: Wavefunction, beta: Bool) -> String {
        DensityGridCache.prefix(docId, wf) + (beta ? "loc-b" : "loc-a")
    }
}

extension Engine {
    /// The Pipek–Mezey result for a document's spin set, computed on first use.
    func localizedOrbitals(docId: String, beta: Bool) async throws -> LocalizedOrbitalStore.Entry {
        let d = try await store.get(docId)
        guard let wf = d.wavefunction else {
            throw RPCError.notFound("localised orbitals need a wavefunction (.fchk, Molden or .wfn file)")
        }
        let key = LocalizedOrbitalStore.key(docId, wf, beta: beta)
        if let e = LocalizedOrbitalStore.shared.get(key) { return e }
        let set = beta ? (wf.beta ?? wf.alpha) : wf.alpha
        let nOcc = beta ? min(wf.betaElectrons, set.orbitalCount) : min(set.occupiedCount, set.orbitalCount)
        if WavefunctionDiagnostics.missingOrbitals(set).contains(where: { $0 < nOcc }) {
            throw RPCError.notFound("the file does not print the coefficients of every occupied orbital, so they cannot be localised; open the .fchk or Molden file")
        }
        let r = try await withProgress { prog in
            try await Offload.run(AsyncCapture((wf, beta, prog))) { input, cancelled -> OrbitalLocalization.Result? in
                let (wf, beta, prog) = input.value
                return OrbitalLocalization.pipekMezey(wf, spin: beta ? .beta : .alpha, isCancelled: { cancelled() || prog.isCancelled })
            }
        }
        try Task.checkCancellation()
        let e = LocalizedOrbitalStore.Entry(result: r, service: OrbitalSurfaceService(wavefunction: r.wavefunction))
        LocalizedOrbitalStore.shared.put(key, e)
        return e
    }

    func analysisLocalizedOrbitals(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let spin = p.optString("spin") ?? "alpha"
        guard spin == "alpha" || spin == "beta" else { throw RPCError.badRequest("spin must be alpha or beta") }
        let r: OrbitalLocalization.Result
        do { r = try await localizedOrbitals(docId: docId, beta: spin == "beta").result } catch is CancellationError { throw RPCError.cancelled }
        let list: [JSON] = r.orbitals.enumerated().map { k, o in
            obj(["index": k, "label": o.label, "energy": o.energy, "energyEV": o.energy * PhysConst.hartreeToEV,
                 "atoms": JSON.array(o.atoms.prefix(3).map { obj(["atom": $0.atom, "population": $0.population]) })])
        }
        return obj(["spin": spin, "orbitals": JSON.array(list), "sweeps": r.sweeps, "converged": r.converged,
                    "objectiveBefore": r.objectiveBefore, "objectiveAfter": r.objectiveAfter, "occupiedCount": r.orbitals.count])
    }
}
