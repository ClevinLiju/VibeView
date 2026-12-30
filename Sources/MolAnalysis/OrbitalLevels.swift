import Foundation
import MolCore
import MolIO

/// Data model for an orbital energy-level diagram (Lead C draws it). Energies in Hartree, with eV helpers.
public struct OrbitalLevelDiagram: Sendable, Equatable {
    public struct Level: Sendable, Equatable, Identifiable {
        public var id: Int { orbitalIndices.first ?? 0 }
        public var energy: Double                 // Hartree (mean of the group)
        public var energyEV: Double { energy * PhysConst.hartreeToEV }
        /// 0-based orbital indices in this (near-)degenerate group.
        public var orbitalIndices: [Int]
        /// Electrons per orbital in the group (2 restricted, 1 spin-resolved, 0 virtual).
        public var occupation: Double
        public var isHOMO: Bool
        public var isLUMO: Bool
        public var degeneracy: Int { orbitalIndices.count }
        /// Occupied side of the HOMO/LUMO line: occupation > 0, or for natural orbitals at least half full.
        public var isOccupied: Bool
        /// Fractional occupation (natural orbital of a CASSCF / NEVPT2 / UNO run).
        public var isFractional: Bool { abs(occupation - occupation.rounded()) > 0.02 }
        /// Short label, e.g. "HOMO", "LUMO+1", "HOMO−2".
        public var label: String
    }

    public struct Column: Sendable, Equatable {
        public enum Spin: String, Sendable { case restricted, alpha, beta }
        public var spin: Spin
        public var levels: [Level]
        public var homo: Level? { levels.first(where: \.isHOMO) }
        public var lumo: Level? { levels.first(where: \.isLUMO) }
        public var homoLumoGapEV: Double? {
            guard let h = homo, let l = lumo else { return nil }
            return (l.energy - h.energy) * PhysConst.hartreeToEV
        }
    }

    public var columns: [Column]
    public var degeneracyTolerance: Double

    /// Smallest HOMO–LUMO gap over all columns (eV); for UHF this is min(α, β) gaps.
    public var homoLumoGapEV: Double? { columns.compactMap(\.homoLumoGapEV).min() }

    /// Builds a column from energies (Hartree, ascending or not) and per-orbital occupations.
    public static func column(energies: [Double], occupations: [Double], spin: Column.Spin,
                              tolerance: Double = 1e-3) -> Column {
        let order = energies.indices.sorted { energies[$0] < energies[$1] }
        // Natural orbitals (some occupations fractional): HOMO is the highest orbital at least half full (≥ 1 electron
        // restricted, ≥ 0.5 per spin), LUMO the next; the other fractional ones are labelled "NO 1.63".
        let full: Double = spin == .restricted ? 2 : 1
        let natural = occupations.contains { abs($0 - $0.rounded()) > 0.02 }
        func occupied(_ o: Double) -> Bool { natural ? o >= full / 2 - 1e-9 : o > 0 }
        var groups: [[Int]] = []
        for i in order {
            // Degenerate groups never mix occupied and virtual orbitals (keeps HOMO/LUMO well defined); natural
            // orbitals of different occupation stay apart.
            if let last = groups.last?.last, abs(energies[i] - energies[last]) <= tolerance,
               occupied(occupations[i]) == occupied(occupations[last]),
               !natural || abs(occupations[i] - occupations[last]) <= 0.02 {
                groups[groups.count - 1].append(i)
            } else { groups.append([i]) }
        }
        let homoG = groups.lastIndex { g in g.contains { occupied(occupations[$0]) } }
        let lumoG = homoG.map { $0 + 1 < groups.count ? $0 + 1 : nil } ?? (groups.isEmpty ? nil : 0)
        var levels: [Level] = []
        for (gi, g) in groups.enumerated() {
            let e = g.map { energies[$0] }.reduce(0, +) / Double(g.count)
            let occ = natural ? g.map { occupations[$0] }.reduce(0, +) / Double(g.count) : (g.map { occupations[$0] }.max() ?? 0)
            var label = ""
            if natural, gi != homoG, gi != lumoG, abs(occ - occ.rounded()) > 0.02 { label = String(format: "NO %.2f", occ) }
            else if let h = homoG, gi <= h { label = gi == h ? "HOMO" : "HOMO−\(h - gi)" }
            else if let l = lumoG { label = gi == l ? "LUMO" : "LUMO+\(gi - l)" }
            levels.append(Level(energy: e, orbitalIndices: g, occupation: occ, isHOMO: gi == homoG, isLUMO: gi == lumoG,
                                isOccupied: g.contains { occupied(occupations[$0]) }, label: label))
        }
        return Column(spin: spin, levels: levels)
    }

    public init(columns: [Column], degeneracyTolerance: Double = 1e-3) {
        self.columns = columns; self.degeneracyTolerance = degeneracyTolerance
    }

    /// From a wavefunction: one restricted column, or alpha + beta columns when unrestricted.
    public init(wavefunction wf: Wavefunction, tolerance: Double = 1e-3) {
        // Occupations the file states (natural orbitals) win over the aufbau filling from the electron counts.
        func stated(_ s: MOCoefficients) -> [Double]? { s.occupations.flatMap { $0.count == s.energies.count ? $0 : nil } }
        if let b = wf.beta, wf.isUnrestricted {
            let nA = wf.alphaElectrons, nB = wf.betaElectrons
            columns = [
                Self.column(energies: wf.alpha.energies, occupations: stated(wf.alpha) ?? wf.alpha.energies.indices.map { $0 < nA ? 1 : 0 }, spin: .alpha, tolerance: tolerance),
                Self.column(energies: b.energies, occupations: stated(b) ?? b.energies.indices.map { $0 < nB ? 1 : 0 }, spin: .beta, tolerance: tolerance),
            ]
        } else {
            let nA = wf.alphaElectrons, nB = wf.betaElectrons
            let occ = stated(wf.alpha) ?? wf.alpha.energies.indices.map { Double(($0 < nA ? 1 : 0) + ($0 < nB ? 1 : 0)) }
            columns = [Self.column(energies: wf.alpha.energies, occupations: occ, spin: .restricted, tolerance: tolerance)]
        }
        degeneracyTolerance = tolerance
    }

    /// From parsed orbital tables (`CalculationResult.orbitals`). `OrbitalInfo.index` is 1-based; output indices are 0-based.
    public init(orbitals: [OrbitalInfo], tolerance: Double = 1e-3) {
        var cols: [Column] = []
        for spin in [OrbitalInfo.Spin.restricted, .alpha, .beta] {
            var printed: [Int: OrbitalInfo] = [:]
            for x in orbitals where x.spin == spin && x.index >= 1 { printed[x.index] = x }
            guard !printed.isEmpty else { continue }
            // Only the orbitals in the table: programs often print just those around the gap.
            let os = printed.values.sorted { $0.index < $1.index }
            var c = Self.column(energies: os.map(\.energy), occupations: os.map { $0.occupation ?? ($0.occupied ? (spin == .restricted ? 2 : 1) : 0) },
                                spin: spin == .restricted ? .restricted : (spin == .alpha ? .alpha : .beta), tolerance: tolerance)
            for k in c.levels.indices { c.levels[k].orbitalIndices = c.levels[k].orbitalIndices.map { os[$0].index - 1 } }
            cols.append(c)
        }
        self.init(columns: cols, degeneracyTolerance: tolerance)
    }

    /// Levels within `window` eV below HOMO and above LUMO of each column (for a compact default view).
    public func energyRange(window: Double = 10) -> ClosedRange<Double> {
        let h = columns.compactMap { $0.homo?.energyEV }.max() ?? 0
        let l = columns.compactMap { $0.lumo?.energyEV }.min() ?? h
        return (min(h, l) - window)...(max(h, l) + window)   // (the lowest empty β level can lie far below the highest α one)
    }
}

/// Density of states: broadened orbital energies.
public enum DensityOfStates {
    /// Total DOS. x = energy (eV), y = states/eV (area-normalized line shapes, so ∫ y dE = Σ weights).
    /// `weights` default to 1 per orbital (use 2 for a restricted closed shell if you want electron-weighted).
    /// Sticks mark the levels (height = weight), `sourceIndex` = orbital index.
    public static func compute(energies: [Double], weights: [Double]? = nil, fwhmEV: Double = 0.3,
                               shape: LineShape = .gaussian, rangeEV: ClosedRange<Double>? = nil,
                               pointCount: Int = 1500) -> Spectrum {
        let ev = energies.map { $0 * PhysConst.hartreeToEV }
        let w = weights ?? Array(repeating: 1, count: ev.count)
        let range = rangeEV ?? automaticRange(ev, fwhm: fwhmEV)
        let lo = range.lowerBound, hi = range.upperBound
        let n = max(2, pointCount)
        let step = (hi - lo) / Double(n - 1)
        var y = [Double](repeating: 0, count: n)
        let reach = (shape == .gaussian ? 4 : 60) * fwhmEV
        // A level without a readable energy (NaN), a zero range or a huge width must not reach Int(…), which traps.
        for (k, e) in ev.enumerated() where w[k] != 0 {
            let a = ((e - reach) - lo) / step, b = ((e + reach) - lo) / step
            guard !a.isNaN, !b.isNaN else { continue }
            let i0 = Int(min(max(a, 0), Double(n))), i1 = min(n - 1, Int(min(max(b, -1), Double(n))) + 1)
            guard i0 <= i1 else { continue }
            for i in i0...i1 { y[i] += w[k] * Broadening.area(shape, x: lo + Double(i) * step, center: e, fwhm: fwhmEV) }
        }
        let pts = (0..<n).map { SpectrumPoint(x: lo + Double($0) * step, y: y[$0]) }
        let sticks = ev.enumerated().filter { lo...hi ~= $0.element }.map { SpectrumStick(x: $0.element, height: w[$0.offset], sourceIndex: $0.offset) }
        return Spectrum(points: pts, sticks: sticks, xLabel: "Energy (eV)", yLabel: "DOS (states/eV)")
    }

    /// From a little below the lowest to a little above the highest level (eV). Energies that could not be read (NaN) don't count.
    static func automaticRange(_ ev: [Double], fwhm: Double) -> ClosedRange<Double> {
        let known = ev.filter(\.isFinite), margin = 5 * abs(fwhm)
        return ((known.min() ?? -20) - margin)...((known.max() ?? 5) + margin)
    }

    /// Total and occupied-only DOS for a wavefunction (alpha + beta orbitals; restricted orbitals count twice).
    public static func compute(_ wf: Wavefunction, fwhmEV: Double = 0.3, shape: LineShape = .gaussian,
                               rangeEV: ClosedRange<Double>? = nil, pointCount: Int = 1500) -> (total: Spectrum, occupied: Spectrum) {
        var e: [Double] = [], w: [Double] = [], occ: [Double] = []
        let nA = wf.alphaElectrons, nB = wf.betaElectrons
        if let b = wf.beta, wf.isUnrestricted {
            e = wf.alpha.energies + b.energies
            w = Array(repeating: 1, count: e.count)
            occ = wf.alpha.energies.indices.map { $0 < nA ? 1 : 0 } + b.energies.indices.map { $0 < nB ? 1 : 0 }
        } else {
            e = wf.alpha.energies
            w = Array(repeating: 2, count: e.count)
            occ = e.indices.map { Double(($0 < nA ? 1 : 0) + ($0 < nB ? 1 : 0)) }
        }
        let evs = e.map { $0 * PhysConst.hartreeToEV }
        let range = rangeEV ?? automaticRange(evs, fwhm: fwhmEV)
        return (compute(energies: e, weights: w, fwhmEV: fwhmEV, shape: shape, rangeEV: range, pointCount: pointCount),
                compute(energies: e, weights: occ, fwhmEV: fwhmEV, shape: shape, rangeEV: range, pointCount: pointCount))
    }
}
