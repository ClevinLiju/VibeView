import Foundation
import MolCore
import MolIO

// The density of states of a wavefunction, and its parts by atoms (elements, or selected atoms and the rest).

extension DensityOfStates {
    /// The orbitals of a wavefunction as a table: restricted, or α and β when they differ in energy or in number.
    public static func orbitalTable(_ wf: Wavefunction) -> [OrbitalInfo] {
        func list(_ set: MOCoefficients, _ n: Int, _ spin: OrbitalInfo.Spin) -> [OrbitalInfo] {
            set.energies.enumerated().map { OrbitalInfo(index: $0.offset + 1, energy: $0.element, occupied: $0.offset < n, spin: spin) }
        }
        if wf.beta == nil, wf.alphaElectrons == wf.betaElectrons { return list(wf.alpha, wf.alphaElectrons, .restricted) }
        return list(wf.alpha, wf.alphaElectrons, .alpha) + list(wf.beta ?? wf.alpha, wf.betaElectrons, .beta)
    }

    /// The DOS of `channel` split over groups of atoms: each orbital counts with its Mulliken share on the group's atoms
    /// (OrbitalComposition), so the curves of groups that cover all atoms add up to the total. One curve per group on the
    /// energies of `channel`. Orbitals without coefficients in the file belong to no group.
    public static func partial(_ wf: Wavefunction, channel: Channel, groups: [Set<Int>], fwhmEV: Double, shape: LineShape = .gaussian,
                               isCancelled: (@Sendable () -> Bool)? = nil) -> [[Double]] {
        guard let lo = channel.total.points.first?.x, let hi = channel.total.points.last?.x else { return [] }
        let beta = channel.spin == .beta
        let set = beta ? (wf.beta ?? wf.alpha) : wf.alpha
        let shares = OrbitalComposition.shares(wf, spin: beta ? .beta : .alpha, minimum: -.infinity, isCancelled: isCancelled)
        let states: Double = channel.spin == .restricted ? 2 : 1
        return groups.map { g in
            let w = set.energies.indices.map { k in
                k < shares.count ? states * shares[k].reduce(0) { $0 + (g.contains($1.atom) ? $1.fraction : 0) } : 0
            }
            return compute(energies: set.energies, weights: w, fwhmEV: fwhmEV, shape: shape, rangeEV: lo...hi,
                           pointCount: channel.total.points.count).points.map(\.y)
        }
    }
}
