import Foundation
import CInChI

// InChI and InChIKey, worked out here by the IUPAC InChI library (Sources/CInChI), and structures from InChIs.
//
// A structure with 3D coordinates is given to the library with them, so that it finds the stereocentres by its own rules (they
// are not quite those of SMILES: aziridine nitrogens count, for example). For a flat one (from a SMILES or a drawing) the
// library gets the parities of the `StereoSpec`.

public enum InChI {
    public struct Result: Sendable, Equatable {
        public var inchi: String
        public var key: String
        /// What someone should know about it; nil when there is nothing to say.
        public var note: String?
    }

    public struct Failure: LocalizedError, CustomStringConvertible, Equatable {
        public var description: String
        public var errorDescription: String? { description }
    }

    /// The library's limit for standard InChIs.
    public static let atomLimit = 1023
    static let timeLimit = 5000   // ms

    /// The library keeps state in static variables: one call at a time.
    private static let lock = NSLock()

    /// Standard InChI and its key. Every hydrogen has to be there as an atom. `spec`: the configuration, for a structure whose
    /// coordinates don't show it; nil reads it from the coordinates.
    public static func make(_ mol: Molecule, spec: StereoSpec? = nil) throws -> Result {
        guard !mol.atoms.isEmpty else { throw Failure(description: "There is no structure to write an InChI for.") }
        guard mol.atoms.count <= atomLimit else { throw Failure(description: "InChI is limited to \(atomLimit) atoms; this structure has \(mol.atoms.count).") }
        guard mol.atoms.allSatisfy({ $0.atomicNumber > 0 }) else { throw Failure(description: "InChI has no place for dummy atoms or R groups.") }
        var m = SMILES.identificationCopy(mol)
        if !m.kekulize() { m = m.kekuleDisplayMolecule() }
        let charges = try placedCharges(m)
        let solid = spec == nil && Depictor.isThreeDimensional(m)
        let atoms = m.atoms.indices.map { i -> vv_inchi_atom in
            var a = vv_inchi_atom()
            withUnsafeMutableBytes(of: &a.symbol) { $0.copyBytes(from: Elements.symbol(m.atoms[i].atomicNumber).utf8.prefix(5)) }
            a.charge = Int32(clamping: charges[i])
            a.isotope = Int32(clamping: m.atoms[i].isotope ?? 0)
            if solid { (a.x, a.y, a.z) = (m.atoms[i].position.x, m.atoms[i].position.y, m.atoms[i].position.z) }
            return a
        }
        let bonds = m.bonds.map { vv_inchi_bond(a: Int32($0.a), b: Int32($0.b), order: Int32($0.order.rawValue)) }
        var stereo: [vv_inchi_stereo] = []
        if !solid {
            let found = spec.map { Stereo.meaningful($0, in: m) } ?? Stereo.perceive(m)
            stereo = found.tetrahedral.map { t in
                let n = t.neighbors.map(Int32.init)
                return vv_inchi_stereo(type: 2, parity: t.anticlockwise ? 1 : 2, center: Int32(t.center), neighbors: (n[0], n[1], n[2], n[3]))
            } + found.doubleBonds.map { d in
                vv_inchi_stereo(type: 1, parity: d.cis ? 1 : 2, center: -1, neighbors: (Int32(d.refA), Int32(d.a), Int32(d.b), Int32(d.refB)))
            }
        }
        lock.lock()
        defer { lock.unlock() }
        var code: Int32 = 0, message: UnsafeMutablePointer<CChar>?
        let text = vv_inchi_make(atoms, Int32(atoms.count), bonds, Int32(bonds.count), stereo, Int32(stereo.count), Int32(timeLimit), &code, &message)
        defer { vv_inchi_free(text); vv_inchi_free(message) }
        let said = message.map { String(cString: $0) } ?? ""
        guard let text else {
            throw Failure(description: "The InChI library can't write this structure" + (said.isEmpty ? "." : " (\(said))."))
        }
        let inchi = String(cString: text)
        guard let key = lockedKey(inchi) else { throw Failure(description: "The InChI library can't make a key for this structure.") }
        return Result(inchi: inchi, key: key,
                      note: said.contains("unusual valence") ? "Unusual valences: check the bond orders and charges."
                        : said.contains("Metal was disconnected") ? "Bonds to metal atoms are left out, as the InChI standard asks." : nil)
    }

    /// InChIKey of a standard InChI; nil when the text is none.
    public static func key(of inchi: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return lockedKey(inchi)
    }

    private static func lockedKey(_ inchi: String) -> String? {
        var key = [CChar](repeating: 0, count: 28)
        guard vv_inchi_key(inchi, &key) == 0 else { return nil }
        return String(decoding: key.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// Formal charges that add up to the charge of the structure. The InChI holds only their sum in each molecule, so in one
    /// molecule any atom will do for what `formalCharges` can't place; the metal of a salt or a complex is the first choice.
    private static func placedCharges(_ m: Molecule) throws -> [Int] {
        var q = m.formalCharges()
        let metals = m.atoms.indices.filter { !nonmetals.contains(m.atoms[$0].atomicNumber) }
        if metals.count == 1 {   // a ligand such as cyclopentadienyl is an anion beside its metal, not a radical
            let adj = m.adjacency()
            for i in m.atoms.indices where m.atoms[i].atomicNumber == 6 && q[i] == 0 && !adj[i].contains(metals[0]) && m.bondOrderSum(of: i) == 3 { q[i] = -1 }
        }
        let missing = m.charge - q.reduce(0, +)
        guard missing != 0 else { return q }
        let heavy = m.atoms.indices.max { m.atoms[$0].atomicNumber < m.atoms[$1].atomicNumber }!
        if metals.count == 1 { q[metals[0]] += missing } else if m.isOnePiece { q[heavy] += missing } else {
            throw Failure(description: "VibeView can't tell which molecule carries the charge (\(m.charge)), so there is no InChI.")
        }
        return q
    }
    private static let nonmetals: Set<Int> = [1, 2, 5, 6, 7, 8, 9, 10, 14, 15, 16, 17, 18, 33, 34, 35, 36, 52, 53, 54, 85, 86]

    /// The structure of an InChI, as `SMILES.parse` gives that of a SMILES. Amides, which the library returns as imidic acids
    /// (both have one standard InChI), are written as amides.
    static func parse(_ text: String, addHydrogens: Bool = true) throws -> SMILESParseResult {
        guard text.utf8.count <= 32_000 else { throw SMILESError.inchi("it is too long") }
        let room = atomLimit + 1
        var atoms = [vv_inchi_atom](repeating: vv_inchi_atom(), count: room)
        var bonds = [vv_inchi_bond](repeating: vv_inchi_bond(), count: room * 20)
        var stereo = [vv_inchi_stereo](repeating: vv_inchi_stereo(), count: room)
        var n = Int32(room), nb = Int32(bonds.count), ns = Int32(room)
        let code = lock.withLock { vv_inchi_read(text, Int32(timeLimit), &atoms, &n, &bonds, &nb, &stereo, &ns) }
        guard code == 0, n > 0 else { throw SMILESError.inchi(code == -1 ? "it has more than \(atomLimit) atoms" : "it isn't valid") }

        var m = Molecule()
        var charges: [Int] = [], hydrogens: [[Int]] = []   // of each atom: the mass numbers of its implicit hydrogens
        for (i, a) in atoms.prefix(Int(n)).enumerated() {
            let symbol = withUnsafeBytes(of: a.symbol) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard let z = symbol == "D" || symbol == "T" ? 1 : Elements.atomicNumber(symbol: symbol), z > 0 else { throw SMILESError.inchi("it has an atom of an unknown element") }
            var atom = Atom(id: i, atomicNumber: z, position: .zero)
            atom.isotope = symbol == "D" ? 2 : symbol == "T" ? 3 : a.isotope > 0 ? Int(a.isotope) : nil
            m.atoms.append(atom)
            charges.append(Int(a.charge))
            hydrogens.append([(0, a.hydrogens), (1, a.protium), (2, a.deuterium), (3, a.tritium)].flatMap { mass, count in
                [Int](repeating: mass, count: max(0, min(20, Int(count)))) })
        }
        var seen = Set<[Int]>()
        for b in bonds.prefix(Int(nb)) {   // (listed at both ends)
            let x = Int(min(b.a, b.b)), y = Int(max(b.a, b.b))
            guard x != y, seen.insert([x, y]).inserted else { continue }
            m.bonds.append(Bond(x, y, order: b.order == 2 ? .double : b.order == 3 ? .triple : .single))
        }
        if addHydrogens {
            for i in 0..<Int(n) {
                for mass in hydrogens[i] {
                    var h = Atom(id: m.atoms.count, atomicNumber: 1, position: .zero)
                    h.isotope = mass > 0 ? mass : nil
                    m.atoms.append(h)
                    m.bonds.append(Bond(i, h.id))
                    charges.append(0)
                }
            }
        }
        amides(&m)
        var spec = StereoSpec()
        let adj = m.adjacency()
        for s in stereo.prefix(Int(ns)) where s.parity == 1 || s.parity == 2 {
            let nb = [s.neighbors.0, s.neighbors.1, s.neighbors.2, s.neighbors.3].map(Int.init)
            if s.type == 2, s.center >= 0 {
                let c = Int(s.center)
                // The centre in the list is a hydrogen that was implicit, or a lone pair.
                let left = adj[c].filter { !nb.contains($0) }
                spec.tetrahedral.append(TetraStereo(center: c, neighbors: nb.map { $0 == c ? left.first ?? c : $0 }, anticlockwise: s.parity == 1))
            } else if s.type == 1 {
                spec.doubleBonds.append(DoubleBondStereo(a: nb[1], b: nb[2], refA: nb[0], refB: nb[3], cis: s.parity == 1))
            }
        }
        m.charge = charges.reduce(0, +)
        let electrons = m.atoms.reduce(-m.charge) { $0 + $1.atomicNumber }
        m.multiplicity = electrons % 2 == 0 || !addHydrogens ? 1 : 2
        m.markAromaticBonds()
        SMILES.layout(&m)
        var aromatic = [Bool](repeating: false, count: m.atoms.count)
        for b in m.bonds where b.order == .aromatic { aromatic[b.a] = true; aromatic[b.b] = true }
        return SMILESParseResult(molecule: m, formalCharges: charges, aromatic: aromatic, stereo: Stereo.meaningful(spec, in: m))
    }

    /// N=C–OH → HN–C=O, and the same with sulfur.
    private static func amides(_ m: inout Molecule) {
        let adj = m.adjacency()
        for k in m.bonds.indices where m.bonds[k].order == .double {
            let b = m.bonds[k]
            for (n, c) in [(b.a, b.b), (b.b, b.a)] where m.atoms[n].atomicNumber == 7 && m.atoms[c].atomicNumber == 6 && m.bonds[k].order == .double {
                for x in adj[c] where x != n && [8, 16].contains(m.atoms[x].atomicNumber) && adj[x].count == 2 {
                    guard let h = adj[x].first(where: { m.atoms[$0].atomicNumber == 1 }), let cx = m.bondIndex(c, x), let xh = m.bondIndex(x, h),
                          adj[n].count < 4 else { continue }
                    m.bonds[k].order = .single
                    m.bonds[cx].order = .double
                    m.bonds[xh] = Bond(n, h)
                    break
                }
            }
        }
    }
}

extension Molecule {
    /// Whether the bonds hold all atoms together.
    var isOnePiece: Bool {
        guard !atoms.isEmpty else { return true }
        let adj = adjacency()
        var seen: Set<Int> = [0], next = [0]
        while let i = next.popLast() { for j in adj[i] where seen.insert(j).inserted { next.append(j) } }
        return seen.count == atoms.count
    }
}
