import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// What each orbital is made of (macOS OrbitalMakeup.swift, MolAnalysis/OrbitalComposition.swift), for the orbital
// list's tooltips and the status line.
//
//   analysis.orbitalMakeup {docId, spin?: alpha|beta, localized?, method?: ibo|pm}
//       -> {spin, texts: ["O1 62 % p, H3 21 % s", …]}   one per orbital of the set, "" where the file has no coefficients
//
// Mulliken shares by atom with the angular momentum that dominates there. Computed once per wavefunction, spin and
// localisation method; cancellable.

final class OrbitalMakeupCache: @unchecked Sendable {
    static let shared = OrbitalMakeupCache()
    private let lock = NSLock()
    private var texts: [String: [String]] = [:]
    private var order: [String] = []

    func get(_ key: String) -> [String]? { lock.lock(); defer { lock.unlock() }; return texts[key] }

    func put(_ key: String, _ t: [String]) {
        lock.lock(); defer { lock.unlock() }
        if texts[key] == nil { order.append(key) }
        texts[key] = t
        while order.count > 12 { texts[order.removeFirst()] = nil }
    }
}

extension Engine {
    func analysisOrbitalMakeup(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let spin = p.optString("spin") ?? "alpha"
        guard spin == "alpha" || spin == "beta" else { throw RPCError.badRequest("spin must be alpha or beta") }
        let beta = spin == "beta"
        guard let file = try await store.get(docId).wavefunction else {
            throw RPCError.notFound("the make-up of orbitals needs a wavefunction (.fchk, Molden or .wfn file)")
        }
        var wf = file
        var key = DensityGridCache.prefix(docId, file) + "makeup-\(spin)"
        if p.bool("localized", default: false) {
            let e = try await localizedOrbitals(docId: docId, beta: beta, method: try LocalizationMethod.parse(p.optString("method")))
            wf = e.result.wavefunction
            key += "-" + e.used.rawValue
        }
        if let t = OrbitalMakeupCache.shared.get(key) { return obj(["spin": spin, "texts": t]) }
        let texts = try await Offload.run(AsyncCapture((wf, beta))) { input, cancelled -> [String]? in
            let (wf, beta) = input.value
            let shares = OrbitalComposition.shares(wf, spin: beta ? .beta : .alpha, isCancelled: cancelled)
            if cancelled() { return nil }
            return shares.map { OrbitalComposition.describe($0, atomicNumbers: wf.atomicNumbers) }
        }
        OrbitalMakeupCache.shared.put(key, texts)
        return obj(["spin": spin, "texts": texts])
    }
}
