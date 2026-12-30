import Foundation
import MolSIMD

// Disorder in crystal structures: some atoms have alternatives (a CF3 group in two orientations, two elements sharing a
// site, a protein side chain with altLoc A and B). An assembly is a set of alternatives, a component one of them. The
// molecule holds the atoms shown, `Molecule.disorder` the list of alternatives and the atoms not shown, so the formula,
// the exports and every calculation follow the view. Readers: MolIO CrystalSites.swift and AltLocs.swift.

/// The alternative an atom belongs to: indices into `Disorder.assemblies` and its `components`.
public struct DisorderTag: Hashable, Sendable, Codable {
    public var assembly: Int
    public var component: Int
    public init(assembly: Int, component: Int) { self.assembly = assembly; self.component = component }
}

public struct Disorder: Hashable, Sendable, Codable {
    public struct Component: Hashable, Sendable, Codable {
        public var name: String
        /// Share of the unit cells with this alternative (0…1); nil: not stated.
        public var occupancy: Double?
        public init(name: String, occupancy: Double?) { self.name = name; self.occupancy = occupancy }
    }
    public struct Assembly: Hashable, Sendable, Codable {
        public var name: String
        /// Labels of a few of its atoms, to recognise it by.
        public var sites: String
        public var components: [Component]
        /// The component shown unless another is chosen.
        public var major: Int
        /// `major`: nil takes the highest occupancy, the first of equal ones.
        public init(name: String, sites: String, components: [Component], major: Int? = nil) {
            self.name = name; self.sites = sites; self.components = components
            var best = 0
            for k in components.indices where (components[k].occupancy ?? 0) > (components[best].occupancy ?? 0) + 1e-6 { best = k }
            self.major = major ?? best
        }
    }

    public var assemblies: [Assembly]
    /// Atoms of the components not shown, at their positions beside the molecule's.
    public var hidden: [Atom]
    /// Components with the same name belong together across assemblies (altLoc letters of a PDB file).
    public var lettered: Bool

    public init(assemblies: [Assembly], hidden: [Atom] = [], lettered: Bool = false) {
        self.assemblies = assemblies; self.hidden = hidden; self.lettered = lettered
    }

    /// Per assembly, which of its components are shown (those without a hidden atom).
    public var shown: [[Bool]] {
        var out = assemblies.map { [Bool](repeating: true, count: $0.components.count) }
        for a in hidden {
            guard let t = a.disorder, out.indices.contains(t.assembly), out[t.assembly].indices.contains(t.component) else { continue }
            out[t.assembly][t.component] = false
        }
        return out
    }
}

public enum DisorderChoice: Hashable, Sendable {
    /// The component with the highest occupancy.
    case major
    /// Every component at once.
    case all
    /// One component by index; assemblies with fewer components keep theirs.
    case component(Int)
}

extension Molecule {
    /// The structure with another choice of components, in one assembly or (nil) in all of them. Bonds among the atoms that
    /// stay are kept; those of the atoms that come in are perceived, with the orders of the atoms they replace.
    public func showing(_ choice: DisorderChoice, assembly: Int? = nil) -> Molecule {
        guard let model = disorder else { return self }
        var want = model.shown
        for k in model.assemblies.indices where assembly == nil || assembly == k {
            let n = model.assemblies[k].components.count
            switch choice {
            case .all: want[k] = [Bool](repeating: true, count: n)
            case .major: let m = model.assemblies[k].major; want[k] = (0..<n).map { $0 == m }
            case .component(let c): if c >= 0, c < n { want[k] = (0..<n).map { $0 == c } }
            }
        }
        return showing(want)
    }

    /// `want`: per assembly, whether each component is shown.
    public func showing(_ want: [[Bool]]) -> Molecule {
        guard var model = disorder, want != model.shown else { return self }
        func wanted(_ a: Atom) -> Bool {
            guard let t = a.disorder, want.indices.contains(t.assembly), want[t.assembly].indices.contains(t.component) else { return true }
            return want[t.assembly][t.component]
        }
        var incoming: [Int: [Atom]] = [:]
        for a in model.hidden where wanted(a) { incoming[a.disorder?.assembly ?? -1, default: []].append(a) }
        // New atoms go where the first atom they replace was, or after the last atom of their assembly.
        var place: [Int: Int] = [:], last: [Int: Int] = [:]
        for (i, a) in atoms.enumerated() {
            guard let k = a.disorder?.assembly, incoming[k] != nil else { continue }
            last[k] = i
            if !wanted(a), place[k] == nil { place[k] = i }
        }
        var at: [Int: [Int]] = [:]   // atom index -> assemblies that go in there
        for k in incoming.keys.sorted() { at[place[k] ?? last[k] ?? atoms.count, default: []].append(k) }

        var out = self
        out.atoms = []
        out.atoms.reserveCapacity(atoms.count + model.hidden.count)
        var map = [Int](repeating: -1, count: atoms.count)
        var new = Set<Int>(), away: [Atom] = []
        func bring(_ i: Int) {
            for k in at[i] ?? [] { for a in incoming[k]! { new.insert(out.atoms.count); out.atoms.append(a) } }
        }
        for (i, a) in atoms.enumerated() {
            if wanted(a) { map[i] = out.atoms.count; out.atoms.append(a) } else { away.append(a) }
            bring(i)
        }
        bring(atoms.count)
        for i in out.atoms.indices { out.atoms[i].id = i }
        model.hidden = model.hidden.filter { !wanted($0) } + away
        out.disorder = model

        // Orders of the bonds that go, by the labels of their atoms (altLoc B has the atom names of altLoc A).
        func key(_ x: Atom, _ y: Atom) -> String { "\(x.disorder?.assembly ?? y.disorder?.assembly ?? -1)|" + [x.label ?? "", y.label ?? ""].sorted().joined(separator: "|") }
        var orders: [String: BondOrder] = [:]
        out.bonds = []
        for b in bonds {
            if map[b.a] >= 0, map[b.b] >= 0 { out.bonds.append(Bond(map[b.a], map[b.b], order: b.order)) }
            if b.order != .single, atoms[b.a].disorder != nil || atoms[b.b].disorder != nil { orders[key(atoms[b.a], atoms[b.b])] = b.order }
        }
        if out.atoms.count < 200_000, !new.isEmpty {
            for b in out.perceivedBonds() where new.contains(b.a) || new.contains(b.b) {
                out.bonds.append(Bond(b.a, b.b, order: orders[key(out.atoms[b.a], out.atoms[b.b])] ?? .single))
            }
        }
        out.bonds.sort { $0.a != $1.a ? $0.a < $1.a : $0.b < $1.b }
        return out
    }

    /// Whether atoms i and j are alternatives of each other, which are never bonded. nil without disorder.
    func alternatives() -> ((Int, Int) -> Bool)? {
        guard let model = disorder, atoms.contains(where: { $0.disorder != nil }) else { return nil }
        let tags = atoms.map(\.disorder)
        let several = model.shown.map { $0.filter { $0 }.count > 1 }
        return { i, j in
            guard let a = tags[i], let b = tags[j] else { return false }
            if a.assembly == b.assembly { return a.component != b.component }
            // altLoc A of one residue is not bonded to B of the next, unless each is the only one shown.
            guard model.lettered, model.assemblies.indices.contains(a.assembly), model.assemblies.indices.contains(b.assembly),
                  several[a.assembly] || several[b.assembly] else { return false }
            let x = model.assemblies[a.assembly].components, y = model.assemblies[b.assembly].components
            guard x.indices.contains(a.component), y.indices.contains(b.component) else { return false }
            return x[a.component].name != y[b.component].name
        }
    }

    /// Applies a movement of the whole structure to the atoms not shown.
    public mutating func moveHiddenAtoms(_ move: (inout Atom) -> Void) {
        guard var d = disorder, !d.hidden.isEmpty else { return }
        for i in d.hidden.indices { move(&d.hidden[i]) }
        disorder = d
    }
}
