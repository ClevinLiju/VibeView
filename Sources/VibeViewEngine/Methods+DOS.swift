import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// Density of states from the orbital energies, for the Orbitals tab (windows/renderer/src/dos.js).
//
//   analysis.dos {docId, fwhm? (eV, 0.3), shape? gaussian|lorentzian, xMin?, xMax?, points?, partial?: "element"|"atoms",
//                 atoms?: [0-based]}
//       -> {xMin, xMax, pointCount, groups: [label], hasShares, channels: [{spin: restricted|alpha|beta, states, homoEV, lumoEV,
//           totalB64, occupiedB64, partial: [yB64 per group]}]}
//
// y is in states/eV, both spins counted: a doubly occupied orbital is two states, so the area is the number of spin
// orbitals. `partial` splits every orbital by its Mulliken shares, which needs the wavefunction; "atoms" gives the atoms named
// and the rest.

extension Engine {
    func analysisDOS(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let fwhm = p.optDouble("fwhm") ?? 0.3
        guard fwhm >= 0.01, fwhm <= 20 else { throw RPCError.badRequest("fwhm: 0.01 to 20 eV") }
        guard let shape = LineShape(rawValue: p.optString("shape") ?? "gaussian") else { throw RPCError.badRequest("shape must be gaussian or lorentzian") }
        let points = min(20_000, max(100, p.optInt("points") ?? 1500))
        var range: ClosedRange<Double>? = nil
        if let lo = p.optDouble("xMin"), let hi = p.optDouble("xMax") {
            guard lo < hi, hi - lo < 1e6 else { throw RPCError.badRequest("xMin must be below xMax") }
            range = lo...hi
        }
        let split = p.optString("partial")
        guard split == nil || split == "element" || split == "atoms" else { throw RPCError.badRequest("partial must be element or atoms") }
        let atoms = try p.optInts("atoms") ?? []
        guard atoms.allSatisfy({ d.molecule.atoms.indices.contains($0) }) else { throw RPCError.badRequest("atoms: no such atom") }
        if split == "atoms", atoms.isEmpty { throw RPCError.badRequest("Select the atoms first.") }
        if split != nil, d.wavefunction == nil { throw RPCError.notFound("The parts by atom need a wavefunction (.fchk, Molden or .wfn file).") }
        let table = d.wavefunction.map(DensityOfStates.orbitalTable) ?? d.result?.orbitals ?? []
        guard table.contains(where: { $0.energy.isFinite }) else { throw RPCError.notFound("This document has no orbital energies.") }

        return try await Offload.run(AsyncCapture((d, table, fwhm, shape, points, range, split, atoms))) { input, cancelled -> JSON? in
            let (d, table, fwhm, shape, points, range, split, atoms) = input.value
            let channels = DensityOfStates.channels(table, fwhmEV: fwhm, shape: shape, rangeEV: range, pointCount: points)
            var groups: [Set<Int>] = [], labels: [String] = []
            if let split, let wf = d.wavefunction {
                if split == "element" {
                    for z in Set(wf.atomicNumbers).sorted(by: >) {
                        groups.append(Set(wf.atomicNumbers.indices.filter { wf.atomicNumbers[$0] == z })); labels.append(Elements.symbol(z))
                    }
                } else {
                    let map = WfnReport.atomMap(wf.atomicNumbers, nuclei: WavefunctionSurfaces.atomPositions(wf), molecule: d.molecule), chosen = Set(atoms)
                    let own = Set(map.indices.filter { map[$0].map(chosen.contains) ?? false })
                    groups = [own, Set(map.indices).subtracting(own)]
                    labels = [atoms.count == 1 ? "Selected atom" : "Selected atoms", "Other atoms"]
                }
            }
            let out: [JSON] = channels.map { c in
                let parts = groups.isEmpty ? [] : DensityOfStates.partial(d.wavefunction!, channel: c, groups: groups, fwhmEV: fwhm, shape: shape, isCancelled: cancelled)
                let n = table.filter { (c.spin == .beta) == ($0.spin == .beta) }.count
                return obj(["spin": c.spin.rawValue, "states": n * (c.spin == .restricted ? 2 : 1), "homoEV": c.homoEV, "lumoEV": c.lumoEV,
                            "totalB64": Binary.float32(c.total.points.map(\.y)), "occupiedB64": Binary.float32(c.occupied.points.map(\.y)),
                            "partial": parts.map { Binary.float32($0) }])
            }
            if cancelled() { return nil }
            return obj(["xMin": channels.first?.total.points.first?.x, "xMax": channels.first?.total.points.last?.x, "pointCount": points,
                        "groups": labels, "hasShares": d.wavefunction != nil, "channels": JSON.array(out)])
        }
    }
}
