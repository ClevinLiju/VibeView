import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

// The dipole moment as an arrow in the 3D view (windows/renderer/src/dipole-layer.js) and for the console's `dipole`.
//
//   analysis.dipole {docId, frame?}
//       -> {available, reason?, vector: [x,y,z] (debye, in the coordinates shown), magnitude, centre: [x,y,z] (Å),
//           source: "file"|"wavefunction", charge, originNote?, text: [lines]}
//
// The vector points from the negative to the positive side (physicists' convention). A file gives it in the orientation of its
// own final geometry (Gaussian: the standard orientation, where it prints one), so that geometry is laid over the structure
// shown and the vector turned with it. When the two are not the same structure there is no arrow. Without a value in the file
// it comes from the wavefunction, whose atoms are laid over the structure in the same way.

struct DipoleReport: Sendable {
    var vector: [Double]
    var centre: [Double]
    var source: String
    var charge: Int
    var originNote: String?
    var magnitude: Double { (vector[0] * vector[0] + vector[1] * vector[1] + vector[2] * vector[2]).squareRoot() }

    struct Problem: Error { var message: String }

    /// The rotation that lays `positions` (Å) over the atoms of `m`, or nil when any atom ends up more than 0.05 Å away.
    static func rotation(_ elements: [Int], _ positions: [Vec3], onto m: Molecule) -> simd_double3x3? {
        guard elements.count == m.atoms.count, positions.count == elements.count, !elements.isEmpty,
              zip(elements, m.atoms).allSatisfy({ $0 == $1.atomicNumber }) else { return nil }
        let target = m.atoms.map(\.position)
        let k = Geometry.kabsch(moving: positions, target: target)
        guard zip(positions, target).allSatisfy({ simd_distance(k.rotation * $0 + k.translation, $1) < 0.05 }) else { return nil }
        return k.rotation
    }

    /// Runs on a worker thread: without a value in the file the wavefunction's dipole integrals are computed.
    static func make(_ d: EngineDocument, shown m: Molecule, isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> DipoleReport {
        guard !m.atoms.isEmpty else { throw Problem(message: "The document is empty.") }
        guard m.cell == nil else { throw Problem(message: "A periodic cell has no dipole moment of its own: the value depends on where the cell is cut.") }
        let total = m.atoms.reduce(0.0) { $0 + Double($1.atomicNumber) }
        let c = total > 0 ? m.atoms.reduce(Vec3.zero) { $0 + Double($1.atomicNumber) * $1.position } / total : Vec3.zero
        func report(_ v: Vec3, _ source: String, charge: Int, origin: String) -> DipoleReport {
            DipoleReport(vector: [v.x, v.y, v.z], centre: [c.x, c.y, c.z], source: source, charge: charge,
                         originNote: charge == 0 ? nil : "The molecule is charged, so the value depends on the origin; here it is \(origin).")
        }
        let changed = "The structure shown is not the one the dipole moment was calculated for."
        if let mu = d.result?.dipole {
            // Without a geometry of its own the result belongs to the structure as opened.
            let own = d.result?.steps.last ?? d.frames.last ?? (d.model.canUndo ? nil : d.molecule)
            if let own, let r = rotation(own.atoms.map(\.atomicNumber), own.atoms.map(\.position), onto: m) {
                let origin: String
                switch d.program {
                case .orca?: origin = "the centre of mass"
                case .gaussian?: origin = "the origin of the coordinates in the file (the centre of nuclear charge in Gaussian's standard orientation)"
                case let p?: origin = "the one \(p.title) used (see its output)"
                case nil: origin = "the one the program used (see its output)"
                }
                return report(r * mu, "file", charge: d.molecule.charge, origin: origin)
            }
        }
        guard let wf = d.wavefunction else {
            throw Problem(message: d.result?.dipole != nil ? changed : "This document has no dipole moment: open an output that prints one, or a wavefunction (.fchk, Molden or .wfn).")
        }
        guard let r = rotation(wf.atomicNumbers, WavefunctionSurfaces.atomPositions(wf), onto: m) else { throw Problem(message: changed) }
        let missing = DensitySurface.missingOccupiedOrbitals(wf)
        if missing > 0 { throw Problem(message: DensitySurface.Failure.missingOccupied(missing).description) }
        let key = WavefunctionAnalysisCache.key(d.id, wf, numerical: false)
        let analysis: WfnReport
        if let have = WavefunctionAnalysisCache.shared.any(DensityGridCache.prefix(d.id, wf) + "wfn|") { analysis = have } else {
            guard let a = WavefunctionAnalysis.compute(wf, options: .init(molecularCharge: d.molecule.charge, numericalIntegration: false), isCancelled: isCancelled) else { throw CancellationError() }
            analysis = WfnReport.make(a)
            WavefunctionAnalysisCache.shared.store(key, analysis)
        }
        let v = analysis.dipoleDebye
        return report(r * Vec3(v[0], v[1], v[2]), "wavefunction", charge: analysis.json["molecularCharge"]?.doubleValue.map { Int($0.rounded()) } ?? 0,
                      origin: "the centre of nuclear charge")
    }

    /// Smaller moments are zero by symmetry, up to rounding.
    static let smallest = 0.005

    var lines: [String] {
        var out = [String(format: "dipole %.3f D, vector %.3f %.3f %.3f (from the %@)", magnitude, vector[0], vector[1], vector[2], source)]
        if let n = originNote { out.append(n) }
        return out
    }
}

extension Engine {
    func analysisDipole(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let frame = p.optInt("frame")
        if let k = frame, !d.frames.indices.contains(k) { throw RPCError.badRequest("no frame \(k)") }
        return try await Offload.run(AsyncCapture((d, frame))) { input, cancelled -> JSON? in
            let (d, frame) = input.value
            let m = frame.flatMap { d.frame($0) } ?? d.molecule
            do {
                let r = try DipoleReport.make(d, shown: m, isCancelled: cancelled)
                return obj(["available": true, "vector": r.vector, "magnitude": r.magnitude, "centre": r.centre, "source": r.source,
                            "charge": r.charge, "originNote": r.originNote, "text": r.lines])
            } catch let e as DipoleReport.Problem {
                return obj(["available": false, "reason": e.message])
            } catch { return nil }
        }
    }
}
