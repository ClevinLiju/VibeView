import Foundation
import MolCore
import MolSIMD
import MolIO

// GAMESS-UK, DIRAC, GAMESS (US) and NWChem output checks. None of these programs is installed: the fixtures in
// TestData/io/{gamessuk,dirac,gamess,nwchem}/ are SYNTHETIC files written to the layouts of real outputs (the cclib
// regression files and the DIRAC test-suite reference outputs), so these checks validate the parsers against those
// layouts, not against output produced for this project (NWChem: water_optfreq_synthetic.out; the real NWChem 7.3.0
// outputs are checked in IOChecks+NWChem.swift).

fileprivate func progFixture(_ n: String) throws -> String { try readText(testDataURL("io/" + n)) }

fileprivate func progLoad(_ n: String) throws -> LoadedMolecularFile {
    try MolecularFileLoader.load(url: testDataURL("io/" + n))
}

fileprivate func expectStepsParallel(_ r: CalculationResult, _ label: String) throws {
    try expect(r.energies.isEmpty || r.energies.count == r.steps.count, "\(label): \(r.energies.count) energies for \(r.steps.count) steps")
    if let si = r.extras?.stepInfo { try expect(si.count == r.steps.count, "\(label): \(si.count) step infos for \(r.steps.count) steps") }
}

fileprivate func dist(_ m: Molecule, _ a: Int, _ b: Int) -> Double { simd_length(m.atoms[a].position - m.atoms[b].position) }

fileprivate func expectThrows(_ label: String, _ body: () throws -> Void) throws {
    do { try body() } catch is MolIOError { return } catch { throw CheckFailure(description: "wrong error type for \(label): \(error)") }
    throw CheckFailure(description: "expected a throw: \(label)")
}

extension Checks {
    static let ioPrograms: [Check] = [
        Check("io.programs.detect") {
            let cases: [(String, MoleculeFileFormat)] = [
                ("gamessuk/water_opt.out", .gamessUKOutput), ("gamessuk/water_ir.out", .gamessUKOutput),
                ("dirac/hbr_dc_scf.out", .diracOutput), ("dirac/h2o_x2c_opt.out", .diracOutput),
                ("gamess/water_optfreq.out", .gamessOutput), ("nwchem/water_optfreq_synthetic.out", .nwchemOutput),
            ]
            for (f, want) in cases {
                let text = try progFixture(f)
                try expect(MoleculeFileFormat.detect(contents: text, fileName: "job.out") == want, "\(f) by content")
                try expect(MoleculeFileFormat.detect(url: testDataURL("io/" + f)) == want, "\(f) by url")
                try expect(want.isCalculationOutput && !want.canWrite, "\(want) is a read-only output format")
            }
            // the four extensions round-trip and the older programs are still detected first
            for f in [MoleculeFileFormat.gamessUKOutput, .diracOutput, .gamessOutput, .nwchemOutput] {
                try expect(MoleculeFileFormat.format(forExtension: f.fileExtensions[0]) == f, "extension of \(f)")
            }
            try expect(MoleculeFileFormat.detect(contents: try progFixture("orca/water_optfreq.out")) == .orcaOutput, "ORCA unchanged")
            try expect(MoleculeFileFormat.detect(contents: try progFixture("qchem/water_optfreq.out")) == .qchemOutput, "Q-Chem unchanged")
            // a banner beyond the first 4 KB (long pam / rungms preamble) is still found in the full text
            let pad = String(repeating: " preamble line of a job script that says nothing about the program\n", count: 100)
            try expect(MoleculeFileFormat.detect(contents: pad + (try progFixture("nwchem/water_optfreq_synthetic.out"))) == .nwchemOutput, "late banner")
        },
        Check("io.programs.gamessuk.optimization") {
            let o = try GamessUKOutput.parse(try progFixture("gamessuk/water_opt.out"))
            let r = o.result
            try expect(o.version == "8.0", "version \(o.version ?? "nil")")
            try expect(r.steps.count == 3 && r.energies.count == 3, "3 points, got \(r.steps.count)/\(r.energies.count)")
            try expectStepsParallel(r, "gamess-uk")
            try expectClose(r.energies[0], -74.9643287912, tol: 1e-9)
            try expectClose(r.energies[2], -74.9659011245, tol: 1e-9)
            try expect(r.steps.allSatisfy { $0.atoms.map(\.atomicNumber) == [8, 1, 1] }, "elements")
            // bohr → Å: last point O–H = |(0, 1.425, 1.17)| bohr
            try expectClose(dist(r.steps[2], 0, 1), (1.425 * 1.425 + 1.17 * 1.17).squareRoot() * 0.529177210903, tol: 1e-6)
            try expect(r.extras?.optimizationConverged == true, "converged")
            let si = r.extras?.stepInfo ?? []
            try expect(si.count == 3, "step info")
            try expectClose(si[0].maxForce ?? 0, 0.0291432, tol: 1e-9)
            try expect(si[0].converged == false && si[2].converged == true, "per-step convergence")
            try expect(r.normalTermination, "normal termination")
            // orbitals: 5 doubly occupied of 7, restricted
            try expect(r.orbitals.count == 7 && r.orbitals.filter(\.occupied).count == 5, "orbitals \(r.orbitals.count)")
            try expect(r.orbitals.allSatisfy { $0.spin == .restricted }, "restricted")
            try expectClose(r.orbitals[4].energy, -0.39101745, tol: 1e-9)
            try expectClose(r.extras?.homoLumoGapEV ?? 0, (0.59210337 + 0.39101745) * 27.211386245988, tol: 1e-6)
            // Mulliken charge = Z - gross population
            try expect(r.mullikenCharges.count == 3, "charges")
            try expectClose(r.mullikenCharges[0], 8.0 - 8.35102, tol: 1e-9)
            try expectClose(r.extras?.charges["Loewdin"]?[1] ?? 0, 1.0 - 0.87645, tol: 1e-9)
            try expectClose(r.dipole?.z ?? 0, 0.6702210 * 2.541746473, tol: 1e-6)
            let info = r.extras?.info
            try expect(r.extras?.program == "GAMESS-UK", "program")
            try expect(info?.method == "HF" && info?.reference == "RHF" && info?.basisSet == "STO3G", "info \(String(describing: info))")
            try expect(info?.jobTypes == ["Optimization"] && info?.electrons == 10 && info?.basisFunctions == 7, "job / counts")
            try expectClose(info?.wallTimeSeconds ?? 0, 1, tol: 1e-9)
        },
        Check("io.programs.gamessuk.infrared") {
            let r = try GamessUKOutput.parse(try progFixture("gamessuk/water_ir.out")).result
            try expect(r.steps.count == 1 && r.energies.count == 1, "single geometry")
            try expect(r.normalModes.count == 3, "3 vibrations, got \(r.normalModes.count)")
            try expectClose(r.normalModes[0].frequency, 2170.1342, tol: 1e-6)
            try expectClose(r.normalModes[0].irIntensity, 75.31002, tol: 1e-6)
            try expectClose(r.normalModes[2].irIntensity, 31.98034, tol: 1e-6)
            // displacements: rows are x, y, z per atom
            try expectClose(r.normalModes[0].displacements[0].z, -0.069, tol: 1e-9)
            try expectClose(r.normalModes[2].displacements[0].y, -0.069, tol: 1e-9)
            try expectClose(r.normalModes[1].displacements[2].y, -0.583, tol: 1e-9)
            try expect(r.extras?.info?.jobTypes == ["Frequencies"], "job type")
        },
        Check("io.programs.dirac.single_point") {
            let o = try DiracOutput.parse(try progFixture("dirac/hbr_dc_scf.out"))
            let r = o.result
            try expect(o.version == "25", "version \(o.version ?? "nil")")
            try expect(o.hamiltonian == "Dirac-Coulomb", "hamiltonian \(o.hamiltonian ?? "nil")")
            try expect(r.steps.count == 1 && r.steps[0].atoms.map(\.atomicNumber) == [35, 1], "HBr")
            try expectClose(dist(r.steps[0], 0, 1), 1.4144622, tol: 1e-9)
            try expectClose(r.energies.first ?? 0, -2605.6069489814572, tol: 1e-9)
            // Kramers pairs: 16 printed occupied values, two of them "( 4)" → 18 pairs = 36 electrons
            let occ = r.orbitals.filter(\.occupied)
            try expect(occ.count == 18, "18 occupied Kramers pairs, got \(occ.count)")
            try expect(r.orbitals.count == 24 && r.orbitals.allSatisfy { $0.spin == .restricted }, "one column of pairs")
            try expect(r.orbitals.filter { abs($0.energy + 58.4059324521) < 1e-9 }.count == 2, "( 4) → two degenerate pairs")
            try expect(zip(r.orbitals, r.orbitals.dropFirst()).allSatisfy { $0.energy <= $1.energy }, "sorted")
            try expectClose(r.extras?.homoLumoGapEV ?? 0, 0.53597067 * 27.211386245988, tol: 1e-5)
            try expectClose(r.dipole?.z ?? 0, 0.98951314, tol: 1e-9)
            try expect(r.normalTermination, "termination")
            let info = r.extras?.info
            try expect(r.extras?.program == "DIRAC" && info?.method == "HF" && info?.basisSet == "dyall.v2z", "info \(String(describing: info))")
            try expect(info?.approximations == ["Dirac-Coulomb Hamiltonian"] && info?.jobTypes == ["Properties"], "hamiltonian row")
            try expectClose(info?.wallTimeSeconds ?? 0, 6, tol: 1e-9)
        },
        Check("io.programs.dirac.optimization") {
            let o = try DiracOutput.parse(try progFixture("dirac/h2o_x2c_opt.out"))
            let r = o.result
            try expect(o.hamiltonian == "Exact-Two-Component (X2C)", "hamiltonian")
            // three optimizer iterations; the numerical-gradient displacements (extra XYZ blocks / energies) are not steps
            try expect(r.steps.count == 3 && r.energies.count == 3, "3 iterations, got \(r.steps.count)/\(r.energies.count)")
            try expectStepsParallel(r, "dirac")
            try expectClose(r.energies[0], -72.854968165876, tol: 1e-9)
            try expectClose(r.energies[2], -73.012999405275, tol: 1e-9)
            try expectClose(r.steps[0].atoms[1].position.y, 0.6, tol: 1e-9)
            // iteration 1 runs at the "Next geometry (au)" of iteration 0, in bohr
            try expectClose(r.steps[1].atoms[1].position.y, 1.2987786243 * 0.529177210903, tol: 1e-9)
            try expectClose(r.steps[2].atoms[1].position.y, 1.4560840856 * 0.529177210903, tol: 1e-9)
            try expect(r.extras?.optimizationConverged == true, "converged")
            let si = r.extras?.stepInfo ?? []
            try expectClose(si.first?.gradientNorm ?? 0, 0.8525159, tol: 1e-9)
            try expect(si.last?.converged == true, "last step converged")
            // orbitals from the last SCF
            try expect(r.orbitals.count == 7 && r.orbitals.filter(\.occupied).count == 5, "pairs")
            try expectClose(r.orbitals[4].energy, -0.392112, tol: 1e-9)
            let info = r.extras?.info
            try expect(info?.basisSet == "STO-2G" && info?.jobTypes == ["Optimization"], "info \(String(describing: info))")
            try expectClose(info?.wallTimeSeconds ?? 0, 73, tol: 1e-9)
        },
        Check("io.programs.gamess.optfreq") {
            let o = try GamessOutput.parse(try progFixture("gamess/water_optfreq.out"))
            let r = o.result
            try expect(o.version == "30 SEP 2018 (R3)", "version \(o.version ?? "nil")")
            try expect(r.steps.count == 3 && r.energies.count == 3, "3 search points, got \(r.steps.count)/\(r.energies.count)")
            try expectStepsParallel(r, "gamess")
            try expectClose(r.energies[2], -76.4084172560, tol: 1e-9)
            try expectClose(r.steps[2].atoms[1].position.y, 0.7668, tol: 1e-9)
            let si = r.extras?.stepInfo ?? []
            try expect(si.count == 3, "\(si.count) step infos")
            try expectClose(si[0].maxForce ?? 0, 0.0123410, tol: 1e-9)
            try expectClose(si[1].rmsForce ?? 0, 0.0011474, tol: 1e-9)
            try expect(r.extras?.optimizationConverged == true && r.normalTermination, "converged / terminated")
            try expect(r.orbitals.count == 7 && r.orbitals.filter(\.occupied).count == 5, "orbitals")
            try expectClose(r.orbitals[5].energy, 0.0656, tol: 1e-9)
            try expectClose(r.mullikenCharges[0], -0.659140, tol: 1e-9)
            try expectClose(r.extras?.charges["Loewdin"]?[0] ?? 0, -0.461310, tol: 1e-9)
            try expectClose(r.dipole?.z ?? 0, 2.091733, tol: 1e-9)
            // 9 printed modes, 6 rotations / translations dropped (one printed as "21.47 I")
            try expect(r.normalModes.count == 3, "3 vibrations, got \(r.normalModes.count)")
            try expectClose(r.normalModes[0].frequency, 1638.42, tol: 1e-9)
            try expectClose(r.normalModes[0].irIntensity, 1.53710 * 42.2561, tol: 1e-6)
            try expectClose(r.normalModes[2].displacements[1].z, -0.42490, tol: 1e-9)
            try expectClose(r.normalModes[0].reducedMass ?? 0, 1.08250, tol: 1e-9)
            let th = r.extras?.thermochemistry
            try expectClose(th?.zeroPointEnergy ?? 0, 0.021255, tol: 1e-9)
            try expectClose(th?.enthalpyCorrection ?? 0, 15.709 / 627.5094740631, tol: 1e-9)
            try expectClose(th?.temperature ?? 0, 298.15, tol: 1e-9)
            let info = r.extras?.info
            try expect(r.extras?.program == "GAMESS" && info?.method == "B3LYP" && info?.methodFamily == "DFT" && info?.reference == "RKS", "method \(String(describing: info))")
            try expect(info?.basisSet == "6-31G(d)" && info?.jobTypes == ["Optimization"] && info?.basisFunctions == 19, "basis/job")
            try expectClose(info?.wallTimeSeconds ?? 0, 3.4, tol: 1e-9)
        },
        Check("io.programs.gamess.imaginary") {
            // "FREQUENCY: 512.3 I" marks an imaginary mode: stored negative
            var t = try progFixture("gamess/water_optfreq.out")
            t = t.replacingOccurrences(of: "FREQUENCY:        14.26     1638.42", with: "FREQUENCY:        14.26      612.30 I")
            let r = try GamessOutput.parse(t).result
            try expectClose(r.normalModes[0].frequency, -612.30, tol: 1e-9)
        },
        Check("io.programs.nwchem.optfreq") {
            let o = try NWChemOutput.parse(try progFixture("nwchem/water_optfreq_synthetic.out"))
            let r = o.result
            try expect(o.version == "7.0.0", "version \(o.version ?? "nil")")
            // "@ 2" is printed twice (before and after "Optimization converged"): one step
            try expect(r.steps.count == 3 && r.energies.count == 3, "3 steps, got \(r.steps.count)/\(r.energies.count)")
            try expectStepsParallel(r, "nwchem")
            try expectClose(r.energies[1], -76.40839041, tol: 1e-9)
            try expectClose(r.steps[1].atoms[1].position.y, 0.7655, tol: 1e-9)
            let si = r.extras?.stepInfo ?? []
            try expect(si.count == 3, "\(si.count) step infos")
            try expectClose(si[1].maxForce ?? 0, 0.00199, tol: 1e-9)
            try expectClose(si[1].maxStep ?? 0, 0.00623, tol: 1e-9)
            try expect(si[2].converged == true && r.extras?.optimizationConverged == true, "converged")
            try expect(r.orbitals.count == 7 && r.orbitals.filter(\.occupied).count == 5, "orbitals \(r.orbitals.count)")
            try expectClose(r.orbitals[0].energy, -19.13380, tol: 1e-9)
            try expectClose(r.mullikenCharges[0], 8 - 8.66, tol: 1e-9)
            try expectClose(r.dipole?.z ?? 0, 0.822960 * 2.541746473, tol: 1e-6)
            try expect(r.normalModes.count == 3, "3 vibrations, got \(r.normalModes.count)")
            try expectClose(r.normalModes[1].frequency, 3801.66, tol: 1e-9)
            try expectClose(r.normalModes[1].irIntensity, 2.131, tol: 1e-9)
            try expectClose(r.normalModes[2].displacements[0].y, -0.06890, tol: 1e-9)
            let th = r.extras?.thermochemistry
            try expectClose(th?.zeroPointEnergy ?? 0, 0.021255, tol: 1e-9)
            try expectClose(th?.enthalpyCorrection ?? 0, 0.025033, tol: 1e-9)
            let info = r.extras?.info
            try expect(r.extras?.program == "NWChem" && info?.method == "B3LYP" && info?.basisSet == "6-31G*", "info \(String(describing: info))")
            try expect(info?.jobTypes == ["Optimization", "Frequencies"] && info?.electrons == 10, "jobs \(info?.jobTypes ?? [])")
            try expect(r.normalTermination, "termination")
        },
        Check("io.programs.loader") {
            // the loader returns the optimization frames, the result and no QCProgram (no input writer for these)
            for (f, frames) in [("gamessuk/water_opt.out", 3), ("dirac/h2o_x2c_opt.out", 3), ("gamess/water_optfreq.out", 3), ("nwchem/water_optfreq_synthetic.out", 3),
                                ("dirac/hbr_dc_scf.out", 1), ("gamessuk/water_ir.out", 1)] {
                let l = try progLoad(f)
                try expect(l.molecules.count == frames && l.result != nil && l.program == nil, "\(f): \(l.molecules.count) frames")
                try expect(l.molecule.atoms.count >= 2, "\(f) atoms")
            }
        },
        Check("io.programs.truncated_and_foreign") {
            // a run cut during the last SCF keeps the finished steps parallel
            let t = try progFixture("gamessuk/water_opt.out")
            let cut = String(t[..<t.range(of: "electronic energy                -83.7710411902")!.lowerBound])
            let r = try GamessUKOutput.parse(cut).result
            try expect(r.steps.count == 2 && r.energies.count == 2 && !r.normalTermination, "2 finished points")
            try expect(r.extras?.optimizationConverged == false, "not converged")
            try expectThrows("ORCA text as GAMESS-UK") { _ = try GamessUKOutput.parse(try progFixture("orca/water_optfreq.out")) }
            try expectThrows("xyz as DIRAC") { _ = try DiracOutput.parse("3\nwater\nO 0 0 0\nH 0 0 1\nH 0 1 0\n") }
            try expectThrows("empty NWChem") { _ = try NWChemOutput.parse("") }
            try expectThrows("ORCA text as GAMESS") { _ = try GamessOutput.parse(try progFixture("orca/water_optfreq.out")) }
        },
    ]
}
