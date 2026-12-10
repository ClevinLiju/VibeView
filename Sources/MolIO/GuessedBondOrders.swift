import Foundation
import MolCore

// Bond orders for structures whose reader joined the atoms by distance itself (every bond single). Without this the
// loaders saw "bonds already there" and never perceived orders, so ORCA outputs, inputs and Hessians drew every ring
// with single bonds.

public extension MoleculeFileFormat {
    /// Readers that make their own distance-based (all single) bonds rather than stating orders.
    var guessesConnectivity: Bool { [.orcaOutput, .orcaInput, .orcaHessian, .xtbOutput].contains(self) }
}

public enum GuessedBondOrders {
    /// Above this, perception is left out (proteins, big clusters): same limit as the app's loader.
    public static let maxAtoms = 2000

    /// Perceives orders when every bond is single. Stated orders, periodic cells and very big structures are left as
    /// they are.
    public static func perceive(_ m: inout Molecule) {
        guard !m.bonds.isEmpty, m.atoms.count < maxAtoms, m.cell == nil,
              m.bonds.allSatisfy({ $0.order == .single }) else { return }
        m.perceiveBondOrders()
    }

    /// Frames of one run: orders are perceived on the last frame and copied to every frame with the same
    /// connectivity (normally all); a frame whose bonds differ gets its own perception when small.
    public static func perceive(frames: inout [Molecule]) {
        guard var last = frames.last else { return }
        perceive(&last)
        guard last.bonds.contains(where: { $0.order != .single }) else { return }
        func key(_ b: Bond) -> Int64 { Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b)) }
        let orders = Dictionary(last.bonds.map { (key($0), $0.order) }, uniquingKeysWith: { a, _ in a })
        let pairs = Set(orders.keys)
        for i in frames.indices {
            guard frames[i].bonds.allSatisfy({ $0.order == .single }) else { continue }
            if i == frames.count - 1 { frames[i].bonds = last.bonds; continue }
            if frames[i].bonds.count == pairs.count, Set(frames[i].bonds.map(key)) == pairs {
                for k in frames[i].bonds.indices { frames[i].bonds[k].order = orders[key(frames[i].bonds[k])] ?? .single }
            } else if frames[i].atoms.count < 300 {
                perceive(&frames[i])
            }
        }
    }
}
