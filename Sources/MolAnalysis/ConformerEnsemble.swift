import Foundation
import MolSIMD
import MolCore

// Conformer ensembles: Boltzmann populations p_i = exp(−ΔE_i/RT) / Σ exp(−ΔE_j/RT), what may be averaged together
// (one molecule, one stereoisomer), and the averages themselves. Spectra whose transitions are fast compared with the
// exchange (IR, Raman, VCD, UV-Vis, ECD) are averaged as curves; NMR shieldings and couplings are averaged per nucleus,
// because conformers interconvert much faster than the NMR time scale, and one spectrum follows from the averages.

public enum ConformerEnsemble {
    /// Boltzmann populations (they sum to 1) of energies in Hartree at `temperature` (K).
    public static func populations(energies: [Double], temperature: Double) -> [Double] {
        guard let lowest = energies.min(), temperature > 0 else { return energies.map { _ in 0 } }
        let beta = PhysConst.hartreeToKcalMol * 4184 / (PhysConst.R * temperature)   // 1/RT per Hartree
        let w = energies.map { exp(-($0 - lowest) * beta) }
        let sum = w.reduce(0, +)
        return w.map { $0 / sum }
    }

    // MARK: Same molecule?

    public enum Difference: Equatable, Sendable {
        case formula, charge, multiplicity
        /// Other atoms are bonded to each other: constitutional isomers.
        case connectivity
        /// The same bonds with another configuration: diastereomers or enantiomers, cis and trans.
        case configuration
    }

    /// Why two structures are not conformers of one molecule; nil when they are. The order of the atoms doesn't matter.
    public static func difference(_ a: Molecule, _ b: Molecule) -> Difference? {
        guard a.formula == b.formula, a.atoms.count == b.atoms.count else { return .formula }
        guard a.charge == b.charge else { return .charge }
        guard a.multiplicity == b.multiplicity else { return .multiplicity }
        let ga = Graph(a), gb = Graph(b)
        guard ga.classes.sorted() == gb.classes.sorted(), ga.bondKeys == gb.bondKeys else { return .connectivity }
        return ga.configuration == gb.configuration ? nil : .configuration
    }

    /// True when atom k is the same nucleus in both structures: the elements and the bonds agree index by index.
    public static func sameAtomOrder(_ a: Molecule, _ b: Molecule) -> Bool {
        guard a.atoms.map(\.atomicNumber) == b.atoms.map(\.atomicNumber) else { return false }
        func pairs(_ m: Molecule) -> Set<[Int]> { Set(NMREquivalence.bonds(m).bonds.map { [min($0.a, $0.b), max($0.a, $0.b)] }) }
        return pairs(a) == pairs(b)
    }

    /// The bond graph without bond orders (perceived orders can differ between conformers) and the configuration read
    /// from the coordinates.
    struct Graph {
        /// Constitutional class of each atom; the numbers mean the same in every molecule with the same graph.
        let classes: [Int]
        /// Class pairs of the bonds, sorted.
        let bondKeys: [[Int]]
        /// One entry per stereocentre and double bond: [class(es), sign], sorted. Enantiotopic pairs cancel in kind.
        let configuration: [[Int]]

        init(_ molecule: Molecule) {
            var m = NMREquivalence.bonds(molecule)
            for i in m.bonds.indices { m.bonds[i].order = .single }
            let cls = NMREquivalence.topologicalClasses(m)
            classes = cls
            bondKeys = m.bonds.map { [min(cls[$0.a], cls[$0.b]), max(cls[$0.a], cls[$0.b])] }.sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }
            let adj = m.adjacency()
            var marks: [[Int]] = []
            // Four different neighbours: the handedness of the neighbours in class order.
            for i in m.atoms.indices where adj[i].count == 4 && Set(adj[i].map { cls[$0] }).count == 4 {
                let n = adj[i].sorted { cls[$0] < cls[$1] }.map { m.atoms[$0].position }
                let volume = simd_dot(simd_cross(n[1] - n[0], n[2] - n[0]), n[3] - n[0])
                marks.append([cls[i], volume > 0 ? 1 : -1])
            }
            // C=C (under 1.40 Å, not in a ring where only cis fits) with two different neighbours at each end: cis or trans.
            for b in m.bonds where m.atoms[b.a].atomicNumber == 6 && m.atoms[b.b].atomicNumber == 6 && adj[b.a].count == 3 && adj[b.b].count == 3 {
                guard simd_distance(m.atoms[b.a].position, m.atoms[b.b].position) < 1.40, !Graph.ringBond(adj, b.a, b.b) else { continue }
                let p = adj[b.a].filter { $0 != b.b }, q = adj[b.b].filter { $0 != b.a }
                guard p.count == 2, q.count == 2, cls[p[0]] != cls[p[1]], cls[q[0]] != cls[q[1]] else { continue }
                let hiP = cls[p[0]] > cls[p[1]] ? p[0] : p[1], hiQ = cls[q[0]] > cls[q[1]] ? q[0] : q[1]
                marks.append([min(cls[b.a], cls[b.b]), max(cls[b.a], cls[b.b]), abs(m.dihedral(hiP, b.a, b.b, hiQ)) < 90 ? 1 : -1])
            }
            configuration = marks.sorted { x, y in
                for k in 0..<min(x.count, y.count) where x[k] != y[k] { return x[k] < y[k] }
                return x.count < y.count
            }
        }

        /// Whether a path of at most seven more bonds joins `a` and `b` without their own bond.
        private static func ringBond(_ adj: [[Int]], _ a: Int, _ b: Int) -> Bool {
            var seen: Set<Int> = [a], front = [a]
            for step in 0..<7 {
                var next: [Int] = []
                for i in front { for j in adj[i] where !(step == 0 && j == b) {
                    if j == b { return true }
                    if seen.insert(j).inserted { next.append(j) }
                } }
                front = next
            }
            return false
        }
    }

    /// RMSD (Å, all atoms, no mirror image) when the atoms are in the same order; nil otherwise.
    public static func rmsd(_ a: Molecule, _ b: Molecule) -> Double? {
        guard a.atoms.count == b.atoms.count, a.atoms.map(\.atomicNumber) == b.atoms.map(\.atomicNumber) else { return nil }
        return try? MoleculeAlignment.align(a, onto: b, atoms: .all, matchByConnectivity: false).rmsd
    }

    // MARK: Averages

    /// Population-weighted mean of spectra on the same x grid. The sticks of all of them stay, with their weighted heights;
    /// `owners` tells which spectrum each stick came from.
    public static func average(_ spectra: [Spectrum], weights: [Double]) -> (spectrum: Spectrum, owners: [Int])? {
        guard let first = spectra.first, spectra.count == weights.count,
              spectra.allSatisfy({ $0.points.count == first.points.count }) else { return nil }
        var out = first
        for i in out.points.indices {
            var y = 0.0
            for (s, w) in zip(spectra, weights) { y += w * s.points[i].y }
            out.points[i].y = y
        }
        var sticks: [(SpectrumStick, Int)] = []
        for (k, s) in spectra.enumerated() { for var t in s.sticks { t.height *= weights[k]; sticks.append((t, k)) } }
        sticks.sort { $0.0.x < $1.0.x }
        out.sticks = sticks.map { $0.0 }
        return (out, sticks.map { $0.1 })
    }

    /// Mean shielding of every nucleus and mean coupling of every pair (those that all conformers have). The atoms must be
    /// in the same order.
    public static func average(_ sets: [NMRData], weights: [Double]) -> NMRData? {
        guard var out = sets.first, sets.count == weights.count else { return nil }
        let tables = sets.map { s in Dictionary(s.shieldings.map { ($0.atomIndex, $0.isotropic) }, uniquingKeysWith: { _, b in b }) }
        out.shieldings = out.shieldings.compactMap { s in
            var mean = 0.0
            for (t, w) in zip(tables, weights) { guard let v = t[s.atomIndex] else { return nil }; mean += w * v }
            return NMRNucleusShielding(atomIndex: s.atomIndex, element: s.element, isotropic: mean)
        }
        let js = sets.map { s in Dictionary(s.couplings.map { ([min($0.a, $0.b), max($0.a, $0.b)], $0.j) }, uniquingKeysWith: { _, b in b }) }
        out.couplings = out.couplings.compactMap { c in
            var mean = 0.0
            for (t, w) in zip(js, weights) { guard let v = t[[min(c.a, c.b), max(c.a, c.b)]] else { return nil }; mean += w * v }
            return NMRCoupling(a: c.a, b: c.b, j: mean)
        }
        return out.shieldings.isEmpty ? nil : out
    }
}
