import Foundation
import MolCore
import MolSIMD
import MolIO

// NWChem output checks. Fixtures in TestData/io/nwchem/ are real NWChem 7.3.0 outputs (conda-forge build, macOS arm64)
// of the .nw inputs next to them.

fileprivate func nwFixture(_ n: String) throws -> String { try readText(testDataURL("io/nwchem/" + n)) }

extension Checks {
    static let ioNWChem: [Check] = [
        Check("io.nwchem.dft_optfreq") {
            // water_optfreq.nw: B3LYP/6-31G*, "task dft optimize" then "task dft freq".
            let o = try NWChemOutput.parse(try nwFixture("water_optfreq.out"))
            let r = o.result
            try expect(o.version == "7.3.0", "version \(o.version ?? "nil")")
            // "@ 3" is printed twice (the last step and the converged summary): four steps 0…3.
            try expect(r.steps.count == 4 && r.energies.count == 4, "steps \(r.steps.count) energies \(r.energies.count)")
            try expectClose(r.energies[0], -76.40887050, tol: 1e-8)
            try expectClose(r.energies[3], -76.40895454, tol: 1e-8)
            let si = r.extras?.stepInfo ?? []
            try expect(si.count == 4, "stepInfo \(si.count)")
            try expectClose(si[0].maxForce ?? -1, 0.00610, tol: 1e-9)
            try expect(r.extras?.optimizationConverged == true && r.normalTermination, "converged / terminated")
            // Final geometry: O–H 0.9686 Å (NWChem reorients the molecule).
            let m = r.steps[3]
            try expectClose(simd_length(m.atoms[0].position - m.atoms[1].position), 0.96855, tol: 2e-4)
            try expect(r.orbitals.count == 19 && r.orbitals.filter(\.occupied).count == 5, "orbitals \(r.orbitals.count)")
            try expectClose(r.orbitals[0].energy, -19.13817, tol: 1e-5)
            // Dipole: L = 1 z component −0.824378 a.u. in Debye.
            try expectClose(r.dipole?.z ?? 0, -0.824378 * 2.541746473, tol: 1e-5)
            // Projected frequencies: the six zero modes are dropped.
            try expect(r.normalModes.count == 3, "modes \(r.normalModes.count)")
            try expectClose(r.normalModes[0].frequency, 1713.01, tol: 0.01)   // the eigenvector table prints 2 decimals
            try expectClose(r.normalModes[2].frequency, 3849.09, tol: 0.01)
            try expectClose(r.normalModes[0].irIntensity, 75.785, tol: 1e-3)
            let th = r.extras?.thermochemistry
            try expectClose(th?.zeroPointEnergy ?? 0, 0.021152, tol: 1e-9)
            try expectClose(th?.enthalpyCorrection ?? 0, 0.024929, tol: 1e-9)
            let i = r.extras?.info
            try expect(r.extras?.program == "NWChem" && i?.method == "B3LYP" && i?.basisSet == "6-31G*", "info \(String(describing: i))")
            try expect(i?.jobTypes == ["Optimization", "Frequencies"] && i?.electrons == 10 && i?.multiplicity == 1, "jobs \(i?.jobTypes ?? [])")
        },
        Check("io.nwchem.uhf_radical") {
            // oh_uhf.nw: SCF module, UHF doublet. The SCF module prints alpha/beta electron counts, not a multiplicity.
            let r = try NWChemOutput.parse(try nwFixture("oh_uhf.out")).result
            try expect(r.steps.count == 1 && r.energies.count == 1, "single point")
            try expectClose(r.energies[0], -75.223225876486, tol: 1e-10)
            let i = r.extras?.info
            try expect(i?.method == "HF" && i?.multiplicity == 2 && i?.electrons == 9 && i?.charge == 0,
                       "mult \(String(describing: i?.multiplicity)) electrons \(String(describing: i?.electrons))")
            try expect(r.steps[0].multiplicity == 2, "molecule multiplicity")
            try expect(r.orbitals.contains { $0.spin == .alpha } && r.orbitals.contains { $0.spin == .beta }, "alpha and beta orbitals")
            try expectClose(r.mullikenCharges[0], -0.46, tol: 1e-9)
            try expectClose(r.mullikenCharges[1], 0.46, tol: 1e-9)
        },
        Check("io.nwchem.detect_and_load") {
            for f in ["water_optfreq.out", "oh_uhf.out"] {
                let url = testDataURL("io/nwchem/" + f)
                try expect(MoleculeFileFormat.detect(url: url) == .nwchemOutput, "\(f) by url")
                try expect(MoleculeFileFormat.detect(contents: try nwFixture(f), fileName: "job.out") == .nwchemOutput, "\(f) by content")
            }
            try expect(MoleculeFileFormat.nwchemOutput.isCalculationOutput && !MoleculeFileFormat.nwchemOutput.canWrite)
            try expect(MoleculeFileFormat.format(forExtension: "nwout") == .nwchemOutput)
            // A banner after a long job-script preamble (beyond the first 4 KB) is still found.
            let pad = String(repeating: "preamble line of a job script that says nothing about the program\n", count: 100)
            try expect(MoleculeFileFormat.detect(contents: pad + (try nwFixture("oh_uhf.out"))) == .nwchemOutput, "late banner")
            try expect(MoleculeFileFormat.detect(contents: try readText(testDataURL("io/orca/water_optfreq.out"))) == .orcaOutput, "ORCA unchanged")
            let l = try MolecularFileLoader.load(url: testDataURL("io/nwchem/water_optfreq.out"))
            try expect(l.molecules.count == 4 && l.result != nil && l.program == nil, "loader frames \(l.molecules.count)")
            // Foreign or empty text throws.
            do { _ = try NWChemOutput.parse(""); throw CheckFailure(description: "empty parsed") } catch is MolIOError {}
            do { _ = try NWChemOutput.parse(try readText(testDataURL("io/orca/water_optfreq.out"))); throw CheckFailure(description: "ORCA parsed as NWChem") } catch is MolIOError {}
            // Cut mid-run: finished steps stay parallel, no normal termination.
            let t = try nwFixture("water_optfreq.out")
            let cut = String(t[..<t.range(of: "@    2")!.lowerBound])
            let c = try NWChemOutput.parse(cut).result
            try expect(c.steps.count == c.energies.count && !c.normalTermination, "cut: \(c.steps.count)/\(c.energies.count)")
        },
    ]
}
