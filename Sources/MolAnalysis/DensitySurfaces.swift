import Foundation
import simd
import MolCore
import MolIO

/// Electron-density surfaces from a wavefunction: total density, density coloured by the electrostatic potential and
/// spin density (port of the Windows engine's `analysis.densitySurface`). Pure computation, no UI: callers run it off
/// the main thread and pass `isCancelled` to drop stale requests.
public enum DensitySurface {
    public enum Kind: String, Sendable, CaseIterable {
        case total, esp, spin
        public var title: String {
            switch self { case .total: "Total density"; case .esp: "ESP-mapped density"; case .spin: "Spin density" }
        }
    }

    /// Isovalue used when none is given (e/Bohr³), as in the Windows app.
    public static let defaultIsovalue = 0.002

    public struct Output: Sendable {
        /// One mesh (total, ESP) or the two lobes of the spin density (positive = excess α, negative = excess β).
        public var meshes: [IsoSurfaceMesh]
        /// Colour range of the ESP map (Hartree/e, symmetric around 0); nil for the other kinds.
        public var espRange: ClosedRange<Double>?
        /// ESP extremes on the surface (Hartree/e).
        public var espMin: Double?, espMax: Double?
        public var gridPoints: Int
        public var triangleCount: Int { meshes.reduce(0) { $0 + $1.triangleCount } }
    }

    public enum Failure: Error, CustomStringConvertible, Equatable {
        case missingOccupied(Int)
        case noSpin
        public var description: String {
            switch self {
            case .missingOccupied(let n):
                "the file does not print the coefficients of \(n) occupied orbital\(n == 1 ? "" : "s"), so the density cannot be computed; re-run with pop=full or open the .fchk"
            case .noSpin: "this is a closed-shell wavefunction: the spin density is zero everywhere"
            }
        }
    }

    /// True when the spin density can be non-zero (unrestricted, or more α than β electrons).
    public static func hasSpin(_ wf: Wavefunction) -> Bool { wf.beta != nil || wf.alphaElectrons != wf.betaElectrons }

    /// Number of occupied orbitals (α + β) whose coefficients are all zero (Gaussian pop=regular prints only some).
    public static func missingOccupiedOrbitals(_ wf: Wavefunction) -> Int {
        func missing(_ set: MOCoefficients, _ n: Int) -> Int {
            (0..<min(n, set.orbitalCount)).filter { k in !set.orbital(k).contains { $0 != 0 } }.count
        }
        return missing(wf.alpha, wf.alphaElectrons) + (wf.beta.map { missing($0, wf.betaElectrons) } ?? 0)
    }

    /// Validates the request without computing anything.
    public static func check(_ wf: Wavefunction, kind: Kind) throws {
        let n = missingOccupiedOrbitals(wf)
        if n > 0 { throw Failure.missingOccupied(n) }
        if kind == .spin && !hasSpin(wf) { throw Failure.noSpin }
    }

    /// Computes the surface. Returns nil when `isCancelled` became true. `grid` defaults to `GridSpec.adaptive`.
    public static func compute(_ wf: Wavefunction, kind: Kind, isovalue: Double = defaultIsovalue,
                               quality: OrbitalGridQuality = .normal, grid: GridSpec? = nil,
                               espRange: ClosedRange<Double>? = nil,
                               isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> Output? {
        try check(wf, kind: kind)
        guard let rho = densityGrid(wf, kind: kind, quality: quality, grid: grid, isCancelled: isCancelled) else { return nil }
        return surface(wf, kind: kind, density: rho, isovalue: isovalue, espRange: espRange, isCancelled: isCancelled)
    }

    /// The density (total for `.total` / `.esp`, α − β for `.spin`) on a grid, e/Bohr³. nil when cancelled.
    public static func densityGrid(_ wf: Wavefunction, kind: Kind, quality: OrbitalGridQuality = .normal, grid: GridSpec? = nil,
                                   isCancelled: @escaping @Sendable () -> Bool = { false }) -> VolumeGrid? {
        let spec = grid ?? GridSpec.adaptive(wf, quality: quality)
        let (orbs, w) = WavefunctionSurfaces.weightedOrbitals(wf, kind == .spin ? .spin : .total)
        guard let rho = OrbitalEvaluator(wavefunction: wf).evaluate(.orbitalDensity(orbitals: orbs, weights: w), on: spec,
                                                                    isCancelled: isCancelled), !isCancelled() else { return nil }
        return rho
    }

    /// Isosurface of a density grid from `densityGrid` (coloured by the ESP for `.esp`). nil when cancelled.
    public static func surface(_ wf: Wavefunction, kind: Kind, density rho: VolumeGrid, isovalue: Double,
                               espRange: ClosedRange<Double>? = nil,
                               isCancelled: @escaping @Sendable () -> Bool = { false }) -> Output? {
        let iso = max(abs(isovalue), 1e-8)
        let points = rho.values.count
        if kind == .spin {
            return Output(meshes: MarchingCubes.orbitalLobes(grid: rho, isovalue: iso), espRange: nil, gridPoints: points)
        }
        var mesh = MarchingCubes.extract(grid: rho, isovalue: iso)
        guard kind == .esp, !mesh.vertices.isEmpty else { return Output(meshes: [mesh], espRange: nil, gridPoints: points) }
        // ESP at the vertices, in chunks so a newer request does not wait for the whole surface.
        let esp = ElectrostaticPotential(wavefunction: wf)
        var values: [Double] = []
        values.reserveCapacity(mesh.vertices.count)
        let chunk = 4096
        var i = 0
        while i < mesh.vertices.count {
            if isCancelled() { return nil }
            let j = min(mesh.vertices.count, i + chunk)
            values += esp.evaluate(atAngstrom: Array(mesh.vertices[i..<j]))
            i = j
        }
        mesh.vertexScalars = values.map(Float.init)
        let outer = esp.extremes(values, atAngstrom: mesh.vertices)
        let range = espRange ?? ESPColorMap.symmetricRange(values)
        ESPColorMap.colorize(&mesh, range: range)
        return Output(meshes: [mesh], espRange: range, espMin: outer?.min, espMax: outer?.max, gridPoints: points)
    }
}

extension ESPColorMap {
    /// Symmetric colour range around 0 from the 2nd–98th percentile of `values` (what `colorize` uses without a range).
    public static func symmetricRange(_ values: [Double]) -> ClosedRange<Double> {
        guard !values.isEmpty else { return -0.05...0.05 }
        let s = values.sorted()
        let lo = s[Int(Double(s.count - 1) * 0.02)], hi = s[Int(Double(s.count - 1) * 0.98)]
        let m = max(abs(lo), abs(hi), 1e-6)
        return -m...m
    }
}

// MARK: - Density of states from parsed orbital energies

extension DensityOfStates {
    /// One spin channel of a density of states: the broadened total and its occupied part (x in eV).
    public struct Channel: Sendable {
        public var spin: OrbitalInfo.Spin
        public var total: Spectrum
        public var occupied: Spectrum
        /// HOMO / LUMO energies of the channel (eV).
        public var homoEV: Double?, lumoEV: Double?
    }

    /// DOS from the orbital table of a result: one restricted channel (each orbital weighs 2 electrons' states), or
    /// separate α and β channels for unrestricted results (weight 1). All channels share the energy range.
    public static func channels(_ orbitals: [OrbitalInfo], fwhmEV: Double = 0.3, shape: LineShape = .gaussian,
                                rangeEV: ClosedRange<Double>? = nil, pointCount: Int = 1500) -> [Channel] {
        guard !orbitals.isEmpty else { return [] }
        let unrestricted = orbitals.contains { $0.spin == .beta }
        let groups: [(OrbitalInfo.Spin, [OrbitalInfo])] = unrestricted
            ? [(.alpha, orbitals.filter { $0.spin != .beta }), (.beta, orbitals.filter { $0.spin == .beta })]
            : [(.restricted, orbitals)]
        let ev = orbitals.map { $0.energy * PhysConst.hartreeToEV }
        let fw = max(fwhmEV, 1e-4)
        let range = rangeEV ?? (((ev.min() ?? -20) - 5 * fw)...((ev.max() ?? 5) + 5 * fw))
        let weight: Double = unrestricted ? 1 : 2
        return groups.filter { !$0.1.isEmpty }.map { spin, list in
            let e = list.map(\.energy)
            let total = compute(energies: e, weights: list.map { _ in weight }, fwhmEV: fw, shape: shape, rangeEV: range, pointCount: pointCount)
            let occ = compute(energies: e, weights: list.map { $0.occupied ? weight : 0 }, fwhmEV: fw, shape: shape,
                              rangeEV: range, pointCount: pointCount)
            let homo = list.filter(\.occupied).map(\.energy).max().map { $0 * PhysConst.hartreeToEV }
            let lumo = list.filter { !$0.occupied }.map(\.energy).min().map { $0 * PhysConst.hartreeToEV }
            return Channel(spin: spin, total: total, occupied: occ, homoEV: homo, lumoEV: lumo)
        }
    }

    /// CSV of the channels: energy, then total / occupied / virtual DOS per channel (states/eV).
    public static func csv(_ channels: [Channel]) -> String {
        guard let first = channels.first else { return "" }
        func tag(_ c: Channel) -> String { c.spin == .alpha ? "alpha " : c.spin == .beta ? "beta " : "" }
        var head = ["energy_eV"]
        for c in channels { let t = tag(c).replacingOccurrences(of: " ", with: "_"); head += ["\(t)total", "\(t)occupied", "\(t)virtual"] }
        var lines = [head.joined(separator: ",")]
        for (i, p) in first.total.points.enumerated() {
            var row = [String(format: "%.5f", p.x)]
            for c in channels {
                let t = c.total.points.indices.contains(i) ? c.total.points[i].y : 0
                let o = c.occupied.points.indices.contains(i) ? c.occupied.points[i].y : 0
                row += [String(format: "%.6g", t), String(format: "%.6g", o), String(format: "%.6g", max(0, t - o))]
            }
            lines.append(row.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
