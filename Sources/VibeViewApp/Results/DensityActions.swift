import Foundation
import simd
import MolCore
import MolIO
import MolRender
import MolAnalysis

/// A density drawn instead of an orbital: the ground-state electron or spin density, or a picture of an excited state.
enum DensityView: Hashable, Codable {
    case total
    case spin
    /// The electron density coloured by the electrostatic potential (red negative … blue positive).
    case esp
    /// `state` is 0-based into `result.excitedStates`.
    case excited(state: Int, kind: ExcitedPicture)
    /// Electron localisation function (isovalue 0…1): bonds, lone pairs and shells.
    case elf
    /// Non-covalent interactions: reduced density gradient isosurface coloured by sign(λ₂)ρ (isovalue = s).
    case nci

    /// ELF and NCI isovalues are not densities: linear sliders over their own ranges.
    var isovalueRange: ClosedRange<Double>? {
        switch self { case .elf: 0.5...0.98; case .nci: 0.2...1.0; default: nil }
    }

    var defaultIsovalue: Double {
        switch self {
        case .total: ResultDefaults.double(ResultDefaults.totalIsoKey)
        case .spin: ResultDefaults.double(ResultDefaults.spinIsoKey)
        case .esp: ResultDefaults.double(ResultDefaults.espIsoKey)
        case .excited(_, let k): k.defaultIsovalue
        case .elf: 0.8
        case .nci: 0.5
        }
    }
    var title: String {
        switch self {
        case .total: "Electron density"
        case .spin: "Spin density"
        case .esp: "Electrostatic potential on the density"
        case .excited(let s, let k): "S\(s + 1) \(k.title.lowercased())"
        case .elf: "ELF"
        case .nci: "NCI"
        }
    }
}

/// What to draw for an excited state.
enum ExcitedPicture: String, CaseIterable, Codable, Identifiable {
    case difference, holeElectron, holeNTO, electronNTO
    var id: String { rawValue }
    var title: String {
        switch self {
        case .difference: "Difference density"
        case .holeElectron: "Hole and electron"
        case .holeNTO: "Hole NTO"
        case .electronNTO: "Electron NTO"
        }
    }
    var help: String {
        switch self {
        case .difference: "Excited minus ground-state density: green where the excitation adds density, blue where it removes it."
        case .holeElectron: "Where the electron leaves (hole, blue) and where it goes (electron, green)."
        case .holeNTO: "The main natural transition orbital the electron leaves; its share of the excitation is shown."
        case .electronNTO: "The main natural transition orbital the electron moves into."
        }
    }
    var defaultIsovalue: Double { ResultDefaults.double(isOrbital ? ResultDefaults.ntoIsoKey : ResultDefaults.excitedIsoKey) }
    var isOrbital: Bool { self == .holeNTO || self == .electronNTO }
}

extension EditorModel {
    nonisolated static let densityID = "density"
    nonisolated static let densityID2 = "density.electron"

    /// Excited-state analysis (NTOs) for state `k`, or a reason it can't be done.
    func excitationAnalysis(_ k: Int) -> Result<ExcitationAnalysis, DensityProblem> {
        guard let st = result?.excitedStates, st.indices.contains(k) else { return .failure(.noState) }
        guard let amps = st[k].amplitudes, !amps.isEmpty else { return .failure(.noAmplitudes) }
        guard let wf = wavefunction else { return .failure(.noWavefunction) }
        let key = "\(k)"
        if let a = excitationCache[key] { return .success(a) }
        guard let a = ExcitedStateDensities.analyse(wf, amplitudes: amps) else { return .failure(.mismatch) }
        excitationCache[key] = a
        return .success(a)
    }

    enum DensityProblem: Error {
        case noState, noAmplitudes, noWavefunction, mismatch
        var message: String {
            switch self {
            case .noState: "No such excited state."
            case .noAmplitudes: "The output doesn't list the orbital pairs of this state."
            case .noWavefunction: "Open the formatted checkpoint (.fchk) or Molden file of this calculation to draw excited-state densities."
            case .mismatch: "The orbitals in the output don't match the wavefunction file."
            }
        }
    }

    /// Picks a density (or nil to hide it); an orbital on show is hidden.
    func showDensity(_ v: DensityView?) {
        if let v, v != densityView { densityIsovalue = v.defaultIsovalue; densityNeedsFit = v == .esp || v == .total }
        if v != nil { activeOrbitalIndex = nil }
        densityView = v
    }

    func refreshDensitySurface() {
        let r = viewport.renderer
        let cache = OrbitalSurfaceCache.shared
        let gen = cache.nextGeneration("density", uid)
        guard let view = densityView else {
            for a in activities where a.key == "density" { a.progress.cancel(); endActivity(a.progress) }
            r.removeIsosurface(id: Self.densityID); r.removeIsosurface(id: Self.densityID2); densityInfo = ""; return
        }
        guard let wf = wavefunction else {
            r.removeIsosurface(id: Self.densityID); r.removeIsosurface(id: Self.densityID2)
            densityInfo = DensityProblem.noWavefunction.message; return
        }
        let iso = densityIsovalue
        let look = orbitalLook
        let quality = look.quality
        var analysis: ExcitationAnalysis?
        if case .excited(let k, _) = view {
            switch excitationAnalysis(k) {
            case .success(let a): analysis = a
            case .failure(let p):
                r.removeIsosurface(id: Self.densityID); r.removeIsosurface(id: Self.densityID2)
                densityInfo = p.message; return
            }
        }
        if view == .spin && !WavefunctionSurfaces.hasSpin(wf) {
            r.removeIsosurface(id: Self.densityID); densityInfo = "Closed shell: the spin density is zero everywhere."; return
        }
        let base = "\(uid)-density-\(quality.rawValue)-"
        densityInfo = "Computing \(view.title.lowercased())…"
        let a = analysis
        let prog = beginActivity("Computing the \(view.title.lowercased()) (\(quality.title.lowercased()) grid)…", key: "density")
        Task.detached(priority: .userInitiated) {
            defer { Task { @MainActor in self.endActivity(prog) } }
            let spec = GridSpec.adaptive(wf, quality: quality)
            func grid(_ tag: String, _ make: () -> VolumeGrid?) async -> VolumeGrid? {
                if let g = await MainActor.run(body: { cache.grid(base + tag) }) { return g }
                guard let g = make(), !prog.isCancelled else { return nil }
                await MainActor.run { cache.store(base + tag, g) }
                return g
            }
            var surfaces: [Isosurface] = []
            var extra = ""
            switch view {
            case .total:
                guard let g = await grid("total", { WavefunctionSurfaces.fileDensityGrid(wf, spin: false, grid: spec, progress: prog) }) else { return }
                var m = MarchingCubes.extract(grid: g, isovalue: iso); m.sign = .positive
                var s = Isosurface(id: Self.densityID, meshes: [m]); s.positiveColor = RGBA(0.35, 0.55, 0.92)
                surfaces = [s]
            case .esp:
                guard let g = await grid("total", { WavefunctionSurfaces.fileDensityGrid(wf, spin: false, grid: spec, progress: prog) }) else { return }
                guard let out = DensitySurface.surface(wf, kind: .esp, density: g, isovalue: iso, isCancelled: { prog.isCancelled }) else { return }
                var s = Isosurface(id: Self.densityID, meshes: out.meshes); s.positiveColor = RGBA(1, 1, 1)
                surfaces = [s]
                if let lo = out.espMin, let hi = out.espMax {
                    extra = String(format: " · ESP %.3f to %.3f a.u. (%.0f to %.0f kcal/mol; red negative, blue positive)", lo, hi, lo * 627.5095, hi * 627.5095)
                }
            case .spin:
                guard let g = await grid("spin", { WavefunctionSurfaces.fileDensityGrid(wf, spin: true, grid: spec, progress: prog) }) else { return }
                var s = Isosurface(id: Self.densityID, meshes: MarchingCubes.orbitalLobes(grid: g, isovalue: iso))
                s.positiveColor = RGBA(0.20, 0.45, 0.95); s.negativeColor = RGBA(0.95, 0.60, 0.15)
                surfaces = [s]
            case .elf:
                guard let g = await grid("elf", {
                    RealSpaceAnalysis.fields(wf, grid: Self.realSpaceGrid(wf, quality), isCancelled: { prog.isCancelled }, progress: prog).map { RealSpaceAnalysis.elf($0) }
                }) else { return }
                var m = MarchingCubes.extract(grid: g, isovalue: iso); m.sign = .positive
                var s = Isosurface(id: Self.densityID, meshes: [m]); s.positiveColor = RGBA(0.25, 0.72, 0.62)
                surfaces = [s]
                extra = " · high in bonds, lone pairs and atomic shells"
            case .nci:
                var sg = await MainActor.run(body: { cache.grid(base + "nci-s") })
                var lg = await MainActor.run(body: { cache.grid(base + "nci-l") })
                if sg == nil || lg == nil {
                    guard let f = RealSpaceAnalysis.fields(wf, grid: Self.realSpaceGrid(wf, quality, nci: true), isCancelled: { prog.isCancelled }, progress: prog),
                          !prog.isCancelled else { return }
                    let (s0, l0) = RealSpaceAnalysis.nci(f)
                    sg = s0; lg = l0
                    await MainActor.run { cache.store(base + "nci-s", s0); cache.store(base + "nci-l", l0) }
                }
                guard let sg, let lg else { return }
                let m = RealSpaceAnalysis.nciSurface(s: sg, signedRho: lg, isovalue: iso)
                var s = Isosurface(id: Self.densityID, meshes: [m]); s.positiveColor = RGBA(1, 1, 1)
                surfaces = [s]
                extra = " · blue attractive (H-bonds), green van der Waals, red steric clash; sign(λ₂)ρ −0.035…0.02 a.u."
            case .excited(let k, let kind):
                guard let a else { return }
                let p0 = a.pairs[0]
                extra = String(format: " · main NTO pair %.0f%%", p0.weight * 100)
                switch kind {
                case .difference:
                    guard let g = await grid("diff\(k)", { ExcitedStateDensities.densityGrid(a, wf, kind: .difference, grid: spec, progress: prog) }) else { return }
                    var s = Isosurface(id: Self.densityID, meshes: MarchingCubes.orbitalLobes(grid: g, isovalue: iso))
                    s.positiveColor = RGBA(0.20, 0.72, 0.40); s.negativeColor = RGBA(0.22, 0.42, 0.92)
                    surfaces = [s]
                case .holeElectron:
                    guard let h = await grid("hole\(k)", { ExcitedStateDensities.densityGrid(a, wf, kind: .hole, grid: spec, progress: prog) }),
                          let e = await grid("elec\(k)", { ExcitedStateDensities.densityGrid(a, wf, kind: .electron, grid: spec, progress: prog) }) else { return }
                    var mh = MarchingCubes.extract(grid: h, isovalue: iso); mh.sign = .positive
                    var me = MarchingCubes.extract(grid: e, isovalue: iso); me.sign = .positive
                    var sh = Isosurface(id: Self.densityID, meshes: [mh]); sh.positiveColor = RGBA(0.22, 0.42, 0.92)
                    var se = Isosurface(id: Self.densityID2, meshes: [me]); se.positiveColor = RGBA(0.20, 0.72, 0.40)
                    surfaces = [sh, se]
                    if let ch = ExcitedStateDensities.centroid(h), let ce = ExcitedStateDensities.centroid(e) {
                        extra += String(format: " · hole–electron distance %.2f Å", simd_length(ce - ch))
                    }
                case .holeNTO, .electronNTO:
                    let el = kind == .electronNTO
                    guard let g = await grid("nto\(k)\(el)", { ExcitedStateDensities.ntoGrid(a, wf, pair: 0, electron: el, grid: spec, progress: prog) }) else { return }
                    let s = Isosurface(id: Self.densityID, meshes: MarchingCubes.orbitalLobes(grid: g, isovalue: iso),
                                       colors: look.scheme(occupied: !el))
                    surfaces = [s]
                }
                if a.printedFraction < 0.95 { extra += String(format: " (from the %.0f%% of the excitation the output prints)", a.printedFraction * 100) }
            }
            let shown = surfaces.map { $0.presmoothed() }, note = extra   // smoothing here, not on the main thread
            await MainActor.run {
                guard cache.generation("density", self.uid) == gen, !prog.isCancelled else { return }
                r.removeIsosurface(id: Self.densityID); r.removeIsosurface(id: Self.densityID2)
                for var s in shown {
                    s.mode = look.mode
                    s.opacity = look.mode.isSeeThrough ? 1 : 0.95
                    r.setIsosurface(s)
                }
                MoleculeRenderer.releaseFreedMemory()
                if self.densityNeedsFit { self.densityNeedsFit = false; self.fitView() }
                let tri = shown.reduce(0) { $0 + $1.meshes.reduce(0) { $0 + $1.indices.count / 3 } }
                let what = view == .nci ? String(format: "NCI at s = %.2f", iso) : view == .elf ? String(format: "ELF at %.2f", iso)
                                                                    : String(format: "%@ at %.4g a.u.", view.title, iso)
                self.densityInfo = tri == 0 ? "\(view.title): nothing at \(iso) — try \(view == .elf ? "a smaller" : view == .nci ? "a larger" : "a smaller") isovalue"
                                            : what + note
            }
        }
    }
}

extension EditorModel {
    /// Grid for ELF / NCI: finer than the orbital grids (both need the density's shape between atoms).
    nonisolated static func realSpaceGrid(_ wf: Wavefunction, _ q: OrbitalGridQuality, nci: Bool = false) -> GridSpec {
        let spacing: Double = switch q { case .draft: 0.2; case .normal: 0.12; case .high: 0.09; case .ultra: 0.07 }
        return GridSpec.automatic(around: WavefunctionSurfaces.atomPositions(wf), padding: nci ? 2.5 : 3.0,
                                  spacing: spacing, maxPoints: q == .ultra ? 12_000_000 : 6_000_000)
    }
}
