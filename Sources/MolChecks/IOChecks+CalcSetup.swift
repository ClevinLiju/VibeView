import Foundation
import MolCore
import MolIO

// Inputs written by the calculation setup model (CalcSetup).

fileprivate func lcFixture(_ name: String) throws -> String { try readText(testDataURL("io/" + name)) }

fileprivate func lcThrows(_ label: String, _ body: () throws -> Void) throws {
    do { try body() } catch is MolIOError { return } catch { throw CheckFailure(description: "\(label): non-MolIOError \(error)") }
    throw CheckFailure(description: "expected a throw: \(label)")
}

fileprivate func lcWater() -> Molecule {
    Molecule(atoms: [Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0.117)),
                     Atom(id: 1, atomicNumber: 1, position: Vec3(0, 0.757, -0.469)),
                     Atom(id: 2, atomicNumber: 1, position: Vec3(0, -0.757, -0.469))], title: "water")
}

extension Checks {
    static let ioCalcSetup: [Check] = [
        Check("io.safety.referencedPaths") {
            let local = ["C:\\a\\b.xyz", "c:/a", "b.xyz", "..\\b.xyz", "\\a\\b", "\\\\wsl.localhost\\Ubuntu\\a", "//wsl$/Ubuntu/a", "\\\\?\\C:\\a", ""]
            for p in local { try expect(ReferencedPath.networkHost(p) == nil, "\(p) is local") }
            let far = ["\\\\h\\s\\x", "//h/s/x", "/\\h/s", "\\\\?\\UNC\\h\\s", "//?/unc/h/s", "\\??\\UNC\\h\\s", " \\\\H\\s"]
            for p in far { try expect(ReferencedPath.networkHost(p) == "h", "\(p) leads to h") }
            for p in ["\\\\wsl.localhost.evil.org\\s", "\\\\wsl.localhost@80\\s", "\\\\.\\pipe\\x", "\\\\?\\GLOBALROOT\\x", "//wsl$/u/../../h/s/x"] {
                try expect(!ReferencedPath.isTrusted(p, namedBy: "C:\\a"), "\(p) must be asked about")
            }
            try expect(ReferencedPath.isTrusted("//h/s/x", namedBy: "\\\\H\\t\\y"), "same server")
            try expect(!ReferencedPath.isTrusted("//h/s/x", namedBy: "\\\\other\\t\\y"), "another server")
        },
        Check("io.safety.orcaXyzfile") {
            let t0 = Date()
            do {
                _ = try OrcaInputFile.parse("! HF\n* xyzfile 0 1 \\\\192.0.2.1\\s\\x.xyz\n", baseDirectory: FileManager.default.temporaryDirectory)
                try expect(false, "should be refused")
            } catch is MolIOError {}
            try expect(Date().timeIntervalSince(t0) < 1, "the server was contacted")
        },
        Check("io.safety.inputPrograms") {
            func f(_ t: String, _ p: QCProgram) -> [String] { InputPrograms.found(in: t, program: p) }
            try expect(f("%chk=a\n#p opt\n external=\"x.bat\"\n\nt\n\n0 1\n", .gaussian) == ["External"], "External")
            try expect(f("%Subst L302 C:\\x\n# hf\n\nt\n", .gaussian) == ["%Subst"], "Subst")
            try expect(f("#p b3lyp/6-31g(d) opt\n\nexternal field study\n\n0 1\n", .gaussian).isEmpty, "a title is not a keyword")
            try expect(f("! ExtOpt\n%method\n ProgExt \"x\"\nend\n", .orca) == ["ExtOpt", "ProgExt"], "ORCA")
            try expect(f("! B3LYP def2-SVP Opt\n", .orca).isEmpty, "plain ORCA")
            try expect(f("job.xyz --opt --driver x.exe", .xtb) == ["--driver"] && f("job.xyz --opt tight", .xtb).isEmpty, "xtb")
        },
        Check("io.safety.networkPaths") {
            func n(_ t: String) -> [String] { ReferencedPath.networkPaths(in: t) }
            try expect(n("%oldchk=\\\\h\\s\\x.chk\n# hf\n") == ["\\\\h\\s\\x.chk"], "%oldchk")
            try expect(n("%rwf=a,2GB,//h/s/b\n@\\\\h\\s\\geom.txt\n").count == 2, "%rwf and @file")
            try expect(n("%moinp \"//h/s/x.gbw\"\n") == ["//h/s/x.gbw"], "%moinp")
            for t in ["#p mp2/cc-pvtz//b3lyp/6-31g(d) opt", "%chk=C:\\a\\b.chk", "// a title", "@/home/x.txt", "\\\\wsl$\\Ubuntu\\x"] { try expect(n(t).isEmpty, t) }
        },
        Check("io.calcsetup.convertMatchesSheet") {
            // Convert To / `convert` / Save As write program inputs exactly as the Calculation Setup sheet would, with
            // what the app remembers from it (installed as `CalcSetup.rememberedDefaults`).
            let saved = CalcSetup.rememberedDefaults
            defer { CalcSetup.rememberedDefaults = saved }
            CalcSetup.rememberedDefaults = { s in
                if s.program == .orca { s.method = "PBE0"; s.basis = "def2-TZVP" }
                s.nprocs = 8; s.memoryMB = 16384
            }
            let m = lcWater()
            for (format, program) in [(MoleculeFileFormat.gaussianInput, QCProgram.gaussian), (.orcaInput, .orca), (.qchemInput, .qchem)] {
                let written = try MolecularFileLoader.write(m, format: format)
                try expect(written == CalcSetup.forFile(molecule: m, program: program).inputText(molecule: m), "\(program): same as the sheet")
            }
            let orca = try MolecularFileLoader.write(m, format: .orcaInput)
            try expect(orca.contains("PBE0") && orca.contains("def2-TZVP") && orca.contains("%pal nprocs 8 end") && orca.contains("%maxcore 2048"), orca)
            let gau = try MolecularFileLoader.write(m, format: .gaussianInput)
            try expect(gau.contains("%nprocshared=8") && gau.contains("%mem=16GB"), gau)
            try expect(try GaussianInputReader.parse(gau).first?.molecule.atoms.count == 3, "reads back")
        },
        Check("io.calcsetup.memoryText") {
            try expect(CalcSetup.parseMemoryMB("4GB") == 4096 && CalcSetup.parseMemoryMB("512MB") == 512, "memory")
            try expect(CalcSetup.parseMemoryMB("9223372036854775807GB") == nil, "overflowing memory")
        },
        Check("io.calcsetup.gaussianRoundTrip") {
            // The Calculation Setup sheet's Gaussian input reads back with its Link 0, route and coordinates.
            var s = CalcSetup(molecule: lcWater(), program: .gaussian)
            s.jobType = .optFreq; s.method = "B3LYP"; s.basis = "6-31G(d)"
            s.dispersion = .d3bj
            s.solvation = .smd("Water")
            s.nprocs = 4; s.memoryMB = 4000; s.checkpoint = "w"
            let text = s.inputText(molecule: lcWater())
            let jobs = try GaussianInputReader.parse(text)
            try expect(jobs.count == 1, text)
            let j = jobs[0]
            try expect(j.link0.nprocShared == 4 && j.link0.checkpoint == "w.chk" && j.link0.memory?.lowercased() == "4000mb", "\(j.link0)")
            let r = j.route.text.lowercased()
            for k in ["b3lyp/6-31g(d)", "opt", "freq", "gd3bj", "smd", "water"] { try expect(r.contains(k), "route lacks \(k): \(r)") }
            try expect(j.molecule.atoms.count == 3)
            try expectClose(j.molecule.atoms[1].position.y, 0.757, tol: 1e-6)
            // A relaxed scan: one ModRedundant line read back.
            var sc = CalcSetup(molecule: lcWater(), program: .gaussian)
            sc.jobType = .scan; sc.method = "HF"; sc.basis = "STO-3G"
            sc.scanCoordinates = [ScanCoordinate(kind: .bond, atoms: [1, 2], steps: 4, stepSize: 0.1)]
            let t2 = sc.inputText(molecule: lcWater())
            try expect(t2.lowercased().contains("modredundant") && t2.contains("B 1 2 S 4"), t2)
            try expect(try GaussianInputReader.parse(t2)[0].modRedundant.count == 1, t2)
        },
    ]
}

extension Optional {
    fileprivate func unwrapLC(_ what: String) throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing \(what)") }
        return v
    }
}
