import Foundation
import MolCore
import MolSIMD
@testable import MolIO

// Malformed-input robustness: every test file, mutated the ways real files go wrong (cut-off runs, edited or
// corrupted lines, odd numbers), must parse or throw — never trap or hang. Deterministic (seeded) so a failure
// reproduces. The suite runs a few mutations per file; VIBEVIEW_FUZZ=<n> runs n per file, and
// VIBEVIEW_FUZZ_START=<case> resumes after a crash, VIBEVIEW_FUZZ_SEED=<k> explores other mutations (each case is printed before it runs when VIBEVIEW_FUZZ is set).

struct FuzzRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

enum InputFuzz {
    static let kinds = ["truncate", "deleteLines", "duplicateLines", "badInteger", "badFloat", "swapLines", "garbageLine",
                        "cutLines", "flipDigits"]

    /// One mutation of `text`.
    static func mutate(_ text: String, kind: Int, seed: UInt64) -> String {
        var rng = FuzzRandom(seed)
        var lines = text.components(separatedBy: "\n")
        guard !lines.isEmpty else { return text }
        func randomLine() -> Int { Int.random(in: 0..<lines.count, using: &rng) }
        switch kinds[kind % kinds.count] {
        case "truncate":
            let n = text.utf8.count
            guard n > 1 else { return "" }
            let cut = Int.random(in: 0..<n, using: &rng)
            return String(decoding: Array(text.utf8.prefix(cut)), as: UTF8.self)
        case "deleteLines":
            let at = randomLine(), n = Int.random(in: 1...6, using: &rng)
            lines.removeSubrange(at..<min(lines.count, at + n))
        case "duplicateLines":
            let at = randomLine(), n = Int.random(in: 1...4, using: &rng)
            let block = Array(lines[at..<min(lines.count, at + n)])
            lines.insert(contentsOf: block, at: at)
        case "badInteger", "badFloat":
            let wantInt = kinds[kind % kinds.count] == "badInteger"
            let values = wantInt ? ["0", "-1", "-7", "999999", "2147483648", "99999999999999999999", "3", "9223372036854775807", "-9223372036854775808"]
                                 : ["NaN", "nan", "inf", "-inf", "1e400", "-1e400", "*********", "0.0", "-0", "1.#QNAN", "1.0E+300", "-1.0E+19"]
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                let li = randomLine()
                var toks = lines[li].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                let idx = toks.indices.filter { t in
                    let s = toks[t]
                    return wantInt ? (!s.isEmpty && Int(s) != nil) : (s.contains(".") && Double(s) != nil)
                }
                guard let t = idx.randomElement(using: &rng) else { continue }
                toks[t] = values.randomElement(using: &rng)!
                lines[li] = toks.joined(separator: " ")
            }
        case "swapLines":
            let a = randomLine(), b = randomLine()
            lines.swapAt(a, b)
        case "garbageLine":
            let junk = ["", " ", "\t", "****", "%%%%%%", "1 2 3", "X 0 0 0", "-1", "\u{0}", "Ã©Ã¨", "0 0", "end", "[Atoms]",
                        "Standard orientation:", "CARTESIAN COORDINATES (ANGSTROEM)", "  1  6  0  nan nan nan"]
            lines.insert(junk.randomElement(using: &rng)!, at: randomLine())
        case "cutLines":
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                let li = randomLine()
                let s = lines[li]
                if !s.isEmpty { lines[li] = String(s.prefix(Int.random(in: 0..<s.count, using: &rng))) }
            }
        default:   // flipDigits
            var chars = Array(text.unicodeScalars)
            let digits = chars.indices.filter { ("0"..."9").contains(chars[$0]) }
            guard !digits.isEmpty else { return text }
            for _ in 0..<max(1, digits.count / 200) {
                let i = digits.randomElement(using: &rng)!
                chars[i] = Unicode.Scalar(UInt8(48 + Int.random(in: 0...9, using: &rng)))
            }
            var s = String.UnicodeScalarView(); s.append(contentsOf: chars)
            return String(s)
        }
        return lines.joined(separator: "\n")
    }

    /// Text test files with their detected format.
    static func corpus() -> [(name: String, text: String, format: MoleculeFileFormat)] {
        let root = testDataURL("")
        // Folder by folder: check.ps1 links the test data (a junction), and an enumerator doesn't enter the link it starts at.
        let files = (FolderListing.items(in: root) ?? []).map(\.url).flatMap {
            [$0] + (FileManager.default.enumerator(at: $0, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? [])
        }
        var out: [(String, String, MoleculeFileFormat)] = []
        for u in files {
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let t = try? readText(u), t.utf8.count < 4_000_000,
                  let f = MoleculeFileFormat.detect(contents: t, fileName: u.lastPathComponent) ?? MoleculeFileFormat.detect(url: u) else { continue }
            out.append((u.path.replacingOccurrences(of: root.path + "/", with: ""), t, f))
        }
        return out.sorted { $0.0 < $1.0 }
    }
}

/// Exits the process when one case runs longer than `limit` seconds (a hang), naming it.
final class FuzzWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var started = Date(), label = "", stopped = false
    init(limit: TimeInterval) {
        Thread.detachNewThread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 1)
                lock.lock(); let s = started, l = label, done = stopped; lock.unlock()
                if done { return }
                if Date().timeIntervalSince(s) > limit { print("FUZZ HANG \(l)"); fflush(stdout); exit(3) }
            }
        }
    }
    func begin(_ l: String) { lock.lock(); started = Date(); label = l; lock.unlock() }
    /// The check is over: the watchdog must not fire while later checks run.
    func stop() { lock.lock(); stopped = true; lock.unlock() }
}

/// A small water trajectory (atoms × frames) for the binary formats.
func fuzzTrajectory(waters: Int, frames: Int) -> (Molecule, MDTrajectory) {
    var m = Molecule()
    var t = MDTrajectory(atomCount: 3 * waters)
    for f in 0..<frames {
        var xyz: [Float] = []
        for w in 0..<waters {
            let o = Vec3(Double(w % 4) * 3.1, Double(w / 4) * 3.1, 0.2 * Double(f))
            for (k, p) in [o, o + Vec3(0.96, 0, 0), o + Vec3(-0.24, 0.93, 0)].enumerated() {
                xyz += [Float(p.x), Float(p.y), Float(p.z)]
                if f == 0 { m.atoms.append(Atom(id: m.atoms.count, atomicNumber: k == 0 ? 8 : 1, position: p)) }
            }
        }
        t.append(xyz, time: Double(f), box: UnitCell(a: 20, b: 20, c: 20, alpha: 90, beta: 90, gamma: 90))
    }
    return (m, t)
}

enum BinaryFuzz {
    static let kinds = ["truncate", "flipBits", "badWord", "duplicateChunk", "zeroRun"]
    static let words: [UInt32] = [0, 1, 2, 3, 9, 10, 0xFFFF_FFFF, 0x7FFF_FFFF, 0x8000_0000, 0x0010_0000, 1995, 84, 0x4B4F_4452]

    static func mutate(_ data: Data, kind: Int, seed: UInt64) -> Data {
        var rng = FuzzRandom(seed)
        var b = [UInt8](data)
        guard b.count > 8 else { return data }
        switch kinds[kind % kinds.count] {
        case "truncate": b = Array(b.prefix(Int.random(in: 0..<b.count, using: &rng)))
        case "flipBits":
            for _ in 0..<Int.random(in: 1...8, using: &rng) { b[Int.random(in: 0..<b.count, using: &rng)] ^= UInt8(1 << Int.random(in: 0..<8, using: &rng)) }
        case "badWord":
            for _ in 0..<Int.random(in: 1...3, using: &rng) {
                // Mostly the header region, where the counts and sizes are.
                let limit = Bool.random(using: &rng) ? min(b.count - 4, 128) : b.count - 4
                let at = Int.random(in: 0...max(0, limit), using: &rng) & ~3
                let w = words.randomElement(using: &rng)!
                let big = Bool.random(using: &rng)
                for k in 0..<4 { b[at + k] = UInt8(truncatingIfNeeded: big ? w >> (24 - 8 * k) : w >> (8 * k)) }
            }
        case "duplicateChunk":
            let at = Int.random(in: 0..<b.count, using: &rng), n = Int.random(in: 1...min(64, b.count - at), using: &rng)
            b.insert(contentsOf: b[at..<(at + n)], at: at)
        default:   // zeroRun
            let at = Int.random(in: 0..<b.count, using: &rng), n = Int.random(in: 1...min(32, b.count - at), using: &rng)
            for k in at..<(at + n) { b[k] = 0 }
        }
        return Data(b)
    }
}

extension Checks {
    static let ioFuzz: [Check] = [
        Check("io.fuzz.trajectories") {
            // Binary trajectories (XTC compressed and small-uncompressed, TRR, DCD) plus the text ones without test
            // files (GRO, AMBER mdcrd): read or throw, never trap, hang or allocate wildly.
            let env = ProcessInfo.processInfo.environment
            let deep = env["VIBEVIEW_FUZZ"].flatMap(Int.init)
            let perFile = deep.map { $0 * 5 } ?? 20
            let verbose = deep != nil
            let dog = FuzzWatchdog(limit: env["VIBEVIEW_FUZZ_LIMIT"].flatMap(Double.init) ?? 30)
            defer { dog.stop() }
            let (m, big) = fuzzTrajectory(waters: 10, frames: 3)
            let (_, small) = fuzzTrajectory(waters: 2, frames: 2)   // 6 atoms: XTC stores them uncompressed
            let samples: [(String, Data, (Data) throws -> Void)] = [
                ("xtc", XTCFormat.write(big), { _ = try XTCFormat.read($0) }),
                ("xtc-small", XTCFormat.write(small), { _ = try XTCFormat.read($0) }),
                ("trr", TRRFormat.write(big), { _ = try TRRFormat.read($0) }),
                ("dcd", DCDFormat.write(big), { _ = try DCDFormat.read($0) }),
            ]
            var n = 0
            for (name, data, read) in samples {
                for k in 0..<perFile {
                    let kind = k % BinaryFuzz.kinds.count
                    let label = "\(name) case \(k) \(BinaryFuzz.kinds[kind])"
                    if verbose { print("FUZZ \(label)"); fflush(stdout) }
                    dog.begin(label)
                    let d = BinaryFuzz.mutate(data, kind: kind, seed: UInt64(truncatingIfNeeded: k &* 2654435761 &+ name.hashValueStable))
                    try? read(d)
                    _ = XTCFormat.atomCount(d); _ = TRRFormat.atomCount(d); _ = DCDFormat.atomCount(d)
                    n += 1
                }
            }
            // Text trajectories: GRO (one structure or frames) and AMBER mdcrd.
            let gro = GROFormat.write(m)
            var crd = "title\n"
            var line = ""
            for (i, v) in big.coordinates.enumerated() {
                line += String(format: "%8.3f", v)
                if (i + 1) % 10 == 0 || (i + 1) % (3 * big.atomCount) == 0 { crd += line + "\n"; line = "" }
            }
            for k in 0..<perFile {
                let kind = k % InputFuzz.kinds.count
                if verbose { print("FUZZ gro/mdcrd case \(k) \(InputFuzz.kinds[kind])"); fflush(stdout) }
                dog.begin("gro/mdcrd \(k)")
                _ = try? GROFormat.parse(InputFuzz.mutate(gro, kind: kind, seed: UInt64(k &+ 17)))
                _ = try? MolecularFileLoader.load(text: InputFuzz.mutate(gro, kind: kind, seed: UInt64(k &+ 29)), format: .gro)
                _ = try? AmberMdcrdFormat.read(InputFuzz.mutate(crd, kind: kind, seed: UInt64(k &+ 31)), atomCount: big.atomCount)
                n += 1
            }
            print("    \(n) trajectory cases")
        },
        Check("io.fuzz.parsers") {
            let env = ProcessInfo.processInfo.environment
            let deep = env["VIBEVIEW_FUZZ"].flatMap(Int.init)
            let perFile = deep ?? 3
            let start = env["VIBEVIEW_FUZZ_START"].flatMap(Int.init) ?? 0
            // VIBEVIEW_FUZZ_ONLY=1: just the case VIBEVIEW_FUZZ_START (to reproduce one), its input saved as fuzz-case.txt.
            let only = env["VIBEVIEW_FUZZ_ONLY"] == "1"
            let verbose = deep != nil
            let seedOffset = env["VIBEVIEW_FUZZ_SEED"].flatMap(Int.init) ?? 0
            let dog = FuzzWatchdog(limit: env["VIBEVIEW_FUZZ_LIMIT"].flatMap(Double.init) ?? 30)
            defer { dog.stop() }
            var n = 0, threw = 0, parsed = 0
            let corpus = InputFuzz.corpus()
            try expect(corpus.count > 100, "only \(corpus.count) test files found")
            for (name, text, f) in corpus {
                for m in 0..<perFile {
                    defer { n += 1 }
                    guard n >= start, !only || n == start else { continue }
                    let kind = m % InputFuzz.kinds.count
                    let seed = UInt64(truncatingIfNeeded: name.hashValueStable &+ m &* 7919 &+ seedOffset &* 1_000_003)
                    let label = "\(n) \(name) \(InputFuzz.kinds[kind]) seed=\(seed)"
                    if verbose { print("FUZZ \(label)"); fflush(stdout) }
                    dog.begin(label)
                    let mutated = InputFuzz.mutate(text, kind: kind, seed: seed)
                    if only { try? mutated.write(toFile: NSTemporaryDirectory() + "fuzz-case.txt", atomically: true, encoding: .utf8) }
                    if (try? MolecularFileLoader.load(text: mutated, format: f)) != nil { parsed += 1 } else { threw += 1 }
                    // The content sniffing path as well (what a dropped or pasted file goes through).
                    _ = try? MolecularFileLoader.load(text: mutated, fileName: (name as NSString).lastPathComponent)
                    _ = ClipboardStructure.classify(mutated)
                }
            }
            print("    \(n) cases: \(parsed) parsed, \(threw) rejected")
        },
    ]
}

private extension String {
    /// FNV-1a: stable across runs (Swift's hashValue is seeded per process).
    var hashValueStable: Int {
        var h: UInt64 = 0xcbf29ce484222325
        for b in utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return Int(truncatingIfNeeded: h)
    }
}

extension Checks {
    static let ioGaussianResave: [Check] = [
        Check("io.gaussianInput.comPreferred") {
            // Gaussian inputs are written as .com; .gjf (and .gau) are still read.
            try expect(MoleculeFileFormat.format(forExtension: "gjf") == .gaussianInput && MoleculeFileFormat.format(forExtension: "com") == .gaussianInput, "both read")
            try expect(MoleculeFileFormat.gaussianInput.fileExtensions.first == "gjf" && QCProgram.gaussian.inputExtension == "gjf", "written as .gjf")
            try expect(FileConversion.format(named: "gaussian") == .gaussianInput, "gaussian by name")
            let gjf = try MolecularFileLoader.load(url: testDataURL("io/input_water_optfreq.gjf"))
            try expect(gjf.format == .gaussianInput && !gjf.molecule.atoms.isEmpty, "a .gjf file still opens")
        },
        Check("io.gaussianInput.resaveKeepsSetup") {
            // Saving an opened input over itself keeps its route, sections and Link1 jobs; only the structure changes.
            for name in ["io/input_modredundant.gjf", "io/input_link1.gjf", "io/input_zmat_variables.gjf", "io/input_oniom.com", "io/input_gen_pcm.gjf"] {
                let text = try readText(testDataURL(name))
                let jobs = try GaussianInputReader.parse(text)
                guard var first = jobs.first else { throw CheckFailure(description: "no job in \(name)") }
                // Unchanged structure: the same input (a Z-matrix stays a Z-matrix).
                let same = GaussianInputWriter.write([first.replacingStructure(with: first.molecule)] + jobs.dropFirst())
                let back = try GaussianInputReader.parse(same)
                try expect(back.count == jobs.count && back[0].route == first.route && back[0].modRedundant == first.modRedundant
                           && back[0].extraSections == first.extraSections && (back[0].zMatrix == nil) == (first.zMatrix == nil), "\(name) unchanged")
                // Moved atom: new coordinates, same setup, Cartesian.
                var m = first.molecule
                guard !m.atoms.isEmpty else { continue }
                m.atoms[0].position += Vec3(0.25, 0, 0)
                first = first.replacingStructure(with: m)
                let moved = try GaussianInputReader.parse(GaussianInputWriter.write([first] + jobs.dropFirst()))
                try expect(moved.count == jobs.count, "\(name): Link1 jobs kept")
                try expect(moved[0].route == jobs[0].route && moved[0].link0 == jobs[0].link0 && moved[0].title == jobs[0].title, "\(name): route/Link 0/title kept")
                try expect(moved[0].modRedundant == jobs[0].modRedundant && moved[0].extraSections == jobs[0].extraSections, "\(name): sections kept")
                try expect(simd_distance(moved[0].molecule.atoms[0].position, m.atoms[0].position) < 1e-4, "\(name): moved atom saved")
                try expect(moved[0].chargeMultiplicities.first == jobs[0].chargeMultiplicities.first, "\(name): charge/multiplicity kept")
            }
        },
    ]
}
