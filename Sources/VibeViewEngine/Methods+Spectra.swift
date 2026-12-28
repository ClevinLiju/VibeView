import Foundation
import MolCore
import MolIO
import MolAnalysis

// analysis.spectrum for the measurable spectra: ir, raman, vcd, uvvis and ecd, of one output or averaged over an
// ensemble of conformers (Methods+Ensemble.swift). The densities of states stay in Methods+Analysis.swift.
//
//   vcd    scale?, enantiomer?: bool -> y Δε in 1e-3 L mol⁻¹ cm⁻¹
//   ecd    axis?, shift? (eV added to every state), gauge?: "length" (default) | "velocity", enantiomer?: bool
//          -> y Δε in L mol⁻¹ cm⁻¹, plus {gauge, gauges: ["length", "velocity"]} (those the file gives)
//   uvvis  axis?, shift?
//   with ensemble: {…} the reply is the weighted mean, its sticks carry their weighted heights and `conformer` (position in
//          docIds), and it gains {ensemble: {…}, conformers: [{docId, yB64}]}: each conformer's own curve on the same x.

private struct SpectrumRequest {
    var kind: String
    var profile: LineShapeProfile
    var scale: Double
    var axis: SpectrumAxis
    var range: ClosedRange<Double>?
    var points: Int
    var shift: Double
    var velocity: Bool
    var enantiomer: Bool
    var excitationNM: Double?

    /// The excited states of `r` as this spectrum shows them.
    func states(_ r: CalculationResult?) -> [ExcitedState] { SpectrumBuilder.shifted(r?.excitedStates ?? [], by: shift) }

    /// One document's spectrum; throws `notFound` with what is missing.
    func spectrum(_ d: EngineDocument, range: ClosedRange<Double>?, normalised: Bool) throws -> Spectrum {
        let name = d.displayTitle
        switch kind {
        case "ir", "raman", "vcd":
            let modes = d.result?.normalModes ?? []
            guard !modes.isEmpty else { throw RPCError.notFound("\(name) has no vibrational modes") }
            let r = range ?? 0...4000
            if kind == "ir" { return SpectrumBuilder.ir(modes: modes, scale: scale, profile: profile, range: r, pointCount: points) }
            if kind == "vcd" {
                guard modes.contains(where: { $0.rotationalStrength != nil }) else {
                    throw RPCError.notFound("\(name) has no VCD rotational strengths (Gaussian: freq=VCD; ORCA: DOVCD true in %freq)")
                }
                return SpectrumBuilder.vcd(modes: modes, scale: scale, profile: profile, range: r, pointCount: points, enantiomer: enantiomer)
            }
            guard modes.contains(where: { $0.ramanActivity != nil }) else { throw RPCError.notFound("\(name) has no Raman activities") }
            return SpectrumBuilder.raman(modes: modes, scale: scale, profile: profile, range: r, pointCount: points,
                                         excitationNM: excitationNM, normalised: normalised)
        default:
            let st = states(d.result)
            guard !st.isEmpty else { throw RPCError.notFound("\(name) has no excited states") }
            if kind == "uvvis" { return SpectrumBuilder.uvVis(states: st, profile: profile, axis: axis, range: range, pointCount: points) }
            let strengths = st.map { velocity ? $0.rotatoryVelocity : $0.rotatoryLength }
            guard strengths.contains(where: { $0 != nil }) else {
                let other = st.contains { (velocity ? $0.rotatoryLength : $0.rotatoryVelocity) != nil }
                throw RPCError.notFound(other ? "\(name) has no rotatory strengths in the \(velocity ? "velocity" : "length") gauge, only in the other one"
                                              : "\(name) has no rotatory strengths")
            }
            let sign = enantiomer ? -1.0 : 1.0
            return SpectrumBuilder.ecd(states: st, rotatoryStrengths: strengths.map { sign * ($0 ?? 0) }, profile: profile, axis: axis,
                                       range: range, pointCount: points)
        }
    }
}

extension Engine {
    /// The gauges in which a result has rotatory strengths.
    static func rotatoryGauges(_ r: CalculationResult?) -> [String] {
        let st = r?.excitedStates ?? []
        return (st.contains { $0.rotatoryLength != nil } ? ["length"] : []) + (st.contains { $0.rotatoryVelocity != nil } ? ["velocity"] : [])
    }

    func spectrumReply(_ d: EngineDocument, kind: String, _ p: Params, scale: Double) async throws -> JSON {
        let vibrational = ["ir", "raman", "vcd"].contains(kind)
        guard scale > 0, scale < 10 else { throw RPCError.badRequest("scale must be positive") }
        var range: ClosedRange<Double>? = nil
        let lo = p.optDouble("xMin") ?? (vibrational ? 0 : nil), hi = p.optDouble("xMax") ?? (vibrational ? 4000 : nil)
        if let lo, let hi {
            if lo < hi { range = lo...hi } else if vibrational { throw RPCError.badRequest("xMin must be below xMax") }
        }
        let gauges = Engine.rotatoryGauges(d.result)
        let gauge = p.optString("gauge") ?? gauges.first ?? "length"
        guard ["length", "velocity"].contains(gauge) else { throw RPCError.badRequest("gauge must be length or velocity") }
        let shift = p.optDouble("shift") ?? 0
        guard abs(shift) <= 5 else { throw RPCError.badRequest("shift must be between −5 and 5 eV") }
        let q = SpectrumRequest(
            kind: kind,
            // Widths: cm⁻¹ for vibrations, eV for electronic states.
            profile: try spectrumProfile(p, defaultKind: vibrational ? .lorentzian : .gaussian, defaultFWHM: vibrational ? 10 : 0.3),
            scale: scale, axis: SpectrumAxis(rawValue: p.optString("axis") ?? "wavelengthNM") ?? .wavelengthNM, range: range,
            points: max(2, min(p.optInt("points") ?? (vibrational ? 2000 : 1000), 100_000)), shift: shift,
            velocity: gauge == "velocity", enantiomer: p.bool("enantiomer", default: false), excitationNM: p.optDouble("excitationNM"))
        // %Transmittance on request (Beer–Lambert, strongest band at `minimumPercent`, default 15 %T).
        let percent = kind == "ir" && p.optBool("transmittance") == true ? p.optDouble("minimumPercent") ?? 15 : nil
        let normalization = vibrational && kind != "vcd" ? "height" : "area"
        func finish(_ s: Spectrum, _ more: [String: JSON]) -> JSON {
            guard case .object(var o) = spectrumJSON(s, profile: q.profile, normalization: normalization, transmittance: percent != nil) else { return .null }
            o["kind"] = .string(kind)
            if kind == "ecd" { o["gauge"] = .string(gauge); o["gauges"] = JSON.array(gauges.map { .string($0) }) }
            for (k, v) in more { o[k] = v }
            return .object(o)
        }

        guard let e = p.optObject("ensemble") else {
            let s = try q.spectrum(d, range: q.range, normalised: true)
            return finish(percent.map { TransmittanceScale.transmittance(s, minimumPercent: $0) } ?? s, [:])
        }

        var ensemble = try await resolveEnsemble(e)
        let docs = ensemble.members.map(\.doc)
        // The spectra must come from one level of theory too (the energies may come from other files).
        try Engine.requireOneLevel(docs, what: "spectra", notes: &ensemble.notes)
        ensemble.notes = ensemble.notes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if !vibrational {
            let counts = Set(docs.map { $0.result?.excitedStates.count ?? 0 })
            if counts.count > 1 { ensemble.notes.append("The conformers have different numbers of excited states: the high-energy end of the mean is not balanced.") }
        }
        let common = q.range ?? SpectrumBuilder.range(of: docs.flatMap { q.states($0.result) }, axis: q.axis, profile: q.profile)
        var spectra = try docs.map { try q.spectrum($0, range: common, normalised: false) }
        guard let mean = ConformerEnsemble.average(spectra, weights: ensemble.weights) else { throw RPCError.badRequest("the spectra can't be averaged") }
        var average = mean.spectrum
        func rescale(_ f: (Double) -> Double) {
            for i in average.points.indices { average.points[i].y = f(average.points[i].y) }
            for i in average.sticks.indices { average.sticks[i].height = f(average.sticks[i].height) }
            for k in spectra.indices { for i in spectra[k].points.indices { spectra[k].points[i].y = f(spectra[k].points[i].y) } }
        }
        if let percent {
            // One Beer–Lambert scale for all, so that the single conformers compare with the mean.
            let mx = max(average.points.map(\.y).max() ?? 0, average.sticks.map(\.height).max() ?? 0)
            let t = TransmittanceScale(maxIntensity: mx, minimumPercent: percent)
            rescale(t.percent)
            average.yLabel = "Transmittance (%)"
        } else if kind == "raman", q.excitationNM != nil, let mx = average.sticks.map(\.height).max(), mx > 0 {
            rescale { $0 / mx }
        }
        let sticks: [JSON] = zip(average.sticks, mean.owners).map { s, k in
            obj(["x": s.x, "height": s.height, "label": s.label, "sourceIndex": s.sourceIndex, "conformer": k])
        }
        let conformers: [JSON] = zip(docs, spectra).map { d, s in obj(["docId": d.id, "yB64": Binary.float32(s.points.map(\.y))]) }
        return finish(average, ["sticks": .array(sticks), "ensemble": ensemble.json, "conformers": .array(conformers)])
    }
}
