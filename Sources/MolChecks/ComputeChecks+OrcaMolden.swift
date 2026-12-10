import Foundation
import MolCore
import MolIO
import MolBuild
import MolCompute
import simd

/// ORCA for live checks: `VIBEVIEW_ORCA`, then PATH, then ~/Library/orca*/orca and /Applications/orca*/orca.
private func checkLocateORCA() -> URL? {
    let fm = FileManager.default
    var c: [String] = []
    if let e = ProcessInfo.processInfo.environment["VIBEVIEW_ORCA"], !e.isEmpty { c.append(e) }
    for d in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") { c.append("\(d)/orca") }
    for parent in [NSHomeDirectory() + "/Library", "/Applications", "/opt"] {
        let names = ((try? fm.contentsOfDirectory(atPath: parent)) ?? []).filter { $0.lowercased().hasPrefix("orca") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        c += names.map { "\(parent)/\($0)/orca" }
    }
    return c.first { p in var dir: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &dir) && !dir.boolValue && fm.isExecutableFile(atPath: p) }
        .map { URL(fileURLWithPath: $0) }
}

extension Checks {
    static let computeOrcaMolden: [Check] = [
        Check("compute.orcaMolden.missingInputs") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-2mkl-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try expect(!OrcaMoldenConversion.hasWavefunction(baseName: "job", in: dir))
            try expect(OrcaMoldenConversion.moldenFileName(baseName: "job") == "job.molden.input")
            // No .gbw: a clear notFound error, no process started.
            let e1 = computeRunAsyncError { _ = try await OrcaMoldenConversion.convert(baseName: "job", in: dir, tool: URL(fileURLWithPath: "/usr/bin/true")) }
            guard case .notFound? = e1 as? ComputeError else { throw CheckFailure(description: "expected notFound, got \(String(describing: e1))") }
            // A .gbw but a tool that writes nothing: processFailed, not success.
            try Data([0, 1, 2]).write(to: dir.appendingPathComponent("job.gbw"))
            let e2 = computeRunAsyncError { _ = try await OrcaMoldenConversion.convert(baseName: "job", in: dir, tool: URL(fileURLWithPath: "/usr/bin/true")) }
            guard case .processFailed? = e2 as? ComputeError else { throw CheckFailure(description: "expected processFailed, got \(String(describing: e2))") }
            // A tool that is not there.
            let e3 = computeRunAsyncError { _ = try await OrcaMoldenConversion.convert(baseName: "job", in: dir, orca: dir.appendingPathComponent("orca")) }
            guard case .notFound? = e3 as? ComputeError else { throw CheckFailure(description: "expected notFound for missing orca_2mkl, got \(String(describing: e3))") }
        },
        Check("compute.orcaVersion.parse") {
            try expect(OrcaVersion.parse("                         Program Version 7.0.0  -  RELEASE   -\n") == "7.0.0")
            try expect(OrcaVersion.parse(try readText(testDataURL("io/orca/water_optfreq.out"))) == "6.1.1")
            try expect(OrcaVersion.parse(try readText(testDataURL("io/orca/water_iefpcm_orca7.out"))) == "7.0.0")
            try expect(OrcaVersion.parse("no banner") == nil && OrcaVersion.parse("Program Version -") == nil)
            try expect(OrcaVersion.major("7.0.0") == 7 && OrcaVersion.major("6.1.1") == 6 && OrcaVersion.major("x") == nil)
            try expect(OrcaVersion.fromFolderName(URL(fileURLWithPath: "/Users/a/Library/orca_7_0_0/orca")) == "7.0.0")
            try expect(OrcaVersion.fromFolderName(URL(fileURLWithPath: "/Users/a/Library/orca_6_1_1/orca")) == "6.1.1")
            try expect(OrcaVersion.fromFolderName(URL(fileURLWithPath: "/opt/homebrew/bin/orca")) == nil)
            try expect(OrcaVersion.fromFolderName(URL(fileURLWithPath: "/opt/orca_latest/orca")) == nil)
        },
        Check("compute.surff.relax") {
            // Input: SURFF with L-Opt, connectivity from VibeView's bonds (MolFile).
            let inp = SURFFRelax.input(charge: -1, multiplicity: 1)
            try expect(inp.hasPrefix("! SURFF L-Opt\n") && inp.contains("* MolFile -1 1 job.mol"), inp)
            try expect(inp.contains("MaxIter 1000") && !inp.contains("Convergence"), "default caps at 1000 cycles: \(inp)")
            let custom = SURFFRelax.input(charge: 0, multiplicity: 1, options: .init(optimizer: .opt, convergence: .tight, maxIterations: 5))
            try expect(custom.hasPrefix("! SURFF Opt\n") && custom.contains("MaxIter 5") && custom.contains("Convergence tight"), custom)
            let orcaDefault = SURFFRelax.input(charge: 0, multiplicity: 1, options: .init(maxIterations: nil))
            try expect(!orcaDefault.contains("%geom"), "nil cap leaves ORCA's default: \(orcaDefault)")
            guard let orca = checkLocateORCA(),
                  let v = try computeRunAsync(timeout: 30, { await OrcaVersion.detect(orca: orca) }), (OrcaVersion.major(v) ?? 0) >= 7 else {
                print("    SKIP live run (ORCA 7 not installed)"); return
            }
            // Ethanol with C–C squeezed to 1.30 Å relaxes to a normal C–C single bond; atoms and bonds keep their order.
            var m = Molecule(atoms: [
                Atom(id: 0, atomicNumber: 6, position: Vec3(-1.0, 0, 0)), Atom(id: 1, atomicNumber: 6, position: Vec3(0.3, 0, 0)),
                Atom(id: 2, atomicNumber: 8, position: Vec3(1.0, 1.2, 0)), Atom(id: 3, atomicNumber: 1, position: Vec3(-1.4, 1.0, 0)),
                Atom(id: 4, atomicNumber: 1, position: Vec3(-1.4, -0.5, 0.87)), Atom(id: 5, atomicNumber: 1, position: Vec3(-1.4, -0.5, -0.87)),
                Atom(id: 6, atomicNumber: 1, position: Vec3(0.6, -0.5, 0.9)), Atom(id: 7, atomicNumber: 1, position: Vec3(0.6, -0.5, -0.9)),
                Atom(id: 8, atomicNumber: 1, position: Vec3(1.9, 1.0, 0))])
            m.perceiveBonds()
            let mol = m
            let r = try computeRunAsync(timeout: 120) { try await SURFFRelax.relax(mol, orca: orca) }
            let cc = simd_length(r.molecule.atoms[0].position - r.molecule.atoms[1].position)
            print(String(format: "    SURFF L-Opt %.2f s, C–C %.3f Å, E %@", r.seconds, cc, r.energy.map { String($0) } ?? "nil"))
            try expect(cc > 1.48 && cc < 1.58, "C–C \(cc)")
            try expect(r.molecule.bonds == m.bonds && r.molecule.atoms.map(\.atomicNumber) == m.atoms.map(\.atomicNumber), "topology kept")
            try expect(r.converged && r.directory == nil, "converged, temporary folder removed")
            // A run folder: kept when asked to, deleted after convergence otherwise.
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-surff-check-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: base) }
            let keepDir = base.appendingPathComponent("keep"), dropDir = base.appendingPathComponent("drop")
            let k = try computeRunAsync(timeout: 120) { try await SURFFRelax.relax(mol, orca: orca, directory: keepDir, deleteIfConverged: false) }
            let files = (try? FileManager.default.contentsOfDirectory(atPath: keepDir.path)) ?? []
            try expect(k.directory == keepDir && ["job.inp", "job.mol", "job.out", "job.xyz"].allSatisfy(files.contains), "kept: \(files.sorted())")
            try expect(files.contains { $0.hasSuffix(".surff.tmp") }, "SURFF topology file kept")
            let d = try computeRunAsync(timeout: 120) { try await SURFFRelax.relax(mol, orca: orca, directory: dropDir, deleteIfConverged: true) }
            try expect(d.converged && d.directory == nil && !FileManager.default.fileExists(atPath: dropDir.path), "converged run deleted")
            try expect(SURFFRelax.converged("***        THE OPTIMIZATION HAS CONVERGED     ***") && !SURFFRelax.converged("The optimization has not yet converged"))
        },
        // `orca --version` on the installed ORCA: a version comes back, from the banner.
        Check("compute.orcaVersion.live") {
            guard let orca = checkLocateORCA() else { print("    SKIP (ORCA not installed)"); return }
            let t0 = Date()
            let v = try computeRunAsync(timeout: 30) { await OrcaVersion.detect(orca: orca) }
            print(String(format: "    %@ → %@ in %.2f s", orca.path, v ?? "nil", Date().timeIntervalSince(t0)))
            guard let v, let major = OrcaVersion.major(v) else { throw CheckFailure(description: "no version for \(orca.path)") }
            try expect(major >= 5, "version \(v)")
            let again = try computeRunAsync(timeout: 5) { await OrcaVersion.detect(orca: orca) }
            try expect(again == v, "cached")
        },
        // Real ORCA run: water HF/STO-3G single point on 1 core, then orca_2mkl, then load with companions.
        Check("compute.orcaMolden.live") {
            guard let orca = checkLocateORCA() else { print("    SKIP (ORCA not installed)"); return }
            guard let tool = OrcaMoldenConversion.locateTool(nextTo: orca) else { throw CheckFailure(description: "orca_2mkl not next to \(orca.path)") }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-orca-check-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let water = Molecule(atoms: [Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0.117)),
                                         Atom(id: 1, atomicNumber: 1, position: Vec3(0, 0.757, -0.469)),
                                         Atom(id: 2, atomicNumber: 1, position: Vec3(0, -0.757, -0.469))])
            var s = CalcSetup(molecule: water, program: .orca)
            s.jobType = .energy; s.method = "HF"; s.basis = "STO-3G"; s.nprocs = 1; s.memoryMB = 1024
            let input = s.inputText(molecule: water)
            try input.write(to: dir.appendingPathComponent("job.inp"), atomically: true, encoding: .utf8)
            let t0 = Date()
            let run = try computeRunAsync(timeout: 180) {
                try await ProgramRunner.run(executable: orca, arguments: ["job.inp"], workingDirectory: dir, timeout: 170, throwOnFailure: false)
            }
            try run.stdout.write(to: dir.appendingPathComponent("job.out"), atomically: true, encoding: .utf8)
            print(String(format: "    orca %.1f s, exit %d", Date().timeIntervalSince(t0), run.exitCode))
            try expect(run.stdout.contains("ORCA TERMINATED NORMALLY"), "ORCA did not terminate normally:\n" + String(run.stdout.suffix(800)) + run.stderr)
            try expect(OrcaMoldenConversion.hasWavefunction(baseName: "job", in: dir), "no job.gbw")
            let out = try computeRunAsync(timeout: 60) { try await OrcaMoldenConversion.convert(baseName: "job", in: dir, tool: tool) }
            try expect(out.moldenURL.lastPathComponent == "job.molden.input" && FileManager.default.fileExists(atPath: out.moldenURL.path))
            print("    \(out.commandLine) → \(out.moldenURL.lastPathComponent)")
            let loaded = try MolecularFileLoader.loadWithCompanions(url: dir.appendingPathComponent("job.out"))
            try expect(loaded.companions.contains { $0.fileName == "job.molden.input" && $0.used }, "companions \(loaded.companions.map { "\($0.fileName) \($0.used) \($0.note)" })")
            guard let wf = loaded.file.wavefunction else { throw CheckFailure(description: "no wavefunction after conversion") }
            // Water / STO-3G: 7 basis functions, 7 MOs, 5 doubly occupied.
            try expect(wf.alpha.orbitalCount == 7 && wf.alpha.basisCount == 7, "MOs \(wf.alpha.orbitalCount) basis \(wf.alpha.basisCount)")
            try expect(wf.homoIndex == 4, "HOMO \(String(describing: wf.homoIndex))")
            if let e = loaded.file.result?.extras?.finalEnergy { try expect(abs(e + 74.96) < 0.02, "E \(e)") }
        },
        Check("compute.interruptibleWork") {
            // Auto-optimise runs SURFF through this, so an edit stops the run: the program is killed and nothing comes
            // back. Work that isn't stopped returns its result, and its errors come through.
            let tag = "31.\(Int.random(in: 100...999))"   // an unusual duration, to find this sleep in the process list
            let start = Date(), flip = start.addingTimeInterval(0.4)
            let stopped: ProcessOutput? = try computeRunAsync(timeout: 15) {
                try await InterruptibleWork.run(stopWhen: { Date() >= flip }) {
                    try await ProgramRunner.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: [tag])
                }
            }
            let took = Date().timeIntervalSince(start)
            try expect(stopped == nil, "a stopped run returned a result")
            try expect(took < 5, "took \(took) s")
            let pgrep = Process()
            pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            pgrep.arguments = ["-f", "sleep \(tag)"]
            pgrep.standardOutput = FileHandle.nullDevice
            try pgrep.run(); pgrep.waitUntilExit()
            try expect(pgrep.terminationStatus == 1, "the program is still running")
            let done: Int? = try computeRunAsync(timeout: 15) { try await InterruptibleWork.run(stopWhen: { false }) { 42 } }
            try expect(done == 42, "\(String(describing: done))")
            let err = computeRunAsyncError { _ = try await InterruptibleWork.run(stopWhen: { false }) { () -> Int in throw ComputeError.timeout } }
            try expect((err as? ComputeError) == .timeout, "\(String(describing: err))")
        },
        Check("compute.surff.retryPolicy") {
            // After SURFF fails on a structure, auto-optimise relaxes that structure with UFF (its positions keep
            // changing) and tries SURFF again after the next structural edit; after three failures in a row it stays
            // with UFF.
            let m = Molecule(atoms: [Atom(id: 0, atomicNumber: 6, position: Vec3(0, 0, 0)), Atom(id: 1, atomicNumber: 8, position: Vec3(1.2, 0, 0))],
                             bonds: [Bond(0, 1, order: .double)])
            var p = SURFFRetry()
            try expect(p.shouldTry(m), "fresh")
            p.failed(m)
            try expect(!p.shouldTry(m), "same structure after a failure")
            var moved = m; moved.atoms[1].position = Vec3(1.3, 0.1, 0)
            try expect(!p.shouldTry(moved), "only the positions changed (UFF relaxing it)")
            var sulfur = m; sulfur.atoms[1].atomicNumber = 16
            try expect(p.shouldTry(sulfur), "element changed")
            var single = m; single.bonds[0].order = .single
            try expect(p.shouldTry(single), "bond order changed")
            var anion = m; anion.charge = -1
            try expect(p.shouldTry(anion), "charge changed")
            p.failed(sulfur); p.failed(anion)
            var silicon = m; silicon.atoms[0].atomicNumber = 14
            try expect(!p.shouldTry(silicon), "three failures in a row: UFF from then on")
            var q = SURFFRetry()
            q.failed(m); q.failed(sulfur); q.succeeded()
            try expect(q.shouldTry(m) && q.shouldTry(sulfur), "a success clears the failures")
        },
    ]
}

private func computeRunAsyncError(_ op: @escaping @Sendable () async throws -> Void) -> Error? {
    do { try computeRunAsync(timeout: 30, op); return nil } catch { return error }
}
