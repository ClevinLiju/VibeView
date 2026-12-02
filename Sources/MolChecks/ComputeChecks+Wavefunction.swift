import Foundation
import MolCore
import MolIO
import MolBuild
import MolAnalysis
import MolCompute

// "Compute Wavefunction": xtb --molden command line, the xtb-style Molden fixture (reader conventions + electron
// count), a stand-in xtb run end to end, and the ORCA single-point preset.

private func water() -> Molecule {
    Molecule(atoms: [Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0.150)),
                     Atom(id: 1, atomicNumber: 1, position: Vec3(0, 0.758, -0.486)),
                     Atom(id: 2, atomicNumber: 1, position: Vec3(0, -0.758, -0.486))])
}

private func fixtureText() throws -> String {
    try String(contentsOf: testDataURL("analysis/water_xtbstyle.molden"), encoding: .utf8)
}

extension Checks {
    static let computeWavefunction: [Check] = [
        Check("compute.wavefunction.xtbArguments") {
            var m = water()
            let a = WavefunctionCompute.xtbSettings(molecule: m, threads: 2).arguments(molecule: m)
            print("    xtb " + a.joined(separator: " "))
            try expect(a == ["input.xyz", "--gfn", "2", "--chrg", "0", "--uhf", "0", "-P", "2", "--molden"], "\(a)")
            // Doublet cation: charge +1, multiplicity 2 -> --uhf 1; the settings validate.
            m.charge = 1; m.multiplicity = 2
            let s = WavefunctionCompute.xtbSettings(molecule: m)
            let b = s.arguments(molecule: m)
            try expect(b.contains("--molden") && !b.contains("--opt"), "\(b)")
            let i = b.firstIndex(of: "--uhf")!, c = b.firstIndex(of: "--chrg")!
            try expect(b[i + 1] == "1" && b[c + 1] == "1", "\(b)")
            try expect(s.validationErrors(molecule: m).isEmpty, "\(s.validationErrors(molecule: m))")
            // Triplet O2: --uhf 2.
            let o2 = Molecule(atoms: [Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0)), Atom(id: 1, atomicNumber: 8, position: Vec3(0, 0, 1.21))],
                              bonds: [], charge: 0, multiplicity: 3, title: "O2")
            let c3 = WavefunctionCompute.xtbSettings(molecule: o2).arguments(molecule: o2)
            try expect(c3[c3.firstIndex(of: "--uhf")! + 1] == "2", "\(c3)")
            // Inconsistent multiplicity is reported.
            m.multiplicity = 1
            try expect(!WavefunctionCompute.xtbSettings(molecule: m).validationErrors(molecule: m).isEmpty)
        },
        Check("compute.wavefunction.xtbMoldenFixture") {
            // Fixture: water RHF/STO-3G orbitals (from the ORCA fixture water_sto3g.molden) rewritten the way xtb
            // writes its molden.input: [Molden Format] header, Fortran D exponents, no [5D] flags, coefficients
            // for *normalized* primitives, valence orbitals only (the O 1s core MO dropped -> 8 electrons).
            let text = try fixtureText()
            let x = try XTBMoldenWavefunction.load(text: text)
            let wf = x.wavefunction
            let n = x.integratedElectrons ?? .nan
            print(String(format: "    nbf=%d MOs=%d occ=%.3f ∫ρ=%.5f normalizedPrimitives=%@ eV->Eh=%@", wf.basis.functionCount,
                         wf.alpha.orbitalCount, x.fileElectrons, n, "\(x.normalizedPrimitives)", "\(x.energiesConvertedFromEV)"))
            try expect(wf.basis.functionCount == 7 && wf.alpha.orbitalCount == 6, "basis/MO count")
            try expect(wf.alphaElectrons == 4 && wf.betaElectrons == 4, "electrons \(wf.alphaElectrons)/\(wf.betaElectrons)")
            try expect(abs(x.fileElectrons - 8) < 1e-9)
            try expect(abs(n - 8) < 2e-3, "∫ρ = \(n)")
            try expect(x.normalizedPrimitives, "convention not detected")
            try expect(!x.energiesConvertedFromEV && x.warnings.isEmpty, "\(x.warnings)")
            try expect(x.orbitals.count == 6 && x.orbitals.filter(\.occupied).count == 4)
            try expectClose(x.orbitals[3].energy, -0.3926170969, tol: 1e-8)
            // Full-accuracy grid: the integrated density is the valence electron count.
            let full = WavefunctionSurfaces.electronCount(wf)
            try expect(abs(full - 8) < 1e-3, "full grid ∫ρ = \(full)")
            // Reading with the wrong (ORCA) convention is measurably off: that is what the detection uses.
            let wrong = try MoldenFile.parse(text).wavefunction!
            let nw = XTBMoldenWavefunction.integrate(wrong)
            print(String(format: "    unnormalized-primitive reading would give ∫ρ=%.4f", nw))
            try expect(abs(nw - 8) > 0.02, "conventions indistinguishable (\(nw))")
            // The HOMO is a normalized orbital that can be drawn.
            let ev = OrbitalEvaluator(wavefunction: wf)
            let grid = WavefunctionSurfaces.defaultGrid(wf, padding: 5.0, spacing: 0.1, maxPoints: 4_000_000)
            let g = WavefunctionSurfaces.orbitalGrid(wf, mo: wf.homoIndex!, grid: grid, evaluator: ev)
            let sq = g.values.reduce(0.0) { $0 + Double($1) * Double($1) } * grid.voxelVolume * pow(PhysConst.angstromToBohr, 3)
            try expect(abs(sq - 1) < 1e-2, "∫|HOMO|² = \(sq)")
        },
        Check("compute.wavefunction.xtbEnergyUnits") {
            // Same file with energies in eV: converted back to Hartree (by magnitude, and by xtb's printed gap).
            let text = try fixtureText()
            var lines: [String] = []
            for l in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("Ene="), let v = Double(t.dropFirst(4).trimmingCharacters(in: .whitespaces)) {
                    lines.append(" Ene= \(v * XTBMoldenWavefunction.hartreeToEV)")
                } else { lines.append(String(l)) }
            }
            let ev = try XTBMoldenWavefunction.load(text: lines.joined(separator: "\n"))
            try expect(ev.energiesConvertedFromEV)
            try expectClose(ev.orbitals[3].energy, -0.3926170969, tol: 1e-8)
            try expectClose(ev.wavefunction.alpha.energies[0], -1.2575492312, tol: 1e-8)
            let gapEV = (0.5817942261 + 0.3926170969) * XTBMoldenWavefunction.hartreeToEV
            try expect(try XTBMoldenWavefunction.load(text: lines.joined(separator: "\n"), gapEV: gapEV).energiesConvertedFromEV)
            try expect(!(try XTBMoldenWavefunction.load(text: text, gapEV: gapEV).energiesConvertedFromEV))
        },
        Check("compute.wavefunction.xtbStandInRun") {
            // A stand-in `xtb` that prints xtb's energy lines and copies the fixture to molden.input, run through
            // XTBRunner with the wavefunction settings, then loaded like the app does.
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-wfcalc-check-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: base) }
            let bin = base.appendingPathComponent("bin"), run = base.appendingPathComponent("run")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let fixture = testDataURL("analysis/water_xtbstyle.molden").path
            let script = """
            #!/bin/sh
            echo "args: $*" > args.txt
            case " $* " in *" --molden "*) cp '\(fixture)' molden.input ;; esac
            echo "          | TOTAL ENERGY               -5.070544440612 Eh   |"
            echo "          | HOMO-LUMO GAP               26.513 eV   |"
            """
            let exe = bin.appendingPathComponent("xtb")
            try script.write(to: exe, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
            let m = water()
            let s = WavefunctionCompute.xtbSettings(molecule: m, threads: 1)
            let r = try computeRunAsync(timeout: 60) { try await XTBRunner(executable: exe).run(m, settings: s, runDirectory: run) }
            try expect(abs(r.energy + 5.070544440612) < 1e-9)
            let args = try String(contentsOf: run.appendingPathComponent("args.txt"), encoding: .utf8)
            try expect(args.contains("--molden") && args.contains("--uhf 0"), args)
            let x = try XTBMoldenWavefunction.load(url: run.appendingPathComponent(WavefunctionCompute.xtbMoldenFileName), gapEV: r.homoLumoGap)
            try expect(!x.energiesConvertedFromEV && abs((x.integratedElectrons ?? 0) - 8) < 2e-3)
        },
        Check("compute.wavefunction.externalMolden") {
            // Integrates a Molden file from a real run: VIBEVIEW_CHECK_MOLDEN=<file> [VIBEVIEW_CHECK_ELECTRONS=<n>].
            let env = ProcessInfo.processInfo.environment
            guard let path = env["VIBEVIEW_CHECK_MOLDEN"], !path.isEmpty else { print("    SKIP (set VIBEVIEW_CHECK_MOLDEN)"); return }
            guard let wf = try MoldenFile.read(url: URL(fileURLWithPath: path)).wavefunction else { throw CheckFailure(description: "no wavefunction") }
            let n = WavefunctionSurfaces.electronCount(wf)
            let ev = OrbitalEvaluator(wavefunction: wf)
            let grid = WavefunctionSurfaces.defaultGrid(wf, padding: 5.0, spacing: 0.1, maxPoints: 4_000_000)
            let g = WavefunctionSurfaces.orbitalGrid(wf, mo: wf.homoIndex!, grid: grid, evaluator: ev)
            let sq = g.values.reduce(0.0) { $0 + Double($1) * Double($1) } * grid.voxelVolume * pow(PhysConst.angstromToBohr, 3)
            print(String(format: "    %@: nbf=%d electrons %d/%d ∫ρ=%.5f ∫|HOMO|²=%.4f", (path as NSString).lastPathComponent,
                         wf.basis.functionCount, wf.alphaElectrons, wf.betaElectrons, n, sq))
            let expected = env["VIBEVIEW_CHECK_ELECTRONS"].flatMap(Double.init) ?? Double(wf.alphaElectrons + wf.betaElectrons)
            try expect(abs(n - expected) < 2e-3, "∫ρ = \(n), expected \(expected)")
            try expect(abs(sq - 1) < 1e-2, "∫|HOMO|² = \(sq)")
        },
        Check("compute.wavefunction.orcaPreset") {
            let m = water()
            var p = OrcaWavefunctionPreset(molecule: m, cores: 2)
            let text = p.inputText(molecule: m)
            print(text.split(separator: "\n").prefix(4).map { "    " + $0 }.joined(separator: "\n"))
            let lines = text.split(separator: "\n").map(String.init)
            try expect(lines.contains { $0.hasPrefix("! B3LYP def2-SVP") && $0.hasSuffix(" SP") || $0.hasPrefix("! B3LYP def2-SVP") && $0.contains(" SP") }, text)
            try expect(lines.contains("%pal nprocs 2 end") && lines.contains("%maxcore 1024"), text)
            try expect(lines.contains("* xyz 0 1") && lines.last == "*", text)
            try expect(!text.contains("Opt"), text)
            try expect(p.validationErrors(molecule: m).isEmpty)
            p.method = "PBE0"; p.basis = "def2-TZVP"; p.charge = 1; p.multiplicity = 2; p.cores = 1
            let t2 = p.inputText(molecule: m)
            try expect(t2.contains("! PBE0 def2-TZVP") && t2.contains("* xyz 1 2") && !t2.contains("%pal"), t2)
            p.multiplicity = 1
            try expect(!p.validationErrors(molecule: m).isEmpty, "odd electrons, singlet accepted")
            try expect(OrcaWavefunctionPreset.methods.first == "B3LYP" || OrcaWavefunctionPreset.methods.contains("B3LYP"))
            try expect(OrcaWavefunctionPreset.bases.contains("def2-SVP"))
        },
    ]
}
