import Foundation
import simd
import MolCore

/// A 2D structure being drawn in the editor: heavy atoms with 2D positions (in bond lengths), bonds and charges.
/// Hydrogens are implicit (normal valences), as in ChemDraw.
@MainActor
final class SketchModel: ObservableObject {
    enum Tool: Hashable {
        case draw          // click empty: atom; click atom: grow a bond; drag atom→atom/space: bond; click bond: cycle order
        case element(Int)  // click atom: change element; click empty: new atom of that element
        case bond(BondOrder)  // click bond: set order; drag/click like draw with that order
        case ring(Int, aromatic: Bool)  // click empty: ring; click atom: spiro ring; click bond: fused ring
        case chain         // drag from an atom (or empty space) to draw a zig-zag chain
        case charge(Int)   // +1 / -1
        case erase
        case label         // click atom: type a free-text label (R1, Ar)
    }

    @Published private(set) var molecule = Molecule()
    @Published private(set) var points: [Vec2] = []
    @Published private(set) var charges: [Int] = []
    @Published var tool: Tool = .draw
    /// Element for new atoms with the draw/bond/chain tools (C unless an element was picked).
    @Published var drawElement = 6
    @Published var hover: Hit = .none
    /// Atoms of the zig-zag chain being dragged (preview).
    @Published var chainPreview: [Vec2] = []
    /// The element each atom had before it was labelled (0: none).
    private var unlabelled: [Int] = []
    /// The atom whose label is being typed.
    @Published var editingLabel: Int?
    private typealias State = (molecule: Molecule, points: [Vec2], charges: [Int], unlabelled: [Int])
    private var state: State {
        get { (molecule, points, charges, unlabelled) }
        set { (molecule, points, charges, unlabelled) = newValue; hover = .none; editingLabel = nil }
    }
    private var undoStack: [State] = []
    private var redoStack: [State] = []

    enum Hit: Equatable { case none, atom(Int), bond(Int) }

    var isEmpty: Bool { molecule.atoms.isEmpty }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var depiction: Depiction { Depiction.sketch(molecule, points: points, charges: charges) }

    /// SMILES of the sketch (implicit hydrogens), or nil when empty.
    var smiles: String? { build?.smiles }

    /// The SMILES to build in 3D and the free-text labels of its atoms (by position in the SMILES, which can't hold them).
    var build: (smiles: String, labels: [Int: String])? {
        guard !isEmpty else { return nil }
        // Hydrogens explicit, so charged atoms keep theirs ([NH3+], not [N+]).
        let d = depiction
        var m = molecule
        var q = charges
        for i in 0..<molecule.atoms.count {
            for _ in 0..<d.hydrogenCount[i] {
                let h = m.atoms.count
                m.atoms.append(Atom(id: h, atomicNumber: 1, position: .zero))
                m.bonds.append(Bond(i, h)); q.append(0)
            }
        }
        let w = SMILES.writeOrdered(m, formalCharges: q)
        var labels: [Int: String] = [:]
        for (k, i) in w.order.enumerated() { if let l = m.atoms[i].pseudoLabel { labels[k] = l } }
        return (w.smiles, labels)
    }

    // MARK: Editing primitives

    private func snapshot() {
        undoStack.append(state)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(state)
        state = s
    }

    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(state)
        state = s
    }

    func clear() {
        guard !isEmpty else { return }
        snapshot()
        state = (Molecule(), [], [], [])
    }

    /// Start from an existing depiction (e.g. the 3D structure's drawing).
    func load(_ d: Depiction) {
        snapshot()
        var m = Molecule(title: d.molecule.title)
        for (i, a) in d.molecule.atoms.enumerated() {
            var atom = Atom(id: i, atomicNumber: a.atomicNumber, position: .zero)
            atom.pseudoLabel = a.pseudoLabel
            m.atoms.append(atom)
        }
        for (k, b) in d.molecule.bonds.enumerated() { m.bonds.append(Bond(b.a, b.b, order: d.displayOrders[k])) }
        let c = centroid(d.points)
        state = (m, d.points.map { $0 - c }, d.formalCharge, [Int](repeating: 0, count: m.atoms.count))
    }

    @discardableResult
    private func addAtom(_ z: Int, at p: Vec2) -> Int {
        let i = molecule.atoms.count
        molecule.atoms.append(Atom(id: i, atomicNumber: z, position: .zero))
        points.append(p); charges.append(0); unlabelled.append(0)
        return i
    }

    private func bondIndex(_ a: Int, _ b: Int) -> Int? {
        molecule.bonds.firstIndex { ($0.a == a && $0.b == b) || ($0.a == b && $0.b == a) }
    }

    private func neighbours(_ i: Int) -> [Int] {
        molecule.bonds.compactMap { $0.a == i ? $0.b : ($0.b == i ? $0.a : nil) }
    }

    /// Atom within `radius` (bond lengths) of `p`.
    func atom(near p: Vec2, radius: Double = 0.28) -> Int? {
        var best: (Int, Double)?
        for (i, q) in points.enumerated() {
            let d = simd_distance(p, q)
            if d < radius && (best == nil || d < best!.1) { best = (i, d) }
        }
        return best?.0
    }

    /// Bond whose segment passes within `radius` of `p`.
    func bond(near p: Vec2, radius: Double = 0.18) -> Int? {
        var best: (Int, Double)?
        for (k, b) in molecule.bonds.enumerated() {
            let a = points[b.a], c = points[b.b]
            let e = c - a, l2 = simd_length_squared(e)
            guard l2 > 1e-9 else { continue }
            let t = max(0.1, min(0.9, simd_dot(p - a, e) / l2))
            let d = simd_distance(p, a + e * t)
            if d < radius && (best == nil || d < best!.1) { best = (k, d) }
        }
        return best?.0
    }

    func hitTest(_ p: Vec2) -> Hit {
        if let a = atom(near: p) { return .atom(a) }
        if let b = bond(near: p) { return .bond(b) }
        return .none
    }

    /// Where a new bond from atom `i` should point (120° zig-zag, away from crowding).
    func growDirection(from i: Int) -> Vec2 {
        let nb = neighbours(i)
        let p = points[i]
        if nb.count == 1 {
            let v = nb[0]
            let back = simd_normalize(p - points[v])
            // continue the zig-zag: ±60° from the incoming direction, on the side away from v's other neighbours
            func rot(_ d: Vec2, _ deg: Double) -> Vec2 { let a = deg * .pi / 180; return Vec2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a)) }
            let c1 = rot(back, 60), c2 = rot(back, -60)
            func crowd(_ d: Vec2) -> Double {
                let q = p + d
                return points.enumerated().reduce(0) { $0 + ($1.offset == i ? 0 : 1 / max(simd_distance_squared($1.element, q), 0.05)) }
            }
            return crowd(c1) <= crowd(c2) ? c1 : c2
        }
        if nb.isEmpty { return Vec2(cos(Double.pi / 6), sin(Double.pi / 6)) }
        return Depiction.freeDirectionsPublic(at: p, neighbours: nb.map { points[$0] }, count: 1).first ?? Vec2(1, 0)
    }

    // MARK: Tool actions (model coordinates)

    func click(at p: Vec2) {
        let hit = hitTest(p)
        switch tool {
        case .draw, .chain:
            switch hit {
            case .none: snapshot(); addAtom(drawElement, at: p)
            case .atom(let i): snapshot(); grow(from: i, element: drawElement, order: .single)
            case .bond(let k): snapshot(); cycleOrder(k)
            }
        case .element(let z):
            switch hit {
            case .none: snapshot(); addAtom(z, at: p)
            case .atom(let i):
                snapshot()
                if molecule.atoms[i].atomicNumber == z { grow(from: i, element: z, order: .single) }
                else { molecule.atoms[i].atomicNumber = z; molecule.atoms[i].pseudoLabel = nil }
            case .bond: break
            }
        case .bond(let order):
            switch hit {
            case .none: snapshot(); let a = addAtom(drawElement, at: p); grow(from: a, element: drawElement, order: order)
            case .atom(let i): snapshot(); grow(from: i, element: drawElement, order: order)
            case .bond(let k): snapshot(); molecule.bonds[k].order = molecule.bonds[k].order == order && order != .single ? .single : order
            }
        case .ring(let size, let aromatic):
            snapshot()
            switch hit {
            case .none: placeRing(size: size, aromatic: aromatic, center: p)
            case .atom(let i): spiroRing(size: size, aromatic: aromatic, at: i)
            case .bond(let k): fusedRing(size: size, aromatic: aromatic, on: k)
            }
        case .charge(let q):
            if case .atom(let i) = hit { snapshot(); charges[i] += q }
        case .label:
            if case .atom(let i) = hit { editingLabel = i }
        case .erase:
            switch hit {
            case .atom(let i): snapshot(); deleteAtom(i)
            case .bond(let k): snapshot(); molecule.bonds.remove(at: k)
            case .none: break
            }
        }
        hover = hitTest(p)
    }

    /// Free text on an atom makes it a generic atom, drawn as typed; empty text gives its element back.
    func setLabel(_ i: Int, _ text: String) {
        editingLabel = nil
        guard molecule.atoms.indices.contains(i) else { return }
        let new = PseudoLabel.clean(text)
        guard new != molecule.atoms[i].pseudoLabel else { return }
        snapshot()
        let z = molecule.atoms[i].atomicNumber
        if new != nil { if z != 0 { unlabelled[i] = z }; molecule.atoms[i].atomicNumber = 0 }
        else if z == 0 { molecule.atoms[i].atomicNumber = unlabelled[i] }
        molecule.atoms[i].pseudoLabel = new
    }

    /// Drag from `a` to `b`: a bond to an existing atom, or to a new atom (snapped to one bond length).
    func drag(from a: Vec2, to b: Vec2) {
        if case .chain = tool { commitChain(from: a, to: b); return }
        let order: BondOrder = { if case .bond(let o) = tool { return o }; return .single }()
        let start = atom(near: a)
        let end = atom(near: b)
        snapshot()
        let i = start ?? addAtom(drawElement, at: a)
        if let j = end, j != i {
            if let k = bondIndex(i, j) { molecule.bonds[k].order = order == .single ? next(molecule.bonds[k].order) : order }
            else { molecule.bonds.append(Bond(i, j, order: order)) }
        } else if end == nil {
            let d = b - points[i]
            let len = simd_length(d)
            guard len > 0.2 else { return }
            // snap the angle to 30° steps, length to one bond
            let ang = (atan2(d.y, d.x) / (.pi / 6)).rounded() * (.pi / 6)
            let q = points[i] + Vec2(cos(ang), sin(ang))
            if let j = atom(near: q, radius: 0.3), j != i {
                if bondIndex(i, j) == nil { molecule.bonds.append(Bond(i, j, order: order)) }
            } else {
                let j = addAtom(drawElement, at: q)
                molecule.bonds.append(Bond(i, j, order: order))
            }
        }
    }

    /// Zig-zag chain preview while dragging with the chain tool.
    func previewChain(from a: Vec2, to b: Vec2) {
        let start = atom(near: a).map { points[$0] } ?? a
        let d = b - start
        let len = simd_length(d)
        guard len > 0.3 else { chainPreview = []; return }
        let n = max(1, Int((len / 0.866).rounded()))
        let u = d / len, perp = Vec2(-u.y, u.x)
        // Explicit loop: the one-line map is too slow for the type checker on some Swift versions (CI).
        var pts: [Vec2] = []
        for k in 0...n {
            let along: Vec2 = u * (Double(k) * 0.866)
            let side: Vec2 = perp * (k % 2 == 0 ? 0.0 : 0.5)
            pts.append(start + along + side)
        }
        chainPreview = pts
    }

    private func commitChain(from a: Vec2, to b: Vec2) {
        previewChain(from: a, to: b)
        let pts = chainPreview
        chainPreview = []
        guard pts.count >= 2 else { return }
        snapshot()
        var prev = atom(near: a) ?? addAtom(drawElement, at: pts[0])
        for q in pts.dropFirst() {
            let j = atom(near: q, radius: 0.25) ?? addAtom(drawElement, at: q)
            if j != prev && bondIndex(prev, j) == nil { molecule.bonds.append(Bond(prev, j)) }
            prev = j
        }
    }

    private func next(_ o: BondOrder) -> BondOrder { o == .single ? .double : o == .double ? .triple : .single }

    private func cycleOrder(_ k: Int) { molecule.bonds[k].order = next(molecule.bonds[k].order) }

    private func grow(from i: Int, element z: Int, order: BondOrder) {
        let q = points[i] + growDirection(from: i)
        if let j = atom(near: q, radius: 0.3), j != i {
            if bondIndex(i, j) == nil { molecule.bonds.append(Bond(i, j, order: order)) }
            return
        }
        let j = addAtom(z, at: q)
        molecule.bonds.append(Bond(i, j, order: order))
    }

    private func deleteAtom(_ i: Int) {
        molecule.bonds.removeAll { $0.a == i || $0.b == i }
        molecule.atoms.remove(at: i); points.remove(at: i); charges.remove(at: i); unlabelled.remove(at: i)
        for k in molecule.bonds.indices {
            if molecule.bonds[k].a > i { molecule.bonds[k].a -= 1 }
            if molecule.bonds[k].b > i { molecule.bonds[k].b -= 1 }
        }
        for k in molecule.atoms.indices { molecule.atoms[k].id = k }
    }

    // MARK: Rings

    private func ringPoints(size n: Int, center c: Vec2, start: Double) -> [Vec2] {
        let R = 0.5 / sin(.pi / Double(n))
        return (0..<n).map { k in c + R * Vec2(cos(start + Double(k) * 2 * .pi / Double(n)), sin(start + Double(k) * 2 * .pi / Double(n))) }
    }

    /// Add ring atoms at `pts`, reusing atoms already there; alternate double bonds when aromatic.
    private func addRing(_ pts: [Vec2], aromatic: Bool) {
        let ids = pts.map { q in atom(near: q, radius: 0.25) ?? addAtom(6, at: q) }
        for k in ids.indices {
            let a = ids[k], b = ids[(k + 1) % ids.count]
            guard a != b else { continue }
            let want: BondOrder = aromatic && k % 2 == 0 ? .double : .single
            if let e = bondIndex(a, b) {
                // keep an existing double bond; don't create two doubles at one atom
                if want == .double && molecule.bonds[e].order == .single && !hasDouble(a) && !hasDouble(b) { molecule.bonds[e].order = .double }
            } else {
                let order: BondOrder = want == .double && !hasDouble(a) && !hasDouble(b) ? .double : .single
                molecule.bonds.append(Bond(a, b, order: order))
            }
        }
    }

    private func hasDouble(_ i: Int) -> Bool {
        molecule.bonds.contains { ($0.a == i || $0.b == i) && $0.order != .single }
    }

    private func placeRing(size: Int, aromatic: Bool, center: Vec2) {
        addRing(ringPoints(size: size, center: center, start: .pi / 2), aromatic: aromatic)
    }

    private func spiroRing(size: Int, aromatic: Bool, at i: Int) {
        let dir = growDirection(from: i)
        let R = 0.5 / sin(.pi / Double(size))
        let c = points[i] + dir * R
        let start = atan2(points[i].y - c.y, points[i].x - c.x)
        addRing(ringPoints(size: size, center: c, start: start), aromatic: aromatic && neighbours(i).isEmpty)
    }

    private func fusedRing(size: Int, aromatic: Bool, on k: Int) {
        let b = molecule.bonds[k]
        let a = points[b.a], c = points[b.b]
        let mid = (a + c) / 2
        let e = c - a
        var perp = simd_normalize(Vec2(-e.y, e.x))
        // build on the side with fewer atoms
        var score = 0.0
        for q in points { score += simd_dot(q - mid, perp) }
        if score > 0 { perp = -perp }
        let apothem = 0.5 / tan(.pi / Double(size))
        let center = mid + perp * apothem
        let start = atan2(a.y - center.y, a.x - center.x)
        var pts = ringPoints(size: size, center: center, start: start)
        // make sure the ring walks a → c → … (orientation)
        if simd_distance(pts[1], c) > 0.2 { pts = [pts[0]] + pts[1...].reversed() }
        addRing(pts, aromatic: aromatic)
    }

    /// Re-lay out the sketch with the depiction engine (tidy angles and spacing).
    func clean() {
        guard !isEmpty else { return }
        snapshot()
        let laid = Depictor.layout(molecule)
        let c = centroid(laid)
        points = laid.map { $0 - c }
    }

    private func centroid(_ p: [Vec2]) -> Vec2 {
        p.isEmpty ? .zero : p.reduce(Vec2.zero, +) / Double(p.count)
    }
}
