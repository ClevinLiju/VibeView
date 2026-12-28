import Foundation
import MolCore
import MolIO
import MolAnalysis

// Conformer ensembles over the open documents: Boltzmann populations and population-weighted spectra. The rules and the
// averages are in MolAnalysis/ConformerEnsemble.swift.
//
//   ensemble = {docIds: [id] (2 or more), basis?: "auto"|"G"|"E", temperature?, pressure?, frequencyScale?, quasiRRHO?}
//   analysis.populations {ensemble…} -> {basis, temperature, rows: [{docId, name, energy, relativeKcal, population,
//       level, imaginary, energyFrom?}] (in the order of docIds), notes: [string]}
//   analysis.spectrum {docId, kind, …, ensemble} and analysis.nmr {docId, …, ensemble}: see docs/WINDOWS_PROTOCOL.md.
//
// "G": E + the Gibbs correction at the temperature (as Results ▸ Summary computes it); "E": electronic energies;
// "auto": G when every conformer has frequencies. An output without what is needed (a TD-DFT or NMR single point) takes
// its energy from another open document with the same geometry (0.02 Å) that has it. Outputs of different molecules,
// stereoisomers or levels of theory are refused.

struct EnsembleMember {
    var doc: EngineDocument
    var energy: Double          // Hartree, the one the weight comes from
    var population: Double
    var level: String?          // of the energy
    var imaginary: Int
    var energyFrom: EngineDocument?
}

struct Ensemble {
    var members: [EnsembleMember]
    var basis: String
    var temperature: Double
    var notes: [String]
    var weights: [Double] { members.map(\.population) }

    var json: JSON {
        let lowest = members.map(\.energy).min() ?? 0
        return obj(["basis": basis, "temperature": temperature, "notes": notes,
                    "rows": JSON.array(members.map { m in
                        obj(["docId": m.doc.id, "name": m.doc.displayTitle, "energy": m.energy,
                             "relativeKcal": (m.energy - lowest) * PhysConst.hartreeToKcalMol, "population": m.population,
                             "level": m.level, "imaginary": m.imaginary, "energyFrom": m.energyFrom?.displayTitle])
                    })])
    }
}

extension Engine {
    /// Electronic energy for thermochemistry and populations: the ground state's, also for an ORCA TD-DFT output, whose final
    /// energy is that of the excited root.
    static func electronicEnergy(_ r: CalculationResult) -> Double? {
        if let e = r.extras?.thermochemistry?.electronicEnergy { return e }
        if let e = r.extras?.finalEnergy { return e - (r.extras?.excitationInFinalEnergy ?? 0) }
        return r.energies.last
    }

    static func thermo(_ d: EngineDocument, _ p: Params) throws -> ThermoResult {
        guard let r = d.result, !r.normalModes.isEmpty else { throw RPCError.notFound("thermochemistry needs vibrational frequencies") }
        guard let e = electronicEnergy(r) else { throw RPCError.notFound("thermochemistry needs an electronic energy") }
        let geom = d.resultGeometry
        let T = p.optDouble("temperature") ?? 298.15
        let P = p.optDouble("pressure") ?? 1
        guard T > 0, P > 0 else { throw RPCError.badRequest("temperature and pressure must be positive") }
        let input = ThermoInput(molecule: geom, frequencies: r.normalModes.map(\.frequency), electronicEnergy: e,
                                symmetryNumber: p.optInt("symmetryNumber"), multiplicity: geom.multiplicity)
        return Thermochemistry.compute(input, temperature: T, pressure: P, frequencyScale: p.optDouble("frequencyScale") ?? 1,
                                       quasiRRHO: p.bool("quasiRRHO", default: false) ? QuasiRRHO() : nil)
    }

    /// Method, basis set and solvent, to tell levels of theory apart; nil when the file doesn't say.
    static func levelLabel(_ d: EngineDocument) -> String? {
        guard let i = d.result?.extras?.info, let l = i.levelOfTheory else { return nil }
        return i.solvationModel == nil ? l : "\(l), \(i.solvationLabel)"
    }

    /// Resolves `ensemble`: checks that the documents belong together and works out their populations.
    func resolveEnsemble(_ p: Params) async throws -> Ensemble {
        guard let raw = p["docIds"]?.arrayValue else { throw RPCError.badRequest("ensemble: docIds is missing") }
        let ids = raw.compactMap(\.stringValue)
        guard ids.count == raw.count, Set(ids).count == ids.count else { throw RPCError.badRequest("docIds must be different documents") }
        guard ids.count >= 2 else { throw RPCError.badRequest("A conformer average needs at least two open conformers") }
        guard ids.count <= 500 else { throw RPCError.badRequest("A conformer average takes at most 500 documents") }
        let wanted = p.optString("basis") ?? "auto"
        guard ["auto", "G", "E"].contains(wanted) else { throw RPCError.badRequest("basis must be auto, G or E") }
        var docs: [EngineDocument] = []
        for id in ids { docs.append(try await store.get(id)) }
        let geometries = docs.map(\.resultGeometry)
        for k in docs.indices.dropFirst() {
            guard let d = ConformerEnsemble.difference(geometries[0], geometries[k]) else { continue }
            let a = docs[0].displayTitle, b = docs[k].displayTitle
            switch d {
            case .formula: throw RPCError.badRequest("\(a) is \(geometries[0].formula) and \(b) is \(geometries[k].formula): only conformers of one molecule can be averaged")
            case .charge: throw RPCError.badRequest("\(a) and \(b) have different charges, so they are not conformers of one molecule")
            case .multiplicity: throw RPCError.badRequest("\(a) and \(b) have different spin multiplicities, so they are not conformers of one molecule")
            case .connectivity: throw RPCError.badRequest("\(a) and \(b) are isomers (their atoms are bonded differently), not conformers")
            case .configuration: throw RPCError.badRequest("\(a) and \(b) are different stereoisomers, not conformers: their configurations differ")
            }
        }

        // Where each conformer's energy comes from: its own file, or another open one with the same geometry.
        let others = await store.all().filter { d in d.result != nil && !ids.contains(d.id) }
        func hasModes(_ d: EngineDocument) -> Bool { !(d.result?.normalModes.isEmpty ?? true) && hasEnergy(d) }
        func hasEnergy(_ d: EngineDocument) -> Bool { d.result.flatMap(Engine.electronicEnergy) != nil }
        func twin(_ k: Int, _ ok: (EngineDocument) -> Bool) -> EngineDocument? {
            others.first { o in
                guard ok(o) else { return false }
                let g = o.resultGeometry
                guard g.charge == geometries[k].charge, let r = ConformerEnsemble.rmsd(g, geometries[k]) else { return false }
                return r < 0.02
            }
        }
        func sources(_ ok: @escaping (EngineDocument) -> Bool) -> [EngineDocument?] {
            docs.indices.map { ok(docs[$0]) ? docs[$0] : twin($0, ok) }
        }
        var basis = wanted == "E" ? "E" : "G"
        var from = sources(basis == "G" ? hasModes : hasEnergy)
        if basis == "G", let k = from.firstIndex(where: { $0 == nil }) {
            if wanted == "G" {
                throw RPCError.badRequest("Free energies need frequencies: open the frequency output of \(docs[k].displayTitle) as well, or weight by E")
            }
            basis = "E"
            from = sources(hasEnergy)
        }
        if let k = from.firstIndex(where: { $0 == nil }) { throw RPCError.badRequest("\(docs[k].displayTitle) has no energy, so it has no population") }
        let energySources = from.compactMap { $0 }

        var notes: [String] = []
        try Engine.requireOneLevel(energySources, what: "energies", notes: &notes)
        let energies = try energySources.map { d in basis == "G" ? try Engine.thermo(d, p).sumG : Engine.electronicEnergy(d.result!)! }
        let T = p.optDouble("temperature") ?? 298.15
        guard T > 0 else { throw RPCError.badRequest("temperature must be positive") }
        let populations = ConformerEnsemble.populations(energies: energies, temperature: T)
        let members = docs.indices.map { k -> EnsembleMember in
            let s = energySources[k]
            return EnsembleMember(doc: docs[k], energy: energies[k], population: populations[k], level: Engine.levelLabel(s),
                                  imaginary: s.result!.normalModes.filter { $0.frequency < 0 }.count, energyFrom: s.id == docs[k].id ? nil : s)
        }
        for m in members where m.imaginary > 0 {
            notes.append("\(m.doc.displayTitle) has \(m.imaginary) imaginary frequenc\(m.imaginary == 1 ? "y" : "ies"): it is not a minimum.")
        }
        // The same minimum reached twice would count twice (mirror images of a conformer are two, and stay).
        if docs.count <= 60 {
            for a in docs.indices { for b in docs.indices where b > a && abs(energies[a] - energies[b]) < 1e-4 {
                if let r = ConformerEnsemble.rmsd(geometries[a], geometries[b]), r < 0.05 {
                    notes.append("\(docs[a].displayTitle) and \(docs[b].displayTitle) are the same conformer (RMSD \(String(format: "%.3f", r)) Å): it counts twice.")
                }
            } }
        }
        return Ensemble(members: members, basis: basis, temperature: T, notes: notes)
    }

    /// Refuses documents at different levels of theory; files that don't state theirs only give a note.
    static func requireOneLevel(_ docs: [EngineDocument], what: String, notes: inout [String]) throws {
        let levels = docs.map(levelLabel)
        if let k = levels.firstIndex(where: { $0 != nil }), let other = levels.firstIndex(where: { $0 != nil && $0 != levels[k] }) {
            throw RPCError.badRequest("The \(what) are at different levels of theory (\(docs[k].displayTitle): \(levels[k]!); \(docs[other].displayTitle): \(levels[other]!)), so they can't be weighted against each other")
        }
        let unknown = levels.indices.filter { levels[$0] == nil }
        if !unknown.isEmpty {
            notes.append("No level of theory found in \(unknown.map { docs[$0].displayTitle }.joined(separator: ", ")): check that it is the same for all.")
        }
    }

    func analysisPopulations(_ p: Params) async throws -> JSON { try await resolveEnsemble(p).json }
}
