import Foundation
import simd
import MolCore
import MolRender
import MolAnalysis

/// How a molecular surface is coloured.
enum SurfaceColouring: String, CaseIterable, Codable, Identifiable {
    case uniform, element, chain, hydrophobicity, charge
    var id: String { rawValue }
    var title: String {
        switch self {
        case .uniform: "Single colour"
        case .element: "Element"
        case .chain: "Chain / molecule"
        case .hydrophobicity: "Hydrophobicity"
        case .charge: "Electrostatics (charges)"
        }
    }
    var help: String {
        switch self {
        case .uniform: "One soft colour for the whole surface."
        case .element: "Each patch takes the colour of the atom underneath it."
        case .chain: "One colour per protein chain, or per separate molecule when there are no chains."
        case .hydrophobicity: "Kyte–Doolittle hydropathy of the residue underneath: orange hydrophobic, teal hydrophilic. Needs a PDB/mmCIF file."
        case .charge: "Coulomb potential of the atomic charges on the surface: red negative, blue positive. Uses the charge scheme picked under Atomic Charges."
        }
    }
}

/// Molecular surface shown in a window (nil on the editor = no surface).
struct MolSurfaceSettings: Equatable, Codable {
    var kind: MolecularSurfaceKind = .ses
    var colouring: SurfaceColouring = .element
    /// solid, transparent, wireframe or points.
    var mode: SurfaceDisplayMode = .solid
    var opacity: Double = 0.55        // used when `mode == .transparent`
    var probe: Double = MolecularSurface.waterProbe
    /// Only the selected atoms (captured when the surface is made).
    var atoms: [Int]? = nil
}

/// Background work for the surfaces, newest request wins.
@MainActor
final class SurfaceJobs {
    static let shared = SurfaceJobs()
    var generation: [Int: Int] = [:]
    func next(_ e: EditorModel) -> Int { let g = (generation[e.uid] ?? 0) + 1; generation[e.uid] = g; return g }
    func isCurrent(_ e: EditorModel, _ g: Int) -> Bool { generation[e.uid] == g }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
}

extension EditorModel {
    static let surfaceID = "molsurface"

    /// Shows a surface of `kind` (keeps the colouring and look of the one already shown).
    func showSurface(_ kind: MolecularSurfaceKind, selectionOnly: Bool = false) {
        var s = molSurface ?? ResultDefaults.surface
        s.kind = kind
        s.atoms = selectionOnly && !selection.isEmpty ? selection.sorted() : nil
        if s.colouring == .charge && activeCharges.isEmpty { s.colouring = .element }
        molSurface = s
    }

    func hideSurface() { molSurface = nil }

    /// Rebuilds the surface for the structure on screen (called after edits, frame changes and setting changes).
    func refreshMolecularSurface() {
        let r = viewport.renderer
        let jobs = SurfaceJobs.shared
        let gen = jobs.next(self)
        currentSurfaceCancel?.set()
        guard let s = molSurface else {
            for a in activities where a.key == "surface" { a.progress.cancel(); endActivity(a.progress) }
            r.removeIsosurface(id: Self.surfaceID); molSurfaceInfo = ""; return
        }
        let m = ChargeDisplay.apply(scheme: chargeScheme, result: result, to: displayedMolecule)
        // Solvent and ions (molecules of up to 3 atoms beside a big one) are left out of the whole-structure surface.
        var solvent = [Bool](repeating: false, count: m.atoms.count)
        if s.atoms == nil, m.atoms.count > 200, !m.bonds.isEmpty {
            let frags = m.fragments()
            if frags.contains(where: { $0.count >= 50 }) { for f in frags where f.count <= 3 { for i in f { solvent[i] = true } } }
        }
        let pick = (s.atoms ?? Array(m.atoms.indices)).filter { m.atoms.indices.contains($0) && !solvent[$0] && (renderOptions.showHydrogens || m.atoms[$0].atomicNumber != 1 || s.atoms != nil) }
        guard !pick.isEmpty else { r.removeIsosurface(id: Self.surfaceID); molSurfaceInfo = "No atoms for the surface."; return }
        let pos = pick.map { m.atoms[$0].position }
        let radii = pick.map { Elements.element(m.atoms[$0].atomicNumber).vdwRadius }
        let colours = surfaceAtomColours(s.colouring, molecule: m)
        let charges = m.atoms.map(\.charge)
        let flag = CancelFlag()
        currentSurfaceCancel = flag
        molSurfaceInfo = "Computing the \(s.kind.title.lowercased()) surface…"
        let prog = beginActivity("Computing the \(s.kind.title.lowercased()) surface (\(pick.count) atoms)…", key: "surface")
        Task.detached(priority: .userInitiated) {
            guard let res = MolecularSurface.compute(positions: pos, radii: radii, kind: s.kind, probe: s.probe,
                                                     isCancelled: { flag.isSet || prog.isCancelled }, progress: prog) else {
                await MainActor.run {
                    self.endActivity(prog)
                    if jobs.isCurrent(self, gen) && !prog.isCancelled && !flag.isSet { self.molSurfaceInfo = "The structure is too large for a surface." }
                }
                return
            }
            var mesh = res.mesh
            let owner = res.nearestAtom.map { pick[Int($0)] }
            mesh.vertexColors = Self.vertexColours(s.colouring, owner: owner, atomColours: colours, vertices: mesh.vertices,
                                                   molecule: m, charges: charges)
            let shown = IsosurfaceSmoothing.smoothed([mesh], iterations: 2)[0]   // here, not on the main thread
            await MainActor.run {
                self.endActivity(prog)
                guard jobs.isCurrent(self, gen), self.molSurface == s, !prog.isCancelled else { return }
                var iso = Isosurface(id: Self.surfaceID, meshes: [shown])
                iso.mode = s.mode
                iso.opacity = 1
                iso.transparentOpacity = s.opacity
                iso.smoothingIterations = 0   // smoothed above
                self.viewport.renderer.setIsosurface(iso)
                MoleculeRenderer.releaseFreedMemory()
                self.molSurfaceInfo = String(format: "%@ · %.0f Å² · %.0f Å³", s.kind.title, res.area, res.volume)
            }
        }
    }

    /// Per-atom base colours for `colouring` (nil entries: use the vertex rule instead).
    private func surfaceAtomColours(_ c: SurfaceColouring, molecule m: Molecule) -> [SIMD4<Float>] {
        func v(_ x: RGBA) -> SIMD4<Float> { SIMD4(Float(x.r), Float(x.g), Float(x.b), 1) }
        switch c {
        case .uniform, .charge:
            return []
        case .element:
            return m.atoms.map { a in
                if let cc = a.customColor { return SIMD4(Float(cc.x), Float(cc.y), Float(cc.z), 1) }
                return v(ElementPalette.color(a.atomicNumber))
            }
        case .chain:
            let palette = CartoonLayerBuilder.chainColors
            if let recs = viewport.renderer.proteinRecords?.models.first, recs.count == m.atoms.count {
                var order: [String: Int] = [:]
                return recs.map { r in
                    let k = order[r.chainID] ?? { let n = order.count; order[r.chainID] = n; return n }()
                    return v(palette[k % palette.count])
                }
            }
            var out = [SIMD4<Float>](repeating: v(palette[0]), count: m.atoms.count)
            for (k, frag) in m.fragments().enumerated() { for i in frag { out[i] = v(palette[k % palette.count]) } }
            return out
        case .hydrophobicity:
            let recs = viewport.renderer.proteinRecords?.models.first
            return m.atoms.indices.map { i in
                guard let recs, recs.count == m.atoms.count, let h = MolecularSurface.hydropathy(recs[i].resName) else { return SIMD4(0.92, 0.92, 0.92, 1) }
                return Self.hydropathyColour(h)
            }
        }
    }

    /// Teal (−4.5, hydrophilic) – white – orange (+4.5, hydrophobic).
    nonisolated static func hydropathyColour(_ h: Double) -> SIMD4<Float> {
        let t = Float(max(-1, min(1, h / 4.5)))
        let white = SIMD4<Float>(0.96, 0.96, 0.96, 1)
        let philic = SIMD4<Float>(0.15, 0.62, 0.66, 1), phobic = SIMD4<Float>(0.93, 0.55, 0.16, 1)
        return t < 0 ? white + (philic - white) * (-t) : white + (phobic - white) * t
    }

    /// Red (negative) – white – blue (positive), `t` in −1…1.
    nonisolated static func potentialColour(_ t: Float) -> SIMD4<Float> {
        let t = max(-1, min(1, t))
        let white = SIMD4<Float>(0.97, 0.97, 0.97, 1)
        let neg = SIMD4<Float>(0.84, 0.10, 0.11, 1), pos = SIMD4<Float>(0.13, 0.30, 0.86, 1)
        return t < 0 ? white + (neg - white) * (-t) : white + (pos - white) * t
    }

    nonisolated static func vertexColours(_ c: SurfaceColouring, owner: [Int], atomColours: [SIMD4<Float>], vertices: [SIMD3<Float>],
                                          molecule m: Molecule, charges: [Double]) -> [SIMD4<Float>] {
        switch c {
        case .uniform:
            return [SIMD4<Float>](repeating: SIMD4(0.74, 0.78, 0.86, 1), count: vertices.count)
        case .charge:
            let phi = MolecularSurface.coulombPotential(at: vertices, positions: m.atoms.map(\.position), charges: charges)
            // Symmetric range at the 95th percentile of |φ|, so a few spikes don't wash out the rest.
            let mags = phi.map(abs).sorted()
            let range = max(mags.isEmpty ? 1 : mags[min(mags.count - 1, Int(Double(mags.count) * 0.95))], 1e-6)
            return phi.map { potentialColour($0 / range) }
        case .element, .chain, .hydrophobicity:
            return owner.map { $0 < atomColours.count ? atomColours[$0] : SIMD4(0.8, 0.8, 0.8, 1) }
        }
    }
}
