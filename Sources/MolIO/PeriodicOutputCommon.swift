import Foundation
import MolCore
import MolSIMD

// Helpers shared by the readers of VASP, Quantum ESPRESSO, CP2K, Psi4, MOPAC and Turbomole outputs: energy and force
// units, numbers printed without a space between them, cells, and vibrations given in mass-weighted coordinates.

extension ProgramOutputText {
    /// Hartree → eV (CODATA 2018), as in MolAnalysis.PhysConst.
    static let evPerHartree = 27.211386245988
    /// eV/Å → Hartree/Bohr.
    static let auPerEVPerAngstrom = bohrToAngstrom / evPerHartree

    /// The numbers of a line up to the first thing that is not one. Fixed-width columns can touch ("1.234-5.678"):
    /// a minus sign that does not follow an exponent letter starts a new number. NaN and overflowed values end the list.
    static func numbers(_ s: Substring) -> [Double] {
        var out: [Double] = []
        for t in tokens(s) {
            if let v = parseFortranDouble(t) {
                guard v.isFinite else { return out }
                out.append(v); continue
            }
            var parts: [Substring] = []
            var start = t.startIndex, i = t.startIndex, previous: Character = " "
            while i < t.endIndex {
                let c = t[i]
                if c == "-", i > start, !"eEdD".contains(previous) { parts.append(t[start..<i]); start = i }
                previous = c
                i = t.index(after: i)
            }
            parts.append(t[start...])
            guard parts.count > 1 else { return out }
            for p in parts {
                guard let v = parseFortranDouble(p), v.isFinite else { return out }
                out.append(v)
            }
        }
        return out
    }

    /// A cell from three lattice vectors (Å); nil when they are flat, not finite or absurdly long.
    static func cell(_ a: Vec3, _ b: Vec3, _ c: Vec3) -> UnitCell? {
        let u = UnitCell(a: a, b: b, c: c)
        let l = u.lengths, v = u.volume
        guard v.isFinite, v > 1e-3, l.x < 1e5, l.y < 1e5, l.z < 1e5 else { return nil }
        return u
    }

    static func vec(_ v: [Double], _ from: Int = 0) -> Vec3? {
        v.count >= from + 3 ? Vec3(v[from], v[from + 1], v[from + 2]) : nil
    }

    /// Normal modes from eigenvectors of the mass-weighted Hessian (`e`, normalised) as `NormalMode`s with Cartesian
    /// displacements u = e/√m scaled to unit length, the reduced mass 1/Σu² (amu, Gaussian's convention) and, with
    /// Born effective charges Z* (rows: field direction, columns: displacement), the IR intensity
    /// 42.2561 km/mol·amu·Å²/D² · |4.80320 D/(e·Å) · Σ Z*·e/√m|².
    /// A complete set (3N modes) loses the three that are translations of the whole cell. Ascending frequencies.
    static func modes(massWeighted e: [[Vec3]], frequencies: [Double], masses: [Double], born: [[Vec3]] = []) -> [NormalMode] {
        let n = masses.count
        guard n > 0, e.count == frequencies.count, e.allSatisfy({ $0.count == n }), masses.allSatisfy({ $0 > 0 }) else { return [] }
        let root = masses.map { $0.squareRoot() }
        let total = masses.reduce(0, +)
        var drop = Set<Int>()
        if e.count == 3 * n {
            let weight = e.map { v -> Double in
                var s = Vec3.zero, q = 0.0
                for i in 0..<n { s += v[i] * root[i]; q += simd_dot(v[i], v[i]) }
                return q > 0 ? simd_dot(s, s) / (total * q) : 0
            }
            drop = Set(weight.indices.sorted { weight[$0] > weight[$1] }.prefix(3).filter { weight[$0] > 0.5 })
        }
        var out: [NormalMode] = []
        for k in e.indices where !drop.contains(k) && frequencies[k].isFinite {
            var norm = 0.0, square = 0.0
            for i in 0..<n { norm += simd_dot(e[k][i], e[k][i]); square += simd_dot(e[k][i], e[k][i]) / masses[i] }
            guard norm > 1e-12, square > 1e-12 else { continue }
            let length = square.squareRoot()
            var m = NormalMode(frequency: frequencies[k], irIntensity: 0, displacements: (0..<n).map { e[k][$0] / (root[$0] * length) })
            m.reducedMass = norm / square
            if born.count == n {
                var d = Vec3.zero
                for i in 0..<n {
                    let u = e[k][i] / root[i]
                    d += Vec3(simd_dot(born[i][0], u), simd_dot(born[i][1], u), simd_dot(born[i][2], u))
                }
                m.irIntensity = kmMolPerDebye2AmuA2 * 4.80320471 * 4.80320471 * simd_dot(d, d) / norm
            }
            out.append(m)
        }
        return out.sorted { $0.frequency < $1.frequency }
    }

    /// Largest and RMS force (Hartree/Bohr) of each step from the forces in eV/Å. Atoms that never move in the run while
    /// others do are held fixed by the input: their forces don't count towards convergence, so they are left out.
    static func forceInfo(positions: [[Vec3]], forces: [[Vec3]], toAU: Double) -> [OptimizationStepInfo] {
        guard let first = positions.first, positions.count == forces.count else { return [] }
        var moves = [Bool](repeating: false, count: first.count)
        for p in positions.dropFirst() where p.count == first.count {
            for i in p.indices where !moves[i] { moves[i] = simd_length(p[i] - first[i]) > 1e-5 }
        }
        let all = !moves.contains(true)
        return forces.map { f in
            var top = 0.0, sum = 0.0, n = 0
            for i in f.indices where all || (i < moves.count && moves[i]) {
                let q = simd_dot(f[i], f[i])
                top = max(top, q); sum += q; n += 1
            }
            var s = OptimizationStepInfo()
            if n > 0 { s.maxForce = top.squareRoot() * toAU; s.rmsForce = (sum / Double(3 * n)).squareRoot() * toAU }
            return s
        }
    }
}
