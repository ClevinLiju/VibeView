import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// Localised orbitals (macOS OrbitalsView / AnalysisBridge.ensureLocalizedOrbitals): the occupied orbitals of one spin
// set rotated into bonds, lone pairs and cores, as intrinsic bond orbitals (MolAnalysis/IntrinsicBondOrbitals.swift,
// the default) or by Pipek–Mezey (OrbitalLocalization.swift). The virtual orbitals stay canonical.
//
//   analysis.localizedOrbitals {docId, spin?: alpha|beta, method?: ibo|pm}
//       -> {spin, method, methodUsed, note, orbitals: [{index (0-based, the localised wavefunction's orbital), label,
//            energy, energyEV, atoms: [{atom (0-based), population}]}], sweeps, converged, objectiveBefore, objectiveAfter,
//            occupiedCount}
//       When intrinsic orbitals can't be made (an element outside H–Kr) the Pipek–Mezey ones come back, with
//       methodUsed "pm" and the reason in `note`.
//   analysis.orbitalSurface {…, localized: true, method?} draws occupied orbital `orbital` of the localised set
//       (virtuals are the canonical ones).
//
// Computed once per document wavefunction, spin and method (cancellable, with request.progress), then cached.

enum LocalizationMethod: String, Sendable {
    case ibo, pm
    var title: String { self == .ibo ? "Intrinsic bond orbitals" : "Pipek–Mezey" }

    static func parse(_ s: String?) throws -> LocalizationMethod {
        guard let s else { return .ibo }
        guard let m = LocalizationMethod(rawValue: s) else { throw RPCError.badRequest("method must be ibo or pm") }
        return m
    }
}

final class LocalizedOrbitalStore: @unchecked Sendable {
    static let shared = LocalizedOrbitalStore()
    struct Entry {
        var result: OrbitalLocalization.Result
        var service: OrbitalSurfaceService
        var used: LocalizationMethod
        var note: String?
    }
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

    static func key(_ docId: String, _ wf: Wavefunction, beta: Bool, method: LocalizationMethod) -> String {
        DensityGridCache.prefix(docId, wf) + (beta ? "loc-b-" : "loc-a-") + method.rawValue
    }
}

extension Engine {
    /// The localised orbitals of a document's spin set, computed on first use.
    func localizedOrbitals(docId: String, beta: Bool, method: LocalizationMethod = .ibo) async throws -> LocalizedOrbitalStore.Entry {
        let d = try await store.get(docId)
        guard let wf = d.wavefunction else {
            throw RPCError.notFound("localised orbitals need a wavefunction (.fchk, Molden or .wfn file)")
        }
        let key = LocalizedOrbitalStore.key(docId, wf, beta: beta, method: method)
        if let e = LocalizedOrbitalStore.shared.get(key) { return e }
        let set = beta ? (wf.beta ?? wf.alpha) : wf.alpha
        let nOcc = beta ? min(wf.betaElectrons, set.orbitalCount) : min(set.occupiedCount, set.orbitalCount)
        if WavefunctionDiagnostics.missingOrbitals(set).contains(where: { $0 < nOcc }) {
            throw RPCError.notFound("the file does not print the coefficients of every occupied orbital, so they cannot be localised; open the .fchk or Molden file")
        }
        let (r, used, note) = try await withProgress { prog in
            try await Offload.run(AsyncCapture((wf, beta, method, prog))) { input, cancelled -> (OrbitalLocalization.Result, LocalizationMethod, String?)? in
                let (wf, beta, method, prog) = input.value
                let spin: WavefunctionSurfaces.Spin = beta ? .beta : .alpha
                let stop: @Sendable () -> Bool = { cancelled() || prog.isCancelled }
                var note: String? = nil
                if method == .ibo {
                    switch IntrinsicOrbitals.intrinsicBondOrbitals(wf, spin: spin, isCancelled: stop) {
                    case .success(let r): return (r, .ibo, nil)
                    case .failure(let f):
                        if stop() { return nil }
                        note = "Pipek–Mezey orbitals shown: \(f.description)."
                    }
                }
                return OrbitalLocalization.pipekMezey(wf, spin: spin, isCancelled: stop).map { ($0, .pm, note) }
            }
        }
        try Task.checkCancellation()
        let e = LocalizedOrbitalStore.Entry(result: r, service: OrbitalSurfaceService(wavefunction: r.wavefunction), used: used, note: note)
        LocalizedOrbitalStore.shared.put(key, e)
        return e
    }

    func analysisLocalizedOrbitals(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let spin = p.optString("spin") ?? "alpha"
        guard spin == "alpha" || spin == "beta" else { throw RPCError.badRequest("spin must be alpha or beta") }
        let method = try LocalizationMethod.parse(p.optString("method"))
        let e: LocalizedOrbitalStore.Entry
        do { e = try await localizedOrbitals(docId: docId, beta: spin == "beta", method: method) } catch is CancellationError { throw RPCError.cancelled }
        let r = e.result
        let list: [JSON] = r.orbitals.enumerated().map { k, o in
            obj(["index": k, "label": o.label, "energy": o.energy, "energyEV": o.energy * PhysConst.hartreeToEV,
                 "atoms": JSON.array(o.atoms.prefix(3).map { obj(["atom": $0.atom, "population": $0.population]) })])
        }
        return obj(["spin": spin, "method": method.rawValue, "methodUsed": e.used.rawValue, "note": e.note, "orbitals": JSON.array(list), "sweeps": r.sweeps, "converged": r.converged,
                    "objectiveBefore": r.objectiveBefore, "objectiveAfter": r.objectiveAfter, "occupiedCount": r.orbitals.count])
    }
}
