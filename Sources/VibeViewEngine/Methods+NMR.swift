import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolCommand

// NMR tab (macOS 8e4b2b9 NMRView.swift): chemical shifts δ = σ_ref − σ from the shieldings a Gaussian / ORCA output
// carries (CalculationResult.nmr), reference sets, equivalent-nuclei averaging and first-order multiplets from the
// J couplings. The science is in MolAnalysis/NMRShifts.swift; the front end draws the Lorentzian curve itself.
//
//   analysis.nmr {docId, referenceId?, reference?: {"<Z>": σ_ref}, equivalence?: none|methyl|topological,
//                 multiplets?: bool, protonMHz?,
//                 ensemble?: {docIds, basis?, …}: σ and J of every nucleus averaged over the conformers (Methods+Ensemble.swift)}
//     -> {hasNMR, levelOfTheory, method, couplingCount, atomsMatch, elements: [{element, symbol, label, referenceCompound,
//         xi, abundance}], referenceSets: [{id, title, note, values}], bestReferenceId, referenceId, reference: {"<Z>": σ},
//         equivalence, signals: [{index, element, atoms, sigma, delta, count}], entries: [{atom, element, sigma, delta,
//         signal}], spectra: {"<Z>": {lines: [{delta, intensity, signal}], range: [lo, hi], multiplets: [{signal, pattern,
//         constants, label}], strong: [{a, b, ratio}]}}, ensemble?}. `strong`: pairs of signals with Δν < 10 J, whose real
//         pattern is not first order.
//   analysis.nmrCompare {docId, element, text, referenceId?, reference?, equivalence?, ensemble?}
//     -> {pairs: [{signal, atoms, measured, computed, scaled, assigned}], raw: {mae, rmsd, max}, scaled, slope, intercept, r2}:
//     measured shifts typed by the user against the computed ones (MolAnalysis/NMRComparison.swift).
//   analysis.nmrReference {path} -> {id, title, note, values, levelOfTheory, count}: the mean σ per element of a
//     reference calculation (e.g. TMS at the same level), for use as `reference`.
//
// Console: `nmr [H|C|N|F|P|Si] [labels|off]` (NMRCommand.swift) -> ViewChange `nmr: {element?, labels?: {"<atom>": "δ"},
// labelsOff?}`.

enum NMRPayload {
    static func valuesJSON(_ v: [Int: Double]) -> JSON {
        .object(Dictionary(uniqueKeysWithValues: v.map { (String($0.key), JSON.number($0.value)) }))
    }

    static func setJSON(_ s: NMRReferenceSet) -> JSON {
        obj(["id": s.id, "title": s.title, "note": s.note, "values": valuesJSON(s.values)])
    }

    /// The geometry the shieldings belong to: the result's last step when its atoms match, else the document's.
    static func molecule(_ d: EngineDocument, _ n: NMRData) -> Molecule? {
        func fits(_ m: Molecule) -> Bool {
            n.shieldings.allSatisfy { $0.atomIndex < m.atoms.count && m.atoms[$0.atomIndex].atomicNumber == $0.element }
        }
        if let m = d.result?.steps.last, fits(m) { return m }
        return fits(d.molecule) ? d.molecule : nil
    }

    static func atomsMatch(_ d: EngineDocument, _ n: NMRData) -> Bool {
        let m = d.molecule
        return n.shieldings.allSatisfy { $0.atomIndex < m.atoms.count && m.atoms[$0.atomIndex].atomicNumber == $0.element }
    }

    /// δ labels (signal shift, equivalent nuclei averaged) by atom index, as the macOS "Show δ as Labels" button.
    static func labels(_ t: NMRShiftTable) -> [Int: String] {
        var map: [Int: String] = [:]
        for e in t.entries { if let d = t.signals[e.signal].delta { map[e.atomIndex] = String(format: "%.2f", d) } }
        return map
    }
}

extension Engine {
    func analysisNMR(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        guard var n = d.result?.nmr, !n.shieldings.isEmpty else {
            return obj(["hasNMR": false, "elements": [JSON](), "signals": [JSON](), "entries": [JSON](),
                        "referenceSets": NMRReferenceSet.builtIn.map(NMRPayload.setJSON), "spectra": JSON.object([:])])
        }
        var ensemble: Ensemble? = nil
        if let e = p.optObject("ensemble") {
            let r = try await averagedNMR(d, e)
            n = r.data; ensemble = r.ensemble
        }
        let (best, refID, values, eq) = try nmrSettings(p, n)
        let multiplets = p.bool("multiplets", default: true)
        let mhz = p.optDouble("protonMHz") ?? 400
        guard mhz > 0 && mhz < 10_000 else { throw RPCError.badRequest("protonMHz: a spectrometer frequency in MHz") }

        let t = NMRShiftTable(shieldings: n.shieldings, molecule: NMRPayload.molecule(d, n), reference: values, equivalence: eq)
        var spectra: [String: JSON] = [:]
        for z in n.elements {
            let m = NMRSpectrum.multiplets(t, element: z, couplings: multiplets ? n.couplings : [], protonMHz: mhz,
                                           molecule: NMRPayload.molecule(d, n))
            let lines = m.flatMap(\.lines)
            let r = NMRSpectrum.defaultRange(element: z, lines: lines)
            spectra[String(z)] = obj(["lines": JSON.array(lines.map { obj(["delta": $0.delta, "intensity": $0.intensity, "signal": $0.signal]) }),
                                      "range": [r.lowerBound, r.upperBound],
                                      "multiplets": JSON.array(m.map { obj(["signal": $0.signal, "pattern": $0.pattern, "constants": $0.constants, "label": $0.label]) }),
                                      "strong": JSON.array(NMRSpectrum.stronglyCoupled(m, in: t, element: z, protonMHz: mhz).map {
                                          obj(["a": $0.a, "b": $0.b, "ratio": $0.ratio])
                                      })])
        }
        return obj([
            "hasNMR": true, "levelOfTheory": n.levelOfTheory, "method": n.method, "couplingCount": n.couplings.count,
            "atomsMatch": NMRPayload.atomsMatch(d, n),
            "elements": JSON.array(n.elements.map { z in
                let iso = NMRIsotope.forElement(z)
                return obj(["element": z, "symbol": Elements.symbol(z), "label": iso.label, "referenceCompound": iso.referenceCompound,
                            "xi": iso.xi, "abundance": iso.abundance])
            }),
            "referenceSets": NMRReferenceSet.builtIn.map(NMRPayload.setJSON),
            "bestReferenceId": best.id, "referenceId": refID ?? best.id, "reference": NMRPayload.valuesJSON(values),
            "equivalence": eq.rawValue,
            "signals": JSON.array(t.signals.enumerated().map { k, s in
                obj(["index": k, "element": s.element, "atoms": s.atoms, "sigma": s.sigma, "delta": s.delta, "count": s.count])
            }),
            "entries": JSON.array(t.entries.map { e in
                obj(["atom": e.atomIndex, "element": e.element, "sigma": e.sigma, "delta": e.delta, "signal": e.signal])
            }),
            "spectra": JSON.object(spectra), "ensemble": ensemble?.json,
        ])
    }

    /// The reference values and the grouping of nuclei a request asks for.
    private func nmrSettings(_ p: Params, _ n: NMRData) throws -> (best: NMRReferenceSet, id: String?, values: [Int: Double], equivalence: NMREquivalence) {
        let best = NMRReferenceSet.bestMatch(levelOfTheory: n.levelOfTheory)
        let refID = p.optString("referenceId")
        var values: [Int: Double]
        if let id = refID {
            values = NMRReferenceSet.builtIn.first { $0.id == id }?.values ?? [:]   // other ids: `reference` carries them
        } else {
            values = best.values
        }
        if let o = p["reference"]?.objectValue {
            for (k, v) in o {
                guard let z = Int(k), (1...118).contains(z) else { throw RPCError.badRequest("reference: keys are atomic numbers") }
                if let x = v.doubleValue, x.isFinite { values[z] = x } else if v.isNull { values[z] = nil }
            }
        }
        let eqName = p.optString("equivalence") ?? NMREquivalence.topological.rawValue
        guard let eq = NMREquivalence(rawValue: eqName) else { throw RPCError.badRequest("equivalence: none, methyl or topological") }
        return (best, refID, values, eq)
    }

    func analysisNMRCompare(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        guard var n = d.result?.nmr, !n.shieldings.isEmpty else { throw RPCError.notFound("no NMR shieldings in this result") }
        if let e = p.optObject("ensemble") { n = try await averagedNMR(d, e).data }
        let z = try p.int("element"), text = try p.string("text")
        guard text.utf8.count < 200_000 else { throw RPCError.badRequest("too much text") }
        let set = try nmrSettings(p, n)
        let m = NMRPayload.molecule(d, n)
        let t = NMRShiftTable(shieldings: n.shieldings, molecule: m, reference: set.values, equivalence: set.equivalence)
        let c: NMRComparison
        do {
            c = try NMRComparison(measured: try NMRComparison.parse(text, elements: (m ?? d.molecule).atoms.map(\.atomicNumber)), table: t, element: z)
        } catch let e as NMRComparison.Problem { throw RPCError.badRequest(e.description) }
        func stats(_ s: NMRComparison.Statistics?) -> JSON { s.map { obj(["mae": $0.mae, "rmsd": $0.rmsd, "max": $0.maximum]) } ?? .null }
        return obj(["pairs": JSON.array(c.pairs.map { obj(["signal": $0.signal, "atoms": $0.atoms, "measured": $0.measured, "computed": $0.computed,
                                                           "scaled": $0.scaled, "assigned": $0.assigned]) }),
                    "raw": stats(c.raw), "scaled": stats(c.scaled), "slope": c.slope, "intercept": c.intercept, "r2": c.r2])
    }

    /// The shieldings and couplings averaged over the conformers of `e`, in the atom order of `d`.
    private func averagedNMR(_ d: EngineDocument, _ e: Params) async throws -> (data: NMRData, ensemble: Ensemble) {
        var ensemble = try await resolveEnsemble(e)
        let docs = ensemble.members.map(\.doc)
        var sets: [NMRData] = []
        for m in docs {
            guard let n = m.result?.nmr, !n.shieldings.isEmpty else { throw RPCError.notFound("\(m.displayTitle) has no NMR shieldings") }
            // Averages are per nucleus, so atom 5 has to be the same atom in every file.
            guard let g = NMRPayload.molecule(m, n), let own = d.result?.nmr.flatMap({ NMRPayload.molecule(d, $0) }),
                  ConformerEnsemble.sameAtomOrder(own, g) else {
                throw RPCError.badRequest("\(m.displayTitle) lists its atoms in another order than \(d.displayTitle), so their shieldings can't be averaged atom by atom")
            }
            sets.append(n)
        }
        try Engine.requireOneLevel(docs, what: "shieldings", notes: &ensemble.notes)
        ensemble.notes = ensemble.notes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if Set(sets.map(\.couplings.isEmpty)).count > 1 {
            ensemble.notes.append("Only some of the conformers have J couplings, so the mean has none.")
            for k in sets.indices { sets[k].couplings = [] }
        }
        guard let mean = ConformerEnsemble.average(sets, weights: ensemble.weights) else {
            throw RPCError.badRequest("the conformers have no shieldings in common")
        }
        return (mean, ensemble)
    }

    func analysisNMRReference(_ p: Params) async throws -> JSON {
        let path = try p.string("path")
        let url = URL(fileURLWithPath: path)
        let f = try MolecularFileLoader.load(url: url)
        guard let n = f.result?.nmr, !n.shieldings.isEmpty else {
            throw RPCError.badRequest("\(url.lastPathComponent) has no NMR shieldings")
        }
        let set = NMRReferenceSet.fromCalculation(n, title: url.deletingPathExtension().lastPathComponent)
        return obj(["id": set.id, "title": set.title, "note": set.note, "values": NMRPayload.valuesJSON(set.values),
                    "levelOfTheory": n.levelOfTheory, "count": n.shieldings.count])
    }
}

// MARK: - console `nmr`

extension EngineCommandContext: NMRCommandHost {
    func showNMR(element: Int?, labels: Bool?) throws -> String {
        guard let n = doc.result?.nmr, !n.shieldings.isEmpty else { throw CommandError("no NMR shieldings in this result") }
        if labels == false { nmrDisplay = obj(["labelsOff": true]); return "NMR labels off" }
        let ref = NMRReferenceSet.bestMatch(levelOfTheory: n.levelOfTheory)
        let t = NMRShiftTable(shieldings: n.shieldings, molecule: NMRPayload.molecule(doc, n), reference: ref.values, equivalence: .topological)
        var o: [String: (any JSONConvertible)?] = ["element": element]
        if labels == true {
            guard NMRPayload.atomsMatch(doc, n) else { throw CommandError("the shieldings don't belong to the structure shown") }
            o["labels"] = JSON.object(Dictionary(uniqueKeysWithValues: NMRPayload.labels(t).map { (String($0.key), JSON.string($0.value)) }))
        }
        nmrDisplay = obj(o)
        var lines = ["reference: \(ref.title)" + (n.levelOfTheory.map { ", shieldings at \($0)" } ?? "")]
        for s in t.signals where element == nil || s.element == element {
            let atoms = s.atoms.map { "\($0 + 1)" }.joined(separator: ",")
            lines.append("\(NMRIsotope.forElement(s.element).label) " + (s.delta.map { String(format: "δ %.2f", $0) } ?? "δ –")
                         + String(format: " (σ %.2f) ×%d  atoms %@", s.sigma, s.count, atoms))
        }
        return lines.joined(separator: "\n")
    }
}
