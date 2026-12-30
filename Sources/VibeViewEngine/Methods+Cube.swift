import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolCommand
import MolSIMD

// Cube files of what the view shows, and sums and differences of volumes (windows/renderer/src/cubes.js, console `cube`).
//
//   cube.save {docId, path, what, quality?}       -> {path, info}
//     what: {orbital: 0-based, spin?, localized?, method?} | {density: total|spin|esp|elf} | {state: 0-based, kind, pair?} | {volume: name}
//   cube.combine {docId, a, scaleA?, b?, scaleB?} -> {name, info, summary}     a, b: {volume: name} | {path}
//
// Values are in atomic units (orbitals bohr^-3/2, densities e/bohr³, potential hartree/e), positions in bohr, at the grid quality
// asked for (default normal; the potential, which has no short cuts, on the draft grid). `cube.combine` adds
// scaleA·a + scaleB·b to the document's volumes, which the Orbitals tab draws and `cube.save` writes. Different grids are refused.

/// What to write, as the front end names it.
struct CubeSource: Sendable {
    enum What: Sendable { case orbital(Int, beta: Bool), density(String), excited(Int, String, pair: Int), volume(String) }
    var what: What
    var quality: OrbitalGridQuality

    init(_ what: What, quality: OrbitalGridQuality = .normal) { self.what = what; self.quality = quality }

    init(_ j: JSON?, quality: OrbitalGridQuality) throws {
        self.quality = quality
        if let i = j?["orbital"]?.intValue { what = .orbital(i, beta: j?["spin"]?.stringValue == "beta") }
        else if let k = j?["density"]?.stringValue { what = .density(k) }
        else if let s = j?["state"]?.intValue { what = .excited(s, j?["kind"]?.stringValue ?? "difference", pair: j?["pair"]?.intValue ?? 0) }
        else if let v = j?["volume"]?.stringValue { what = .volume(v) }
        else { throw RPCError.badRequest("what: {orbital}, {density}, {state, kind} or {volume}") }
    }

    /// The cube and a line about it. `localized`: the wavefunction of localised orbitals when the orbital is one of them.
    /// Runs on a worker thread; nil when cancelled.
    func make(_ d: EngineDocument, localized: Wavefunction? = nil, stop: @escaping @Sendable () -> Bool, progress: GridProgress? = nil) throws -> (cube: CubeFile, info: String)? {
        if case .volume(let name) = what {
            guard let v = d.volumes.first(where: { $0.name == name }) else {
                throw RPCError.notFound("no volume '\(name)' (have: \(d.volumes.map(\.name).joined(separator: ", ")))")
            }
            let orbital = name.hasPrefix("MO ") ? Int(name.dropFirst(3)).map { [$0] } ?? [] : []
            return (CubeFile(title: d.displayTitle, comment: name, molecule: d.molecule, grids: [v.grid], orbitalIndices: orbital), name)
        }
        guard let own = d.wavefunction else {
            throw RPCError.notFound("no wavefunction: " + (WavefunctionDiagnostics.noSurfacesReason(d) ?? "open a .fchk, Molden or .wfn file"))
        }
        let wf = localized ?? own
        let spec = GridSpec.adaptive(wf, quality: quality)
        let cache = DensityGridCache.shared, prefix = DensityGridCache.prefix(d.id, own) + "\(quality.rawValue)|"
        let grid: VolumeGrid?, info: String
        var number: [Int] = []
        switch what {
        case .volume: return nil
        case .orbital(let k, let beta):
            let set = beta ? (wf.beta ?? wf.alpha) : wf.alpha
            guard k >= 0, k < set.orbitalCount else { throw RPCError.badRequest("orbital \(k + 1) is not one of the \(set.orbitalCount)") }
            guard set.orbital(k).contains(where: { $0 != 0 }) else { throw RPCError.notFound("the file does not print the coefficients of orbital \(k + 1)") }
            info = (localized == nil ? "MO" : "LMO") + " \(k + 1)" + (wf.beta == nil ? "" : beta ? " beta" : " alpha")
            number = [k + 1]
            grid = OrbitalEvaluator(wavefunction: wf).evaluateOrbitalFast(Array(set.orbital(k)), on: spec, isCancelled: stop, progress: progress)
        case .density(let kind):
            let missing = DensitySurface.missingOccupiedOrbitals(wf)
            if missing > 0 { throw RPCError.notFound(DensitySurface.Failure.missingOccupied(missing).description) }
            switch kind {
            case "total", "spin":
                if kind == "spin", !WavefunctionSurfaces.hasSpin(wf) { throw RPCError.notFound("Closed shell: the spin density is zero everywhere.") }
                info = kind == "spin" ? "Spin density (alpha - beta), e/bohr^3" : "Electron density, e/bohr^3"
                grid = WavefunctionSurfaces.fileDensityGrid(wf, spin: kind == "spin", grid: spec, isCancelled: stop, progress: progress)
            case "elf":
                info = "Electron localisation function"
                grid = cache.grid(prefix + "elf") {
                    RealSpaceAnalysis.fields(wf, grid: Engine.realSpaceGrid(wf, quality), isCancelled: stop, progress: progress).map { RealSpaceAnalysis.elf($0) }
                }
            case "esp":
                info = "Electrostatic potential, hartree/e"
                grid = Self.potential(wf, on: GridSpec.adaptive(wf, quality: quality == .normal ? .draft : quality), stop: stop, progress: progress)
            case "nci": throw RPCError.badRequest("NCI is drawn from two fields; one cube can't hold it")
            default: throw RPCError.badRequest("density must be total, spin, esp or elf")
            }
        case .excited(let state, let kind, let pair):
            guard kind != "holeElectron" else { throw RPCError.badRequest("Hole and electron are two densities: show one of them, then save it") }
            let a: ExcitationAnalysis
            switch ExcitedPictures.analysis(d, state: state) {
            case .success(let x): a = x
            case .failure(let e): throw RPCError.notFound(e.message)
            }
            guard a.pairs.indices.contains(pair) else { throw RPCError.badRequest("no NTO pair \(pair + 1)") }
            info = "S\(state + 1) \(ExcitedPictures.title(kind))"
            if ExcitedPictures.isOrbital(kind) { number = [pair + 1] }
            grid = try ExcitedPictures.grid(kind, a, wf, pair: pair, on: spec, prefix: prefix + "S\(state)|", stop: stop, progress: progress)
        }
        guard let grid, !stop() else { return nil }
        let nuclei = Molecule(atoms: WavefunctionSurfaces.atomPositions(wf).enumerated().map { Atom(id: $0.offset, atomicNumber: wf.atomicNumbers[$0.offset], position: $0.element) })
        let cores = WavefunctionAnalysis.missingCores(wf, molecularCharge: d.molecule.charge)
        return (CubeFile(title: d.displayTitle, comment: info, molecule: nuclei, grids: [grid], orbitalIndices: number,
                         nuclearCharges: zip(wf.atomicNumbers, cores).map { Double($0 - $1) }), info)
    }

    /// Plane by plane, for the progress bar and Cancel.
    private static func potential(_ wf: Wavefunction, on g: GridSpec, stop: @escaping @Sendable () -> Bool, progress: GridProgress?) -> VolumeGrid? {
        let v = ElectrostaticPotential(wavefunction: wf)
        var values: [Float] = []
        values.reserveCapacity(g.pointCount)
        progress?.begin(g.counts[0])
        for i in 0..<g.counts[0] {
            var pts: [Vec3] = []
            pts.reserveCapacity(g.counts[1] * g.counts[2])
            for j in 0..<g.counts[1] { for k in 0..<g.counts[2] { pts.append(g.point(i, j, k) * PhysConst.angstromToBohr) } }
            // On a nucleus the potential is infinite.
            values += v.evaluate(atBohr: pts, isCancelled: stop).map { $0.isFinite ? Float(min($0, 1e6)) : 1e6 }
            if stop() { return nil }
            progress?.step()
        }
        return g.volumeGrid(values: values)
    }

    static func write(_ cube: CubeFile, to url: URL) throws {
        do { try cube.write().write(to: url, atomically: true, encoding: .utf8) } catch {
            throw RPCError.io("could not write \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// A volume of the document, or the one in a cube file.
    static func operand(_ d: [(name: String, grid: VolumeGrid)], volume: String?, url: URL?) throws -> (name: String, grid: VolumeGrid) {
        if let volume {
            guard let v = d.first(where: { $0.name == volume }) else { throw RPCError.notFound("no volume '\(volume)'") }
            return v
        }
        guard let url else { throw RPCError.badRequest("give a volume or a cube file") }
        let c = try CubeFile.read(url: url)
        guard c.grids.count == 1 else { throw RPCError.badRequest("\(url.lastPathComponent) holds \(c.grids.count) volumes: open it, and combine the volume by name") }
        return (url.deletingPathExtension().lastPathComponent, c.grids[0])
    }

    static func combined(_ a: (name: String, grid: VolumeGrid), _ sa: Double, _ b: (name: String, grid: VolumeGrid)?, _ sb: Double,
                         taken: [String]) throws -> (name: String, grid: VolumeGrid) {
        func term(_ s: Double, _ n: String) -> String { abs(s) == 1 ? n : String(format: "%g × ", abs(s)) + n }
        var name = (sa < 0 ? "−" : "") + term(sa, a.name)
        let grid: VolumeGrid
        if let b {
            name += (sb < 0 ? " − " : " + ") + term(sb, b.name)
            do { grid = try CubeArithmetic.combine(a.grid, sa, b.grid, sb) } catch let e as CubeArithmetic.Mismatch { throw RPCError.badRequest(e.description) }
        } else { grid = CubeArithmetic.scale(a.grid, sa) }
        var free = name, k = 2
        while taken.contains(free) { free = "\(name) (\(k))"; k += 1 }
        return (free, grid)
    }

    static func describe(_ g: VolumeGrid) -> String {
        let lo = g.values.min() ?? 0, hi = g.values.max() ?? 0, sum = g.integral() * pow(PhysConst.angstromToBohr, 3)
        return String(format: "%.4g to %.4g, integral %.4f", lo, hi, sum)
    }
}

extension Engine {
    func cubeSave(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let path = try p.string("path")
        let source = try CubeSource(p["what"], quality: try Engine.quality(p.optString("quality")))
        var localized: Wavefunction? = nil
        if case .orbital(let k, let beta) = source.what, p["what"]?["localized"]?.boolValue == true {
            let e = try await localizedOrbitals(docId: d.id, beta: beta, method: try LocalizationMethod.parse(p["what"]?["method"]?.stringValue))
            if k < e.result.orbitals.count { localized = e.result.wavefunction }
        }
        let r = try await withProgress { prog in
            try await Offload.run(AsyncCapture((d, source, localized, path, prog))) { input, cancelled -> Result<String, RPCError>? in
                let (d, source, localized, path, prog) = input.value
                let stop: @Sendable () -> Bool = { cancelled() || prog.isCancelled }
                do {
                    guard let (cube, info) = try source.make(d, localized: localized, stop: stop, progress: prog), !stop() else { return nil }
                    try CubeSource.write(cube, to: URL(fileURLWithPath: path))
                    return .success(info)
                } catch { return .failure(RPCError.from(error)) }
            }
        }
        return obj(["path": path, "info": try r.get()])
    }

    func cubeCombine(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let d = try await store.get(id)
        guard let a = p.optObject("a") else { throw RPCError.badRequest("a: {volume} or {path}") }
        let b = p.optObject("b")
        let sa = p.optDouble("scaleA") ?? 1, sb = p.optDouble("scaleB") ?? 1
        guard sa.isFinite, sb.isFinite, sa != 0, b == nil || sb != 0 else { throw RPCError.badRequest("scale factors must not be zero") }
        try a.checkPaths(); try b?.checkPaths()
        let paths = [a.optString("path"), b?.optString("path")], names = [a.optString("volume"), b?.optString("volume")]
        // The grids stay inside boxes: VolumeGrid holds SIMD values (Offload.swift).
        let made = try await Offload.run(AsyncCapture((d, paths, names, sa, sb, b != nil))) { input, _ -> Result<AsyncCapture<(name: String, grid: VolumeGrid)>, RPCError>? in
            let (d, paths, names, sa, sb, two) = input.value
            do {
                let x = try CubeSource.operand(d.volumes, volume: names[0], url: paths[0].map { URL(fileURLWithPath: $0) })
                let y = two ? try CubeSource.operand(d.volumes, volume: names[1], url: paths[1].map { URL(fileURLWithPath: $0) }) : nil
                return .success(AsyncCapture(try CubeSource.combined(x, sa, y, sb, taken: d.volumes.map(\.name))))
            } catch { return .failure(RPCError.from(error)) }
        }
        let box = try made.get()
        let info = CubeSource.describe(box.value.grid), name = box.value.name
        let summary = try await store.mutate(id) { doc -> JSON in
            doc.volumes.append(box.value)
            return doc.summary()
        }
        return obj(["name": name, "info": info, "summary": summary])
    }
}

// MARK: - console `dipole`, `esp`, `cube`, `clip`

extension EngineCommandContext: AnalysisCommandHost {
    func showDipole(_ show: Bool?) throws -> [String] {
        if show == false { dipoleDisplay = obj(["show": false]); return ["dipole arrow hidden"] }
        let r: DipoleReport
        do { r = try DipoleReport.make(doc, shown: molecule) } catch let e as DipoleReport.Problem { throw CommandError(e.message) }
        if show == true {
            guard r.magnitude >= DipoleReport.smallest else { throw CommandError("the dipole moment is zero: there is no arrow to draw") }
            dipoleDisplay = obj(["show": true])
        }
        return r.lines
    }

    func showESPExtrema(_ show: Bool, isovalue: Double?) throws -> [String] {
        guard show else { espExtremaDisplay = obj(["show": false]); return ["ESP extrema hidden"] }
        let iso = isovalue ?? 0.002
        do {
            let wf = try ESPExtremaCache.wavefunction(doc)
            let points = ESPExtremaCache.shared.points(doc, wf, isovalue: iso, isCancelled: { false }) ?? []
            espExtremaDisplay = obj(["show": true, "isovalue": iso])
            return ESPExtremaCache.lines(points, isovalue: iso, molecule: molecule)
        } catch let e as RPCError { throw CommandError(e.message) }
    }

    var volumeNames: [String] { (doc.volumes + volumesAdded).map(\.name) }

    func saveCube(to url: URL, what: [String]) throws -> String {
        try checkWrite(url)
        var d = doc
        d.volumes += volumesAdded
        do {
            let source: CubeSource
            switch what.first?.lowercased() {
            case nil:
                if let v = volumesAdded.last { source = CubeSource(.volume(v.name)) }
                else if let s = shownField, !s.isNull { source = try CubeSource(s, quality: .normal) }
                else if let o = shownOrbital { source = CubeSource(.orbital(o.index, beta: o.beta)) }
                else if d.volumes.count == 1 { source = CubeSource(.volume(d.volumes[0].name)) }
                else { throw CommandError("nothing is shown: say what to save, e.g. cube save \(url.lastPathComponent) homo") }
            case "volume": source = CubeSource(.volume(what.dropFirst().joined(separator: " ")))
            case let w? where ["total", "density", "spin", "esp", "elf"].contains(w): source = CubeSource(.density(w == "density" ? "total" : w))
            case let w?:
                guard let which = OrbitalSelector.parse(w), which != .off else { throw CommandError("cube save: homo, lumo, <n>, total, spin, esp, elf or volume <name>") }
                source = CubeSource(.orbital(try resolveOrbital(which).index, beta: false))
            }
            // Localised orbitals need the Orbitals tab: their set is made by another request.
            if shownField?["localized"]?.boolValue == true, what.isEmpty { throw CommandError("save a localised orbital with Save cube in the Orbitals tab") }
            guard let (cube, info) = try source.make(d, stop: { false }) else { throw CommandError("nothing to write") }
            try CubeSource.write(cube, to: url)
            return "\(url.path): \(info)"
        } catch let e as RPCError { throw CommandError(e.message) }
    }

    func combineCubes(_ a: String, _ scaleA: Double, _ b: String?, _ scaleB: Double) throws -> String {
        let have = doc.volumes + volumesAdded
        func operand(_ s: String) throws -> (name: String, grid: VolumeGrid) {
            if have.contains(where: { $0.name == s }) { return try CubeSource.operand(have, volume: s, url: nil) }
            let url = CommandPaths.resolve(s, cwd: currentDirectory)
            guard FileManager.default.fileExists(atPath: url.path) else { throw CommandError("no volume and no file named '\(s)'") }
            return try CubeSource.operand(have, volume: nil, url: url)
        }
        do {
            let r = try CubeSource.combined(try operand(a), scaleA, try b.map(operand), scaleB, taken: have.map(\.name))
            volumesAdded.append(r)
            volumeDisplay = obj(["show": r.name])
            return "volume '\(r.name)': \(CubeSource.describe(r.grid))"
        } catch let e as RPCError { throw CommandError(e.message) } catch let e as MolIOError { throw CommandError(e.description) }
    }

    func clip(_ r: ClipRequest) throws -> String {
        clipDisplay = obj(["on": r.on, "axis": r.axis, "position": r.position, "flip": r.flip])
        guard r.on != false else { return "clipping off" }
        return "clipping" + (r.axis.map { $0 == "view" ? " facing the viewer" : " across \($0.uppercased())" } ?? "")
            + (r.position.map { String(format: " at %g Å from the middle", $0) } ?? "") + (r.flip ? ", other half" : "")
    }
}
