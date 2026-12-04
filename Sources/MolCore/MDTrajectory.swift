import Foundation
import simd

/// Coordinates of a molecular-dynamics run: many frames over one topology (the atoms and bonds of a structure).
/// Stored compactly as Float (12 bytes per atom per frame) rather than one `Molecule` per frame.
public struct MDTrajectory: Sendable, Equatable {
    public var atomCount: Int
    /// frame-major, atom, xyz (Å).
    public var coordinates: [Float]
    /// Simulation time per frame (ps), when the file has it.
    public var times: [Double]
    /// Periodic box per frame, when the file has it.
    public var boxes: [UnitCell?]
    /// Every n-th frame of the file was kept (1 = all).
    public var stride: Int
    /// Where the coordinates came from (trajectory file) and the topology they sit on.
    public var sourcePath: String?
    public var topologyPath: String?

    public init(atomCount: Int, coordinates: [Float] = [], times: [Double] = [], boxes: [UnitCell?] = [], stride: Int = 1,
                sourcePath: String? = nil, topologyPath: String? = nil) {
        self.atomCount = atomCount; self.coordinates = coordinates; self.times = times; self.boxes = boxes
        self.stride = stride; self.sourcePath = sourcePath; self.topologyPath = topologyPath
    }

    public var frameCount: Int { atomCount == 0 ? 0 : coordinates.count / (3 * atomCount) }

    public mutating func append(_ frame: [Float], time: Double? = nil, box: UnitCell? = nil) {
        precondition(frame.count == 3 * atomCount, "frame size")
        coordinates.append(contentsOf: frame)
        if let time { times.append(time) }
        boxes.append(box)
    }

    public func positions(_ f: Int) -> [Vec3] {
        let base = 3 * atomCount * f
        return coordinates.withUnsafeBufferPointer { c in
            (0..<atomCount).map { i in Vec3(Double(c[base + 3 * i]), Double(c[base + 3 * i + 1]), Double(c[base + 3 * i + 2])) }
        }
    }

    public func box(_ f: Int) -> UnitCell? { boxes.indices.contains(f) ? boxes[f] : nil }
    public func time(_ f: Int) -> Double? { times.indices.contains(f) ? times[f] : nil }

    /// Approximate memory held by the coordinates, bytes.
    public var byteCount: Int { coordinates.count * MemoryLayout<Float>.size }
}

/// Per-frame operations on MD coordinates.
public enum MDFrames {
    /// Molecules split by the periodic boundary are put back together: walking the bond graph from the first atom of
    /// each molecule, every bonded neighbour is moved by whole box vectors to its nearest image. Only an
    /// orthorhombic or triclinic `box` with positive volume is used.
    public static func makeWhole(_ p: inout [Vec3], bonds: [Bond], box: UnitCell) {
        guard box.volume > 1e-6, !bonds.isEmpty else { return }
        let n = p.count
        var adj = [[Int]](repeating: [], count: n)
        for b in bonds where b.a < n && b.b < n { adj[b.a].append(b.b); adj[b.b].append(b.a) }
        let inv = box.matrix.inverse, m = box.matrix
        var seen = [Bool](repeating: false, count: n)
        var stack: [Int] = []
        for s in 0..<n where !seen[s] {
            seen[s] = true; stack.append(s)
            while let i = stack.popLast() {
                for j in adj[i] where !seen[j] {
                    seen[j] = true
                    var f = inv * (p[j] - p[i])
                    f -= Vec3(f.x.rounded(), f.y.rounded(), f.z.rounded())
                    p[j] = p[i] + m * f
                    stack.append(j)
                }
            }
        }
    }

    /// `p` superposed on `reference` over `atoms` (all when empty), the whole frame moved by that fit.
    public static func aligned(_ p: [Vec3], onto reference: [Vec3], atoms: [Int]) -> [Vec3] {
        let idx = atoms.isEmpty ? Array(p.indices) : atoms
        guard idx.count >= 3 else { return p }
        let fit = Geometry.kabsch(moving: idx.map { p[$0] }, target: idx.map { reference[$0] })
        return p.map { fit.rotation * $0 + fit.translation }
    }

    /// RMSD (Å) of every frame against frame 0 after superposition, over `atoms` (all when empty).
    public static func rmsdSeries(_ t: MDTrajectory, atoms: [Int], every: Int = 1, isCancelled: (@Sendable () -> Bool)? = nil) -> [(frame: Int, value: Double)] {
        guard t.frameCount > 0 else { return [] }
        let idx = atoms.isEmpty ? Array(0..<t.atomCount) : atoms
        let ref0 = t.positions(0)
        let ref = idx.map { ref0[$0] }
        var out: [(Int, Double)] = []
        var f = 0
        while f < t.frameCount {
            if isCancelled?() == true { break }
            let p = t.positions(f)
            out.append((f, Geometry.kabsch(moving: idx.map { p[$0] }, target: ref).rmsd))
            f += max(1, every)
        }
        return out
    }

    /// Radius of gyration (Å, unweighted) per frame over `atoms` (all when empty).
    public static func radiusOfGyration(_ p: [Vec3], atoms: [Int]) -> Double {
        let idx = atoms.isEmpty ? Array(p.indices) : atoms
        guard !idx.isEmpty else { return 0 }
        let c = idx.reduce(Vec3.zero) { $0 + p[$1] } / Double(idx.count)
        let s = idx.reduce(0.0) { $0 + simd_length_squared(p[$1] - c) }
        return (s / Double(idx.count)).squareRoot()
    }

    /// The bonds of `m` that stay bonded through the run (checked on a few frames, molecules made whole):
    /// contacts the bond guesser took for bonds in the starting structure (ions, close waters) drift apart.
    public static func persistentBonds(_ m: Molecule, _ t: MDTrajectory) -> [Bond] {
        guard t.frameCount > 0, t.atomCount == m.atoms.count else { return m.bonds }
        let samples = Array(Set([0, t.frameCount / 2, t.frameCount - 1])).sorted()
        var keep = [Bool](repeating: true, count: m.bonds.count)
        for f in samples {
            var p = t.positions(f)
            if let b = t.box(f) { makeWhole(&p, bonds: m.bonds, box: b) }
            for (k, b) in m.bonds.enumerated() where keep[k] {
                let r = Elements.element(m.atoms[b.a].atomicNumber).covalentRadius + Elements.element(m.atoms[b.b].atomicNumber).covalentRadius
                if simd_length(p[b.a] - p[b.b]) > max(2.0, 1.35 * r) { keep[k] = false }
            }
        }
        return m.bonds.indices.filter { keep[$0] }.map { m.bonds[$0] }
    }

    /// Atoms used to align and measure a structure: protein backbone (CA) when the labels say so, else heavy atoms.
    public static func fitAtoms(_ m: Molecule) -> [Int] {
        let ca = m.atoms.indices.filter { m.atoms[$0].atomicNumber == 6 && m.atoms[$0].label?.trimmingCharacters(in: .whitespaces) == "CA" }
        if ca.count >= 3 { return ca }
        // Heavy atoms of the larger molecules: solvent and ions (fragments of up to 3 atoms) wander off.
        var small = [Bool](repeating: false, count: m.atoms.count)
        if !m.bonds.isEmpty { for f in m.fragments() where f.count <= 3 { for i in f { small[i] = true } } }
        let solute = m.atoms.indices.filter { m.atoms[$0].atomicNumber > 1 && !small[$0] }
        if solute.count >= 3 { return solute }
        let heavy = m.atoms.indices.filter { m.atoms[$0].atomicNumber > 1 }
        return heavy.count >= 3 ? heavy : Array(m.atoms.indices)
    }
}
