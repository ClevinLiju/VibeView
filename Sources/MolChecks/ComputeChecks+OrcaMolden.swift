import Foundation
import MolCore
import MolIO
import MolBuild
import MolCompute

/// ORCA for live checks: `VIBEVIEW_ORCA`, then the program search (PATH, C:\ORCA*, …).
func checkLocateORCA() -> URL? {
    if let e = ProgramLocator.environmentValue("VIBEVIEW_ORCA"), !e.isEmpty, ProgramLocator.isExecutable(atPath: e) {
        return URL(fileURLWithPath: e)
    }
    return ProgramLocator.find("orca")
}

private func tempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

#if os(Windows)
/// Running processes whose command line contains `marker` (PowerShell/CIM; the check's own query is excluded).
private func processCount(commandLineContaining marker: String) -> Int {
    let p = Process()
    let root = ProgramLocator.environmentValue("SystemRoot") ?? "C:\\Windows"
    p.executableURL = URL(fileURLWithPath: root + "\\System32\\WindowsPowerShell\\v1.0\\powershell.exe")
    p.arguments = ["-NoProfile", "-NonInteractive", "-Command",
                   "@(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*\(marker)*' -and $_.Name -ne 'powershell.exe' }).Count"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    let d = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return Int(String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
}
#endif

extension Checks {
    static let computeOrcaMolden: [Check] = [
        Check("compute.orcaMolden.missingInputs") {
            let dir = try tempDir("vibeview-2mkl")
            defer { try? FileManager.default.removeItem(at: dir) }
            try expect(!OrcaMoldenConversion.hasWavefunction(baseName: "job", in: dir))
            try expect(OrcaMoldenConversion.moldenFileName(baseName: "job") == "job.molden.input")
            // A program that exits 0 and writes nothing stands in for orca_2mkl.
            let noop = CheckTool.echo
            // No .gbw: a clear notFound error, no process started.
            let e1 = computeAsyncError { _ = try await OrcaMoldenConversion.convert(baseName: "job", in: dir, tool: noop.executable) }
            guard case .notFound? = e1 as? ComputeError else { throw CheckFailure(description: "expected notFound, got \(String(describing: e1))") }
            // A .gbw but a tool that writes nothing: processFailed, not success.
            try Data([0, 1, 2]).write(to: dir.appendingPathComponent("job.gbw"))
            let e2 = computeAsyncError { _ = try await OrcaMoldenConversion.convert(baseName: "job", in: dir, tool: noop.executable) }
            guard case .processFailed? = e2 as? ComputeError else { throw CheckFailure(description: "expected processFailed, got \(String(describing: e2))") }
            // An orca without orca_2mkl next to it.
            let e3 = computeAsyncError { _ = try await OrcaMoldenConversion.convert(baseName: "job", in: dir, orca: dir.appendingPathComponent("orca.exe")) }
            guard case .notFound? = e3 as? ComputeError else { throw CheckFailure(description: "expected notFound for missing orca_2mkl, got \(String(describing: e3))") }
        },
        Check("compute.orcaMolden.locateTool") {
            // orca_2mkl(.exe) next to orca(.exe) is found; nothing else is.
            let dir = try tempDir("vibeview-2mkl-loc")
            defer { try? FileManager.default.removeItem(at: dir) }
            let ext = ProgramLocator.isWindows ? ".exe" : ""
            let orca = dir.appendingPathComponent("orca" + ext), tool = dir.appendingPathComponent("orca_2mkl" + ext)
            try Data("x".utf8).write(to: orca)
            try expect(OrcaMoldenConversion.locateTool(nextTo: orca) == nil, "no tool yet")
            try Data("x".utf8).write(to: tool)
            #if !os(Windows)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
            #endif
            let found = OrcaMoldenConversion.locateTool(nextTo: orca)
            try expect(found?.lastPathComponent.lowercased() == "orca_2mkl" + ext, "\(String(describing: found))")
        },
        Check("compute.orcaMolden.companionSkipsBinaryOnceLoaded") {
            // job.out + job.molden.input + job.gbw: orbitals come from the Molden file, the .gbw is "not needed".
            let dir = try tempDir("vibeview-2mkl-comp")
            defer { try? FileManager.default.removeItem(at: dir) }
            let src = testDataURL("io/orca")
            try FileManager.default.copyItem(at: src.appendingPathComponent("water_optfreq.molden.input"), to: dir.appendingPathComponent("job.molden.input"))
            try FileManager.default.copyItem(at: src.appendingPathComponent("water_optfreq.out"), to: dir.appendingPathComponent("job.out"))
            try Data([0, 1, 2]).write(to: dir.appendingPathComponent("job.gbw"))
            var loaded = try MolecularFileLoader.load(url: dir.appendingPathComponent("job.out"))
            let printed = loaded.wavefunction   // this output prints basis + MOs (OrcaOutputOrbitals); the Molden file still wins
            let report = CompanionFiles.merge(into: &loaded, primaryURL: dir.appendingPathComponent("job.out"))
            try expect(loaded.wavefunction != nil && loaded.wavefunction != printed, "\(report.map { "\($0.fileName) \($0.used) \($0.note)" })")
            let gbw = report.first { $0.fileName == "job.gbw" }
            try expect(gbw?.used == false && gbw?.note.hasPrefix("not needed") == true, "\(String(describing: gbw))")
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
            // Windows archives and installers: orca_6_1_0_win64_msmpi\orca.exe, ORCA_7.0.0\orca.exe.
            try expect(OrcaVersion.fromFolderName(URL(fileURLWithPath: "C:\\orca_6_1_0_win64_msmpi\\orca.exe")) == "6.1.0")
            try expect(OrcaVersion.fromFolderName(URL(fileURLWithPath: "C:\\Program Files\\ORCA_7.0.0\\orca.exe")) == "7.0.0")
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
        Check("compute.surff.relax") {
            // Input: SURFF with L-Opt, connectivity from VibeView's bonds (MolFile).
            let inp = SURFFRelax.input(charge: -1, multiplicity: 1)
            try expect(inp.hasPrefix("! SURFF L-Opt\n") && inp.contains("* MolFile -1 1 job.mol"), inp)
            try expect(inp.contains("MaxIter 1000") && !inp.contains("Convergence"), "default caps at 1000 cycles: \(inp)")
            let custom = SURFFRelax.input(charge: 0, multiplicity: 1, options: .init(optimizer: .opt, convergence: .tight, maxIterations: 5))
            try expect(custom.hasPrefix("! SURFF Opt\n") && custom.contains("MaxIter 5") && custom.contains("Convergence tight"), custom)
            let orcaDefault = SURFFRelax.input(charge: 0, multiplicity: 1, options: .init(maxIterations: nil))
            try expect(!orcaDefault.contains("%geom"), "nil cap leaves ORCA's default: \(orcaDefault)")
            try expect(SURFFRelax.converged("***        THE OPTIMIZATION HAS CONVERGED     ***") && !SURFFRelax.converged("The optimization has not yet converged"))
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
            let d = r.molecule.atoms[0].position - r.molecule.atoms[1].position
            let cc = (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()
            print(String(format: "    SURFF L-Opt %.2f s, C–C %.3f Å", r.seconds, cc))
            try expect(cc > 1.48 && cc < 1.58, "C–C \(cc)")
            try expect(r.molecule.bonds == m.bonds && r.molecule.atoms.map(\.atomicNumber) == m.atoms.map(\.atomicNumber), "topology kept")
            try expect(r.converged && r.directory == nil, "converged, temporary folder removed")
        },
        Check("compute.interruptibleWork") {
            // Auto-optimise runs SURFF through this, so an edit stops the run: the program is killed and nothing comes
            // back. Work that isn't stopped returns its result, and its errors come through.
            #if os(Windows)
            let n = 30 + Int.random(in: 0..<40)
            let marker = "-n \(n) -w 1003"   // an unusual ping, to find it in the process list
            let start = Date(), flip = start.addingTimeInterval(0.4)
            let ping = URL(fileURLWithPath: (ProgramLocator.environmentValue("SystemRoot") ?? "C:\\Windows") + "\\System32\\PING.EXE")
            let stopped: ProcessOutput? = try computeRunAsync(timeout: 15) {
                try await InterruptibleWork.run(stopWhen: { Date() >= flip }) {
                    try await ProgramRunner.run(executable: ping, arguments: ["-n", "\(n)", "-w", "1003", "127.0.0.1"])
                }
            }
            let took = Date().timeIntervalSince(start)
            try expect(stopped == nil, "a stopped run returned a result")
            try expect(took < 5, "took \(took) s")
            Thread.sleep(forTimeInterval: 0.5)
            try expect(processCount(commandLineContaining: marker) == 0, "the program is still running")
            #endif
            let done: Int? = try computeRunAsync(timeout: 15) { try await InterruptibleWork.run(stopWhen: { false }) { 42 } }
            try expect(done == 42, "\(String(describing: done))")
            let err = computeAsyncError { _ = try await InterruptibleWork.run(stopWhen: { false }) { () -> Int in throw ComputeError.timeout } }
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
        // Real ORCA run: water HF/STO-3G single point on 1 core, then orca_2mkl, then load with companions.
        Check("compute.orcaMolden.live") {
            guard let orca = checkLocateORCA() else { print("    SKIP (ORCA not installed)"); return }
            guard let tool = OrcaMoldenConversion.locateTool(nextTo: orca) else { throw CheckFailure(description: "orca_2mkl not next to \(orca.path)") }
            let dir = try tempDir("vibeview-orca-check")
            defer { try? FileManager.default.removeItem(at: dir) }
            let water = Molecule(atoms: [Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0.117)),
                                         Atom(id: 1, atomicNumber: 1, position: Vec3(0, 0.757, -0.469)),
                                         Atom(id: 2, atomicNumber: 1, position: Vec3(0, -0.757, -0.469))])
            var s = CalcSetup(molecule: water, program: .orca)
            s.jobType = .energy; s.method = "HF"; s.basis = "STO-3G"; s.nprocs = 1; s.memoryMB = 1024
            try s.inputText(molecule: water).write(to: dir.appendingPathComponent("job.inp"), atomically: true, encoding: .utf8)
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
            let loaded = try MolecularFileLoader.loadWithCompanions(url: dir.appendingPathComponent("job.out"))
            try expect(loaded.companions.contains { $0.fileName == "job.molden.input" && $0.used }, "companions \(loaded.companions.map { "\($0.fileName) \($0.used) \($0.note)" })")
            guard let wf = loaded.file.wavefunction else { throw CheckFailure(description: "no wavefunction after conversion") }
            try expect(wf.alpha.orbitalCount == 7 && wf.alpha.basisCount == 7, "MOs \(wf.alpha.orbitalCount) basis \(wf.alpha.basisCount)")
        },
    ]

    /// Stopping whole process trees, the managed xtb folder and XTBPATH.
    static let computeProcessTree: [Check] = [
        Check("compute.processTree.cancelKillsOrphanedGrandchild") {
            #if os(Windows)
            // outer.bat starts an intermediate cmd that launches a ping and exits at once, so the ping's parent is gone
            // (taskkill /T can no longer reach it) while it still holds the output pipe. Cancelling must stop it.
            let dir = try tempDir("vibeview-tree")
            defer { try? FileManager.default.removeItem(at: dir) }
            let n = 40 + Int.random(in: 0..<50)   // unique ping count = marker in the command line
            let marker = "-n \(n) -w 1001"
            let bat = "@echo off\r\necho begin\r\ncmd /d /c start \"\" /b %SystemRoot%\\System32\\ping.exe \(marker) 127.0.0.1\r\n%SystemRoot%\\System32\\ping.exe -n 60 127.0.0.1 >nul\r\necho never\r\n"
            try bat.write(to: dir.appendingPathComponent("outer.bat"), atomically: true, encoding: .utf8)
            let cmd = URL(fileURLWithPath: (ProgramLocator.environmentValue("ComSpec") ?? "C:\\Windows\\System32\\cmd.exe"))
            let task = Task.detached {
                try await ProgramRunner.run(executable: cmd, arguments: ["/d", "/c", ProgramLocator.nativePath(dir.appendingPathComponent("outer.bat"))], workingDirectory: dir, throwOnFailure: false)
            }
            Thread.sleep(forTimeInterval: 2.0)
            let before = processCount(commandLineContaining: marker)
            try expect(before >= 1, "the orphaned ping did not start (\(before))")
            let t0 = Date()   // (counting the processes above can take many seconds on a busy computer)
            task.cancel()
            let e = computeAsyncError(timeout: 20) { _ = try await task.value }
            let took = Date().timeIntervalSince(t0)
            guard case .cancelled? = e as? ComputeError else { throw CheckFailure(description: "expected cancelled, got \(String(describing: e))") }
            try expect(took < 12, String(format: "cancel took %.1f s (pipe held open?)", took))
            Thread.sleep(forTimeInterval: 0.5)
            let after = processCount(commandLineContaining: marker)
            try expect(after == 0, "\(after) process(es) with '\(marker)' still running after cancel")
            print(String(format: "    orphan ping stopped; run ended %.1f s after the cancel", took))
            #else
            print("    SKIP (Windows job objects)")
            #endif
        },
        Check("compute.processTree.normalExitIsNotHeldByLeftovers") {
            #if os(Windows)
            // A program that exits normally but leaves a helper running: the result arrives promptly and the helper is
            // stopped with the job (KILL_ON_JOB_CLOSE).
            let dir = try tempDir("vibeview-tree2")
            defer { try? FileManager.default.removeItem(at: dir) }
            let n = 100 + Int.random(in: 0..<50)
            let marker = "-n \(n) -w 1002"
            let bat = "@echo off\r\necho begin\r\nstart \"\" /b %SystemRoot%\\System32\\ping.exe \(marker) 127.0.0.1\r\necho done\r\n"
            try bat.write(to: dir.appendingPathComponent("leave.bat"), atomically: true, encoding: .utf8)
            let cmd = URL(fileURLWithPath: (ProgramLocator.environmentValue("ComSpec") ?? "C:\\Windows\\System32\\cmd.exe"))
            let t0 = Date()
            let r = try computeRunAsync(timeout: 40) {
                try await ProgramRunner.run(executable: cmd, arguments: ["/d", "/c", ProgramLocator.nativePath(dir.appendingPathComponent("leave.bat"))], workingDirectory: dir, throwOnFailure: false)
            }
            let took = Date().timeIntervalSince(t0)
            try expect(r.stdout.contains("begin") && r.stdout.contains("done"), "stdout: \(r.stdout) stderr: \(r.stderr)")
            try expect(took < 10, String(format: "result took %.1f s", took))
            Thread.sleep(forTimeInterval: 0.5)
            let left = processCount(commandLineContaining: marker)
            try expect(left == 0, "\(left) leftover helper(s) still running")
            #else
            print("    SKIP (Windows job objects)")
            #endif
        },
        Check("compute.managedXTB.searchedAndXTBPATH") {
            let root = try tempDir("vibeview-managed")
            defer { try? FileManager.default.removeItem(at: root) }
            ProgramLocator.managedDirectoryOverride = root
            defer { ProgramLocator.managedDirectoryOverride = nil }
            try expect(ProgramLocator.managedDirectory.standardizedFileURL.path == root.standardizedFileURL.path, ProgramLocator.managedDirectory.path)
            let bin = root.appendingPathComponent("xtb/bin", isDirectory: true)
            let share = root.appendingPathComponent("xtb/share/xtb", isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: share, withIntermediateDirectories: true)
            let exe = bin.appendingPathComponent(ProgramLocator.isWindows ? "xtb.exe" : "xtb")
            try Data("x".utf8).write(to: exe)
            #if !os(Windows)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
            #endif
            let dirs = ProgramLocator.searchDirectories(for: "xtb").map { $0.replacingOccurrences(of: "\\", with: "/").lowercased() }
            let want = bin.path.replacingOccurrences(of: "\\", with: "/").lowercased()
            try expect(dirs.contains { $0.hasSuffix(want.split(separator: ":").last.map(String.init) ?? want) }, "managed bin not searched: \(dirs.suffix(5))")
            // No parameter files yet: no XTBPATH; with them: XTBPATH points at share/xtb, unless the user set one.
            var base = ProcessInfo.processInfo.environment
            ProgramLocator.setEnvironmentValue(nil, forKey: "XTBPATH", in: &base)
            func env() -> [String: String] { XTBRunner.environment(for: exe, settings: XTBSettings(), base: base) }
            try expect(ProgramLocator.environmentValue("XTBPATH", in: env()) == nil)
            try Data("p".utf8).write(to: share.appendingPathComponent("param_gfn2-xtb.txt"))
            let x = ProgramLocator.environmentValue("XTBPATH", in: env()) ?? ""
            try expect(x.replacingOccurrences(of: "\\", with: "/").lowercased().hasSuffix("xtb/share/xtb"), x)
            #if os(Windows)
            try expect(!x.hasPrefix("/") && !x.contains("/"), "native path: \(x)")
            #endif
            ProgramLocator.setEnvironmentValue("C:\\mine", forKey: "XTBPATH", in: &base)
            try expect(ProgramLocator.environmentValue("XTBPATH", in: env()) == "C:\\mine", "user XTBPATH kept")
        },
    ]
}
