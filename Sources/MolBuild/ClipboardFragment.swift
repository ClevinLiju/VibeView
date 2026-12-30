import Foundation
import MolSIMD
import MolCore

// Copy / paste of structure fragments (Windows port, "clipboard"). Not on macOS.
//
// Copy: the selected atoms and the bonds among them. Terminal hydrogens of selected heavy atoms come along even when
// they were not selected themselves (selecting the four heavy atoms of a Si(CH3)3 group copies the whole group).
// Every bond cut between the selection and the rest is recorded as an attachment point: the fragment atom, the unit
// direction of the cut bond (towards the atom that was left behind), that atom's element and the bond order.
//
// Paste as a separate piece: the fragment is added next to the existing structure (to the side given by `direction`,
// e.g. the screen's right, with a 3 Å gap), its open valences (the cut bonds) capped with hydrogens.
//
// Paste replacing an atom r (a terminal atom: exactly one bond, typically H or a halogen, to its host x):
// - attachment atom: the fragment's first recorded attachment point; a fragment without one (a whole molecule, or
//   structure text from another program) uses one of its hydrogens as the leaving atom — the hydrogen on the heavy
//   atom closest to the fragment's centroid (or the hydrogen the caller names). A single atom attaches as it is.
//   Further attachment points are capped with hydrogens.
// - r is removed; the attachment atom goes on the old x→r line at the ideal x–anchor bond length (covalent radii;
//   the new bond takes the order of the bond it replaces, aromatic counted as single), the fragment rotated so its
//   recorded attachment vector points back at x, then turned about the new bond in 5° steps to the torsion with the
//   fewest close contacts with the host (as the functional-group builder does). Real clashes (< 0.9 Å) are relaxed
//   with the force field moving only the new atoms; `relax: true` always runs a short clean-up of the new group.
// - atoms with more than one bond can't be replaced (ClipboardError.notTerminal).

public struct FragmentAttachment: Sendable, Equatable {
    /// Fragment atom that was bonded to an atom outside the selection.
    public var atom: Int
    /// Unit vector from `atom` towards the atom left behind.
    public var direction: Vec3
    /// Element of the atom left behind.
    public var neighborElement: Int
    public var order: BondOrder
    public init(atom: Int, direction: Vec3, neighborElement: Int, order: BondOrder) {
        self.atom = atom; self.direction = direction; self.neighborElement = neighborElement; self.order = order
    }
}

public struct ClipboardFragment: Sendable {
    public var molecule: Molecule
    public var attachments: [FragmentAttachment]
    public init(molecule: Molecule, attachments: [FragmentAttachment] = []) { self.molecule = molecule; self.attachments = attachments }
}

public enum ClipboardError: Error, LocalizedError, Equatable, Sendable {
    case emptySelection
    case emptyFragment
    case noSuchAtom
    case notTerminal(label: String, bonds: Int)
    case noAttachmentPoint
    case badAttachHydrogen

    public var errorDescription: String? {
        switch self {
        case .emptySelection: "Nothing is selected to copy."
        case .emptyFragment: "The copied fragment has no atoms."
        case .noSuchAtom: "There is no such atom to replace."
        case let .notTerminal(l, b):
            b == 0 ? "\(l) has no bond, so there is nothing to attach the fragment to. Pick a terminal atom (one bond), such as a hydrogen or halogen."
                   : "\(l) has \(b) bonds. Only a terminal atom (one bond), such as a hydrogen or halogen, can be replaced by a fragment."
        case .noAttachmentPoint: "The copied structure has no attachment point and no hydrogen to replace. Select the group (not the whole molecule) and copy it again."
        case .badAttachHydrogen: "The chosen attachment hydrogen is not a terminal hydrogen of the fragment."
        }
    }
}

public enum ClipboardEdit {
    // MARK: copy

    /// The atoms copied for `selection`: the selection plus terminal hydrogens of its atoms, in ascending order.
    public static func copiedAtoms(_ m: Molecule, selection: [Int]) -> [Int] {
        var sel = Set(selection.filter { m.atoms.indices.contains($0) })
        for i in Array(sel) where m.atoms[i].atomicNumber > 1 {
            for n in m.buildNeighbors(of: i) where Builder.isTerminalH(m, n) { sel.insert(n) }
        }
        return sel.sorted()
    }

    /// Copy `selection` (see the notes at the top of this file).
    public static func extract(_ m: Molecule, atoms selection: [Int]) throws -> ClipboardFragment {
        let atoms = copiedAtoms(m, selection: selection)
        guard !atoms.isEmpty else { throw ClipboardError.emptySelection }
        var map = [Int: Int]()
        var f = Molecule(title: m.title)
        for (k, i) in atoms.enumerated() {
            map[i] = k
            var a = m.atoms[i]; a.id = k; a.disorder = nil
            f.atoms.append(a)
        }
        var att = [FragmentAttachment]()
        for b in m.bonds {
            switch (map[b.a], map[b.b]) {
            case let (ia?, ib?): f.bonds.append(Bond(ia, ib, order: b.order))
            case let (ia?, nil): att.append(cut(m, inside: b.a, outside: b.b, k: ia, b.order))
            case let (nil, ib?): att.append(cut(m, inside: b.b, outside: b.a, k: ib, b.order))
            default: break
            }
        }
        if atoms.count == m.atoms.count { f.charge = m.charge; f.multiplicity = m.multiplicity }
        else {
            // Formal charges add up to the piece's own. Partial ones (Mulliken, a PDB column) don't: a neutral ring cut from a
            // calculation would be pasted as an ion.
            let q = f.atoms.map(\.charge), sum = q.reduce(0, +)
            f.charge = q.allSatisfy { $0 == $0.rounded() } && abs(sum) < 1000 ? Int(sum) : 0
            f.multiplicity = 1
        }
        att.sort { $0.atom < $1.atom }
        return ClipboardFragment(molecule: f, attachments: att)
    }

    private static func cut(_ m: Molecule, inside: Int, outside: Int, k: Int, _ order: BondOrder) -> FragmentAttachment {
        FragmentAttachment(atom: k, direction: bUnit(m.atoms[outside].position - m.atoms[inside].position),
                           neighborElement: m.atoms[outside].atomicNumber, order: order)
    }

    // MARK: paste as a separate piece

    /// The fragment with every attachment point capped by a hydrogen on the cut-bond line (skip: attachments not capped).
    public static func capped(_ f: ClipboardFragment, skip: Set<Int> = []) -> Molecule {
        var m = f.molecule
        for (k, a) in f.attachments.enumerated() where !skip.contains(k) && m.atoms.indices.contains(a.atom) {
            let p = m.atoms[a.atom].position + a.direction * BuildElements.bondLength(m.atoms[a.atom].atomicNumber, 1)
            let h = m.buildAddAtom(1, at: p)
            m.buildSetBond(a.atom, h, .single)
        }
        return m
    }

    /// Add the fragment to `m` as a disconnected piece beside the existing atoms (along `direction`, default +x).
    /// Returns the new molecule and the indices of the pasted atoms (always the last atoms).
    public static func pasteSeparate(_ f: ClipboardFragment, into m: Molecule, direction: Vec3? = nil, capHydrogens: Bool = true,
                                     gap: Double = 3.0) throws -> (molecule: Molecule, newAtoms: Range<Int>) {
        var frag = capHydrogens ? capped(f) : f.molecule
        guard !frag.atoms.isEmpty else { throw ClipboardError.emptyFragment }
        let fc = Editing.centroid(frag)
        var shift = -fc
        if !m.atoms.isEmpty {
            var dir = direction.map { simd_length($0) > 1e-9 ? simd_normalize($0) : Vec3(1, 0, 0) } ?? Vec3(1, 0, 0)
            if !(dir.x.isFinite && dir.y.isFinite && dir.z.isFinite) { dir = Vec3(1, 0, 0) }
            let mc = Editing.centroid(m)
            let hostMax = m.atoms.map { simd_dot($0.position - mc, dir) + BuildElements.covalentRadius($0.atomicNumber) }.max() ?? 0
            let fragMin = frag.atoms.map { simd_dot($0.position - fc, dir) - BuildElements.covalentRadius($0.atomicNumber) }.min() ?? 0
            shift = mc + dir * (hostMax - fragMin + gap) - fc
        }
        for i in frag.atoms.indices { frag.atoms[i].position += shift }
        var out = m
        let off = out.buildAppend(frag)
        if m.atoms.isEmpty { out.charge = frag.charge; out.multiplicity = frag.multiplicity } else { out.charge += frag.charge }
        return (out, off..<out.atoms.count)
    }

    // MARK: paste replacing an atom

    /// The attachment the fragment would use for a replacement: (fragment with the leaving atom removed and other
    /// attachment points capped, anchor index in it, unit attachment vector, order of the source bond).
    public static func attachmentPlan(_ f: ClipboardFragment, attachHydrogen: Int? = nil)
        throws -> (molecule: Molecule, anchor: Int, direction: Vec3, order: BondOrder) {
        let fm = f.molecule
        guard !fm.atoms.isEmpty else { throw ClipboardError.emptyFragment }
        if attachHydrogen == nil, let a = f.attachments.first, fm.atoms.indices.contains(a.atom) {
            let m = capped(f, skip: [0])
            return (m, a.atom, bUnit(a.direction), a.order)
        }
        // No recorded attachment: a hydrogen of the fragment is the leaving atom.
        let base = capped(f)
        var h = attachHydrogen
        if let hh = h {
            guard base.atoms.indices.contains(hh), Builder.terminalHost(base, hh) != nil else { throw ClipboardError.badAttachHydrogen }
        } else if base.atoms.count == 1 {
            return (base, 0, Vec3(1, 0, 0), .single)
        } else {
            let c = Editing.centroid(base)
            let hosts = base.atoms.indices.filter { base.atoms[$0].atomicNumber > 1 && base.buildNeighbors(of: $0).contains { Builder.isTerminalH(base, $0) } }
            guard let x = hosts.min(by: { simd_distance(base.atoms[$0].position, c) < simd_distance(base.atoms[$1].position, c) }) else {
                // A bare H2 or H–X: use any terminal hydrogen.
                guard let any = base.atoms.indices.first(where: { Builder.terminalHost(base, $0) != nil }) else { throw ClipboardError.noAttachmentPoint }
                return try attachmentPlan(ClipboardFragment(molecule: base), attachHydrogen: any)
            }
            // Of the host's hydrogens, the one pointing farthest from the centroid.
            h = base.buildNeighbors(of: x).filter { Builder.isTerminalH(base, $0) }
                .max { simd_dot(base.atoms[$0].position - c, base.atoms[$0].position - base.atoms[x].position)
                     < simd_dot(base.atoms[$1].position - c, base.atoms[$1].position - base.atoms[x].position) }
        }
        guard let hh = h, let x = Builder.terminalHost(base, hh) else { throw ClipboardError.noAttachmentPoint }
        let dir = bUnit(base.atoms[hh].position - base.atoms[x].position)
        let out = base.buildRemovingAtoms([hh])
        return (out, x - (hh < x ? 1 : 0), dir, .single)
    }

    /// Replace terminal atom `r` of `m` by the fragment (see the notes at the top of this file). Returns the new
    /// molecule and the indices of the fragment's atoms in it (always the last atoms).
    public static func replace(atom r: Int, in m: Molecule, with f: ClipboardFragment, attachHydrogen: Int? = nil,
                               relax: Bool = false) throws -> (molecule: Molecule, newAtoms: Range<Int>) {
        guard m.atoms.indices.contains(r) else { throw ClipboardError.noSuchAtom }
        let nb = m.buildNeighbors(of: r)
        guard nb.count == 1 else {
            throw ClipboardError.notTerminal(label: "\(BuildElements.symbol(m.atoms[r].atomicNumber))\(r + 1)", bonds: nb.count)
        }
        let x = nb[0]
        let plan = try attachmentPlan(f, attachHydrogen: attachHydrogen)
        var fm = plan.molecule
        let anchor = plan.anchor
        let replacedOrder = m.buildBond(x, r)?.order ?? .single
        let order: BondOrder = replacedOrder == .aromatic ? .single : replacedOrder
        let px = m.atoms[x].position
        let dir = bUnit(m.atoms[r].position - px)
        let len = BuildElements.bondLength(m.atoms[x].atomicNumber, fm.atoms[anchor].atomicNumber, order: order)
        let target = px + dir * len
        let anchorPos = fm.atoms[anchor].position
        let q = Builder.rotationAligning(plan.direction, to: -dir)
        // A dummy leaving atom on the new bond (towards x) lets the group builder's torsion scan treat it as a template.
        let dummy = fm.buildAddAtom(1, at: anchorPos + plan.direction)
        fm.buildSetBond(anchor, dummy, .single)
        var local = fm.atoms.map { target + q.act($0.position - anchorPos) }
        local = Builder.bestTorsion(local, about: dir, through: target, fragment: fm, anchor: anchor, leaving: dummy,
                                    host: m, x: x, skip: [r], planar: order == .double)
        fm.atoms.removeLast(); fm.bonds.removeAll { $0.a == dummy || $0.b == dummy }

        var out = m
        let off = out.atoms.count
        for (k, a) in fm.atoms.enumerated() { var na = a; na.id = off + k; na.position = local[k]; out.atoms.append(na) }
        for b in fm.bonds { out.bonds.append(Bond(b.a + off, b.b + off, order: b.order)) }
        out.buildSetBond(x, off + anchor, order)
        out.charge += fm.charge
        out = out.buildRemovingAtoms([r])
        let first = off - 1
        let range = first..<out.atoms.count
        if relax {
            let frozen = Set(0..<first)
            out = Cleanup.minimize(out, frozen: frozen, maxSteps: 200).molecule
        } else {
            out = Builder.relaxClashes(out, newFrom: first)
        }
        return (out, range)
    }

    /// Shortest distance between an atom in `a` and one in `b` (for clash checks).
    public static func minimumDistance(_ m: Molecule, _ a: Range<Int>, _ b: Range<Int>) -> Double {
        var best = Double.infinity
        for i in a { for j in b where i != j { best = min(best, simd_distance(m.atoms[i].position, m.atoms[j].position)) } }
        return best
    }
}
