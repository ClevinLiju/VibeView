import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolCommand
import MolSIMD

// Excited-state pictures (macOS 7638c55 / 0f385af Results/DensityActions.swift): the difference density, hole and
// electron densities and natural transition orbitals of a TD-DFT/CIS state, built from the orbital-pair amplitudes the
// Gaussian log or ORCA output prints and the MOs of the wavefunction (.fchk / Molden, or the log itself with pop=full).
//
//   analysis.excitedStates  {docId}  -> {hasWavefunction, hasSpin, homo, states: [{index, energyEV, wavelengthNM,
//                                       oscillatorStrength, multiplicity, amplitudes: [{from, to, coefficient, spin,
//                                       label, share}], canDraw, reason}]}
//   analysis.excitedDensity {docId, state (0-based), kind: difference|holeElectron|hole|electron|holeNTO|electronNTO,
//                            isovalue?, quality?, pair? (NTO pair, 0-based)}
//                         -> {surfaces: [{role, meshes}], meshes, ntoWeights, pairWeight, printedFraction,
//                             holeElectronDistance?, info}
//
// Both grid methods (this one and analysis.densitySurface) report `request.progress` and keep the evaluated grids in
// `DensityGridCache`, so moving the isovalue slider only re-runs marching cubes.
// Console: `density total|spin|off [iso]` and `excited <n> [difference|hole|electron|nto|nto-electron|off] [iso]`
// (MolCommand/DensityCommand.swift) send the view change `density` that densities.js draws.

/// Evaluated density grids by document, wavefunction, kind and grid quality (least recently used go first), and the
/// partly computed ones of density surfaces (MolAnalysis/SurfaceBand.swift).
/// Only touched from worker threads inside `Offload` bodies (VolumeGrid holds SIMD values inline).
final class DensityGridCache: @unchecked Sendable {
    static let shared = DensityGridCache()
    private let lock = NSLock()
    private enum Entry {
        case grid(VolumeGrid), band(SurfaceBand)
        var bytes: Int { switch self { case .grid(let g): g.values.count * 4; case .band(let b): b.bytes } }
    }
    private var grids: [String: Entry] = [:]
    private var order: [String] = []
    private var bytes = 0
    private let budget = 384 << 20

    func grid(_ key: String) -> VolumeGrid? {
        lock.lock(); defer { lock.unlock() }
        guard case .grid(let g)? = grids[key] else { return nil }
        order.removeAll { $0 == key }; order.append(key)
        return g
    }

    func store(_ key: String, _ g: VolumeGrid) { lock.lock(); keep(key, .grid(g)); lock.unlock() }

    /// The band kept under `key`, else a new one. Two requests for the same surface share it, and the second waits for
    /// what the first has computed (or for it to stop).
    func band(_ key: String, _ make: () -> SurfaceBand) -> SurfaceBand {
        lock.lock()
        if case .band(let b)? = grids[key] {
            order.removeAll { $0 == key }; order.append(key)
            lock.unlock()
            return b
        }
        lock.unlock()
        let b = make()
        lock.lock(); defer { lock.unlock() }
        if case .band(let other)? = grids[key] { return other }
        keep(key, .band(b))
        return b
    }

    /// With the lock held.
    private func keep(_ key: String, _ e: Entry) {
        if let old = grids[key] { bytes -= old.bytes; order.removeAll { $0 == key } }
        grids[key] = e; order.append(key); bytes += e.bytes
        while bytes > budget, order.count > 1 {
            if let o = grids.removeValue(forKey: order.removeFirst()) { bytes -= o.bytes }
        }
    }

    /// Key prefix identifying a document's wavefunction (a reloaded or replaced wavefunction gets new keys).
    static func prefix(_ docId: String, _ wf: Wavefunction) -> String {
        let c = wf.alpha.coefficients
        var h = 0.0
        for k in stride(from: 0, to: c.count, by: max(1, c.count / 32)) { h += c[k] * Double(k % 7 + 1) }
        return "\(docId)|\(wf.basis.functionCount)|\(c.count)|\(wf.beta?.coefficients.count ?? 0)|\(h)|"
    }

    /// Cached grid or `make()` (stored when it finished).
    func grid(_ key: String, _ make: () -> VolumeGrid?) -> VolumeGrid? {
        if let g = grid(key) { return g }
        guard let g = make() else { return nil }
        store(key, g)
        return g
    }
}

/// Why an excited-state picture can't be drawn (macOS DensityProblem wording).
enum ExcitedDensityProblem: Error {
    case noState, noAmplitudes, noWavefunction, mismatch
    var message: String {
        switch self {
        case .noState: return "No such excited state."
        case .noAmplitudes: return "The output doesn't list the orbital pairs of this state."
        case .noWavefunction: return "Open the formatted checkpoint (.fchk) or Molden file of this calculation to draw excited-state densities."
        case .mismatch: return "The orbitals in the output don't match the wavefunction file."
        }
    }
}

enum ExcitedPictures {
    static let kinds = ["difference", "holeElectron", "hole", "electron", "holeNTO", "electronNTO"]
    static func title(_ kind: String) -> String {
        switch kind {
        case "difference": return "Difference density"
        case "holeElectron": return "Hole and electron"
        case "hole": return "Hole density"
        case "electron": return "Electron density"
        case "holeNTO": return "Hole NTO"
        case "electronNTO": return "Electron NTO"
        default: return kind
        }
    }
    static func isOrbital(_ kind: String) -> Bool { kind == "holeNTO" || kind == "electronNTO" }

    /// The grid of one picture (every kind but holeElectron), kept in the cache. nil when cancelled.
    static func grid(_ kind: String, _ a: ExcitationAnalysis, _ wf: Wavefunction, pair: Int, on spec: GridSpec, prefix: String,
                     stop: @escaping @Sendable () -> Bool, progress: GridProgress?) -> VolumeGrid? {
        let cache = DensityGridCache.shared
        if isOrbital(kind) {
            let electron = kind == "electronNTO"
            return cache.grid(prefix + "nto\(pair)\(electron)") { ExcitedStateDensities.ntoGrid(a, wf, pair: pair, electron: electron, grid: spec, progress: progress) }
        }
        let part: ExcitedStateDensities.Kind = kind == "hole" ? .hole : kind == "electron" ? .electron : .difference
        return cache.grid(prefix + (part == .difference ? "diff" : kind)) {
            ExcitedStateDensities.densityGrid(a, wf, kind: part, grid: spec, isCancelled: stop, progress: progress)
        }
    }
    /// Factory isovalues (macOS ResultDefaults): excited densities 0.002, NTOs 0.04.
    static func defaultIsovalue(_ kind: String) -> Double { isOrbital(kind) ? 0.04 : 0.002 }

    /// NTO analysis of state `k` (0-based) of a document, or why there is none.
    static func analysis(_ d: EngineDocument, state k: Int) -> Result<ExcitationAnalysis, ExcitedDensityProblem> {
        guard let st = d.result?.excitedStates, st.indices.contains(k) else { return .failure(.noState) }
        guard let amps = st[k].amplitudes, !amps.isEmpty else { return .failure(.noAmplitudes) }
        guard let wf = d.wavefunction else { return .failure(.noWavefunction) }
        guard let a = ExcitedStateDensities.analyse(wf, amplitudes: amps) else { return .failure(.mismatch) }
        return .success(a)
    }

    /// 1-based alpha HOMO number, from the wavefunction or the orbital list.
    static func homo(_ d: EngineDocument) -> Int? {
        if let wf = d.wavefunction, wf.alpha.occupiedCount > 0 { return wf.alpha.occupiedCount }
        return d.result?.orbitals.filter { $0.occupied && $0.spin != .beta }.map(\.index).max()
    }

    /// "HOMO", "LUMO+1", "HOMO-2" relative to the HOMO, else the number.
    static func name(_ mo: Int, homo: Int?) -> String {
        guard let h = homo else { return "\(mo)" }
        let d = mo - h
        if d == 0 { return "HOMO" }
        if d == 1 { return "LUMO" }
        return d < 0 ? "HOMO\(d)" : "LUMO+\(d - 1)"
    }
}

extension Engine {
    func analysisExcitedStates(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let states = d.result?.excitedStates ?? []
        let homo = ExcitedPictures.homo(d)
        let hasWF = d.wavefunction != nil
        let out: [JSON] = states.enumerated().map { k, s in
            let amps = (s.amplitudes ?? []).sorted { abs($0.coefficient) > abs($1.coefficient) }
            let total = amps.reduce(0) { $0 + $1.coefficient * $1.coefficient }
            let list: [JSON] = amps.map { a in
                let spin = a.spin == .beta ? " β" : a.spin == .alpha ? " α" : ""
                return obj(["from": a.from, "to": a.to, "coefficient": a.coefficient, "spin": a.spin?.rawValue,
                            "label": "\(ExcitedPictures.name(a.from, homo: homo)) → \(ExcitedPictures.name(a.to, homo: homo))\(spin)",
                            "share": total > 0 ? a.coefficient * a.coefficient / total : 0])
            }
            let reason: String? = amps.isEmpty ? ExcitedDensityProblem.noAmplitudes.message
                : !hasWF ? "Open the .fchk or Molden file of this calculation to draw the state." : nil
            return obj(["index": k, "energyEV": s.energyEV, "wavelengthNM": s.wavelengthNM, "oscillatorStrength": s.oscillatorStrength,
                        "multiplicity": s.multiplicity, "symmetry": s.symmetry, "amplitudes": JSON.array(list),
                        "canDraw": reason == nil, "reason": reason])
        }
        return obj(["hasWavefunction": hasWF, "hasSpin": d.wavefunction.map(WavefunctionSurfaces.hasSpin) ?? false,
                    "homo": homo, "states": JSON.array(out)])
    }

    func analysisExcitedDensity(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let d = try await store.get(docId)
        let k = try p.int("state")
        let kind = p.optString("kind") ?? "difference"
        guard ExcitedPictures.kinds.contains(kind) else {
            throw RPCError.badRequest("kind must be \(ExcitedPictures.kinds.joined(separator: ", "))")
        }
        let iso = abs(p.optDouble("isovalue") ?? ExcitedPictures.defaultIsovalue(kind))
        guard iso > 0 else { throw RPCError.badRequest("isovalue must be non-zero") }
        let quality = try Engine.quality(p.optString("quality"))
        let analysis: ExcitationAnalysis
        switch ExcitedPictures.analysis(d, state: k) {
        case .success(let a): analysis = a
        case .failure(let e): throw e == .noState ? RPCError.badRequest(e.message) : RPCError.notFound(e.message)
        }
        let pair = p.optInt("pair") ?? 0
        guard analysis.pairs.indices.contains(pair) else { throw RPCError.badRequest("pair must be 0–\(analysis.pairs.count - 1)") }
        guard let wf = d.wavefunction else { throw RPCError.notFound(ExcitedDensityProblem.noWavefunction.message) }
        let prefix = DensityGridCache.prefix(docId, wf) + "\(quality.rawValue)|S\(k)|"

        typealias Out = (surfaces: [(String, [IsoSurfaceMesh])], distance: Double?)
        let r: Out = try await withProgress { prog in
            try await Offload.run(AsyncCapture((wf, analysis, kind, iso, quality, pair, prefix, prog))) { input, cancelled -> Out? in
                let (wf, a, kind, iso, quality, pair, prefix, prog) = input.value
                let stop: @Sendable () -> Bool = { cancelled() || prog.isCancelled }
                let spec = GridSpec.adaptive(wf, quality: quality)
                switch kind {
                case "holeNTO", "electronNTO", "difference":
                    guard let g = ExcitedPictures.grid(kind, a, wf, pair: pair, on: spec, prefix: prefix, stop: stop, progress: prog), !stop() else { return nil }
                    return ([(kind, MarchingCubes.orbitalLobes(grid: g, isovalue: iso))], nil)
                default:   // hole, electron, holeElectron
                    var out: [(String, [IsoSurfaceMesh])] = []
                    var grids: [String: VolumeGrid] = [:]
                    let parts = kind == "holeElectron" ? ["hole", "electron"] : [kind]
                    for (n, role) in parts.enumerated() {
                        prog.stage(from: Double(n) / Double(parts.count), to: Double(n + 1) / Double(parts.count), units: 1)
                        guard let g = ExcitedPictures.grid(role, a, wf, pair: pair, on: spec, prefix: prefix, stop: stop, progress: prog), !stop() else { return nil }
                        var m = MarchingCubes.extract(grid: g, isovalue: iso); m.sign = .positive
                        out.append((role, [m]))
                        grids[role] = g
                    }
                    var dist: Double? = nil
                    if let h = grids["hole"], let e = grids["electron"],
                       let ch = ExcitedStateDensities.centroid(h), let ce = ExcitedStateDensities.centroid(e) {
                        dist = simd_length(ce - ch)
                    }
                    return (out, dist)
                }
            }
        }
        try Task.checkCancellation()

        let st = d.result!.excitedStates[k]
        let triangles = r.surfaces.reduce(0) { $0 + $1.1.reduce(0) { $0 + $1.indices.count / 3 } }
        let title = "S\(k + 1) \(ExcitedPictures.title(kind).lowercased())"
        var info: String
        if triangles == 0 {
            info = "\(title): nothing at \(String(format: "%.4g", iso)) — try a smaller isovalue"
        } else {
            info = String(format: "%@ at %.4g a.u.", title, iso)
            if ExcitedPictures.isOrbital(kind) {
                info += String(format: " · NTO pair %d of %d carries %.0f%%", pair + 1, analysis.pairs.count, analysis.pairs[pair].weight * 100)
            } else {
                info += String(format: " · main NTO pair %.0f%%", analysis.pairs[0].weight * 100)
            }
            if let dist = r.distance { info += String(format: " · hole–electron distance %.2f Å", dist) }
            if analysis.printedFraction < 0.95 {
                info += String(format: " (from the %.0f%% of the excitation the output prints)", analysis.printedFraction * 100)
            }
        }
        let surfaces: [JSON] = r.surfaces.map { role, meshes in obj(["role": role, "meshes": JSON.array(meshes.map(JSONShapes.mesh))]) }
        return obj([
            "surfaces": JSON.array(surfaces),
            "meshes": JSON.array(r.surfaces.flatMap { $0.1 }.map(JSONShapes.mesh)),
            "state": k, "kind": kind, "isovalue": iso, "energyEV": st.energyEV, "wavelengthNM": st.wavelengthNM,
            "oscillatorStrength": st.oscillatorStrength,
            "ntoWeights": analysis.pairs.prefix(6).map(\.weight), "pairWeight": analysis.pairs[pair].weight,
            "pairCount": analysis.pairs.count, "printedFraction": analysis.printedFraction,
            "holeElectronDistance": r.distance, "info": info,
        ])
    }
}

// MARK: - console `density` / `excited`

extension EngineCommandContext: DensityCommandHost {
    func showDensity(_ kind: String?, isovalue: Double?) throws -> String {
        guard let kind else { densityDisplay = obj(["off": true]); return "density hidden" }
        guard let wf = doc.wavefunction else { throw CommandError("needs the wavefunction: open the .fchk or Molden file") }
        if kind == "spin", !WavefunctionSurfaces.hasSpin(wf) { throw CommandError("closed shell: the spin density is zero") }
        densityDisplay = obj(["kind": kind, "isovalue": isovalue])
        // ELF (0…1) and NCI (reduced gradient s) isovalues are not densities (Methods+RealSpace.swift).
        if kind == "elf" { return String(format: "ELF at %.2f", isovalue ?? 0.8) }
        if kind == "nci" { return String(format: "NCI at s = %.2f", isovalue ?? 0.5) }
        let iso = isovalue ?? (kind == "spin" ? 0.004 : kind == "esp" ? 0.002 : 0.02)
        return String(format: "%@ at %.4g a.u.", kind == "spin" ? "Spin density" : kind == "esp" ? "ESP-mapped electron density" : "Electron density", iso)
    }

    func showExcitedState(_ n: Int, picture: String?, isovalue: Double?) throws -> String {
        guard let picture else { densityDisplay = obj(["off": true]); return "hidden" }
        let states = doc.result?.excitedStates ?? []
        guard !states.isEmpty else { throw CommandError("no excited states in this result") }
        guard (1...states.count).contains(n) else { throw CommandError("give a state from 1 to \(states.count)") }
        switch ExcitedPictures.analysis(doc, state: n - 1) {
        case .failure(let p): throw CommandError(p.message)
        case .success(let a):
            densityDisplay = obj(["state": n - 1, "kind": picture, "isovalue": isovalue])
            let s = states[n - 1]
            let pairs = a.pairs.prefix(3).map { String(format: "%.0f%%", $0.weight * 100) }.joined(separator: ", ")
            return String(format: "S%d %.3f eV (%.1f nm, f=%.4f): %@; NTO pair weights %@", n, s.energyEV, s.wavelengthNM,
                          s.oscillatorStrength, ExcitedPictures.title(picture).lowercased(), pairs)
        }
    }
}
