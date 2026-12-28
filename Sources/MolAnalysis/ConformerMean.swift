import Foundation
import MolCore

/// Which open calculations are averaged and with what weights: checks that they are conformers of one molecule at one level
/// of theory and works out their Boltzmann populations. The averages themselves are in ConformerEnsemble.swift.
public struct ConformerMean: Sendable, Equatable {
    public enum Basis: String, Sendable, CaseIterable, Codable, Identifiable {
        case auto, gibbs, electronic
        public var id: String { rawValue }
        public var title: String { switch self { case .auto: "G, else E"; case .gibbs: "Free energy G"; case .electronic: "Electronic energy E" } }
    }

    /// One open calculation.
    public struct Source: Sendable {
        public var id: Int
        public var name: String
        /// The geometry its energy and spectra belong to, with charge and multiplicity.
        public var geometry: Molecule
        public var result: CalculationResult
        public init(id: Int, name: String, geometry: Molecule, result: CalculationResult) {
            self.id = id; self.name = name; self.geometry = geometry; self.result = result
        }
        /// Method, basis set and solvent; nil when the file doesn't say.
        var level: String? {
            guard let i = result.extras?.info, let l = i.levelOfTheory else { return nil }
            return i.solvationModel == nil ? l : "\(l), \(i.solvationLabel)"
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public var id: Int
        public var name: String
        /// Hartree: what the weight comes from.
        public var energy: Double
        public var relativeKcal: Double
        public var population: Double
        public var level: String?
        /// Another open file with the same geometry gave the energy.
        public var energyFrom: String?
    }

    public struct Refusal: Error, Equatable, Sendable, CustomStringConvertible { public var description: String }

    /// In the order of the members.
    public var rows: [Row]
    /// "G" or "E".
    public var symbol: String
    public var temperature: Double
    public var notes: [String]
    public var weights: [Double] { rows.map(\.population) }

    /// `others`: further open calculations, which can lend their energy to a member with the same geometry (a TD-DFT or NMR
    /// single point on an optimised structure).
    public static func resolve(_ members: [Source], others: [Source], basis wanted: Basis, conditions: ThermoConditions) throws -> ConformerMean {
        func refuse(_ s: String) -> Refusal { Refusal(description: s) }
        guard members.count >= 2 else { throw refuse("choose at least two conformers") }
        let a = members[0]
        for b in members.dropFirst() {
            switch ConformerEnsemble.difference(a.geometry, b.geometry) {
            case nil: continue
            case .formula: throw refuse("\(a.name) is \(a.geometry.formula) and \(b.name) is \(b.geometry.formula)")
            case .charge: throw refuse("\(a.name) and \(b.name) have different charges")
            case .multiplicity: throw refuse("\(a.name) and \(b.name) have different spin multiplicities")
            case .connectivity: throw refuse("\(a.name) and \(b.name) are isomers, not conformers: their atoms are bonded differently")
            case .configuration: throw refuse("\(a.name) and \(b.name) are different stereoisomers, not conformers")
            }
        }
        func gibbs(_ s: Source) -> Double? { conditions.evaluate(s.result, geometry: s.geometry)?.sumG }
        func electronic(_ s: Source) -> Double? { s.result.groundStateEnergy }
        func energies(_ of: (Source) -> Double?) -> [(source: Source, value: Double)?] {
            members.map { m in
                if let e = of(m) { return (m, e) }
                for o in others where o.geometry.charge == m.geometry.charge {
                    guard let e = of(o), let r = ConformerEnsemble.rmsd(o.geometry, m.geometry), r < 0.02 else { continue }
                    return (o, e)
                }
                return nil
            }
        }
        var symbol = wanted == .electronic ? "E" : "G"
        var found = symbol == "G" ? energies(gibbs) : energies(electronic)
        if symbol == "G", let k = found.firstIndex(where: { $0 == nil }) {
            if wanted == .gibbs { throw refuse("free energies need frequencies: open the frequency output of \(members[k].name) too, or weight by E") }
            symbol = "E"
            found = energies(electronic)
        }
        if let k = found.firstIndex(where: { $0 == nil }) { throw refuse("\(members[k].name) has no energy, so it has no population") }
        let from = found.compactMap { $0 }

        var notes: [String] = []
        for (list, what) in [(from.map(\.source), "energies"), (members, "spectra")] {
            let levels = list.map(\.level)
            if let k = levels.firstIndex(where: { $0 != nil }), let j = levels.firstIndex(where: { $0 != nil && $0 != levels[k] }) {
                throw refuse("the \(what) are at different levels of theory (\(list[k].name): \(levels[k]!); \(list[j].name): \(levels[j]!))")
            }
            let unknown = list.filter { $0.level == nil }.map(\.name)
            if !unknown.isEmpty {
                let note = "No level of theory found in \(unknown.joined(separator: ", ")): check that it is the same for all."
                if !notes.contains(note) { notes.append(note) }
            }
        }
        let values = from.map(\.value), lowest = values.min() ?? 0
        let p = ConformerEnsemble.populations(energies: values, temperature: conditions.temperature)
        let rows = members.indices.map { k in
            Row(id: members[k].id, name: members[k].name, energy: values[k], relativeKcal: (values[k] - lowest) * PhysConst.hartreeToKcalMol,
                population: p[k], level: from[k].source.level, energyFrom: from[k].source.id == members[k].id ? nil : from[k].source.name)
        }
        for (m, f) in zip(members, from) {
            let n = f.source.result.normalModes.filter { $0.frequency < 0 }.count
            if n > 0 { notes.append("\(m.name) has \(n) imaginary frequenc\(n == 1 ? "y" : "ies"): it is not a minimum.") }
        }
        // The same minimum reached twice would count twice (mirror images of a conformer are two, and stay).
        if members.count <= 60 {
            for i in members.indices { for j in members.indices where j > i && abs(values[i] - values[j]) < 1e-4 {
                if let r = ConformerEnsemble.rmsd(members[i].geometry, members[j].geometry), r < 0.05 {
                    notes.append("\(members[i].name) and \(members[j].name) are the same conformer: it counts twice.")
                }
            } }
        }
        return ConformerMean(rows: rows, symbol: symbol, temperature: conditions.temperature, notes: notes)
    }
}
