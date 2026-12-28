import Foundation
import MolCore

/// Geometries and energies read from a running program's output, line by line: xtb's xtbopt.log, and the main output of
/// ORCA, Gaussian and Q-Chem. For following an optimisation while it runs.
public struct OptimizationStepReader: Sendable {
    public private(set) var steps = 0
    /// The newest complete geometry, Å.
    public private(set) var positions: [Vec3] = []
    public private(set) var energies: [Double] = []

    private enum Table { case orca, gaussian, qchem }
    private var table: Table?
    private var rows: [Vec3] = []
    private var inputFrame = false
    // xtbopt.log frame: atoms expected, comment line seen
    private var frameCount = 0
    private var comment: String?

    public init() {}

    private static func position(_ t: [Substring], from k: Int) -> Vec3? {
        guard t.count >= k + 3, t[k].contains("."), let x = Double(t[k]), let y = Double(t[k + 1]), let z = Double(t[k + 2]) else { return nil }
        let v = Vec3(x, y, z)
        return x.isFinite && y.isFinite && z.isFinite ? v : nil
    }

    /// One line of the program's output. True when a new geometry or energy was read.
    @discardableResult
    public mutating func feed(_ line: Substring) -> Bool {
        if let table {
            let t = tokens(line)
            let row: Vec3? = switch table {
            case .orca: t.count == 4 && Int(t[0]) == nil ? Self.position(t, from: 1) : nil
            case .gaussian: t.count == 6 && Int(t[0]) != nil ? Self.position(t, from: 3) : nil
            case .qchem: t.count == 5 && Int(t[0]) != nil ? Self.position(t, from: 2) : nil
            }
            if let row { rows.append(row); return false }
            if rows.isEmpty { if !line.fastContains("CARTESIAN") { return false } }   // rules and headings above the first row
            else { self.table = nil; return finish() }
        }
        if line.fastContains("CARTESIAN COORDINATES (ANGSTROEM)") { start(.orca) }
        else if line.fastContains("orientation:") {
            let input = line.fastContains("Input orientation:")
            // Gaussian turns the standard orientation as it goes; the input orientation stays put.
            if input { inputFrame = true }
            if input || (!inputFrame && line.fastContains("Standard orientation:")) { start(.gaussian) }
        } else if line.fastContains("Standard Nuclear Orientation (Angstroms)") { start(.qchem) }
        else if line.fastContains("FINAL SINGLE POINT ENERGY") { return energy(after: "ENERGY", in: line) }
        else if line.fastContains("SCF Done:") { return energy(after: "=", in: line) }
        else if line.fastContains("Total energy in the final basis set =") { return energy(after: "=", in: line) }
        return false
    }

    /// One line of xtb's xtbopt.log (an XYZ file that grows by one frame per step).
    @discardableResult
    public mutating func feedXTB(_ line: Substring) -> Bool {
        if frameCount == 0 {
            let t = tokens(line)
            if t.count == 1, let n = Int(t[0]), n > 0 { frameCount = n; comment = nil; rows = [] }
            return false
        }
        guard comment != nil else { comment = String(line); return false }
        guard let p = Self.position(tokens(line), from: 1) else { frameCount = 0; return false }
        rows.append(p)
        guard rows.count == frameCount else { return false }
        frameCount = 0
        _ = finish()
        if let c = comment { _ = energy(after: "energy:", in: Substring(c)) }
        return true
    }

    private mutating func start(_ t: Table) { table = t; rows = [] }
    private mutating func finish() -> Bool { positions = rows; rows = []; steps += 1; return true }
    private mutating func energy(after mark: String, in line: Substring) -> Bool {
        guard let r = line.range(of: mark), let w = tokens(line[r.upperBound...]).first, let e = Double(w), e.isFinite else { return false }
        energies.append(e)
        return true
    }
}
