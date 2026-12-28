import Foundation
import MolSIMD

// Contacts between a ligand and the residues around it, from geometry alone, for the ligand diagram.
//
// The criteria are the defaults of PLIP 3 (plip/basic/config.py; Salentin et al., Nucleic Acids Res. 2015, 43, W443;
// Schake et al., Nucleic Acids Res. 2025), all in `Criteria`. Differences, on purpose:
//  · Hydrogens. PLIP adds them first. Here hydrogens in the structure are used as they are; a residue or ligand without any
//    has them placed where the heavy atoms fix them (N–H of amides, rings, amidines and guanidines, tertiary amines). O–H,
//    N–H3+ and water turn freely: they are judged at the best angle their cone (109.5°) allows. A histidine without
//    hydrogens may donate and accept with either nitrogen.
//  · One hydrogen bond per hydrogen (PLIP: per donor atom), the one with the largest angle.
//  · Fluorine is no halogen-bond donor (it has no σ-hole to speak of).
//  · Partners are residues, metal ions, other small molecules and, if asked for, waters. Bridging waters are not followed.

public enum LigandInteractions {
    public struct Criteria: Sendable {
        /// Residues with an atom within this distance of the ligand are looked at (Å).
        public var site = 7.5
        public var hydrophobic = 4.0
        /// Donor…acceptor distance and the least D–H…A angle (Hubbard & Haider 2001, loosened).
        public var hydrogenBond = 4.1, donorAngle = 100.0
        /// Ring centres, deviation from parallel or perpendicular, and offset of one centre projected on the other ring (McGaughey 1998).
        public var stacking = 5.5, stackingAngle = 30.0, stackingOffset = 2.0
        /// Charge to ring centre (Gallivan & Dougherty 1999).
        public var cationPi = 6.0
        /// Centres of charge (Barlow & Thornton 1983, + 1.5 Å).
        public var saltBridge = 5.5
        /// Halogen…acceptor, C–X…A and Y–A…X angles (Auffinger 2004).
        public var halogen = 4.0, halogenDonorAngle = 165.0, halogenAcceptorAngle = 120.0, halogenDeviation = 30.0
        /// Metal to donor atom (Harding 2001).
        public var metal = 3.0
        /// Largest angle between the normals at the atoms of an aromatic ring.
        public var planarity = 5.0
        public static let plip = Criteria()
    }

    public enum Kind: String, Sendable, CaseIterable { case covalent, metal, saltBridge, hydrogenBond, halogenBond, stacking, cationPi, hydrophobic }

    public struct Contact: Sendable, Equatable {
        public var kind: Kind
        /// Group of the partner.
        public var group: Int
        /// The atoms taking part (indices in the molecule): one each, or the ring or charged group.
        public var ligandAtoms: [Int]
        public var partnerAtoms: [Int]
        /// Between the atoms, or the centres of rings and charges (Å).
        public var distance: Double
        /// D–H…A, C–X…A, or between the ring planes (degrees); nil when no hydrogen fixes it.
        public var angle: Double? = nil
        /// "parallel" or "T-shaped"; for charges and hydrogen bonds what the ligand is: "donor", "acceptor", "cation", "anion", "ring".
        public var detail = ""
    }

    // MARK: Chemistry of single atoms

    struct Charged { var positive: Bool; var atoms: [Int]; var center: Vec3 }
    struct Ring { var atoms: [Int]; var center: Vec3; var normal: Vec3 }
    struct Donor { var atom: Int; var hydrogens: [Vec3]; var rotor: Vec3?; var count: Int }   // rotor: the atom a free O–H or N–H3 turns about

    static func isMetal(_ z: Int) -> Bool {
        [3, 4, 11, 12, 13, 19, 20, 37, 38, 55, 56, 31, 49, 50, 81, 82, 83].contains(z) || (21...30).contains(z) || (39...48).contains(z) || (57...80).contains(z)
    }

    struct Site {
        let m: Molecule
        let adj: [[(Int, BondOrder)]]
        let p: [Vec3]
        let group: [Int]
        let withH: Set<Int>    // groups that carry hydrogens (-1: the ligand)
        func z(_ i: Int) -> Int { m.atoms[i].atomicNumber }
        func heavy(_ i: Int) -> [(Int, BondOrder)] { adj[i].filter { z($0.0) > 1 && !LigandInteractions.isMetal(z($0.0)) } }
        func hydrogens(_ i: Int) -> [Int] { adj[i].filter { z($0.0) == 1 }.map(\.0) }
        func unsaturated(_ i: Int) -> Bool { adj[i].contains { $0.1 != .single } }
        func explicit(_ i: Int) -> Bool { withH.contains(group[i]) }

        /// The other terminal oxygens on the atom an oxygen is bonded to: an acid, taken as deprotonated.
        func isAcidOxygen(_ i: Int) -> Bool {
            let h = heavy(i)
            guard z(i) == 8, h.count == 1 else { return false }
            let c = h[0].0
            guard [6, 15, 16].contains(z(c)) else { return false }
            return heavy(c).filter { z($0.0) == 8 && heavy($0.0).count == 1 }.count >= (z(c) == 6 ? 2 : 1) && (z(c) == 6 || h[0].1 == .single)
        }

        /// Nitrogen with a delocalised lone pair: beside a double or aromatic bond, or a sulfonamide.
        func isPlanarNitrogen(_ i: Int) -> Bool {
            unsaturated(i) || heavy(i).contains { unsaturated($0.0) && [6, 7, 15, 16].contains(z($0.0)) && z($0.0) != 15 }
        }

        /// Aliphatic amine: taken as protonated.
        func isAmine(_ i: Int) -> Bool { z(i) == 7 && !isPlanarNitrogen(i) && !heavy(i).contains { [7, 8, 15, 16].contains(z($0.0)) } }

        func inFiveOrSix(_ i: Int) -> Bool {
            // A ring of five or six through atom i.
            var frontier: [(Int, Int, Int)] = heavy(i).map { ($0.0, i, $0.0) }   // atom, from, first
            for _ in 0..<5 {
                var next: [(Int, Int, Int)] = []
                for (a, from, first) in frontier {
                    for (b, _) in heavy(a) where b != from {
                        if b == i { if a != first { return true }; continue }
                        next.append((b, a, first))
                    }
                }
                frontier = next
                if frontier.count > 2000 { return false }
            }
            return false
        }

        /// The lone pair is taken: a haem nitrogen, a histidine on zinc.
        func onMetal(_ i: Int) -> Bool { adj[i].contains { LigandInteractions.isMetal(z($0.0)) } }

        func acceptor(_ i: Int) -> Bool {
            if z(i) == 7 && onMetal(i) { return false }
            let h = heavy(i)
            switch z(i) {
            case 8:
                if h.count == 2 {
                    if unsaturated(i) { return false }                                        // furan
                    if h.contains(where: { c in heavy(c.0).contains { z($0.0) == 8 && $0.1 == .double } }) { return false }   // ester C–O–C
                }
                return h.count <= 2
            case 7:
                let nh = hydrogens(i).count
                if h.count + nh >= 4 || h.count == 3 { return false }
                if isAmine(i) { return explicit(i) && h.count + nh == 3 }                     // protonated unless the hydrogens say otherwise
                if nh > 0 { return false }
                if h.contains(where: { $0.1 == .triple }) { return true }
                if h.count == 2 {
                    if h.contains(where: { $0.1 == .double }) { return true }
                    // Aromatic or ring N without hydrogens in the file: either tautomer of an azole.
                    return inFiveOrSix(i) && (h.contains { $0.1 == .aromatic } || (!explicit(i) && isAzole(i)))
                }
                return false
            default: return false
            }
        }

        /// N–H of a ring that has a second nitrogen without substituent (imidazole, pyrazole…): the hydrogen may be on either.
        func isAzole(_ i: Int) -> Bool {
            for (a, _) in heavy(i) {
                if z(a) == 7, heavy(a).count == 2 { return true }
                for (b, _) in heavy(a) where b != i && z(b) == 7 && heavy(b).count == 2 && inFiveOrSix(b) && inFiveOrSix(i) && sameFive(i, b) { return true }
            }
            return false
        }

        func sameFive(_ i: Int, _ j: Int) -> Bool {
            // i–a–j and i–b–c–j: a ring of five.
            let a = Set(heavy(i).map(\.0)), b = Set(heavy(j).map(\.0))
            guard a.contains(where: { b.contains($0) }) else { return false }
            return a.contains { x in !b.contains(x) && heavy(x).contains { b.contains($0.0) && $0.0 != i && !a.contains($0.0) } }
        }

        func donor(_ i: Int) -> Donor? {
            guard z(i) == 7 || z(i) == 8, !onMetal(i) else { return nil }
            let hs = hydrogens(i)
            if !hs.isEmpty { return Donor(atom: i, hydrogens: hs.map { p[$0] }, rotor: nil, count: hs.count) }
            if explicit(i) { return nil }
            let h = heavy(i), n = p[i]
            func dir(_ v: Vec3) -> Vec3? { let l = simd_length(v); return l > 1e-3 ? v / l : nil }
            if z(i) == 8 {
                if h.isEmpty { return Donor(atom: i, hydrogens: [], rotor: nil, count: 2) }
                guard h.count == 1, h[0].1 == .single, !isAcidOxygen(i), [6, 7, 14, 5].contains(z(h[0].0)) else { return nil }
                return Donor(atom: i, hydrogens: [], rotor: p[h[0].0], count: 1)
            }
            let reach = 1.01   // N–H, Å
            if h.count == 3 {
                guard isAmine(i), let d = dir(n * 3 - p[h[0].0] - p[h[1].0] - p[h[2].0]) else { return nil }
                return Donor(atom: i, hydrogens: [n + d * reach], rotor: nil, count: 1)
            }
            if h.count == 2 {
                guard let out = dir((dir(n - p[h[0].0]) ?? .zero) + (dir(n - p[h[1].0]) ?? .zero)) else { return nil }
                if isAmine(i) {
                    guard let side = dir(simd_cross(n - p[h[0].0], n - p[h[1].0])) else { return nil }
                    return Donor(atom: i, hydrogens: [n + (out * 0.577 + side * 0.816) * reach, n + (out * 0.577 - side * 0.816) * reach], rotor: nil, count: 2)
                }
                if h.contains(where: { $0.1 == .double }) && !isAzole(i) { return nil }                    // pyridine, imine
                if h.allSatisfy({ $0.1 == .aromatic }) && !isAzole(i) && !isPyrrole(i) { return nil }
                return Donor(atom: i, hydrogens: [n + out * reach], rotor: nil, count: 1)
            }
            guard h.count == 1, h[0].1 != .triple else { return nil }
            let c = h[0].0
            if isAmine(i) { return Donor(atom: i, hydrogens: [], rotor: p[c], count: 3) }
            // NH2 of an amide, aniline, amidine or guanidine: in the plane of the neighbour.
            guard z(c) == 6, let axis = dir(n - p[c]), let other = heavy(c).first(where: { $0.0 != i })?.0,
                  let side = dir((p[other] - p[c]) - axis * simd_dot(p[other] - p[c], axis)) else { return Donor(atom: i, hydrogens: [], rotor: p[c], count: 2) }
            return Donor(atom: i, hydrogens: [n + (axis * 0.5 + side * 0.866) * reach, n + (axis * 0.5 - side * 0.866) * reach], rotor: nil, count: 2)
        }

        /// Aromatic nitrogen with two neighbours in a five-membered ring without another such heteroatom.
        func isPyrrole(_ i: Int) -> Bool {
            let h = heavy(i).map(\.0)
            guard h.count == 2 else { return false }
            return heavy(h[0]).contains { a in a.0 != i && heavy(h[1]).contains { b in b.0 != i && heavy(a.0).contains { $0.0 == b.0 } } }
        }

        /// Charged groups (PLIP: Arg, Lys, His, Asp, Glu of the protein; amines, guanidines, acids… of the ligand; phosphates of both).
        func charges(_ atoms: [Int], residue: String?) -> [Charged] {
            func centre(_ a: [Int]) -> Vec3 { a.reduce(Vec3.zero) { $0 + p[$1] } / Double(a.count) }
            var out: [Charged] = []
            for i in atoms {
                let h = heavy(i)
                switch z(i) {
                case 6:
                    let o = h.filter { z($0.0) == 8 && heavy($0.0).count == 1 }.map(\.0)
                    if o.count == 2, h.count == 3, h.contains(where: { z($0.0) == 6 }), o.allSatisfy({ hydrogens($0).isEmpty }) { out.append(Charged(positive: false, atoms: o, center: centre(o))) }
                    let n = h.filter { z($0.0) == 7 }.map(\.0)
                    if n.count == 3, h.count == 3, n.contains(where: { heavy($0).count == 1 }) { out.append(Charged(positive: true, atoms: n, center: centre(n))) }
                case 7:
                    if h.count == 4 || (isAmine(i) && (!explicit(i) || h.count + hydrogens(i).count == 4)) { out.append(Charged(positive: true, atoms: [i], center: p[i])) }
                case 15, 16:
                    let o = h.filter { z($0.0) == 8 }.map(\.0), free = o.filter { heavy($0).count == 1 && hydrogens($0).isEmpty }
                    if z(i) == 15 ? free.count >= 2 : (free.count >= 3 || (o.count == 4 && free.count >= 3)) { out.append(Charged(positive: false, atoms: [i] + free, center: p[i])) }
                    if z(i) == 16, h.count == 3, h.allSatisfy({ z($0.0) == 6 }) { out.append(Charged(positive: true, atoms: [i], center: p[i])) }
                default: break
                }
            }
            if residue == "HIS" || residue == "HIP" || residue == "HSP" {
                let n = atoms.filter { z($0) == 7 && ["ND1", "NE2"].contains(m.atoms[$0].label ?? "") }
                if n.count == 2, !explicit(n[0]) || n.allSatisfy({ !hydrogens($0).isEmpty }) { out.append(Charged(positive: true, atoms: n, center: centre(n))) }
            }
            return out
        }

        /// Aromatic (or flat) rings of five and six atoms.
        func rings(_ atoms: [Int], planarity: Double) -> [Ring] {
            let a = atoms.filter { z($0) > 1 && !LigandInteractions.isMetal(z($0)) }
            guard a.count >= 5 else { return [] }
            return m.subMolecule(a).smallestSetOfSmallestRings().compactMap { r in
                guard r.count == 5 || r.count == 6 else { return nil }
                let q = r.map { a[$0] }.map { p[$0] }, n = q.count
                let c = q.reduce(Vec3.zero, +) / Double(n)
                var normals: [Vec3] = [], sum = Vec3.zero
                for k in 0..<n {
                    let v = simd_cross(q[(k + 1) % n] - q[k], q[(k + n - 1) % n] - q[k]), l = simd_length(v)
                    guard l > 1e-3 else { return nil }
                    normals.append(v / l); sum += v / l
                }
                let ids = r.map { a[$0] }
                let aromatic = ids.indices.allSatisfy { k in adj[ids[k]].contains { $0.0 == ids[(k + 1) % n] && $0.1 == .aromatic } }
                let limit = cos((aromatic ? 4 : 1) * planarity * .pi / 180)
                for x in 0..<n { for y in 0..<x where simd_dot(normals[x], normals[y]) < limit { return nil } }
                // A flat ring of sp3 atoms does not occur; one with few double bonds is no π system.
                guard ids.filter({ unsaturated($0) }).count >= n - 1 else { return nil }
                return Ring(atoms: ids, center: c, normal: sum / simd_length(sum))
            }
        }
    }

    static func degrees(_ a: Vec3, _ b: Vec3) -> Double {
        let l = simd_length(a) * simd_length(b)
        return l > 1e-9 ? acos(max(-1, min(1, simd_dot(a, b) / l))) * 180 / .pi : 0
    }

    /// The best D–H…A angle and which hydrogen makes it (nil hydrogen: a free one).
    static func donorAngle(_ d: Donor, at x: Vec3, to a: Vec3) -> (angle: Double, hydrogen: Int?) {
        if !d.hydrogens.isEmpty {
            var best = (0.0, 0)
            for (k, h) in d.hydrogens.enumerated() { let v = degrees(x - h, a - h); if v > best.0 { best = (v, k) } }
            return (best.0, best.1)
        }
        guard let r = d.rotor else { return (180, nil) }
        let delta = abs(109.5 - degrees(r - x, a - x)) * .pi / 180, l = simd_length(a - x), oh = 0.98
        let ha = (oh * oh + l * l - 2 * oh * l * cos(delta)).squareRoot()
        return (acos(max(-1, min(1, (oh * oh + ha * ha - l * l) / (2 * oh * ha)))) * 180 / .pi, nil)
    }

    // MARK: Detection

    /// `groups`: the residue of every atom (-1: none); `names`: residue names; `water`: per group.
    public static func find(in m: Molecule, ligand: [Int], groups: [Int], names: [String], water: [Bool], includeWater: Bool = false,
                            criteria c: Criteria = .plip) -> [Contact] {
        let n = m.atoms.count
        guard groups.count == n, !ligand.isEmpty else { return [] }
        var isLigand = [Bool](repeating: false, count: n)
        for i in ligand where i < n { isLigand[i] = true }
        let p = m.atoms.map(\.position)
        // The site: whole residues with an atom within `site` of the ligand.
        var lo = Vec3(repeating: .infinity), hi = Vec3(repeating: -.infinity)
        for i in ligand { lo = simd_min(lo, p[i]); hi = simd_max(hi, p[i]) }
        let r = c.site, r2 = r * r
        var near = Set<Int>()
        for i in 0..<n where !isLigand[i] && groups[i] >= 0 && !near.contains(groups[i]) {
            let q = p[i]
            if q.x < lo.x - r || q.x > hi.x + r || q.y < lo.y - r || q.y > hi.y + r || q.z < lo.z - r || q.z > hi.z + r { continue }
            if ligand.contains(where: { simd_length_squared(p[$0] - q) < r2 }) { near.insert(groups[i]) }
        }
        near = near.filter { includeWater || !($0 < water.count && water[$0]) }
        var members: [Int: [Int]] = [:]
        for i in 0..<n where !isLigand[i] && near.contains(groups[i]) { members[groups[i], default: []].append(i) }
        var adj = [[(Int, BondOrder)]](repeating: [], count: n)
        var withH = Set<Int>()
        var g = groups
        for i in ligand { g[i] = -1 }
        for b in m.bonds where b.a < n && b.b < n {
            adj[b.a].append((b.b, b.order)); adj[b.b].append((b.a, b.order))
            if m.atoms[b.a].atomicNumber == 1 { withH.insert(g[b.b]) } else if m.atoms[b.b].atomicNumber == 1 { withH.insert(g[b.a]) }
        }
        let s = Site(m: m, adj: adj, p: p, group: g, withH: withH)
        func dist(_ a: Vec3, _ b: Vec3) -> Double { simd_length(a - b) }

        let lig = ligand.filter { s.z($0) > 1 }
        let ligDonors = lig.compactMap(s.donor), ligAcceptors = lig.filter(s.acceptor), ligCharges = s.charges(lig, residue: nil)
        let ligRings = s.rings(lig, planarity: c.planarity)
        func hydrophobic(_ i: Int) -> Bool { s.z(i) == 6 && s.adj[i].allSatisfy { s.z($0.0) == 6 || s.z($0.0) == 1 } }
        let ligCarbon = lig.filter(hydrophobic)
        let ligMetals = lig.filter { isMetal(s.z($0)) }
        func binds(_ i: Int) -> Bool { [7, 8, 16].contains(s.z(i)) && !(s.z(i) == 7 && (s.heavy(i).count >= 3 || s.isAmine(i) && s.heavy(i).count > 1)) }

        var out: [Contact] = []
        struct HBond { var contact: Contact; var donor: Int; var hydrogen: Int?; var capacity: Int }
        var hbonds: [HBond] = [], phobic: [Contact] = []

        for k in members.keys.sorted() {
            let all = members[k]!, atoms = all.filter { s.z($0) > 1 }, name = k < names.count ? names[k].uppercased() : ""
            guard !atoms.isEmpty else { continue }
            var bonded = Set<Int>()   // partner atoms bonded to the ligand, and their neighbours
            // Covalent bonds and metals.
            for i in lig { for (j, _) in adj[i] where g[j] == k && s.z(j) > 1 && !isMetal(s.z(i)) && !isMetal(s.z(j)) {
                out.append(Contact(kind: .covalent, group: k, ligandAtoms: [i], partnerAtoms: [j], distance: dist(p[i], p[j])))
                bonded.insert(j); for (q, _) in adj[j] { bonded.insert(q) }
            } }
            for i in ligMetals { for j in atoms where binds(j) && dist(p[i], p[j]) < c.metal {
                out.append(Contact(kind: .metal, group: k, ligandAtoms: [i], partnerAtoms: [j], distance: dist(p[i], p[j]), detail: "metal"))
                bonded.insert(j)
            } }
            for j in atoms where isMetal(s.z(j)) { for i in lig where binds(i) && dist(p[i], p[j]) < c.metal {
                out.append(Contact(kind: .metal, group: k, ligandAtoms: [i], partnerAtoms: [j], distance: dist(p[i], p[j]), detail: "donor"))
            } }
            // Salt bridges.
            let charges = s.charges(atoms, residue: name)
            var salts: [(Set<Int>, Set<Int>)] = []
            for a in ligCharges { for b in charges where a.positive != b.positive {
                let d = dist(a.center, b.center)
                guard d > 0.5, d < c.saltBridge else { continue }
                salts.append((Set(a.atoms), Set(b.atoms)))
                out.append(Contact(kind: .saltBridge, group: k, ligandAtoms: a.atoms, partnerAtoms: b.atoms, distance: d, detail: a.positive ? "cation" : "anion"))
            } }
            // Hydrogen bonds, not between the groups of a salt bridge.
            func bond(_ d: Donor, _ a: Int, ligandDonates: Bool) {
                let i = ligandDonates ? d.atom : a, j = ligandDonates ? a : d.atom
                let l = dist(p[i], p[j])
                guard l > 0.5, l < c.hydrogenBond, !bonded.contains(j), !salts.contains(where: { $0.0.contains(i) && $0.1.contains(j) }) else { return }
                let v = donorAngle(d, at: p[d.atom], to: p[a])
                guard v.angle > c.donorAngle else { return }
                hbonds.append(HBond(contact: Contact(kind: .hydrogenBond, group: k, ligandAtoms: [i], partnerAtoms: [j], distance: l,
                                                     angle: d.hydrogens.isEmpty ? nil : v.angle, detail: ligandDonates ? "donor" : "acceptor"),
                                    donor: d.atom, hydrogen: v.hydrogen, capacity: d.count))
            }
            let near = atoms.filter { j in lig.contains { simd_length_squared(p[$0] - p[j]) < 36 } }
            for j in near {
                if s.acceptor(j) { for d in ligDonors { bond(d, j, ligandDonates: true) } }
                if let d = s.donor(j) { for a in ligAcceptors { bond(d, a, ligandDonates: false) } }
            }
            // Halogen bonds.
            for x in lig where [17, 35, 53].contains(s.z(x)) && adj[x].count == 1 && s.z(adj[x][0].0) == 6 {
                for a in near where [7, 8, 16].contains(s.z(a)) {
                    let y = s.heavy(a)
                    guard y.count == 1, [6, 7, 15, 16].contains(s.z(y[0].0)) else { continue }
                    let l = dist(p[x], p[a])
                    guard l > 0.5, l < c.halogen else { continue }
                    let atX = degrees(p[adj[x][0].0] - p[x], p[a] - p[x]), atA = degrees(p[y[0].0] - p[a], p[x] - p[a])
                    guard abs(atX - c.halogenDonorAngle) < c.halogenDeviation, abs(atA - c.halogenAcceptorAngle) < c.halogenDeviation else { continue }
                    out.append(Contact(kind: .halogenBond, group: k, ligandAtoms: [x], partnerAtoms: [a], distance: l, angle: atX, detail: "donor"))
                }
            }
            // Rings.
            let rings = s.rings(atoms, planarity: c.planarity)
            var stacked: [(Ring, Ring)] = []
            func offset(_ point: Vec3, _ ring: Ring) -> Double {
                let v = point - ring.center
                return simd_length(v - ring.normal * simd_dot(v, ring.normal))
            }
            for a in ligRings { for b in rings {
                let d = dist(a.center, b.center)
                guard d > 0.5, d < c.stacking, min(offset(b.center, a), offset(a.center, b)) < c.stackingOffset else { continue }
                let v = degrees(a.normal, b.normal), t = min(v, 180 - v)
                guard t < c.stackingAngle || t > 90 - c.stackingAngle else { continue }
                stacked.append((a, b))
                out.append(Contact(kind: .stacking, group: k, ligandAtoms: a.atoms, partnerAtoms: b.atoms, distance: d, angle: t, detail: t < c.stackingAngle ? "parallel" : "T-shaped"))
            } }
            // Cation–π. A charged histidine that stacks counts as stacking.
            for q in charges where q.positive { for a in ligRings {
                let d = dist(q.center, a.center)
                guard d > 0.5, d < c.cationPi, offset(q.center, a) < c.stackingOffset, !stacked.contains(where: { $0.0.atoms == a.atoms && !Set($0.1.atoms).isDisjoint(with: q.atoms) }) else { continue }
                out.append(Contact(kind: .cationPi, group: k, ligandAtoms: a.atoms, partnerAtoms: q.atoms, distance: d, detail: "ring"))
            } }
            for q in ligCharges where q.positive { for b in rings {
                let d = dist(q.center, b.center)
                guard d > 0.5, d < c.cationPi, offset(q.center, b) < c.stackingOffset, !stacked.contains(where: { $0.1.atoms == b.atoms && !Set($0.0.atoms).isDisjoint(with: q.atoms) }) else { continue }
                // A tertiary amine must turn its N–H, not its substituents, to the ring (PLIP).
                let h = s.heavy(q.atoms[0])
                if q.atoms.count == 1, h.count == 3 {
                    let v = degrees(b.normal, simd_cross(p[h[1].0] - p[h[0].0], p[h[2].0] - p[h[0].0]))
                    if min(v, 180 - v) > 30 { continue }
                }
                out.append(Contact(kind: .cationPi, group: k, ligandAtoms: q.atoms, partnerAtoms: b.atoms, distance: d, detail: "cation"))
            } }
            // Hydrophobic contacts: not within a pair of stacked rings; the closest atom of the residue for each ligand atom.
            var closest: [Int: Contact] = [:]
            for j in near where hydrophobic(j) && !bonded.contains(j) { for i in ligCarbon {
                let l = dist(p[i], p[j])
                guard l > 0.5, l < c.hydrophobic, !stacked.contains(where: { $0.0.atoms.contains(i) && $0.1.atoms.contains(j) }) else { continue }
                if let old = closest[i], old.distance <= l { continue }
                closest[i] = Contact(kind: .hydrophobic, group: k, ligandAtoms: [i], partnerAtoms: [j], distance: l)
            } }
            // Neighbouring ligand atoms touching the same atom: the closest of each patch.
            for (_, list) in Dictionary(grouping: closest.values, by: { $0.partnerAtoms[0] }) {
                var left = Dictionary(uniqueKeysWithValues: list.map { ($0.ligandAtoms[0], $0) })
                while let first = left.keys.min() {
                    var patch: [Contact] = [], queue = [first]
                    while let i = queue.popLast() { if let x = left.removeValue(forKey: i) { patch.append(x); for (q, _) in adj[i] where left[q] != nil { queue.append(q) } } }
                    if let best = patch.min(by: { ($0.distance, $0.ligandAtoms[0]) < ($1.distance, $1.ligandAtoms[0]) }) { phobic.append(best) }
                }
            }
        }
        // One hydrogen bond per hydrogen and per pair of atoms, the straightest first.
        var used = Set<Int>(), usedH = Set<Int>(), free: [Int: Int] = [:]
        func straight(_ b: HBond) -> Double { b.contact.angle ?? 150 }
        for b in hbonds.sorted(by: { (-straight($0), $0.contact.distance, $0.donor) < (-straight($1), $1.contact.distance, $1.donor) }) {
            let i = b.contact.ligandAtoms[0], j = b.contact.partnerAtoms[0]
            guard used.insert(i * n + j).inserted else { continue }
            if let h = b.hydrogen { guard usedH.insert(b.donor * 8 + h).inserted else { continue } } else {
                guard free[b.donor, default: 0] < b.capacity else { continue }
                free[b.donor, default: 0] += 1
            }
            out.append(b.contact)
        }
        out += phobic
        let rank = Dictionary(uniqueKeysWithValues: Kind.allCases.enumerated().map { ($1, $0) })
        return out.sorted { (rank[$0.kind]!, $0.distance, $0.group, $0.ligandAtoms[0]) < (rank[$1.kind]!, $1.distance, $1.group, $1.ligandAtoms[0]) }
    }
}
