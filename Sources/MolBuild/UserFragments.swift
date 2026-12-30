// Windows port of macOS 2c7e232 / c2e0f36 / 42261e9 (MolBuild UserFragments, same versioned JSON file format).
import Foundation
import MolSIMD
import MolCore

/// The user's own fragments (library sidebar ▸ My Fragments): made from a structure or a selection, with an
/// attachment point (`anchor` bonds to the host; `leaving` is the hydrogen it replaces), stored as JSON.
public enum UserFragments {
    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// - Exactly one hydrogen selected: the whole structure, attached through that hydrogen.
    /// - A selection cut out of a bigger structure: the selected atoms, attached through the first cut bond to a heavy atom,
    ///   else the first one (a hydrogen is put on the anchor along it); other cut bonds on heavy atoms are capped with
    ///   hydrogens. (A ring picked without its hydrogens is attached where its substituent was, not at its first C–H.)
    /// - Otherwise (nothing or everything selected, or no cut bond): the first carbon with a hydrogen, else the first
    ///   heavy atom with one.
    public static func make(id: String, name: String, from m0: Molecule, selection: Set<Int>) throws -> Fragment {
        var m = m0
        m.renumberAtomIDs()
        let sel = selection.filter { m.atoms.indices.contains($0) }
        if sel.count == 1, let h = sel.first, m.atoms[h].atomicNumber == 1 {
            let nb = m.buildNeighbors(of: h)
            if nb.count == 1 { return finish(id: id, name: name, m, anchor: nb[0], leaving: h) }
        }
        if !sel.isEmpty && sel.count < m.atoms.count {
            // A hydrogen picked up without its heavy atom would float free in the fragment: leave it out.
            let keep = sel.sorted().filter { i in
                m.atoms[i].atomicNumber > 1 || m.buildNeighbors(of: i).contains { sel.contains($0) }
            }
            let map = Dictionary(uniqueKeysWithValues: keep.enumerated().map { ($1, $0) })
            var sub = Molecule(atoms: keep.enumerated().map { k, i in var a = m.atoms[i]; a.id = k; return a }, title: name)
            for b in m.bonds { if let x = map[b.a], let y = map[b.b] { _ = sub.addBond(x, y, order: b.order) } }
            var attach: (anchor: Int, leaving: Int)?, toHeavy = false
            for i in keep where m.atoms[i].atomicNumber > 1 {
                for j in m.buildNeighbors(of: i).sorted() where map[j] == nil {
                    let a = map[i]!
                    let z = m.atoms[i].atomicNumber
                    let dir = simd_normalize(m.atoms[j].position - m.atoms[i].position)
                    let h = Atom(id: sub.atoms.count, atomicNumber: 1, position: sub.atoms[a].position + dir * BuildElements.bondLength(z, 1))
                    sub.atoms.append(h)
                    _ = sub.addBond(a, sub.atoms.count - 1, order: .single)
                    if attach == nil || (!toHeavy && m.atoms[j].atomicNumber > 1) {
                        attach = (a, sub.atoms.count - 1); toHeavy = m.atoms[j].atomicNumber > 1
                    }
                }
            }
            if let at = attach { return finish(id: id, name: name, sub, anchor: at.anchor, leaving: at.leaving) }
            m = sub
        }
        guard let f = FragmentLibrary.makeFragment(id: id, name: name, molecule: m) else {
            throw Failure(message: "No atom can take a bond: add a hydrogen where the fragment should attach")
        }
        return f
    }

    /// Heavy atoms that carry a hydrogen: the possible anchors.
    public static func anchorCandidates(_ f: Fragment) -> [Int] {
        f.molecule.atoms.indices.filter { f.molecule.atoms[$0].atomicNumber > 1 && hydrogen(on: $0, in: f.molecule) != nil }
    }

    /// The same fragment attached through `anchor` (one of its hydrogens becomes the leaving atom); nil if that atom
    /// carries no hydrogen.
    public static func withAnchor(_ f: Fragment, _ anchor: Int) -> Fragment? {
        let m = f.molecule
        guard m.atoms.indices.contains(anchor), m.atoms[anchor].atomicNumber > 1, let h = hydrogen(on: anchor, in: m) else { return nil }
        return Fragment(id: f.id, name: f.name, category: f.category, molecule: m, anchor: anchor, leaving: h)
    }

    /// File format, owned here so it doesn't depend on Molecule's Codable layout: atoms as [Z, x, y, z] (Å), bonds as
    /// [a, b, order].
    private struct Stored: Codable {
        var version: Int
        var id: String; var name: String
        var anchor: Int; var leaving: Int
        var atoms: [[Double]]; var bonds: [[Double]]
    }
    public static let formatVersion = 1

    /// Ids are generated (`user-…`); anything else (a path, a built-in's id) is rejected when reading.
    public static func isValidID(_ id: String) -> Bool {
        id.hasPrefix("user-") && id.count > 5 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    public static func encode(_ f: Fragment) throws -> Data {
        let m = f.molecule
        let s = Stored(version: formatVersion, id: f.id, name: f.name, anchor: f.anchor, leaving: f.leaving,
                       atoms: m.atoms.map { [Double($0.atomicNumber), $0.position.x, $0.position.y, $0.position.z] },
                       bonds: m.bonds.map { [Double($0.a), Double($0.b), $0.order.rawValue] })
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(s)
    }

    public static func decode(_ d: Data) throws -> Fragment {
        let s = try JSONDecoder().decode(Stored.self, from: d)
        let bad = Failure(message: "Not a VibeView fragment")
        guard s.version <= formatVersion, isValidID(s.id) else { throw bad }
        var m = Molecule(atoms: [], title: s.name)
        for (k, a) in s.atoms.enumerated() {
            guard a.count == 4, let z = Int(exactly: a[0]), z >= 0, z <= 118, a[1...3].allSatisfy(\.isFinite) else { throw bad }
            m.atoms.append(Atom(id: k, atomicNumber: z, position: Vec3(a[1], a[2], a[3])))
        }
        let n = m.atoms.count
        for b in s.bonds {
            guard b.count == 3, let i = Int(exactly: b[0]), let j = Int(exactly: b[1]), i >= 0, j >= 0, i < n, j < n, i != j,
                  let o = BondOrder(rawValue: b[2]) else { throw bad }
            _ = m.addBond(i, j, order: o)
        }
        guard s.anchor >= 0, s.anchor < n, s.leaving >= 0, s.leaving < n, m.atoms[s.anchor].atomicNumber > 1,
              m.atoms[s.leaving].atomicNumber == 1, m.buildNeighbors(of: s.leaving) == [s.anchor] else { throw bad }
        return Fragment(id: s.id, name: s.name, category: .groups, molecule: m, anchor: s.anchor, leaving: s.leaving)
    }

    private static func hydrogen(on i: Int, in m: Molecule) -> Int? {
        m.buildNeighbors(of: i).sorted().first { m.atoms[$0].atomicNumber == 1 && m.buildNeighbors(of: $0).count == 1 }
    }

    private static func finish(id: String, name: String, _ m0: Molecule, anchor: Int, leaving: Int) -> Fragment {
        var m = m0
        let c = m.atoms.isEmpty ? Vec3.zero : m.atoms.map(\.position).reduce(.zero, +) / Double(m.atoms.count)
        for i in m.atoms.indices { m.atoms[i].position -= c }
        m.title = name
        return Fragment(id: id, name: name, category: .groups, molecule: m, anchor: anchor, leaving: leaving)
    }
}
