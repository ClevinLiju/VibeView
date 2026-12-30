import Foundation
import MolCore
import MolIO
import MolSIMD

// MD trajectories (macOS 7638c55 MDActions / MDView): XTC, TRR, DCD, AMBER mdcrd and multi-frame GRO played over a
// document's structure (same atoms). The engine keeps the coordinates (MolCore MDTrajectory, Float, frame-major) and
// serves frames in batches, with molecules made whole across the periodic box and drift removed when asked; the
// renderer (windows/renderer/src/md.js) caches the batches and plays them in the 3D view.
//
//   md.probe  {path}                                   → {format, title, atomCount|null, topology|null, topologyAtoms|null}
//       What a trajectory file is and the structure that goes with it (MDTrajectoryLoader.findTopology).
//   md.load   {docId, path, budgetMB?=1024, every?}    → info   (budgetMB 0: keep every frame)
//       Reads the trajectory onto the document; above the memory budget every n-th frame is kept. A GRO file with a
//       single frame gives {loaded: false}.
//   md.info   {docId}                                  → info | {loaded: false}
//   md.frames {docId, start, count, whole?=true, align?=false} → {start, count, atomCount, positionsB64}
//       Float32 xyz (Å), frame after frame. At most ~6 M numbers per call.
//   md.series {docId, measure: rmsd|rg, whole?=true}   → {measure, frames, x, y, xLabel, yLabel, atoms}
//       RMSD to frame 1 after superposition, or the radius of gyration, over the fit atoms; ≤ ~1500 points.
//   md.frameMolecule {docId, frame, whole?, align?}    → molecule   (Use This Frame: the renderer applies it as an edit)
//   md.close  {docId}                                  → {}
//
// info: {loaded, path, fileName, format, frames, atoms, stride, cut (the file stops inside a frame), hasTime, times (ps, per frame) | null, hasBox,
//        fitAtoms, fitKind: ca|heavy, droppedBonds: [[a, b]] (0-based bonds that come apart during the run),
//        addedBonds: [[a, b]] (bonds across the periodic box, macOS a2142de: drawn while molecules are kept whole), bytes}

/// One document's trajectory.
struct EngineMD: Sendable {
    var trajectory: MDTrajectory
    var format: String
    /// Bonds drawn while playing (the structure's plus those across the box, minus those that come apart).
    var bonds: [Bond]
    var dropped: [Bond]
    /// Bonds across the periodic box in frame 1 that hold for the run (in `bonds`, not in the structure).
    var added: [Bond] = []
    /// Bonds that keep molecules whole: the structure's plus those crossing the periodic box (macOS mdWholeBonds).
    var wholeBonds: [Bond] = []
    var fit: [Int]
    var fitKind: String
    var molecule: Molecule

    var info: JSON {
        let t = trajectory
        let hasTime = t.times.count == t.frameCount && t.frameCount > 0
        return obj([
            "loaded": true, "path": t.sourcePath, "fileName": t.sourcePath.map { ($0 as NSString).lastPathComponent },
            "format": format, "frames": t.frameCount, "atoms": t.atomCount, "stride": t.stride, "cut": t.cut,
            "hasTime": hasTime, "times": hasTime ? JSON.array(t.times.map { .number($0) }) : JSON.null,
            "hasBox": t.boxes.contains { $0 != nil }, "fitAtoms": fit.count, "fitKind": fitKind,
            "droppedBonds": JSON.array(dropped.map { .array([.number(Double($0.a)), .number(Double($0.b))]) }),
            "addedBonds": JSON.array(added.map { .array([.number(Double($0.a)), .number(Double($0.b))]) }),
            "bytes": t.byteCount,
        ])
    }

    /// Frame `f` as shown: molecules whole (needs a box), superposed on frame 1 over the fit atoms.
    func positions(_ f: Int, whole: Bool, align: Bool, reference: [Vec3]?) -> [Vec3] {
        var p = trajectory.positions(f)
        if whole, let b = trajectory.box(f) { MDFrames.makeWhole(&p, bonds: wholeBonds, box: b) }
        if align, f > 0, let reference { p = MDFrames.aligned(p, onto: reference, atoms: fit) }
        return p
    }

    func reference(whole: Bool) -> [Vec3] {
        var r = trajectory.positions(0)
        if whole, let b = trajectory.box(0) { MDFrames.makeWhole(&r, bonds: wholeBonds, box: b) }
        return r
    }
}

/// Trajectories of every document (keyed by document id).
final class MDStore: @unchecked Sendable {
    static let shared = MDStore()
    private let lock = NSLock()
    private var byDoc: [String: EngineMD] = [:]
    func get(_ doc: String) -> EngineMD? { lock.lock(); defer { lock.unlock() }; return byDoc[doc] }
    func set(_ doc: String, _ md: EngineMD?) { lock.lock(); byDoc[doc] = md; lock.unlock() }
    /// Forget trajectories of documents that are gone.
    func prune(keeping ids: Set<String>) { lock.lock(); byDoc = byDoc.filter { ids.contains($0.key) }; lock.unlock() }
}

enum MDOps {
    static func format(of url: URL) -> String? {
        if url.pathExtension.lowercased() == "gro" { return "gro" }
        return MDTrajectoryFormat.forExtension(url.pathExtension)?.rawValue
    }

    /// Reads `url` for a structure of `atoms` atoms; GRO files bring their own frames (nil when there is only one).
    static func read(_ url: URL, atoms: Int, budgetMB: Int, every: Int?) throws -> (MDTrajectory, String)? {
        if url.pathExtension.lowercased() == "gro" {
            let text = try readText(url)
            guard var t = try GROFormat.parse(text).trajectory else { return nil }
            guard t.atomCount == atoms else { throw MDFormatError.atomCount(file: t.atomCount, topology: atoms) }
            t.sourcePath = url.path
            return (t, "gro")
        }
        guard let f = MDTrajectoryFormat.forExtension(url.pathExtension) else {
            throw RPCError.badRequest("\(url.lastPathComponent) is not a trajectory (xtc, trr, dcd, mdcrd, gro)")
        }
        let stride = every ?? (budgetMB > 0 ? MDTrajectoryLoader.suggestedStride(url: url, atoms: atoms, budget: min(budgetMB, 1 << 20) << 20) : 1)
        let t = try MDTrajectoryLoader.read(url: url, atoms: atoms, every: max(1, stride))
        return (t, f.rawValue)
    }

    static func make(_ t: MDTrajectory, format: String, molecule m: Molecule) -> EngineMD {
        // Bonds across the periodic box (molecules the file itself splits, rectangular or triclinic) join the
        // structure's for making molecules whole; those that hold for the run are drawn too (macOS a2142de).
        var withPBC = m
        if let b0 = t.box(0), t.frameCount > 0, t.atomCount == m.atoms.count {
            withPBC.bonds = MDFrames.periodicBonds(m, positions: t.positions(0), box: b0)
        }
        let keep = MDFrames.persistentBonds(withPBC, t)
        let kept = Set(keep.map { Preparation.pairKey($0) })
        let own = Set(m.bonds.map { Preparation.pairKey($0) })
        let dropped = m.bonds.filter { !kept.contains(Preparation.pairKey($0)) }
        let added = keep.filter { !own.contains(Preparation.pairKey($0)) }
        let fit = MDFrames.fitAtoms(m)
        let ca = fit.count >= 3 && fit.allSatisfy { m.atoms[$0].label?.trimmingCharacters(in: .whitespaces) == "CA" }
        return EngineMD(trajectory: t, format: format, bonds: keep, dropped: dropped, added: added, wholeBonds: withPBC.bonds, fit: fit,
                        fitKind: ca ? "ca" : "heavy", molecule: m)
    }
}

extension Engine {
    func md(_ p: Params) throws -> EngineMD {
        let id = try p.docId()
        guard let s = MDStore.shared.get(id) else { throw RPCError.notFound("no trajectory on this document (md.load first)") }
        return s
    }

    func mdProbe(_ p: Params) async throws -> JSON {
        let url = URL(fileURLWithPath: try p.string("path"))
        guard FileManager.default.fileExists(atPath: url.path) else { throw RPCError.notFound("no such file: \(url.lastPathComponent)") }
        guard let format = MDOps.format(of: url) else { throw RPCError.badRequest("\(url.lastPathComponent) is not a trajectory (xtc, trr, dcd, mdcrd, gro)") }
        if format == "gro" {
            return obj(["format": format, "title": "GROMACS GRO", "atomCount": MDTrajectoryLoader.structureAtomCount(url), "topology": url.path,
                        "topologyAtoms": MDTrajectoryLoader.structureAtomCount(url)])
        }
        let topo = MDTrajectoryLoader.findTopology(for: url)
        return obj(["format": format, "title": MDTrajectoryFormat(rawValue: format)?.title, "atomCount": MDTrajectoryLoader.atomCount(url: url),
                    "topology": topo?.path, "topologyAtoms": topo.flatMap { MDTrajectoryLoader.structureAtomCount($0) }])
    }

    func mdLoad(_ p: Params) async throws -> JSON {
        let id = try p.docId()
        let d = try await store.get(id)
        MDStore.shared.prune(keeping: Set(await store.all().map(\.id)))
        let m = d.molecule
        guard !m.atoms.isEmpty else { throw RPCError.badRequest("Open the structure (PDB, GRO…) first, then add its trajectory.") }
        let url = URL(fileURLWithPath: try p.string("path"))
        guard FileManager.default.fileExists(atPath: url.path) else { throw RPCError.notFound("no such file: \(url.lastPathComponent)") }
        let budget = max(0, p.optInt("budgetMB") ?? 1024), every = p.optInt("every")
        let input = AsyncCapture((url, m, budget, every))
        let r: Result<EngineMD?, Error> = try await Offload.run(input) { box, _ in
            let (url, m, budget, every) = box.value
            do {
                guard let r = try MDOps.read(url, atoms: m.atoms.count, budgetMB: budget, every: every) else { return .success(nil) }
                return .success(MDOps.make(r.0, format: r.1, molecule: m))
            } catch { return .failure(error) }
        }
        let loaded: EngineMD?
        switch r {
        case .success(let s): loaded = s
        case .failure(let e as MDFormatError): throw RPCError.badRequest("\(url.lastPathComponent): \(e.localizedDescription)")
        case .failure(let e): throw e
        }
        guard let s = loaded else { return ["loaded": false, "frames": 1] }
        MDStore.shared.set(id, s)
        do { _ = try await store.get(id) } catch { MDStore.shared.set(id, nil); throw error }   // closed meanwhile
        return s.info
    }

    func mdInfo(_ p: Params) async throws -> JSON {
        guard let s = MDStore.shared.get(try p.docId()) else { return ["loaded": false] }
        return s.info
    }

    func mdClose(_ p: Params) async throws -> JSON {
        MDStore.shared.set(try p.docId(), nil)
        return [:]
    }

    func mdFrames(_ p: Params) async throws -> JSON {
        let s = try md(p)
        let n = s.trajectory.frameCount, atoms = s.trajectory.atomCount
        guard n > 0 else { throw RPCError.notFound("the trajectory has no frames") }
        let start = max(0, min(n - 1, p.optInt("start") ?? 0))
        let cap = max(1, 6_000_000 / max(1, 3 * atoms))
        let count = max(1, min(n - start, min(cap, p.optInt("count") ?? 1)))
        let whole = p.bool("whole", default: true), align = p.bool("align", default: false)
        let b64: String = try await Offload.run(AsyncCapture(s)) { box, cancelled in
            let s = box.value
            let ref = align ? s.reference(whole: whole) : nil
            var xyz = [Float]()
            xyz.reserveCapacity(count * atoms * 3)
            for f in start..<(start + count) {
                if cancelled() { return nil }
                if !whole && !align {
                    let base = 3 * atoms * f
                    xyz.append(contentsOf: s.trajectory.coordinates[base..<(base + 3 * atoms)])
                    continue
                }
                for q in s.positions(f, whole: whole, align: align, reference: ref) { xyz.append(Float(q.x)); xyz.append(Float(q.y)); xyz.append(Float(q.z)) }
            }
            return Binary.float32(xyz)
        }
        return obj(["start": start, "count": count, "atomCount": atoms, "positionsB64": b64])
    }

    func mdSeries(_ p: Params) async throws -> JSON {
        let s = try md(p)
        let measure = (p.optString("measure") ?? "rmsd").lowercased()
        guard measure == "rmsd" || measure == "rg" else { throw RPCError.badRequest("measure: rmsd or rg") }
        let whole = p.bool("whole", default: true)
        let t = s.trajectory
        guard t.frameCount > 1 else { return obj(["measure": measure, "frames": [Int](), "x": [Double](), "y": [Double]()]) }
        let hasTime = t.times.count == t.frameCount
        let pts: ([Int], [Double], [Double]) = try await Offload.run(AsyncCapture(s)) { box, cancelled in
            let s = box.value, t = s.trajectory
            let atoms = s.fit.isEmpty ? Array(0..<t.atomCount) : s.fit
            let every = max(1, t.frameCount / 1500)
            var fr: [Int] = [], xs: [Double] = [], ys: [Double] = []
            var ref: [Vec3] = []
            var f = 0
            while f < t.frameCount {
                if cancelled() { return nil }
                let q = s.positions(f, whole: whole, align: false, reference: nil)
                let sel = atoms.map { q[$0] }
                let y: Double
                if measure == "rmsd" {
                    if ref.isEmpty { ref = sel }
                    y = Geometry.kabsch(moving: sel, target: ref).rmsd
                } else {
                    y = MDFrames.radiusOfGyration(sel, atoms: [])
                }
                fr.append(f); xs.append(t.time(f) ?? Double(f + 1)); ys.append(y)
                f += every
            }
            return (fr, xs, ys)
        }
        return obj(["measure": measure, "frames": pts.0, "x": pts.1, "y": pts.2, "atoms": s.fit.count, "fitKind": s.fitKind,
                    "xLabel": hasTime ? "Time (ps)" : "Frame", "yLabel": measure == "rmsd" ? "RMSD (Å)" : "Rg (Å)"])
    }

    func mdFrameMolecule(_ p: Params) async throws -> JSON {
        let s = try md(p)
        let f = try p.int("frame")
        guard f >= 0, f < s.trajectory.frameCount else { throw RPCError.badRequest("frame from 1 to \(s.trajectory.frameCount)") }
        let whole = p.bool("whole", default: true), align = p.bool("align", default: false)
        let d = try await store.get(try p.docId())
        guard d.molecule.atoms.count == s.trajectory.atomCount else { throw RPCError.badRequest("the structure no longer has the trajectory's atoms") }
        var m = d.molecule
        let ref = align ? s.reference(whole: whole) : nil
        m.positions = s.positions(f, whole: whole, align: align, reference: ref)
        let dropped = Set(s.dropped.map { Preparation.pairKey($0) })
        m.bonds = m.bonds.filter { !dropped.contains(Preparation.pairKey($0)) }
        // Bonds across the box only make sense once molecules are whole.
        if whole { m.bonds += s.added }
        if let box = s.trajectory.box(f), !align { m.cell = box }
        return JSONShapes.molecule(m)
    }
}
