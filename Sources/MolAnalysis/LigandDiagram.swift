import Foundation
import simd
import MolCore
import MolBuild

/// A ligand drawn in 2D with the residues it touches around it. Coordinates are points of the diagram's own frame, y down,
/// `scale` points per bond.
public struct LigandDiagram: Sendable {
    public static let maxHeavyAtoms = 150, scale = 34.0
    /// Crystallisation leftovers: offered, but never picked first.
    static let additives: Set<String> = ["SO4", "PO4", "GOL", "EDO", "PEG", "PGE", "PG4", "1PE", "ACT", "FMT", "DMS", "MPD", "TRS", "EPE", "MES", "BME", "IMD", "CIT",
                                         "NO3", "IPA", "EOH", "NH4", "ACE", "NH2"]

    public enum NodeKind: String, Sendable { case residue, metal, water, molecule }
    public struct Node: Sendable, Equatable {
        public var group: Int
        public var kind: NodeKind
        public var name: String, label: String
        /// Middle of the label, and its size.
        public var position: Vec2
        public var size: Vec2
    }
    public struct Contact: Sendable, Equatable {
        public var contact: LigandInteractions.Contact
        /// Index in `nodes`.
        public var node: Int
        /// Where its line starts in the drawing.
        public var start: Vec2
        public var ligandNames: [String], partnerNames: [String]
    }
    public struct Refusal: Error, Equatable, Sendable, CustomStringConvertible { public var description: String }

    public var atomCount: Int
    public var group: Int
    public var label: String
    public var compound: String?
    public var drawing: StructureDrawing
    public var nodes: [Node]
    public var contacts: [Contact]

    /// A point of the drawing in the diagram's frame.
    public static func place(_ v: Vec2, in d: StructureDrawing) -> Vec2 { Vec2((v.x - d.minPoint.x) * scale, (d.maxPoint.y - v.y) * scale) }

    /// The small molecules of a structure, the likeliest ligand first.
    public static func choices(_ s: StructureSequence, in m: Molecule) -> [StructureSequence.Ligand] {
        func heavy(_ g: Int) -> Int { s.residues.atoms[g].filter { m.atoms[$0].atomicNumber > 1 }.count }
        func score(_ l: StructureSequence.Ligand) -> Int { (additives.contains(s.residues.name[l.group].uppercased()) ? 0 : 10_000) + min(heavy(l.group), 999) }
        return s.ligands.filter { heavy($0.group) >= 2 }.sorted { (-score($0), $0.group) < (-score($1), $1.group) }
    }

    /// "JZ4", "HEM 142", "HEM 142 A", "142", "A:142" among `groups`.
    public static func resolve(_ text: String, _ t: ResidueTable, among groups: [Int]) -> Int? {
        let words = text.uppercased().split { " :·".contains($0) }.map(String.init)
        guard !words.isEmpty else { return nil }
        return groups.first { k in
            var left = words
            for s in [t.name[k], "\(t.seq[k])\(t.iCode[k])", t.chain[k]] where !s.isEmpty { if let i = left.firstIndex(of: s.uppercased()) { left.remove(at: i) } }
            return left.isEmpty
        }
    }

    public init(_ m: Molecule, sequence s: StructureSequence, group k: Int, waters: Bool = false) throws {
        let t = s.residues
        guard t.atomGroup.count == m.atoms.count, t.atoms.indices.contains(k), !t.atoms[k].isEmpty else { throw Refusal(description: "there is no such ligand") }
        let own = t.atoms[k], heavy = own.filter { m.atoms[$0].atomicNumber > 1 }.count
        guard heavy <= Self.maxHeavyAtoms else {
            throw Refusal(description: "\(t.label(k)) is too large for a diagram (\(heavy) heavy atoms; the limit is \(Self.maxHeavyAtoms))")
        }
        let found = LigandInteractions.find(in: m, ligand: own, groups: t.atomGroup, names: t.name, water: t.water, includeWater: waters)
        let (d, source) = Self.depict(m, own)
        let drawing = StructureDrawing(d)
        var point: [Int: Vec2] = [:]
        for (i, a) in source.enumerated() where a >= 0 && i < d.points.count { point[a] = d.points[i] }
        func middle(_ a: [Int]) -> Vec2 {
            let p = a.compactMap { point[$0] }
            return p.isEmpty ? (drawing.minPoint + drawing.maxPoint) / 2 : p.reduce(Vec2.zero, +) / Double(p.count)
        }
        var order: [Int] = []
        for c in found where !order.contains(c.group) { order.append(c.group) }
        let rank = Dictionary(uniqueKeysWithValues: LigandInteractions.Kind.allCases.enumerated().map { ($1, $0) })
        let boxes = order.map { g -> LigandDiagramLayout.Node in
            let mine = found.filter { $0.group == g }, polar = mine.filter { $0.kind != .hydrophobic }
            let width = max(TextMetrics.width(t.label(g)) * 12.5, 40) + 18
            return .init(anchors: (polar.isEmpty ? mine : polar).map { middle($0.ligandAtoms) }, half: Vec2(width / 2 / Self.scale, 11 / Self.scale),
                         rank: mine.compactMap { rank[$0.kind] }.min() ?? 9)
        }
        let places = LigandDiagramLayout.place(boxes, atoms: d.points, bonds: d.molecule.bonds.map { ($0.a, $0.b) })
        let polymer = Set(s.chains.flatMap(\.cells).map(\.group))
        atomCount = m.atoms.count; group = k; label = t.label(k); self.drawing = drawing
        compound = s.ligands.first { $0.group == k }?.compound
        nodes = order.enumerated().map { n, g in
            let kind: NodeKind = t.water[g] ? .water : polymer.contains(g) ? .residue
                : t.atoms[g].count == 1 && Elements.isMetalForDrawing(m.atoms[t.atoms[g][0]].atomicNumber) ? .metal : .molecule
            return Node(group: g, kind: kind, name: t.name[g], label: t.label(g), position: Self.place(places[n], in: drawing), size: boxes[n].half * 2 * Self.scale)
        }
        contacts = found.map { c in
            Contact(contact: c, node: order.firstIndex(of: c.group)!, start: Self.place(middle(c.ligandAtoms), in: drawing),
                    ligandNames: c.ligandAtoms.map { t.atomName($0, in: m) }, partnerNames: c.partnerAtoms.map { t.atomName($0, in: m) })
        }
    }

    /// The ligand flat, and the atom of `m` behind each drawn atom (-1: a hydrogen filled in).
    static func depict(_ m: Molecule, _ atoms: [Int]) -> (Depiction, [Int]) {
        var work = m.subMolecule(atoms)
        work.charge = 0
        let count = work.atoms.count
        if !work.atoms.contains(where: { $0.atomicNumber == 1 }) {
            // No hydrogens (crystal structures): complete the valences so OH and NH2 read right. A nitrogen with its three
            // bonds gets none for binding a metal as well (haem).
            func metal(_ z: Int) -> Bool { Elements.isMetalForDrawing(z) }
            var own = [Double](repeating: 0, count: count), onMetal = [Bool](repeating: false, count: count)
            for b in work.bonds {
                for (i, j) in [(b.a, b.b), (b.b, b.a)] {
                    if metal(work.atoms[j].atomicNumber) { onMetal[i] = true } else { own[i] += b.order == .aromatic ? 1.5 : Double(b.order.rawValue) }
                }
            }
            let bound = Set(m.bonds.flatMap { b in metal(m.atoms[b.a].atomicNumber) ? [b.b] : metal(m.atoms[b.b].atomicNumber) ? [b.a] : [] })
            azoleNitrogens(&work, onMetal: bound, source: atoms)
            Editing.addHydrogens(&work, atoms: (0..<count).filter { !(onMetal[$0] && work.atoms[$0].atomicNumber == 7 && own[$0] >= 3) })
        }
        var d = Depictor.depict(SMILES.identificationCopy(work))
        // A nitrogen giving its lone pair to a metal has four bonds here, but no charge worth writing (haem).
        for b in d.molecule.bonds {
            for (i, j) in [(b.a, b.b), (b.b, b.a)] where d.molecule.atoms[i].atomicNumber == 7 && Elements.isMetalForDrawing(d.molecule.atoms[j].atomicNumber) {
                if d.formalCharge.indices.contains(i) { d.formalCharge[i] = 0 }
            }
        }
        return (d, d.sourceIndex.map { $0 >= 0 && $0 < count ? atoms[$0] : -1 })
    }

    /// Imidazole, triazole, purine… without hydrogens: five atoms with aromatic bonds only and none that gives two electrons
    /// have no Kekulé structure. One nitrogen carries a hydrogen: single bonds on it, so that it gets one. Not one on a metal.
    private static func azoleNitrogens(_ m: inout Molecule, onMetal: Set<Int>, source: [Int]) {
        guard m.atoms.contains(where: { $0.atomicNumber == 7 }), m.bonds.contains(where: { $0.order == .aromatic }) else { return }
        var bondsOf = [[Int]](repeating: [], count: m.atoms.count)
        for (k, b) in m.bonds.enumerated() { bondsOf[b.a].append(k); bondsOf[b.b].append(k) }
        for ring in m.smallestSetOfSmallestRings() where ring.count == 5 {
            let own = Set(ring), sides = Set(ring.flatMap { bondsOf[$0] }).filter { own.contains(m.bonds[$0].a) && own.contains(m.bonds[$0].b) }
            guard sides.count == 5, sides.allSatisfy({ m.bonds[$0].order == .aromatic }),
                  ring.allSatisfy({ m.atoms[$0].atomicNumber == 6 || (m.atoms[$0].atomicNumber == 7 && bondsOf[$0].count == 2) }) else { continue }
            if let n = ring.filter({ m.atoms[$0].atomicNumber == 7 && !onMetal.contains(source[$0]) }).min() { for k in bondsOf[n] { m.bonds[k].order = .single } }
        }
    }

    /// The lines drawn: every polar contact, and for a residue with none its closest hydrophobic one.
    public var drawnContacts: [Contact] {
        var out = contacts.filter { $0.contact.kind != .hydrophobic }, seen = Set(out.map(\.node))
        for c in contacts.sorted(by: { $0.contact.distance < $1.contact.distance }) where c.contact.kind == .hydrophobic && seen.insert(c.node).inserted { out.append(c) }
        return out
    }

    public static func title(_ k: LigandInteractions.Kind) -> String {
        switch k {
        case .hydrogenBond: "Hydrogen bond"; case .saltBridge: "Salt bridge"; case .stacking: "π stacking"; case .cationPi: "Cation–π"
        case .halogenBond: "Halogen bond"; case .metal: "Metal coordination"; case .covalent: "Covalent bond"; case .hydrophobic: "Hydrophobic contact"
        }
    }
    /// What the ligand does in a contact.
    public static func role(_ c: LigandInteractions.Contact) -> String {
        if c.kind == .metal, c.detail == "donor" { return "ligand on the metal" }
        let words = ["donor": "ligand donates", "acceptor": "ligand accepts", "cation": "ligand positive", "anion": "ligand negative", "ring": "ligand ring", "metal": "ligand metal"]
        return words[c.detail] ?? c.detail
    }

    public var csv: String {
        func cell(_ s: String) -> String { s.contains(where: { ",\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        var lines = ["Interaction,Residue,Residue atoms,Ligand atoms,Distance (Å),Angle (°),Detail"]
        for c in contacts {
            let angle: String = c.contact.angle.map { String(format: "%.1f", $0) } ?? ""
            let row: [String] = [Self.title(c.contact.kind), nodes[c.node].label, c.partnerNames.joined(separator: " "),
                                 c.ligandNames.joined(separator: " "), String(format: "%.3f", c.contact.distance), angle, Self.role(c.contact)]
            lines.append(row.map(cell).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension Elements {
    /// Metals (alkali, alkaline earth, transition, post-transition).
    static func isMetalForDrawing(_ z: Int) -> Bool {
        [3, 4, 11, 12, 13, 19, 20, 37, 38, 55, 56].contains(z) || (21...30).contains(z) || (39...48).contains(z)
            || (57...80).contains(z) || [31, 49, 50, 81, 82, 83].contains(z)
    }
}
