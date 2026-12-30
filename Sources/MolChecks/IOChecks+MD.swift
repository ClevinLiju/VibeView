import Foundation
import MolSIMD
import MolCore
@testable import MolIO

// MD trajectories: XTC, TRR, DCD, AMBER mdcrd, GRO; topology lookup; whole molecules, alignment, RMSD.

/// A small "water box" trajectory: n waters drifting and rotating over `frames` frames, with a box.
private func waterTrajectory(waters: Int, frames: Int) -> (Molecule, MDTrajectory) {
    var m = Molecule()
    var t = MDTrajectory(atomCount: 3 * waters)
    let box = UnitCell(a: 20, b: 22, c: 24, alpha: 90, beta: 90, gamma: 90)
    for f in 0..<frames {
        var xyz: [Float] = []
        for w in 0..<waters {
            let o = Vec3(Double(w % 5) * 3.1 + 1, Double((w / 5) % 5) * 3.1 + 1, Double(w / 25) * 3.1 + 1) + Vec3(0.13, -0.07, 0.05) * Double(f)
            let ang = 0.2 * Double(f + w)
            let h1 = o + Vec3(0.96 * cos(ang), 0.96 * sin(ang), 0), h2 = o + Vec3(-0.24 * cos(ang), 0.24 * sin(ang), 0.93)
            for p in [o, h1, h2] { xyz += [Float(p.x), Float(p.y), Float(p.z)] }
            if f == 0 {
                let base = m.atoms.count
                for (k, p) in [o, h1, h2].enumerated() { m.atoms.append(Atom(id: base + k, atomicNumber: k == 0 ? 8 : 1, position: p)) }
                m.bonds += [Bond(base, base + 1), Bond(base, base + 2)]
            }
        }
        t.append(xyz, time: Double(f) * 2, box: box)
    }
    m.cell = box
    return (m, t)
}

private func maxDiff(_ a: MDTrajectory, _ b: MDTrajectory) -> Float {
    zip(a.coordinates, b.coordinates).map { abs($0 - $1) }.max() ?? .infinity
}

extension Checks {
    static let ioMD: [Check] = [
        Check("io.md.xtcRoundTrip") {
            let (_, t) = waterTrajectory(waters: 60, frames: 5)
            let data = XTCFormat.write(t)
            let back = try XTCFormat.read(data)
            try expect(back.atomCount == 180 && back.frameCount == 5, "\(back.atomCount) atoms, \(back.frameCount) frames")
            // Precision 1000/nm = 0.01 Å.
            let d = maxDiff(t, back)
            print(String(format: "    XTC: %d bytes for %d frames (%.1f bytes/atom), max error %.4f Å", data.count, 5, Double(data.count) / 900, d))
            try expect(d <= 0.0051, "max error \(d)")
            try expect(Double(data.count) < 0.6 * Double(5 * 180 * 12), "compressed (runs used)")
            try expect(back.times == [0, 2, 4, 6, 8] && abs((back.box(0)?.lengths.y ?? 0) - 22) < 1e-4, "time and box")
            // Every other frame; tiny systems (≤ 9 atoms) are stored uncompressed.
            try expect(try XTCFormat.read(data, every: 2).frameCount == 3, "stride")
            let (_, small) = waterTrajectory(waters: 3, frames: 2)
            let sb = try XTCFormat.read(XTCFormat.write(small))
            try expect(sb.atomCount == 9 && maxDiff(small, sb) < 1e-4, "uncompressed small frames")
            try expect(XTCFormat.atomCount(data) == 180, "atom count from the header")
            // Atoms spread far apart (no runs) and big coordinates.
            var far = MDTrajectory(atomCount: 40)
            far.append((0..<120).map { Float(($0 * 7919) % 997) * 0.37 - 150 }, time: 0)
            let fb = try XTCFormat.read(XTCFormat.write(far))
            try expect(maxDiff(far, fb) <= 0.0051, "spread-out atoms")
            try expect((try? XTCFormat.read(data.prefix(100))) == nil, "truncated file is an error")
        },
        Check("io.md.bitPacking") {
            // sizeofints / receiveints against a hand count: sizes 3×(1001) need ceil(log2(1001³)) = 30 bits.
            try expect(XTCFormat.sizeOfInts([1001, 1001, 1001]) == 30, "\(XTCFormat.sizeOfInts([1001, 1001, 1001]))")
            try expect(XTCFormat.sizeOfInt(255) == 8 && XTCFormat.sizeOfInt(256) == 9)
            var w = XTCFormat.BitWriter()
            let cases: [[Int]] = [[0, 0, 0], [1000, 1000, 1000], [17, 999, 3], [512, 0, 731]]
            for c in cases { w.sendInts(30, [1001, 1001, 1001], c) }
            w.send(5, 19); w.send(1, 1); w.send(13, 4097)
            w.flush()
            var r = XTCFormat.Bits(bytes: w.bytes)
            var out = [0, 0, 0]
            for c in cases { try r.receiveInts(30, [1001, 1001, 1001], into: &out); try expect(out == c, "\(out) vs \(c)") }
            try expect(try r.receive(5) == 19 && r.receive(1) == 1 && r.receive(13) == 4097, "plain bits")
        },
        Check("io.md.trrAndDcd") {
            let (_, t) = waterTrajectory(waters: 20, frames: 4)
            let trr = try TRRFormat.read(TRRFormat.write(t))
            try expect(trr.frameCount == 4 && maxDiff(t, trr) < 1e-4 && trr.times == t.times, "TRR")
            try expect(abs((trr.box(3)?.lengths.z ?? 0) - 24) < 1e-4 && TRRFormat.atomCount(TRRFormat.write(t)) == 60, "TRR box / count")
            let dcdData = DCDFormat.write(t)
            let dcd = try DCDFormat.read(dcdData)
            try expect(dcd.frameCount == 4 && maxDiff(t, dcd) < 1e-4, "DCD")
            let l = dcd.box(2)?.lengths ?? .zero, g = dcd.box(2)?.angles ?? .zero
            try expect(abs(l.x - 20) < 1e-6 && abs(l.y - 22) < 1e-6 && abs(g.x - 90) < 1e-6, "DCD cell \(l) \(g)")
            try expect(abs((dcd.time(1) ?? 0) - 1) < 1e-3, "DCD time \(String(describing: dcd.time(1)))")
            try expect(DCDFormat.atomCount(dcdData) == 60 && (try DCDFormat.read(dcdData, every: 3)).frameCount == 2, "count / stride")
            // Big-endian DCD (old SGI / some converters).
            try expect((try? DCDFormat.read(Data("not a dcd at all, really".utf8))) == nil, "rejects other files")
        },
        Check("io.md.atomCountOfLargeFiles") {
            // Only the first 4 KB are read for the count: a DCD of more than 341 atoms was taken for a damaged one.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-md-count-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let (m, t) = waterTrajectory(waters: 400, frames: 2)
            for (ext, data) in [("xtc", XTCFormat.write(t)), ("trr", TRRFormat.write(t)), ("dcd", DCDFormat.write(t))] {
                let url = dir.appendingPathComponent("prod." + ext)
                try data.write(to: url)
                try expect(MDTrajectoryLoader.atomCount(url: url) == 1200, "\(ext): \(String(describing: MDTrajectoryLoader.atomCount(url: url)))")
            }
            // Two structures in the folder: the one with the trajectory's atoms.
            var other = m; other.atoms.removeLast(3); other.bonds = []
            try GROFormat.write(other).write(to: dir.appendingPathComponent("aaa.gro"), atomically: true, encoding: .utf8)
            try GROFormat.write(m).write(to: dir.appendingPathComponent("system.gro"), atomically: true, encoding: .utf8)
            try expect(MDTrajectoryLoader.findTopology(for: dir.appendingPathComponent("prod.dcd"))?.lastPathComponent == "system.gro", "DCD topology")
            try expect(DCDFormat.atomCount(DCDFormat.write(t).prefix(4096), fileSize: 5000) == nil, "a count that can't fit the file")
        },
        Check("io.md.cutFiles") {
            // A run that is still going, or was killed, ends in the middle of a frame: the complete frames are read.
            let (m, t) = waterTrajectory(waters: 20, frames: 4)
            for (name, data, read) in [("XTC", XTCFormat.write(t), { try XTCFormat.read($0) }), ("TRR", TRRFormat.write(t), { try TRRFormat.read($0) }),
                                       ("DCD", DCDFormat.write(t), { try DCDFormat.read($0) })] as [(String, Data, (Data) throws -> MDTrajectory)] {
                let whole = try read(data)
                try expect(whole.frameCount == 4 && !whole.cut, "\(name): whole file")
                for missing in [1, 5, 100, 200] {
                    let r = try read(data.dropLast(missing))
                    try expect(r.frameCount == 3 && r.cut && r.coordinates == Array(whole.coordinates.prefix(3 * 180)) && r.boxes.count == 3,
                               "\(name) without its last \(missing) bytes: \(r.frameCount) frames, cut \(r.cut)")
                }
                try expect((try? read(data.prefix(200))) == nil, "\(name): no complete frame is an error")
            }
            var gro = "", crd = "title\n"
            for f in 0..<3 {
                var mf = m; mf.positions = t.positions(f); gro += GROFormat.write(mf)
                for (k, x) in t.coordinates[(f * 180)..<((f + 1) * 180)].enumerated() { crd += String(format: "%8.3f", x) + (k % 10 == 9 ? "\n" : "") }
            }
            try expect(try GROFormat.parse(gro).trajectory?.cut == false && AmberMdcrdFormat.read(crd, atomCount: 60).cut == false, "whole text files")
            let g = try GROFormat.parse(String(gro.dropLast(300))).trajectory
            try expect(g?.frameCount == 2 && g?.cut == true, "GRO: \(g?.frameCount ?? 0) frames")
            for missing in [4, 13, 300] {
                let c = try AmberMdcrdFormat.read(String(crd.dropLast(missing)), atomCount: 60)
                try expect(c.frameCount == 2 && c.cut, "mdcrd without its last \(missing) characters: \(c.frameCount) frames, cut \(c.cut)")
            }
        },
        Check("io.md.mdcrdAndGro") {
            let (m, t) = waterTrajectory(waters: 7, frames: 3)   // 21 atoms: 63 values, 7 lines per frame
            var text = "title\n"
            for f in 0..<3 {
                let v = t.coordinates[(f * 63)..<((f + 1) * 63)]
                for (k, x) in v.enumerated() { text += String(format: "%8.3f", x); if k % 10 == 9 || k == 62 { text += "\n" } }
                text += String(format: "%8.3f%8.3f%8.3f\n", 20.0, 22.0, 24.0)
            }
            let a = try AmberMdcrdFormat.read(text, atomCount: 21)
            try expect(a.frameCount == 3 && maxDiff(t, a) < 0.001, "mdcrd \(a.frameCount)")
            try expect(abs((a.box(1)?.lengths.y ?? 0) - 22) < 1e-4, "mdcrd box")
            try expect((try? AmberMdcrdFormat.read(text, atomCount: 30)) == nil, "wrong topology is reported")
            // GRO: two frames → molecule + trajectory; names give elements.
            var gro = ""
            for f in 0..<2 {
                var mf = m; mf.title = "water t= \(Double(f) * 5)"
                mf.positions = t.positions(f)
                for i in mf.atoms.indices { mf.atoms[i].label = i % 3 == 0 ? "OW" : "HW\(i % 3)" }
                gro += GROFormat.write(mf, residues: mf.atoms.indices.map { ("SOL", $0 / 3 + 1) })
            }
            try expect(GROFormat.looksLikeGRO(gro) && MoleculeFileFormat.detect(contents: gro) == .gro, "sniffed")
            try expect(MoleculeFileFormat.format(forExtension: "GRO") == .gro, "extension")
            let viaLoader = try MolecularFileLoader.load(text: gro)
            try expect(viaLoader.molecules.first?.atoms.count == 21, "loads as a structure")
            try expect(try MolecularFileLoader.write(m, format: .gro).contains("   21\n"), "writes GRO")
            // Other text formats aren't mistaken for GRO.
            try expect(!GROFormat.looksLikeGRO("3\nwater\nO 0.0 0.0 0.0\nH 0.96 0 0\nH -0.24 0.93 0\n"), "XYZ is not GRO")
            let g = try GROFormat.parse(gro)
            try expect(g.molecule.atoms.count == 21 && g.molecule.atoms[0].atomicNumber == 8 && g.molecule.atoms[1].atomicNumber == 1, "elements")
            try expect(g.molecule.title == "water" && g.residues[4].name == "SOL" && g.residues[4].number == 2, "title / residues")
            let gt = try g.trajectory.orThrowMD("trajectory")
            try expect(gt.frameCount == 2 && gt.times == [0, 5] && maxDiff(MDTrajectory(atomCount: 21, coordinates: Array(t.coordinates.prefix(126))), gt) < 0.006, "GRO frames")
            try expect(abs((g.molecule.cell?.lengths.x ?? 0) - 20) < 1e-3, "GRO box")
            // Element guesses.
            for (atom, res, z) in [("CA", "ALA", 6), ("CA", "CA", 20), ("NA", "NA", 11), ("NZ", "LYS", 7), ("CLA", "CLA", 17), ("CL1", "LIG", 17), ("OW", "SOL", 8), ("1HB", "ALA", 1), ("SOD", "SOD", 11)] {
                try expect(GROFormat.element(atom: atom, residue: res) == z, "\(atom)/\(res) → \(GROFormat.element(atom: atom, residue: res))")
            }
        },
        Check("io.md.topologyLookup") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-md-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let (m, t) = waterTrajectory(waters: 10, frames: 2)
            try XTCFormat.write(t).write(to: dir.appendingPathComponent("prod.xtc"))
            // A structure with a different atom count is ignored; one with the right count is found.
            var other = m; other.atoms.removeLast(3); other.bonds = []
            try GROFormat.write(other).write(to: dir.appendingPathComponent("aaa.gro"), atomically: true, encoding: .utf8)
            try expect(MDTrajectoryLoader.findTopology(for: dir.appendingPathComponent("prod.xtc")) == nil, "no match")
            try GROFormat.write(m).write(to: dir.appendingPathComponent("system.gro"), atomically: true, encoding: .utf8)
            try expect(MDTrajectoryLoader.findTopology(for: dir.appendingPathComponent("prod.xtc"))?.lastPathComponent == "system.gro", "by atom count")
            try GROFormat.write(other).write(to: dir.appendingPathComponent("prod.pdb"), atomically: true, encoding: .utf8)
            try expect(MDTrajectoryLoader.findTopology(for: dir.appendingPathComponent("prod.xtc"))?.lastPathComponent == "prod.pdb", "same name first")
            try expect(MDTrajectoryLoader.atomCount(url: dir.appendingPathComponent("prod.xtc")) == 30)
            let loaded = try MDTrajectoryLoader.read(url: dir.appendingPathComponent("prod.xtc"), atoms: 30)
            try expect(loaded.frameCount == 2 && loaded.sourcePath?.hasSuffix("prod.xtc") == true)
            do { _ = try MDTrajectoryLoader.read(url: dir.appendingPathComponent("prod.xtc"), atoms: 27); throw CheckFailure(description: "accepted wrong atom count") }
            catch let e as MDFormatError { try expect(e == .atomCount(file: 30, topology: 27)) }
            try expect(MDTrajectoryLoader.suggestedStride(url: dir.appendingPathComponent("prod.xtc"), atoms: 30) == 1)
            // A tight memory limit keeps fewer frames; the frames read with that stride are still exact.
            let tight = MDTrajectoryLoader.suggestedStride(url: dir.appendingPathComponent("prod.xtc"), atoms: 30, budget: 400)
            try expect(tight >= 2, "stride under a small budget: \(tight)")
            let thinned = try MDTrajectoryLoader.read(url: dir.appendingPathComponent("prod.xtc"), atoms: 30, every: 2)
            try expect(thinned.frameCount == 1 && thinned.stride == 2 && thinned.positions(0) == loaded.positions(0), "kept frames unchanged")
        },
        Check("io.md.periodicBondsTriclinic") {
            // A rhombic-dodecahedron box (as GROMACS writes) with a propane chain split across the y face: the
            // file's own geometry has no bond across the gap, periodic perception finds it and makeWhole rejoins.
            let box = UnitCell(a: Vec3(30, 0, 0), b: Vec3(0, 30, 0), c: Vec3(15, 15, 21.213))
            var m = Molecule()
            let chain = [Vec3(10, 28.6, 5), Vec3(10, 30.1, 5.3), Vec3(10, 31.6, 5)]   // C–C 1.53 Å
            for (k, p) in chain.enumerated() {
                let wrapped = k == 0 ? p : p - box.b      // atoms 2 and 3 written on the other side of the box
                m.atoms.append(Atom(id: k, atomicNumber: 6, position: wrapped))
            }
            m.bonds = m.perceivedBonds()
            try expect(m.bonds.count == 1, "only the C2–C3 bond is visible in the file: \(m.bonds)")
            let pb = MDFrames.periodicBonds(m, positions: m.atoms.map(\.position), box: box)
            try expect(pb.count == 2 && pb.contains { Set([$0.a, $0.b]) == Set([0, 1]) }, "\(pb)")
            var p = m.atoms.map(\.position)
            MDFrames.makeWhole(&p, bonds: pb, box: box)
            try expect(abs(simd_length(p[0] - p[1]) - simd_length(chain[0] - chain[1])) < 1e-9, "rejoined")
            try expect(abs(simd_length(p[0] - p[2]) - simd_length(chain[0] - chain[2])) < 1e-9)
        },
        Check("io.md.wholeAlignRmsd") {
            // A water split across the box is put back together.
            let box = UnitCell(a: 10, b: 10, c: 10, alpha: 90, beta: 90, gamma: 90)
            var p = [Vec3(9.8, 5, 5), Vec3(0.6, 5, 5), Vec3(9.6, 5.9, 5)]   // O near +x face, H1 wrapped to the other side
            MDFrames.makeWhole(&p, bonds: [Bond(0, 1), Bond(0, 2)], box: box)
            try expect(simd_length(p[1] - p[0]) < 1.0 && abs(p[1].x - 10.6) < 1e-9, "H moved to the nearest image \(p[1])")
            // Alignment removes a rigid motion; RMSD of a rigidly moved frame is 0.
            let (m, t) = waterTrajectory(waters: 4, frames: 1)
            let ref = t.positions(0)
            let rot = simd_double3x3(simd_quatd(angle: 0.7, axis: simd_normalize(Vec3(1, 2, 3))))
            let moved = ref.map { rot * $0 + Vec3(3, -2, 1) }
            let back = MDFrames.aligned(moved, onto: ref, atoms: [])
            try expect(zip(back, ref).allSatisfy { simd_length($0 - $1) < 1e-9 }, "aligned")
            var tt = t; tt.append(moved.flatMap { [Float($0.x), Float($0.y), Float($0.z)] })
            let series = MDFrames.rmsdSeries(tt, atoms: [])
            try expect(series.count == 2 && series[1].value < 1e-4, "rmsd \(series)")
            try expect(abs(MDFrames.radiusOfGyration([Vec3(1, 0, 0), Vec3(-1, 0, 0)], atoms: []) - 1) < 1e-12)
            // Fit atoms: CA when labelled, else heavy atoms of molecules bigger than water.
            try expect(MDFrames.fitAtoms(m) == [0, 3, 6, 9], "waters only: heavy atoms \(MDFrames.fitAtoms(m))")
            var prot = m; prot.atoms[3].label = "CA"; prot.atoms[3].atomicNumber = 6; prot.atoms[6].label = "CA"; prot.atoms[6].atomicNumber = 6; prot.atoms[9].label = "CA"; prot.atoms[9].atomicNumber = 6
            try expect(MDFrames.fitAtoms(prot) == [3, 6, 9], "CA atoms")
        },
        Check("io.md.testDataFiles") {
            // TestData/io/md: the committed water box (written by the sample writer below) reads back as written.
            let (_, t) = waterTrajectory(waters: 10, frames: 5)
            let dir = testDataURL("io/md")
            let gro = try GROFormat.parse(String(contentsOf: dir.appendingPathComponent("water_box.gro"), encoding: .utf8))
            try expect(gro.molecule.atoms.count == 30 && gro.trajectory == nil && gro.molecule.title == "water box", "GRO topology")
            for name in ["water_box.xtc", "water_box.trr", "water_box.dcd"] {
                let r = try MDTrajectoryLoader.read(url: dir.appendingPathComponent(name), atoms: 30)
                try expect(r.frameCount == 5 && maxDiff(t, r) <= 0.0051 && abs((r.box(4)?.lengths.z ?? 0) - 24) < 1e-3, "\(name): \(r.frameCount) frames, error \(maxDiff(t, r))")
            }
            try expect(MDTrajectoryLoader.findTopology(for: dir.appendingPathComponent("water_box.dcd"))?.lastPathComponent == "water_box.gro")
        },
        Check("io.md.dropKindAndCRLF") {
            // Dropped trajectories (macOS io.dropKind addition) and Windows line endings in the topology lookup.
            try expect(["xtc", "TRR", "dcd", "mdcrd"].allSatisfy { DropKind.classify(fileExtension: $0) == .trajectory } && DropKind.classify(fileExtension: "gro") == .structure)
            try expect(MDTrajectoryFormat.forExtension("crd") == .mdcrd && MDTrajectoryFormat.forExtension("pdb") == nil)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-md-crlf-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let (m, t) = waterTrajectory(waters: 4, frames: 2)
            try XTCFormat.write(t).write(to: dir.appendingPathComponent("run.xtc"))
            let crlf = { (s: String) in s.replacingOccurrences(of: "\n", with: "\r\n") }
            try crlf(GROFormat.write(m)).write(to: dir.appendingPathComponent("box.gro"), atomically: true, encoding: .utf8)
            try expect(MDTrajectoryLoader.structureAtomCount(dir.appendingPathComponent("box.gro")) == 12, "CRLF GRO count")
            try expect(MDTrajectoryLoader.findTopology(for: dir.appendingPathComponent("run.xtc"))?.lastPathComponent == "box.gro", "CRLF GRO found")
            try crlf(PDBFormat.write(m)).write(to: dir.appendingPathComponent("run.pdb"), atomically: true, encoding: .utf8)
            try expect(MDTrajectoryLoader.structureAtomCount(dir.appendingPathComponent("run.pdb")) == 12, "CRLF PDB count \(String(describing: MDTrajectoryLoader.structureAtomCount(dir.appendingPathComponent("run.pdb"))))")
            // The same-sized mmCIF of the README: a name of its own, and no GRO or PDB file next to it.
            let cifDir = dir.appendingPathComponent("cif")
            try FileManager.default.createDirectory(at: cifDir, withIntermediateDirectories: true)
            try XTCFormat.write(t).write(to: cifDir.appendingPathComponent("run.xtc"))
            let columns = ["group_PDB", "id", "type_symbol", "label_atom_id", "label_comp_id", "label_asym_id", "label_seq_id", "Cartn_x", "Cartn_y", "Cartn_z"]
            for (name, count) in [("a_small.cif", 3), ("start.cif", 12)] {
                let rows = m.atoms.prefix(count).enumerated().map { k, a in
                    "HETATM \(k + 1) \(Elements.symbol(a.atomicNumber)) \(Elements.symbol(a.atomicNumber))\(k % 3) HOH A . \(a.position.x) \(a.position.y) \(a.position.z)"
                }
                let cif = "data_w\nloop_\n" + columns.map { "_atom_site." + $0 + "\n" }.joined() + rows.joined(separator: "\n") + "\n"
                try cif.write(to: cifDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            try expect(MDTrajectoryLoader.structureAtomCount(cifDir.appendingPathComponent("start.cif")) == 12, "mmCIF count")
            try expect(MDTrajectoryLoader.findTopology(for: cifDir.appendingPathComponent("run.xtc"))?.lastPathComponent == "start.cif", "mmCIF found")
            let g = try GROFormat.parse(crlf(GROFormat.write(m) + GROFormat.write(m)))
            try expect(g.molecule.atoms.count == 12 && g.trajectory?.frameCount == 2, "CRLF multi-frame GRO")
        },
        Check("io.md.localFiles") {
            // Opt-in: VIBEVIEW_TEST_XTC / VIBEVIEW_TEST_DCD point at real trajectories (with a same-folder topology).
            let env = ProcessInfo.processInfo.environment
            // VIBEVIEW_WRITE_MD_SAMPLE=dir writes a demo (a made-up hinge motion of the hemoglobin αβ dimer, not a
            // simulation) as hb_demo.pdb + hb_demo.xtc, for screenshots and trying the MD panel.
            if let dir = env["VIBEVIEW_WRITE_MD_SAMPLE"] {
                // Windows: also the small water box of TestData/io/md (water_box.gro + .xtc/.trr/.dcd, 30 atoms, 5
                // frames), which the engine --selftest reads.
                let (wm, wt) = waterTrajectory(waters: 10, frames: 5)
                let wdir = URL(fileURLWithPath: dir)
                try FileManager.default.createDirectory(at: wdir, withIntermediateDirectories: true)
                var wg = wm; wg.title = "water box"
                for i in wg.atoms.indices { wg.atoms[i].label = i % 3 == 0 ? "OW" : "HW\(i % 3)" }
                try GROFormat.write(wg, residues: wg.atoms.indices.map { ("SOL", $0 / 3 + 1) }).write(to: wdir.appendingPathComponent("water_box.gro"), atomically: true, encoding: .utf8)
                try XTCFormat.write(wt).write(to: wdir.appendingPathComponent("water_box.xtc"))
                try TRRFormat.write(wt).write(to: wdir.appendingPathComponent("water_box.trr"))
                try DCDFormat.write(wt).write(to: wdir.appendingPathComponent("water_box.dcd"))
                print("    wrote water_box.gro + .xtc/.trr/.dcd to \(dir)")
                // Windows: the hemoglobin PDB isn't in this TestData; VIBEVIEW_MD_SAMPLE_PDB points at a copy.
                let pdbURL = env["VIBEVIEW_MD_SAMPLE_PDB"].map { URL(fileURLWithPath: $0) } ?? testDataURL("io/pdb_4hhb_ab.pdb")
                guard FileManager.default.fileExists(atPath: pdbURL.path) else { return }
                let text = try String(contentsOf: pdbURL, encoding: .utf8)
                let m = try MolecularFileLoader.load(text: text).molecules.first.orThrowMD("pdb")
                let n = m.atoms.count, half = n / 2
                let p0 = m.positions
                let c1 = p0[..<half].reduce(Vec3.zero, +) / Double(half), c2 = p0[half...].reduce(Vec3.zero, +) / Double(n - half)
                let axis = simd_normalize(simd_cross(c2 - c1, Vec3(0, 0, 1)))
                var t = MDTrajectory(atomCount: n)
                var rng = SystemRandomNumberGenerator()
                for f in 0..<120 {
                    let ang = 0.12 * sin(Double(f) / 120 * 2 * .pi) + 0.04 * sin(Double(f) / 9)
                    let q = simd_quatd(angle: ang, axis: axis)
                    var xyz: [Float] = []
                    for (i, p) in p0.enumerated() {
                        var r = i >= half ? q.act(p - (c1 + c2) / 2) + (c1 + c2) / 2 : p
                        r += Vec3(Double.random(in: -0.25...0.25, using: &rng), Double.random(in: -0.25...0.25, using: &rng), Double.random(in: -0.25...0.25, using: &rng)) * min(1, Double(f) / 10)
                        xyz += [Float(r.x), Float(r.y), Float(r.z)]
                    }
                    t.append(xyz, time: Double(f) * 10)
                }
                let out = URL(fileURLWithPath: dir)
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                try text.write(to: out.appendingPathComponent("hb_demo.pdb"), atomically: true, encoding: .utf8)
                try XTCFormat.write(t).write(to: out.appendingPathComponent("hb_demo.xtc"))
                print("    wrote hb_demo.pdb + hb_demo.xtc (\(n) atoms, \(t.frameCount) frames) to \(dir)")
            }
            for key in ["VIBEVIEW_TEST_XTC", "VIBEVIEW_TEST_DCD", "VIBEVIEW_TEST_TRR"] {
                guard let path = env[key] else { continue }
                let url = URL(fileURLWithPath: path)
                let topo = try MDTrajectoryLoader.findTopology(for: url).orThrowMD("topology for \(url.lastPathComponent)")
                let n = try MDTrajectoryLoader.structureAtomCount(topo).orThrowMD("atom count")
                let t0 = Date()
                let t = try MDTrajectoryLoader.read(url: url, atoms: n, every: MDTrajectoryLoader.suggestedStride(url: url, atoms: n))
                let p0 = t.positions(0)
                let lo = p0.reduce(Vec3(repeating: .infinity)) { simd_min($0, $1) }, hi = p0.reduce(Vec3(repeating: -.infinity)) { simd_max($0, $1) }
                print(String(format: "    %@: %d atoms, %d frames (stride %d) in %.2f s, extent %.1f×%.1f×%.1f Å, t = %.1f…%.1f ps, topology %@",
                             url.lastPathComponent, t.atomCount, t.frameCount, t.stride, Date().timeIntervalSince(t0), hi.x - lo.x, hi.y - lo.y, hi.z - lo.z,
                             t.times.first ?? 0, t.times.last ?? 0, topo.lastPathComponent))
                // Frame 0 sits close to the topology's own coordinates when the topology is the starting structure.
                if topo.pathExtension == "pdb", let f = try? MolecularFileLoader.load(text: String(contentsOf: topo, encoding: .utf8)), let m0 = f.molecules.first {
                    let d = zip(m0.positions, p0).map { simd_length($0 - $1) }
                    print(String(format: "      frame 0 vs topology: median shift %.3f Å", d.sorted()[d.count / 2]))
                }
                if topo.pathExtension == "gro", let g = try? GROFormat.parse(String(contentsOf: topo, encoding: .utf8), maxFrames: 1) {
                    let d = zip(g.molecule.positions, p0).map { simd_length($0 - $1) }
                    print(String(format: "      frame 0 vs topology: median shift %.3f Å", d.sorted()[d.count / 2]))
                }
                try expect(t.frameCount > 0 && p0.allSatisfy { $0.x.isFinite && abs($0.x) < 10000 }, "sane coordinates")
            }
        },
    ]
}

private extension Optional {
    func orThrowMD(_ what: String) throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing \(what)") }
        return v
    }
}
