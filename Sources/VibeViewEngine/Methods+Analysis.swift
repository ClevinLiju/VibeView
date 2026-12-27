import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolSIMD

extension Engine {
    // MARK: Geometry

    func analysisMeasure(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let a = try p.ints("atoms")
        let m: Molecule
        if let f = p.optInt("frame"), let fm = d.frame(f) { m = fm } else { m = d.molecule }
        try checkAtoms(a, in: m)
        guard Set(a).count == a.count else { throw RPCError.badRequest("atoms must be distinct") }
        switch a.count {
        case 2: return ["kind": "distance", "value": .number(m.distance(a[0], a[1])), "unit": "Å"]
        case 3: return ["kind": "angle", "value": .number(m.angle(a[0], a[1], a[2])), "unit": "°"]
        case 4: return ["kind": "dihedral", "value": .number(m.dihedral(a[0], a[1], a[2], a[3])), "unit": "°"]
        default: throw RPCError.badRequest("measure needs 2, 3 or 4 atoms")
        }
    }

    func analysisSymmetry(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let tol = p.optDouble("tolerance") ?? 0.1
        let r = Symmetry.detect(d.molecule, tolerance: tol)
        func name(_ e: SymmetryElement) -> String {
            switch e {
            case .identity: return "E"
            case .inversion: return "i"
            case .rotation(_, let n): return n == 0 ? "C∞" : "C\(n)"
            case .reflection: return "σ"
            case .improperRotation(_, let n): return "S\(n)"
            }
        }
        func axis(_ e: SymmetryElement) -> JSON {
            switch e {
            case .rotation(let a, _), .improperRotation(let a, _): return JSONShapes.vec3(a)
            case .reflection(let n): return JSONShapes.vec3(n)
            default: return .null
            }
        }
        return obj([
            "pointGroup": r.schoenflies, "elements": r.elements.map(name), "order": r.order,
            "principalAxis": r.principalAxis.map { JSONShapes.vec3($0) } ?? JSON.null,
            "elementDetails": JSON.array(r.elements.map { obj(["name": name($0), "axis": axis($0)]) }),
            "symmetryNumber": Thermochemistry.rotationalSymmetryNumber(pointGroup: r.schoenflies),
        ])
    }

    // MARK: Orbitals

    func analysisOrbitals(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let diagram: OrbitalLevelDiagram
        if let wf = d.wavefunction {
            diagram = OrbitalLevelDiagram(wavefunction: wf)
        } else if let orbs = d.result?.orbitals, !orbs.isEmpty {
            diagram = OrbitalLevelDiagram(orbitals: orbs)
        } else {
            throw RPCError.notFound("this document has no orbitals. " + (WavefunctionDiagnostics.noSurfacesReason(d) ?? ""))
        }
        let cols: [JSON] = diagram.columns.map { c in
            obj(["spin": c.spin.rawValue, "homoLumoGapEV": c.homoLumoGapEV,
                 "levels": JSON.array(c.levels.map { l in
                     obj(["energy": l.energy, "energyEV": l.energyEV, "orbitalIndices": l.orbitalIndices, "occupation": l.occupation,
                          "isHOMO": l.isHOMO, "isLUMO": l.isLUMO, "label": l.label, "degeneracy": l.degeneracy,
                          "isOccupied": l.isOccupied, "isFractional": l.isFractional])
                 })])
        }
        // Orbitals without coefficients (a log that prints only some of them, Gaussian pop=regular).
        let missingA = d.wavefunction.map { WavefunctionDiagnostics.missingOrbitals($0.alpha) } ?? []
        let missingB = d.wavefunction?.beta.map { WavefunctionDiagnostics.missingOrbitals($0) } ?? []
        let canDraw = d.wavefunction != nil || d.volumes.contains { $0.name.hasPrefix("MO ") }
        return obj(["columns": JSON.array(cols), "homoLumoGapEV": diagram.homoLumoGapEV,
                    "canDrawSurfaces": canDraw,
                    "noSurfacesReason": canDraw ? nil : WavefunctionDiagnostics.noSurfacesReason(d),
                    "missingOrbitals": obj(["alpha": missingA, "beta": missingB]),
                    "wavefunctionSource": d.wavefunction == nil ? nil : Engine.wavefunctionSource(d)])
    }

    /// Where the document's basis + MO coefficients came from ("fchk", "molden", "wfn", "log", ...).
    static func wavefunctionSource(_ d: EngineDocument) -> String {
        if let c = d.companions.first(where: { $0.role == .wavefunction && $0.used }) {
            return "companion:" + c.url.lastPathComponent
        }
        switch d.format {
        case .gaussianOutput?, .orcaOutput?, .qchemOutput?: return "printed coefficients"
        case .aimWavefunction?: return "aim"
        case let f?: return f.rawValue
        case nil: return "unknown"
        }
    }

    static func quality(_ s: String?) throws -> OrbitalGridQuality {
        guard let s else { return .normal }
        guard let q = OrbitalGridQuality(rawValue: s) else { throw RPCError.badRequest("quality must be draft, normal, high or ultra") }
        return q
    }

    func analysisOrbitalSurface(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        // An orbital followed along the path, at one computed frame (Methods+OrbitalPath.swift).
        var pathService: OrbitalSurfaceService? = nil
        let orbital: Int
        if let track = p.optInt("track") {
            (pathService, orbital) = try await pathOrbital(docId: d.id, track: track, frame: try p.int("pathFrame"))
        } else { orbital = try p.int("orbital") }
        let spinName = p.optString("spin") ?? "alpha"
        guard spinName == "alpha" || spinName == "beta" else { throw RPCError.badRequest("spin must be alpha or beta") }
        let iso = abs(p.optDouble("isovalue") ?? 0.02)
        guard iso > 0 else { throw RPCError.badRequest("isovalue must be non-zero") }
        let quality = try Engine.quality(p.optString("quality"))
        let smoothing = max(0, min(p.optInt("smoothing") ?? 0, 50))
        // `enclosed` (0.01…0.999): the isovalue whose lobes hold that share of the orbital's density (EnclosedIsovalue.swift).
        let enclosed = p.optDouble("enclosed")
        if let f = enclosed, !(f >= 0.01 && f <= 0.999) { throw RPCError.badRequest("enclosed must be between 0.01 and 0.999") }
        // Localised mode: occupied orbitals come from the localised wavefunction (Methods+Localization.swift).
        var localService: OrbitalSurfaceService? = nil
        if let pathService { localService = pathService } else if p.bool("localized", default: false), d.wavefunction != nil {
            let e = try await localizedOrbitals(docId: d.id, beta: spinName == "beta", method: try LocalizationMethod.parse(p.optString("method")))
            if orbital < e.result.orbitals.count { localService = e.service }
        }
        guard let service = localService ?? d.surfaces else {
            // Fall back to an orbital cube ("MO n", 1-based) when there is no wavefunction.
            if let k = d.volumes.firstIndex(where: { $0.name == "MO \(orbital + 1)" }) {
                let (meshes, used) = try await Offload.run(AsyncCapture((d, k, iso, enclosed, smoothing))) { input, _ -> ([IsoSurfaceMesh], Double)? in
                    let (d, k, iso, enclosed, smoothing) = input.value
                    let g = d.volumes[k].grid
                    let used = enclosed.flatMap { g.isovalueEnclosing(fraction: $0) } ?? iso
                    return (MarchingCubes.orbitalLobes(grid: g, isovalue: used).map { MeshProcessing.taubinSmooth($0, iterations: smoothing) }, used)
                }
                let info = d.result?.orbitals.first { $0.index == orbital + 1 && $0.spin != .beta }
                return obj(["meshes": JSON.array(meshes.map(JSONShapes.mesh)), "energy": info?.energy ?? 0,
                            "isOccupied": info?.occupied ?? false, "isHOMO": false, "isLUMO": false, "source": "cube", "isovalue": used])
            }
            throw RPCError.notFound("no wavefunction: " + (WavefunctionDiagnostics.noSurfacesReason(d)
                ?? "open a .fchk, Molden or .wfn file (or an orbital cube) to draw orbital surfaces"))
        }
        if let wf = d.wavefunction, pathService == nil {
            let set = spinName == "beta" ? (wf.beta ?? wf.alpha) : wf.alpha
            if orbital >= 0, orbital < set.orbitalCount, !set.orbital(orbital).contains(where: { $0 != 0 }) {
                throw RPCError.notFound("the file does not print the coefficients of orbital \(orbital + 1) (Gaussian pop=regular prints only some orbitals); re-run with pop=full or open the .fchk")
            }
        }
        let req = OrbitalSurfaceRequest(orbital: orbital, spin: spinName == "beta" ? .beta : .alpha, isovalue: iso,
                                        quality: quality, smoothing: smoothing,
                                        maxTriangles: p.optInt("maxTriangles") ?? 400_000, enclosedFraction: enclosed)
        let r = try await withProgress { prog in try await service.surfaces(req, progress: prog) }
        try Task.checkCancellation()
        return obj([
            "meshes": JSON.array(r.meshes.map(JSONShapes.mesh)), "energy": r.energy, "energyEV": r.energy * PhysConst.hartreeToEV,
            "isOccupied": r.isOccupied, "isHOMO": r.isHOMO, "isLUMO": r.isLUMO, "occupation": r.occupation,
            "timings": JSON.object(r.timings.mapValues { .number($0) }), "gridPoints": r.grid.pointCount, "source": "wavefunction",
            "isovalue": r.isovalue,
        ])
    }

    /// Total or spin density (macOS 7638c55 DensityActions): from the file's density matrix when it has one (ROHF and
    /// post-HF densities), else from the occupied MOs. Grids are cached (DensityGridCache, Methods+Density.swift), so
    /// a new isovalue only re-runs marching cubes; progress is reported as `request.progress`.
    func analysisDensitySurface(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let d = try await store.get(docId)
        guard let wf = d.wavefunction else {
            throw RPCError.notFound("no wavefunction: " + (WavefunctionDiagnostics.noSurfacesReason(d) ?? "open a .fchk, Molden or .wfn file to draw densities"))
        }
        let kind = p.optString("kind") ?? "total"
        guard ["total", "spin", "elf", "nci"].contains(kind) else { throw RPCError.badRequest("kind must be total, spin, elf or nci") }
        let n = wf.basis.functionCount
        // ELF and NCI need the occupied orbitals (gradients), never a density matrix (Methods+RealSpace.swift).
        let realSpace = kind == "elf" || kind == "nci"
        let hasMatrix = !realSpace && ((kind == "spin" ? wf.spinDensity : wf.totalDensity)?.count ?? 0) == n * (n + 1) / 2
        if !hasMatrix {
            let nOccA = min(wf.alphaElectrons, wf.alpha.orbitalCount), nOccB = min(wf.betaElectrons, (wf.beta ?? wf.alpha).orbitalCount)
            let missingOcc = WavefunctionDiagnostics.missingOrbitals(wf.alpha).filter { $0 < nOccA }.count
                + (wf.beta.map { WavefunctionDiagnostics.missingOrbitals($0).filter { $0 < nOccB }.count } ?? 0)
            if missingOcc > 0 {
                throw RPCError.notFound("the file does not print the coefficients of \(missingOcc) occupied orbital(s), so the density cannot be computed; re-run with pop=full or open the .fchk")
            }
        }
        if kind == "spin", !WavefunctionSurfaces.hasSpin(wf) {
            throw RPCError.notFound("Closed shell: the spin density is zero everywhere.")
        }
        if realSpace { return try await analysisRealSpaceSurface(p, docId: docId, wavefunction: wf, kind: kind) }
        // Factory isovalues as on macOS (Settings ▸ Results): electron density 0.02, spin density 0.004, ESP-mapped density 0.002 e/Bohr³.
        let iso = abs(p.optDouble("isovalue") ?? (kind == "spin" ? 0.004 : p.bool("esp", default: false) ? 0.002 : 0.02))
        guard iso > 0 else { throw RPCError.badRequest("isovalue must be non-zero") }
        let quality = try Engine.quality(p.optString("quality"))
        let esp = p.bool("esp", default: false)
        var espRange: ClosedRange<Double>? = nil
        if let lo = p.optDouble("espMin"), let hi = p.optDouble("espMax"), lo < hi { espRange = lo...hi }
        let key = DensityGridCache.prefix(docId, wf) + "\(quality.rawValue)|\(kind)"
        // All grid work runs in one detached task. GridSpec / VolumeGrid hold SIMD3<Double> inline, so they are
        // created and consumed inside the task and never cross an async boundary (Windows codegen bug, see
        // MolSIMD/AsyncCapture.swift). Only arrays of meshes come back.
        let meshes = try await withProgress { prog in
            try await Offload.run(AsyncCapture((wf, kind, iso, quality, esp, espRange, key, prog))) { input, cancelled -> [IsoSurfaceMesh]? in
                let (wf, kind, iso, quality, esp, espRange, key, prog) = input.value
                let stop: @Sendable () -> Bool = { cancelled() || prog.isCancelled }
                guard let rho = DensityGridCache.shared.grid(key, {
                    WavefunctionSurfaces.fileDensityGrid(wf, spin: kind == "spin", grid: GridSpec.adaptive(wf, quality: quality),
                                                         isCancelled: stop, progress: prog)
                }), !stop() else { return nil }
                if kind == "spin" { return MarchingCubes.orbitalLobes(grid: rho, isovalue: iso) }
                var mesh = MarchingCubes.extract(grid: rho, isovalue: iso)
                mesh.sign = .positive
                if esp, !mesh.vertices.isEmpty, !stop() {
                    let values = ElectrostaticPotential(wavefunction: wf).evaluate(atAngstrom: mesh.vertices)
                    mesh.vertexScalars = values.map(Float.init)
                    ESPColorMap.colorize(&mesh, range: espRange)
                }
                return [mesh]
            }
        }
        try Task.checkCancellation()
        let title = kind == "spin" ? "Spin density" : esp ? "Electron density mapped with the electrostatic potential" : "Electron density"
        let tri = meshes.reduce(0) { $0 + $1.indices.count / 3 }
        var info = tri == 0 ? "\(title): nothing at \(String(format: "%.4g", iso)) — try a smaller isovalue"
            : String(format: "%@ at %.4g a.u.", title, iso)
        // ESP extremes on the surface (macOS 8e4b2b9 DensityActions), Hartree/e and kcal/mol.
        let espValues = esp ? (meshes.first?.vertexScalars ?? []) : []
        let espMin = espValues.min().map(Double.init), espMax = espValues.max().map(Double.init)
        if let lo = espMin, let hi = espMax {
            info += String(format: " · ESP %.3f to %.3f a.u. (%.0f to %.0f kcal/mol; red negative, blue positive)", lo, hi, lo * 627.5095, hi * 627.5095)
        }
        return obj(["meshes": JSON.array(meshes.map(JSONShapes.mesh)), "isovalue": iso, "info": info,
                    "source": hasMatrix ? "density matrix" : "orbitals", "espMin": espMin, "espMax": espMax])
    }

    func analysisVolumeSurface(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let name = try p.string("name")
        guard let k = d.volumes.firstIndex(where: { $0.name == name }) else {
            throw RPCError.notFound("no volume '\(name)' (have: \(d.volumes.map { $0.name }.joined(separator: ", ")))")
        }
        let iso = p.optDouble("isovalue") ?? 0.02
        guard iso != 0 else { throw RPCError.badRequest("isovalue must be non-zero") }
        let signedParam = p.optBool("signed")
        // The VolumeGrid is read inside the worker (it holds SIMD values inline; see Offload).
        let r = try await Offload.run(AsyncCapture((d, k, iso, signedParam))) { input, _ -> ([IsoSurfaceMesh], Double, Double, [Int])? in
            let (d, k, iso, signedParam) = input.value
            let g = d.volumes[k].grid
            let lo = g.values.min() ?? 0, hi = g.values.max() ?? 0
            // Signed data (orbitals, spin densities): both lobes. Positive-only data (densities): one surface.
            let signed = signedParam ?? (Double(lo) < -abs(iso))
            let meshes = signed ? MarchingCubes.orbitalLobes(grid: g, isovalue: abs(iso)) : [MarchingCubes.extract(grid: g, isovalue: iso)]
            return (meshes, Double(lo), Double(hi), g.counts)
        }
        return obj(["meshes": JSON.array(r.0.map(JSONShapes.mesh)), "min": r.1, "max": r.2, "counts": r.3])
    }

    // MARK: Vibrations, spectra, thermochemistry

    func analysisModes(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let modes = d.result?.normalModes ?? []
        guard !modes.isEmpty else { return ["modes": []] }
        let geom = d.resultGeometry
        let usable = modes.allSatisfy { $0.displacements.count == geom.atoms.count }
        let labels = usable ? VibrationalModeAnalysis.labels(for: modes, molecule: geom) : modes.map { _ in "" }
        let out: [JSON] = modes.enumerated().map { k, m in
            obj(["index": k, "frequency": m.frequency, "irIntensity": m.irIntensity, "ramanActivity": m.ramanActivity,
                 "symmetry": m.symmetry, "label": labels.indices.contains(k) ? labels[k] : "",
                 "isImaginary": m.frequency < 0, "reducedMass": m.reducedMass, "forceConstant": m.forceConstant,
                 "displacements": JSON.array(m.displacements.map { JSONShapes.vec3($0) })])
        }
        return ["modes": .array(out), "geometry": JSONShapes.molecule(geom)]
    }

    /// The line shape requested by `analysis.spectrum`: `shape` is "gaussian" | "lorentzian" | "voigt" | "pseudoVoigt" |
    /// "sticks"; `fwhm` (Gaussian, Lorentzian, pseudo-Voigt), `gaussianFWHM` + `lorentzianFWHM` (Voigt; each defaults to
    /// fwhm / 2) and `eta` (pseudo-Voigt Lorentzian fraction, default 0.5). Widths are FWHM in the broadening unit.
    private func spectrumProfile(_ p: Params, defaultKind: LineShapeKind, defaultFWHM: Double) throws -> LineShapeProfile {
        var kind = defaultKind
        if let raw = p.optString("shape") {
            switch raw.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "") {
            case "gaussian": kind = .gaussian
            case "lorentzian": kind = .lorentzian
            case "voigt": kind = .voigt
            case "pseudovoigt": kind = .pseudoVoigt
            case "sticks", "sticksonly", "none": kind = .sticks
            default: throw RPCError.badRequest("shape must be gaussian, lorentzian, voigt, pseudoVoigt or sticks")
            }
        }
        let fwhm = p.optDouble("fwhm") ?? defaultFWHM
        let profile = LineShapeProfile(kind: kind, fwhm: fwhm, gaussianFWHM: p.optDouble("gaussianFWHM"),
                                       lorentzianFWHM: p.optDouble("lorentzianFWHM"), eta: p.optDouble("eta") ?? 0.5)
        switch kind {
        case .gaussian, .lorentzian, .pseudoVoigt:
            guard fwhm > 0 else { throw RPCError.badRequest("fwhm must be positive") }
        case .voigt:
            guard profile.gaussianFWHM >= 0, profile.lorentzianFWHM >= 0, profile.gaussianFWHM + profile.lorentzianFWHM > 0
            else { throw RPCError.badRequest("gaussianFWHM and lorentzianFWHM must be non-negative and not both zero") }
            return .voigt(gaussianFWHM: profile.gaussianFWHM, lorentzianFWHM: profile.lorentzianFWHM)
        case .sticks: break
        }
        return profile
    }

    /// Spectrum JSON plus the line shape actually used: `shape`, effective `fwhm` (the Voigt band's own FWHM),
    /// the Voigt / pseudo-Voigt parameters, `normalization` ("height" | "area") and `transmittance` (+ `baseline` 100).
    private func spectrumJSON(_ s: Spectrum, profile: LineShapeProfile, normalization: String, transmittance: Bool = false) -> JSON {
        var j = JSONShapes.spectrum(s)
        if case .object(var o) = j {
            o["shape"] = .string(profile.kind.rawValue)
            o["fwhm"] = .number(profile.effectiveFWHM)
            if profile.kind == .voigt {
                o["gaussianFWHM"] = .number(profile.gaussianFWHM); o["lorentzianFWHM"] = .number(profile.lorentzianFWHM)
            }
            if profile.kind == .pseudoVoigt { o["eta"] = .number(profile.eta) }
            o["normalization"] = .string(normalization)
            o["transmittance"] = .bool(transmittance)
            if transmittance { o["baseline"] = .number(100) }
            j = .object(o)
        }
        return j
    }

    func analysisSpectrum(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let kind = try p.string("kind")
        let fwhm = p.optDouble("fwhm")
        let scale = p.optDouble("scale") ?? 1
        if let f = fwhm, !(f > 0 && f <= 1e6) { throw RPCError.badRequest("fwhm must be positive (and below a million)") }
        switch kind {
        case "ir", "raman":
            let modes = d.result?.normalModes ?? []
            guard !modes.isEmpty else { throw RPCError.notFound("this document has no vibrational modes") }
            let lo = p.optDouble("xMin") ?? 0, hi = p.optDouble("xMax") ?? 4000
            guard lo < hi else { throw RPCError.badRequest("xMin must be below xMax") }
            let n = max(2, min(p.optInt("points") ?? 2000, 100_000))
            let profile = try spectrumProfile(p, defaultKind: .lorentzian, defaultFWHM: 10)
            if kind == "ir" {
                let s = SpectrumBuilder.ir(modes: modes, scale: scale, profile: profile, range: lo...hi, pointCount: n)
                // %Transmittance on request (Beer–Lambert, strongest band at `minimumPercent`, default 15 %T).
                if p.optBool("transmittance") == true {
                    let t = TransmittanceScale.transmittance(s, minimumPercent: p.optDouble("minimumPercent") ?? 15)
                    return spectrumJSON(t, profile: profile, normalization: "height", transmittance: true)
                }
                return spectrumJSON(s, profile: profile, normalization: "height")
            }
            guard modes.contains(where: { $0.ramanActivity != nil }) else { throw RPCError.notFound("this document has no Raman activities") }
            return spectrumJSON(SpectrumBuilder.raman(modes: modes, scale: scale, profile: profile, range: lo...hi, pointCount: n,
                                                      excitationNM: p.optDouble("excitationNM")),
                                profile: profile, normalization: "height")
        case "uvvis":
            let states = d.result?.excitedStates ?? []
            guard !states.isEmpty else { throw RPCError.notFound("this document has no excited states") }
            let axis = SpectrumAxis(rawValue: p.optString("axis") ?? "wavelengthNM") ?? .wavelengthNM
            var range: ClosedRange<Double>? = nil
            if let lo = p.optDouble("xMin"), let hi = p.optDouble("xMax"), lo < hi { range = lo...hi }
            let profile = try spectrumProfile(p, defaultKind: .gaussian, defaultFWHM: 0.3)   // widths in eV
            return spectrumJSON(SpectrumBuilder.uvVis(states: states, profile: profile, axis: axis, range: range,
                                                      pointCount: max(2, min(p.optInt("points") ?? 1000, 100_000))),
                                profile: profile, normalization: "area")
        case "dos":
            // The density of states keeps the two-shape broadening (Gaussian or Lorentzian).
            var shape: LineShape? = nil
            if let raw = p.optString("shape") {
                guard let s = LineShape(rawValue: raw.lowercased()) else { throw RPCError.badRequest("dos shape must be gaussian or lorentzian") }
                shape = s
            }
            var range: ClosedRange<Double>? = nil
            if let lo = p.optDouble("xMin"), let hi = p.optDouble("xMax"), lo < hi { range = lo...hi }
            let n = max(2, min(p.optInt("points") ?? 1500, 100_000))
            if let wf = d.wavefunction {
                let r = DensityOfStates.compute(wf, fwhmEV: fwhm ?? 0.3, shape: shape ?? .gaussian, rangeEV: range, pointCount: n)
                var j = JSONShapes.spectrum(r.total)
                if case .object(var o) = j {
                    o["occupiedYB64"] = .string(Binary.float32(r.occupied.points.map(\.y)))
                    j = .object(o)
                }
                return j
            }
            let orbs = d.result?.orbitals ?? []
            guard !orbs.isEmpty else { throw RPCError.notFound("this document has no orbital energies") }
            let restricted = !orbs.contains { $0.spin == .beta }
            return JSONShapes.spectrum(DensityOfStates.compute(energies: orbs.map(\.energy),
                                                               weights: orbs.map { _ in restricted ? 2 : 1 },
                                                               fwhmEV: fwhm ?? 0.3, shape: shape ?? .gaussian, rangeEV: range, pointCount: n))
        default:
            throw RPCError.badRequest("kind must be ir, raman, uvvis or dos")
        }
    }

    func analysisThermo(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        guard let r = d.result, !r.normalModes.isEmpty else { throw RPCError.notFound("thermochemistry needs vibrational frequencies") }
        guard let e = r.extras?.thermochemistry?.electronicEnergy ?? r.extras?.finalEnergy ?? r.energies.last else {
            throw RPCError.notFound("thermochemistry needs an electronic energy")
        }
        let geom = d.resultGeometry
        let T = p.optDouble("temperature") ?? 298.15
        let P = p.optDouble("pressure") ?? 1
        guard T > 0, P > 0 else { throw RPCError.badRequest("temperature and pressure must be positive") }
        let input = ThermoInput(molecule: geom, frequencies: r.normalModes.map(\.frequency), electronicEnergy: e,
                                symmetryNumber: p.optInt("symmetryNumber"), multiplicity: geom.multiplicity)
        let t = Thermochemistry.compute(input, temperature: T, pressure: P, frequencyScale: p.optDouble("frequencyScale") ?? 1,
                                        quasiRRHO: p.bool("quasiRRHO", default: false) ? QuasiRRHO() : nil)
        let k = PhysConst.hartreeToKcalMol
        func row(_ label: String, _ h: Double) -> JSON { obj(["label": label, "hartree": h, "kcal": h * k]) }
        return obj([
            "rows": JSON.array([
                row("Electronic energy", t.electronicEnergy),
                row("Zero-point energy", t.zeroPointEnergy),
                row("Thermal correction to energy", t.thermalEnergyCorrection),
                row("Thermal correction to enthalpy", t.enthalpyCorrection),
                row("Thermal correction to Gibbs free energy", t.gibbsCorrection),
                row("E + ZPE", t.sumZPE),
                row("E + thermal energy", t.sumE),
                row("Enthalpy (H)", t.sumH),
                row("Gibbs free energy (G)", t.sumG),
                row("T·S", t.tsTerm),
            ]),
            "temperature": t.temperature, "pressure": t.pressure,
            "entropy": obj(["total": t.entropy, "translational": t.sTrans, "rotational": t.sRot, "vibrational": t.sVib,
                            "electronic": t.sElec, "unit": "cal/(mol·K)"]),
            "heatCapacity": obj(["total": t.cvTotal, "translational": t.cvTrans, "rotational": t.cvRot, "vibrational": t.cvVib,
                                 "unit": "cal/(mol·K)"]),
            "rotationalConstantsGHz": t.rotationalConstantsGHz, "symmetryNumber": t.symmetryNumber, "isLinear": t.isLinear,
            "frequenciesUsed": t.frequenciesUsed,
        ])
    }
}
