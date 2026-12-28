import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolCommand
import MolSIMD

// analysis.molecularSurface: solvent-excluded, solvent-accessible and van der Waals surfaces
// (MolAnalysis/MolecularSurface.swift, the macOS SurfaceActions port). The mesh comes back with, per vertex, the atom
// underneath it (`ownersB64`, 0-based atom index of the whole structure) and, for the colourings that need it, a value
// (`valuesB64`): the chain / molecule number, the Kyte–Doolittle hydropathy of the residue (NaN off amino acids) or
// the Coulomb potential of the atomic charges. The front end turns those into colours (windows/renderer/src/surfaces.js).
// Cancellable; reports progress (`request.progress`).

extension Engine {
    static let surfaceColourings: Set<String> = ["uniform", "element", "chain", "hydrophobicity", "charge"]

    func analysisMolecularSurface(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let mol: Molecule
        if let f = p.optInt("frame") {
            if f == 0 && d.frames.isEmpty { mol = d.molecule } else {
                guard let fm = d.frame(f) else { throw RPCError.badRequest("frame \(f) is out of range") }
                mol = fm
            }
        } else { mol = d.molecule }
        guard let kind = MolecularSurfaceKind(rawValue: (p.optString("kind") ?? "ses").lowercased()) else {
            throw RPCError.badRequest("kind must be ses, sas or vdw")
        }
        let probe = p.optDouble("probe") ?? MolecularSurface.waterProbe
        guard (0...5).contains(probe) else { throw RPCError.badRequest("probe must be between 0 and 5 Å") }
        let colouring = (p.optString("colouring") ?? p.optString("coloring") ?? "element").lowercased()
        guard Engine.surfaceColourings.contains(colouring) else {
            throw RPCError.badRequest("colouring must be uniform, element, chain, hydrophobicity or charge")
        }
        let spacing = p.optDouble("spacing")
        if let s = spacing, !(0.05...3).contains(s) { throw RPCError.badRequest("spacing must be between 0.05 and 3 Å") }
        let selected = try p.optInts("atoms")
        if let a = selected { try checkAtoms(a, in: mol) }
        let hydrogens = p.bool("hydrogens", default: true)

        // Atomic charges for the electrostatics colouring: given, a scheme of the output, or the atoms' own.
        var charges = mol.atoms.map(\.charge)
        if colouring == "charge" {
            if let arr = p["charges"]?.arrayValue {
                let q = arr.compactMap(\.doubleValue)
                guard q.count == mol.atoms.count else { throw RPCError.badRequest("charges must have one value per atom (\(mol.atoms.count))") }
                charges = q
            } else if let s = p.optString("chargeScheme") {
                guard let q = d.result?.atomicCharges(atomCount: mol.atoms.count)[s] else { throw RPCError.notFound("no \(s) charges for this structure") }
                charges = q
            }
            guard charges.contains(where: { $0 != 0 }) else { throw RPCError.notFound("no atomic charges here (open an output that reports them)") }
        }
        let pdbPath = d.format == .pdb ? d.path : nil
        let input = AsyncCapture(Unchecked((mol, kind, probe, spacing, selected, hydrogens, colouring, charges, pdbPath)))
        let t0 = Date()
        let out: SurfaceOutput = try await withProgress { prog in
            try await Offload.run(input) { box, cancelled -> SurfaceOutput? in
                let (m, kind, probe, spacing, selected, hydrogens, colouring, charges, pdbPath) = box.value.value
                return Engine.buildMolecularSurface(m, kind: kind, probe: probe, spacing: spacing, atoms: selected,
                                                    hydrogens: hydrogens, colouring: colouring, charges: charges, pdbPath: pdbPath,
                                                    cancelled: { cancelled() || prog.isCancelled }, progress: prog)
            }
        }
        try Task.checkCancellation()
        if let problem = out.problem { throw RPCError.badRequest(problem) }
        guard let res = out.result else { throw CancellationError() }
        var mesh = res.mesh
        mesh.vertexScalars = nil
        var o: [String: JSON] = [
            "mesh": JSONShapes.mesh(mesh),
            "ownersB64": .string(Binary.uint32(out.owners)),
            "kind": .string(kind.rawValue), "title": .string(kind.title), "colouring": .string(colouring),
            "probe": .number(kind == .vdw ? 0 : probe), "spacing": .number(res.spacing),
            "area": .number(res.area), "volume": .number(res.volume),
            "atomCount": .number(Double(out.atomCount)), "excludedSolvent": .number(Double(out.excludedSolvent)),
            "seconds": .number((Date().timeIntervalSince(t0) * 1000).rounded() / 1000),
        ]
        if let v = out.values {
            o["valuesB64"] = .string(Binary.float32(v))
            if let r = out.valueRange { o["valueRange"] = .number(Double(r)) }
        }
        if !out.chainNames.isEmpty { o["chains"] = .array(out.chainNames.map { .string($0) }) }
        return .object(o)
    }

    struct SurfaceOutput: Sendable {
        var result: MolecularSurfaceResult?
        var problem: String?
        var owners: [UInt32] = []
        var values: [Float]?
        var valueRange: Float?
        var chainNames: [String] = []
        var atomCount = 0
        var excludedSolvent = 0
    }

    /// The whole job off the request thread: pick the atoms, build the surface, map vertices to atoms and values.
    static func buildMolecularSurface(_ m: Molecule, kind: MolecularSurfaceKind, probe: Double, spacing: Double?, atoms: [Int]?,
                                      hydrogens: Bool, colouring: String, charges: [Double], pdbPath: String?,
                                      cancelled: @escaping @Sendable () -> Bool, progress: GridProgress) -> SurfaceOutput? {
        // Solvent and ions (molecules of up to 3 atoms beside a big one) are left out of the whole-structure surface.
        var solvent = [Bool](repeating: false, count: m.atoms.count)
        var excluded = 0
        if atoms == nil, m.atoms.count > 200, !m.bonds.isEmpty {
            let frags = m.fragments()
            if frags.contains(where: { $0.count >= 50 }) {
                for f in frags where f.count <= 3 { for i in f { solvent[i] = true; excluded += 1 } }
            }
        }
        let pick = (atoms ?? Array(m.atoms.indices)).filter {
            m.atoms.indices.contains($0) && !solvent[$0] && (hydrogens || m.atoms[$0].atomicNumber != 1 || atoms != nil)
        }
        guard !pick.isEmpty else { return SurfaceOutput(problem: "No atoms for the surface.") }
        let pos = pick.map { m.atoms[$0].position }
        let radii = pick.map { Elements.element(m.atoms[$0].atomicNumber).vdwRadius }
        guard var res = MolecularSurface.compute(positions: pos, radii: radii, kind: kind, probe: probe, spacing: spacing,
                                                 isCancelled: cancelled, progress: progress) else {
            return cancelled() ? nil : SurfaceOutput(problem: "The structure is too large for a surface.")
        }
        if cancelled() { return nil }
        // Two Taubin passes take the grid steps out of the marching-cubes mesh (macOS smoothingIterations = 2).
        let smooth = MeshProcessing.taubinSmooth(res.mesh, iterations: 2)
        if smooth.vertices.count == res.mesh.vertices.count {
            res.mesh = smooth
        } else {
            res.mesh = smooth
            res.nearestAtom = MolecularSurface.nearestAtoms(smooth.vertices, positions: pos, radii: radii,
                                                            probe: kind == .vdw ? 0 : probe, sas: kind == .sas)
        }
        res.mesh.sign = .positive
        let owners = res.nearestAtom.map { UInt32(pick[Int($0)]) }
        var out = SurfaceOutput(result: res, owners: owners, atomCount: pick.count, excludedSolvent: excluded)
        switch colouring {
        case "chain":
            var chainOf = [Int](repeating: 0, count: m.atoms.count)
            var names: [String] = []
            if let path = pdbPath, let parsed = PDBCache.shared.get(path, assembly: m.assembly), let recs = parsed.models.first {
                let (_, _, atomChain, _) = SecondaryStructure.fromRecords(m, records: recs, recordOf: SecondaryStructure.recordOfAtoms(m, recs))
                var order: [String: Int] = [:]
                for (i, c) in atomChain.enumerated() {
                    let key = c ?? ""
                    let k = order[key] ?? { let n = order.count; order[key] = n; names.append(key); return n }()
                    chainOf[i] = k
                }
            }
            if names.count <= 1 {
                names = []
                for (k, frag) in m.fragments().enumerated() { for i in frag { chainOf[i] = k } }
            }
            out.values = owners.map { Float(chainOf[Int($0)]) }
            out.chainNames = names
        case "hydrophobicity":
            var h = [Float](repeating: .nan, count: m.atoms.count)
            if let path = pdbPath, let parsed = PDBCache.shared.get(path, assembly: m.assembly), let recs = parsed.models.first {
                let (residues, _, _, _) = SecondaryStructure.fromRecords(m, records: recs, recordOf: SecondaryStructure.recordOfAtoms(m, recs))
                for r in residues {
                    guard let v = MolecularSurface.hydropathy(r.name) else { continue }
                    for a in r.atoms where a < h.count { h[a] = Float(v) }
                }
            }
            out.values = owners.map { h[Int($0)] }
            out.valueRange = 4.5
        case "charge":
            let phi = MolecularSurface.coulombPotential(at: res.mesh.vertices, positions: m.atoms.map(\.position), charges: charges)
            // Symmetric range at the 95th percentile of |φ|, so a few spikes don't wash out the rest.
            let mags = phi.map(abs).sorted()
            out.valueRange = max(mags.isEmpty ? 1 : mags[min(mags.count - 1, Int(Double(mags.count) * 0.95))], 1e-6)
            out.values = phi
        default:
            break
        }
        return out
    }
}

extension EngineCommandContext: SurfaceCommandHost {
    var hasAtomicCharges: Bool {
        !(doc.result?.chargeSchemes(atomCount: model.molecule.atoms.count) ?? []).isEmpty
            || model.molecule.atoms.contains { $0.charge != 0 }
    }

    func showSurface(_ r: SurfaceDisplayRequest) {
        if r.off { surfaceDisplay = obj(["off": true]); return }
        var o: [String: JSON] = [:]
        if let k = r.kind { o["kind"] = .string(k) }
        if let c = r.colouring { o["colouring"] = .string(c) }
        if let m = r.mode { o["mode"] = .string(m) }
        if let p = r.probe { o["probe"] = .number(p) }
        if let a = r.atoms { o["atoms"] = .array(a.map { .number(Double($0)) }) }
        if r.wholeStructure { o["all"] = .bool(true) }
        surfaceDisplay = .object(o)
    }
}
