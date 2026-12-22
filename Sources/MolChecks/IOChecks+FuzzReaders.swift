import Foundation
import MolCore
import MolSIMD
@testable import MolIO

// Robustness of the readers that have no counterpart in IOChecks+Fuzz.swift: formats without a test file, the side
// parsers (NMR, Hessian, cube, coordinate text, collections), companion files, byte-level damage (line endings,
// encodings) — plus checks on what a successful read returns, since a bond or mode that points outside the
// structure crashes later. VIBEVIEW_FUZZ=<n> runs n mutations per file, VIBEVIEW_FUZZ_PART=k/m one m-th of the
// files, VIBEVIEW_FUZZ_START / VIBEVIEW_FUZZ_ONLY / VIBEVIEW_FUZZ_SEED as in IOChecks+Fuzz.swift.

private enum DamageFuzz {
    static let kinds = ["truncate", "number", "deleteLines", "duplicateLines", "swapLines", "crlf", "cr", "nonASCII",
                        "badUTF8", "utf16", "oneLine", "empty", "blankTokens"]
    static let numbers = ["0", "-1", "1", "999999999", "-999999999", "2147483648", "9223372036854775807",
                          "-9223372036854775808", "99999999999999999999", "NaN", "Infinity", "-inf", "1e308", "******", ""]

    static func mutate(_ text: String, kind: Int, seed: UInt64) -> String {
        var rng = FuzzRandom(seed)
        var lines = text.components(separatedBy: "\n")
        func line() -> Int { Int.random(in: 0..<lines.count, using: &rng) }
        func bytes() -> [UInt8] { Array(text.utf8) }
        switch kinds[kind % kinds.count] {
        case "truncate":
            let b = bytes()
            return b.count > 1 ? String(decoding: b.prefix(Int.random(in: 0..<b.count, using: &rng)), as: UTF8.self) : ""
        case "number":
            // A few lines holding a number: one of its numbers (integer or not) becomes an odd value.
            var done = 0, tries = 0
            let want = Int.random(in: 1...3, using: &rng)
            while done < want, tries < 200 {
                tries += 1
                let li = line()
                var toks = lines[li].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                guard let t = toks.indices.filter({ !toks[$0].isEmpty && Double(toks[$0]) != nil }).randomElement(using: &rng) else { continue }
                toks[t] = numbers.randomElement(using: &rng)!
                lines[li] = toks.joined(separator: " ")
                done += 1
            }
        case "deleteLines":
            let at = line()
            lines.removeSubrange(at..<min(lines.count, at + Int.random(in: 1...40, using: &rng)))
        case "duplicateLines":
            let at = line()
            lines.insert(contentsOf: Array(lines[at..<min(lines.count, at + Int.random(in: 1...40, using: &rng))]), at: line())
        case "swapLines":
            for _ in 0..<3 { let a = line(), b = line(); lines.swapAt(a, b) }
        case "crlf": return mutate(lines.joined(separator: "\r\n"), kind: Int(seed % 5), seed: seed &+ 1)
        case "cr": return mutate(text, kind: 2, seed: seed &+ 1).replacingOccurrences(of: "\n", with: "\r")
        case "nonASCII":
            for _ in 0..<4 {
                let li = line()
                var s = lines[li]
                let junk = ["é", "Å", "→", "\u{FEFF}", "\u{2003}", "１", "\u{0}", "\u{B}"].randomElement(using: &rng)!
                s.insert(contentsOf: junk, at: s.index(s.startIndex, offsetBy: Int.random(in: 0...s.count, using: &rng)))
                lines[li] = s
            }
        case "badUTF8", "utf16":
            // Through the file decoder, as a dropped file goes.
            var b = bytes()
            if kinds[kind % kinds.count] == "utf16" {
                var d = Data([0xFF, 0xFE])
                for u in text.utf16 { d.append(UInt8(u & 0xFF)); d.append(UInt8(u >> 8)) }
                return (try? decodeText(d.prefix(Int.random(in: 2...d.count, using: &rng)))) ?? ""
            }
            for _ in 0..<8 where !b.isEmpty { b[Int.random(in: 0..<b.count, using: &rng)] = UInt8.random(in: 128...255, using: &rng) }
            return (try? decodeText(Data(b))) ?? ""
        case "oneLine": return Bool.random(using: &rng) ? lines[line()] : lines.joined(separator: " ")
        case "empty": return ["", "\n", " ", "\r\n\r\n", "0\n", "1\n\n"].randomElement(using: &rng)!
        default:   // blankTokens: a line loses one of its fields
            for _ in 0..<4 {
                let li = line()
                var toks = lines[li].split(separator: " ").map(String.init)
                if !toks.isEmpty { toks.remove(at: Int.random(in: 0..<toks.count, using: &rng)); lines[li] = " " + toks.joined(separator: " ") }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Formats without (enough of) a test file, made with the writers.
    static func generated() -> [(name: String, text: String, format: MoleculeFileFormat)] {
        var m = Molecule(title: "sample")
        for (k, z) in [8, 6, 6, 1, 1, 7].enumerated() {
            _ = m.addAtom(atomicNumber: z, position: Vec3(Double(k) * 1.2, Double(k % 2) * 0.7, Double(k % 3) * 0.4))
        }
        m.addBond(0, 1, order: .double); m.addBond(1, 2, order: .single); m.addBond(2, 5, order: .triple)
        m.charge = 1; m.multiplicity = 2
        var p = m
        p.cell = UnitCell(a: 12, b: 13, c: 14, alpha: 90, beta: 100, gamma: 90)
        var out: [(String, String, MoleculeFileFormat)] = []
        for f in MolecularFileLoader.writableFormats {
            if let t = try? MolecularFileLoader.write(f == .poscar || f == .crystalCIF || f == .xyz ? p : m, format: f) {
                out.append(("generated." + f.fileExtensions[0], t, f))
            }
        }
        let v3000 = "t\n\n\n  0  0  0     0  0            999 V3000\nM  V30 BEGIN CTAB\nM  V30 COUNTS 3 2 0 0 0\nM  V30 BEGIN ATOM\n"
            + "M  V30 1 O 0 0 0 0 CHG=-1\nM  V30 2 C 1.2 0 0 0 RAD=2\nM  V30 3 N 2.4 0 0 0\nM  V30 END ATOM\nM  V30 BEGIN BOND\n"
            + "M  V30 1 1 1 2\nM  V30 2 2 2 -\nM  V30 3\nM  V30 END BOND\nM  V30 END CTAB\nM  END\n$$$$\n"
        out.append(("generated-v3000.sdf", v3000, .sdf))
        let zmat = "0 1\nO\nH 1 R\nH 1 R 2 A\nX 1 1.0 2 90.0 3 180.0\n\nR=0.96\nA=104.5\n"
        out.append(("generated-zmatrix.gjf", "# hf/sto-3g\n\nwater\n\n" + zmat, .gaussianInput))
        out.append(("generated-zmatrix.txt", zmat, .gaussianInput))
        out.append(("generated-int.inp", "! HF\n* int 0 1\nO 0 0 0 0 0 0\nH 1 0 0 0.96 0 0\nH 1 2 0 0.96 104.5 0\n*\n", .orcaInput))
        out.append(("generated-nmr.log", " SCF GIAO Magnetic shielding tensor (ppm):\n      1  O    Isotropic =   320.1   Anisotropy =    40.2\n"
                    + "   XX=   1.0\n      2  H    Isotropic =    31.0   Anisotropy =    10.0\n Total nuclear spin-spin coupling J (Hz):\n"
                    + "                1             2\n      1  0.000000D+00\n      2 -0.791234D+02  0.000000D+00\n End\n", .gaussianOutput))
        return out
    }

    /// Small inputs for the parsers that are not reached through `MolecularFileLoader`.
    static func texts() -> [(name: String, text: String)] {
        let collections = ["io/collections/drugs.csv", "io/collections/drugs.smi", "io/collections/mixed.sdf"]
        return collections.compactMap { n in (try? readText(testDataURL(n))).map { (n, $0) } }
    }

    /// Every parser a text can reach, and what must hold for whatever is returned.
    static func run(_ text: String, name: String, format: MoleculeFileFormat?) -> [String] {
        var problems: [String] = []
        func check(_ m: Molecule, _ what: String) {
            let n = m.atoms.count
            if m.bonds.contains(where: { $0.a < 0 || $0.b < 0 || $0.a >= n || $0.b >= n || $0.a == $0.b }) {
                problems.append("\(what): bond outside the \(n) atoms")
            }
        }
        func check(_ f: LoadedMolecularFile, _ what: String) {
            f.molecules.forEach { check($0, what) }
            if let r = f.result {
                r.steps.forEach { check($0, what + " step") }
                let n = (r.steps.last ?? f.molecule).atoms.count
                if r.normalModes.contains(where: { $0.displacements.count != n }) { problems.append("\(what): mode size differs from the atom count") }
            }
            if let w = f.wavefunction {
                for s in [w.alpha, w.beta].compactMap({ $0 }) where s.occupiedCount < 0 || s.occupiedCount > s.orbitalCount {
                    problems.append("\(what): \(s.occupiedCount) occupied of \(s.orbitalCount) orbitals")
                }
            }
        }
        if let f = format, let out = try? MolecularFileLoader.load(text: text, format: f) { check(out, "load") }
        if let out = try? MolecularFileLoader.load(text: text, fileName: (name as NSString).lastPathComponent) { check(out, "sniff") }
        _ = ClipboardStructure.classify(text)
        _ = NMROutputParser.gaussian(text)
        _ = NMROutputParser.orca(text)
        if text.utf8.count < 100_000 {
            if let z = try? ZMatrixText.parse(text) { check(z.molecule, "z-matrix") }
            if let m = try? XYZText.parse(text) { check(m, "xyz text") }
            for kind in [MoleculeCollection.Kind.sdf, .smiles, .csv] {
                (try? MoleculeCollection.parse(text, kind: kind))?.entries.forEach { if let m = $0.molecule { check(m, "collection") } }
            }
        }
        return problems
    }
}

extension Checks {
    static let ioReaderFuzz: [Check] = [
        Check("io.fuzz.readers") {
            let env = ProcessInfo.processInfo.environment
            let deep = env["VIBEVIEW_FUZZ"].flatMap(Int.init)
            let perFile = deep ?? 1
            let start = env["VIBEVIEW_FUZZ_START"].flatMap(Int.init) ?? 0
            let only = env["VIBEVIEW_FUZZ_ONLY"] == "1"
            let seedOffset = env["VIBEVIEW_FUZZ_SEED"].flatMap(Int.init) ?? 0
            let part = (env["VIBEVIEW_FUZZ_PART"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
            let dog = FuzzWatchdog(limit: env["VIBEVIEW_FUZZ_LIMIT"].flatMap(Double.init) ?? 30)
            defer { dog.stop() }
            var samples: [(name: String, text: String, format: MoleculeFileFormat?)] = DamageFuzz.generated()
            samples += DamageFuzz.texts().map { ($0.name, $0.text, nil) }
            // Without VIBEVIEW_FUZZ only the test files of a moderate size, so the suite stays quick.
            samples += InputFuzz.corpus().filter { deep != nil || $0.text.utf8.count < 15_000 }.map { ($0.name, $0.text, $0.format) }
            var n = 0, problems: [String] = []
            for (index, s) in samples.enumerated() {
                guard part.count != 2 || index % part[1] == part[0] else { continue }
                for k in 0..<perFile * DamageFuzz.kinds.count {
                    defer { n += 1 }
                    guard n >= start, !only || n == start else { continue }
                    let kind = k % DamageFuzz.kinds.count
                    let seed = UInt64(truncatingIfNeeded: index &* 1_000_003 &+ k &* 7919 &+ seedOffset &* 2_147_483_647)
                    let label = "\(n) \(s.name) \(DamageFuzz.kinds[kind]) seed=\(seed)"
                    if deep != nil { print("FUZZ \(label)"); fflush(stdout) }
                    dog.begin(label)
                    let mutated = DamageFuzz.mutate(s.text, kind: kind, seed: seed)
                    if only { try? mutated.write(toFile: NSTemporaryDirectory() + "fuzz-case.txt", atomically: true, encoding: .utf8) }
                    for p in DamageFuzz.run(mutated, name: s.name, format: s.format) where problems.count < 20 {
                        problems.append("\(label): \(p)")
                        if deep != nil { print("FUZZ PROBLEM \(label): \(p)") }
                    }
                }
            }
            print("    \(n) cases over \(samples.count) inputs")
            try expect(problems.isEmpty, problems.joined(separator: "\n"))
        },
        Check("io.fuzz.companions") {
            // A damaged file next to the one opened (same base name) must be skipped or read, never trap.
            let env = ProcessInfo.processInfo.environment
            let perFile = env["VIBEVIEW_FUZZ"].flatMap(Int.init).map { $0 * 3 } ?? 4
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("vv-fuzz-\(ProcessInfo.processInfo.processIdentifier)")
            defer { try? fm.removeItem(at: dir) }
            let dog = FuzzWatchdog(limit: 30)
            defer { dog.stop() }
            var n = 0
            for (primary, side) in [("h2co_optfreq.out", "h2co_optfreq.hess"), ("water_optfreq.out", "water_optfreq.molden.input"),
                                    ("water_optfreq.out", "water_optfreq.engrad"), ("water_optfreq.out", "water_optfreq_trj.xyz"),
                                    ("hcn_irc.out", "hcn_irc_IRC_Full_trj.xyz")] {
                try? fm.removeItem(at: dir)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let a = dir.appendingPathComponent(primary)
                try fm.copyItem(at: testDataURL("io/orca/" + primary), to: a)
                let text = try readText(testDataURL("io/orca/" + side))
                for k in 0..<perFile {
                    let kind = k % DamageFuzz.kinds.count
                    let label = "\(side) \(DamageFuzz.kinds[kind]) case \(k)"
                    if env["VIBEVIEW_FUZZ"] != nil { print("FUZZ \(label)"); fflush(stdout) }
                    dog.begin(label)
                    try DamageFuzz.mutate(text, kind: kind, seed: UInt64(k &* 7919 &+ 5)).write(to: dir.appendingPathComponent(side), atomically: false, encoding: .utf8)
                    _ = try? MolecularFileLoader.loadWithCompanions(url: a)
                    n += 1
                }
            }
            print("    \(n) companion cases")
        },
    ]

    static let ioReaderLimits: [Check] = [
        Check("io.limits.diracDegeneracy") {
            // A damaged degeneracy used to size a loop (memory filled until the process died).
            let text = try readText(testDataURL("io/dirac/hbr_dc_scf.out"))
            let bad = text.replacingOccurrences(of: "( 2)", with: "( 999999999999)")
            try expect(bad != text, "fixture has a degeneracy")
            _ = try? DiracOutput.parse(bad)
        },
        Check("io.limits.fchkCounts") {
            let text = try readText(testDataURL("io/fchk/h2_sto3g.fchk"))
            for bad in ["9223372036854775807", "2000000000"] {
                let t = text.replacingOccurrences(of: "Atomic numbers                             I   N=           2",
                                                  with: "Atomic numbers                             I   N= \(bad)")
                try expect(t != text, "fixture header")
                try expectThrows("declared length \(bad)") { _ = try FormattedCheckpoint.parse(t) }
            }
            // electron counts beyond the orbitals / below zero
            let e = "Number of alpha electrons                  I                1"
            try expect(text.contains(e), "fixture electron count")
            for bad in ["-3", "99999"] {
                let f = try FormattedCheckpoint.parse(text.replacingOccurrences(of: e, with: "Number of alpha electrons                  I " + bad))
                let a = f.wavefunction?.alpha
                try expect(a != nil && a!.occupiedCount >= 0 && a!.occupiedCount <= a!.orbitalCount, "occupied orbitals in range for \(bad)")
            }
        },
        Check("io.limits.hessianColumns") {
            // A column header listing more columns than the matrix has left used to index outside it.
            let text = try readText(testDataURL("io/orca/water_optfreq.hess"))
            var lines = splitLines(text).map(String.init)
            guard let h = lines.firstIndex(where: { $0.hasPrefix("$hessian") }) else { throw CheckFailure(description: "no $hessian") }
            lines[h + 2] += " 0 1 2 3 4 5 6 7 8 9"
            for k in (h + 3)..<(h + 12) { lines[k] += " 0 0 0 0 0 0 0 0 0 0" }
            try expectThrows("extra columns") { _ = try OrcaHessian.parse(lines.joined(separator: "\n")) }
        },
        Check("io.limits.xyzCount") {
            try expectThrows("huge atom count") { _ = try XYZFormat.parse("9223372036854775807\nx\nH 0 0 0\n") }
        },
        Check("io.limits.orcaOrbitalNumber") {
            // An orbital number of Int.max overflowed when made 1-based.
            let text = try readText(testDataURL("io/orca/water_optfreq.out"))
            var lines = text.components(separatedBy: "\n")
            guard let h = lines.firstIndex(where: { $0.hasPrefix("ORBITAL ENERGIES") }),
                  let row = lines[h...].firstIndex(where: { $0.split(separator: " ").first == "0" }) else { throw CheckFailure(description: "no orbital table") }
            lines[row] = "9223372036854775807   2.0000     -20.0   -544.0"
            _ = try? OrcaOutput.parse(lines.joined(separator: "\n"))
        },
        Check("io.limits.groCount") {
            try expectThrows("huge GRO atom count") { _ = try GROFormat.parse("t\n9223372036854775807\n    1SOL     OW    1   0.000   0.000   0.000\n1 1 1\n") }
        },
        Check("io.limits.nmrAtomNumber") {
            // A nucleus number of Int.min overflowed when made 0-based.
            let head = " SCF GIAO Magnetic shielding tensor (ppm):\n"
            _ = NMROutputParser.gaussian(head + " -9223372036854775808  O    Isotropic =   320.1   Anisotropy =    40.2\n")
            _ = NMROutputParser.gaussian(" Total nuclear spin-spin coupling J (Hz):\n -9223372036854775808 1\n 2 1.0 2.0\n")
        },
        Check("io.limits.cubeCount") {
            try expectThrows("huge negative atom count") {
                _ = try CubeFile.parse("a\nb\n-9223372036854775808 0 0 0\n2 1 0 0\n2 0 1 0\n2 0 0 1\n")
            }
        },
        Check("io.collections.shortCSVHeader") {
            // The SMILES column found in the data may lie beyond the header: it has no name then.
            let c = try MoleculeCollection.parse("name\naspirin,CC(=O)Oc1ccccc1C(=O)O\n", kind: .csv)
            try expect(c.entries.count == 1 && c.entries[0].molecule != nil && c.smilesColumn == nil, "\(c.entries.count) entries, column \(c.smilesColumn ?? "-")")
        },
        Check("io.collections.crOnlySDF") {
            let text = try readText(testDataURL("io/collections/mixed.sdf")).replacingOccurrences(of: "\r\n", with: "\n")
            let lf = try MoleculeCollection.parse(text, kind: .sdf)
            let cr = try MoleculeCollection.parse(text.replacingOccurrences(of: "\n", with: "\r"), kind: .sdf)
            try expect(lf.entries.count > 1 && cr.entries.count == lf.entries.count, "\(cr.entries.count) entries with CR, \(lf.entries.count) with LF")
        },
        Check("io.roundtrip.allWritableFormats") {
            // Elements up to 118 (and a dummy atom), positions, and whatever else each format can hold.
            var m = Molecule(title: "mixed")
            for (k, z) in [7, 6, 8, 92, 118, 1, 0].enumerated() {
                _ = m.addAtom(atomicNumber: z, position: Vec3(Double(k) * 1.7, Double(k % 3) * 0.9, -Double(k % 2) * 1.1))
            }
            m.addBond(0, 1, order: .triple); m.addBond(1, 2, order: .double); m.addBond(3, 4, order: .single)
            m.charge = -1; m.multiplicity = 3
            var periodic = m
            periodic.cell = UnitCell(a: 15, b: 16, c: 17, alpha: 90, beta: 101, gamma: 90)
            var problems: [String] = []
            for f in MolecularFileLoader.writableFormats {
                let crystal = f == .poscar || f == .crystalCIF
                var source = crystal || f == .xyz ? periodic : m
                // Crystal formats have no dummy atoms; program inputs take real atoms only here.
                if crystal || f == .gaussianInput || f == .orcaInput || f == .qchemInput { source.atoms.removeLast() }
                let back: Molecule
                do { back = try MolecularFileLoader.load(text: try MolecularFileLoader.write(source, format: f), format: f).molecule }
                catch { problems.append("\(f): \(error)"); continue }
                if back.atoms.map(\.atomicNumber).sorted() != source.atoms.map(\.atomicNumber).sorted() {
                    problems.append("\(f): elements \(back.atoms.map(\.atomicNumber))"); continue
                }
                if !crystal, zip(source.atoms, back.atoms).contains(where: { simd_distance($0.position, $1.position) > 2e-3 }) {
                    problems.append("\(f): positions")
                }
                if [.mol, .sdf, .cml].contains(f), back.charge != -1 || back.multiplicity != 3 || Set(back.bonds) != Set(source.bonds) {
                    problems.append("\(f): charge \(back.charge), multiplicity \(back.multiplicity), \(back.bonds.count) bonds")
                }
                if [.gaussianInput, .orcaInput, .qchemInput].contains(f), back.charge != -1 || back.multiplicity != 3 {
                    problems.append("\(f): charge \(back.charge), multiplicity \(back.multiplicity)")
                }
                if crystal || f == .xyz {
                    guard let c = back.cell, abs(c.volume - periodic.cell!.volume) < 0.05 else { problems.append("\(f): cell lost"); continue }
                }
            }
            try expect(problems.isEmpty, problems.joined(separator: "; "))
        },
        Check("io.roundtrip.pdbCell") {
            // Saving a crystal as PDB dropped its cell.
            var m = Molecule(title: "crystal")
            _ = m.addAtom(atomicNumber: 11, position: Vec3(1, 2, 3))
            m.cell = UnitCell(a: 15, b: 16, c: 17, alpha: 80, beta: 101, gamma: 95)
            for text in [PDBFormat.write(m), PDBFormat.write(models: [m, m])] {
                let c = try PDBFormat.parse(text).cell
                try expect(c != nil && abs(c!.a - 15) < 1e-3 && abs(c!.c - 17) < 1e-3 && abs(c!.alpha - 80) < 0.01 && abs(c!.gamma - 95) < 0.01, "cell \(String(describing: c))")
            }
            // CRYST1 can't describe a cell in another orientation.
            m.cell = UnitCell(a: Vec3(0, 15, 0), b: Vec3(16, 0, 0), c: Vec3(0, 0, 17))
            try expect(!PDBFormat.write(m).contains("CRYST1"), "turned cell")
        },
        Check("io.roundtrip.pdbNumbers") {
            // Negative residue numbers, and serials past 99999 (they wrap; every atom still reads).
            var m = Molecule()
            _ = m.addAtom(atomicNumber: 6, position: .zero)
            let r = PDBAtomRecord(serial: 100007, name: "CA", resName: "ALA", chainID: "A", resSeq: -12, element: "C", isHetero: false)
            let back = try PDBFormat.parse(PDBFormat.write(m, records: [r]))
            try expect(back.atomRecords[0][0].resSeq == -12 && back.models[0].atoms.count == 1, "resSeq \(back.atomRecords[0][0].resSeq)")
        },
        Check("io.roundtrip.largeMol") {
            // More than 999 atoms does not fit V2000's 3-column counts: written as V3000 and read back whole.
            var m = Molecule(title: "chain")
            for i in 0..<1200 { _ = m.addAtom(atomicNumber: i == 5 ? 7 : (i == 7 ? 0 : (i == 9 ? 92 : 6)), position: Vec3(Double(i) * 1.5, 0, 0)) }
            for i in 1..<1200 { m.addBond(i - 1, i, order: i % 2 == 0 ? .double : .single) }
            m.charge = 2; m.multiplicity = 3
            for f in [MoleculeFileFormat.mol, .sdf] {
                let back = try MolecularFileLoader.load(text: try MolecularFileLoader.write(m, format: f), format: f).molecule
                try expect(back.atoms.count == 1200 && back.bonds.count == 1199, "\(f): \(back.atoms.count) atoms, \(back.bonds.count) bonds")
                try expect(back.charge == 2 && back.multiplicity == 3, "\(f): charge \(back.charge), multiplicity \(back.multiplicity)")
                try expect(back.atoms.map(\.atomicNumber) == m.atoms.map(\.atomicNumber), "\(f): elements")
                try expect(back.bonds.map(\.order) == m.bonds.map(\.order) && abs(back.atoms[1199].position.x - 1798.5) < 1e-3, "\(f): orders and positions")
            }
            // A small molecule far from the origin needs V3000 too.
            var far = Molecule(title: "far")
            _ = far.addAtom(atomicNumber: 6, position: Vec3(-12345.5, 100000.25, 0))
            let b = try MolecularFileLoader.load(text: try MolecularFileLoader.write(far, format: .mol), format: .mol).molecule
            try expect(simd_distance(b.atoms[0].position, far.atoms[0].position) < 1e-3, "far atom: \(b.atoms[0].position)")
        },
        Check("io.roundtrip.pdbWideCoordinates") {
            // Coordinates wider than 8 columns shifted the following fields (wrong positions when read back).
            var m = Molecule(title: "far")
            for p in [Vec3(-1234.567, 2.5, -3.25), Vec3(12345.678, -999.999, 9999.999), Vec3(0, -123456.7, 0)] {
                _ = m.addAtom(atomicNumber: 6, position: p)
            }
            let back = try PDBFormat.parse(PDBFormat.write(m)).models[0]
            for (a, b) in zip(m.atoms, back.atoms) {
                try expect(simd_distance(a.position, b.position) < 1, "\(a.position) read as \(b.position)")
            }
        },
    ]
}

private func expectThrows(_ what: String, _ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw CheckFailure(description: "\(what): no error")
}
