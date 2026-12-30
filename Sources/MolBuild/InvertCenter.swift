import Foundation
import MolSIMD
import MolCore

/// Turns a stereocentre into its mirror image: two of its substituents change places by half a turn about the line between
/// them, each moving as one piece, so that every bond length and all angles inside them stay.
public enum InvertCenter {
    public struct Refusal: LocalizedError, CustomStringConvertible, Equatable {
        public var description: String
        public var errorDescription: String? { description }
    }

    /// The structure with the centre `c` (0-based) inverted. `relaxed`: the moved groups ran into others and were relaxed.
    public static func invert(_ m: Molecule, center c: Int) throws -> (molecule: Molecule, relaxed: Bool) {
        guard m.atoms.indices.contains(c) else { throw Refusal(description: "There is no atom \(c + 1).") }
        let name = "Atom \(c + 1) (\(Elements.symbol(m.atoms[c].atomicNumber)))"
        let before = Stereo.perceive(SMILES.identificationCopy(m))
        guard let centre = before.tetrahedral.first(where: { $0.center == c }) else { throw Refusal(description: "\(name) is not a stereocentre.") }
        let adj = m.adjacency(), o = m.atoms[c].position
        func direction(_ x: Int) -> Vec3 { simd_normalize(m.atoms[x].position - o) }
        /// What hangs on the substituent x; nil when it leads back to the centre through a ring.
        func branch(_ x: Int) -> Set<Int>? {
            var seen: Set<Int> = [c, x], next = [x]
            while let i = next.popLast() {
                for j in adj[i] {
                    if j == c, i != x { return nil }
                    if seen.insert(j).inserted { next.append(j) }
                }
            }
            return seen.subtracting([c])
        }
        var free = adj[c].compactMap { x in branch(x).map { (direction: direction(x), atoms: $0) } }
        if centre.neighbors.contains(c) {   // the lone pair can change places too
            free.append((simd_normalize(-adj[c].reduce(Vec3.zero) { $0 + direction($1) }), []))
        }
        free.sort { ($0.atoms.count, $0.atoms.min() ?? 0) < ($1.atoms.count, $1.atoms.min() ?? 0) }
        guard free.count > 1 else {
            throw Refusal(description: "\(name) can't be inverted by swapping two substituents, because its rings hold \(free.isEmpty ? "all" : "all but one") of them. Build the other isomer from SMILES instead.")
        }
        let axis = simd_normalize(free[0].direction + free[1].direction)
        let moved = free[0].atoms.union(free[1].atoms)
        var out = m
        for i in moved {
            let w = m.atoms[i].position - o
            out.atoms[i].position = o + 2 * simd_dot(w, axis) * axis - w
        }
        let relaxed = clash(out, moved, center: c, adj)
        if relaxed { out = Cleanup.minimize(out, frozen: Set(m.atoms.indices).subtracting(moved), maxSteps: 500, keepMetals: true).molecule }
        guard Stereo.violations(out, StereoSpec(tetrahedral: [centre])).tetra.count == 1, out.atoms.allSatisfy({ $0.position.x.isFinite }) else {
            throw Refusal(description: "\(name) could not be inverted.")
        }
        return (out, relaxed)
    }

    /// Whether a moved atom comes much too close to one that stayed (three bonds away or more).
    private static func clash(_ m: Molecule, _ moved: Set<Int>, center: Int, _ adj: [[Int]]) -> Bool {
        let grid = NeighborGrid(positions: m.positions, cellSize: 3)
        for i in moved {
            let near = Set(adj[i]).union(adj[i].flatMap { adj[$0] })
            for j in grid.neighbors(of: m.atoms[i].position, within: 3) where !moved.contains(j) && j != center && !near.contains(j) {
                let contact = m.atoms[i].element.vdwRadius + m.atoms[j].element.vdwRadius
                if simd_distance(m.atoms[i].position, m.atoms[j].position) < 0.72 * contact { return true }
            }
        }
        return false
    }
}
