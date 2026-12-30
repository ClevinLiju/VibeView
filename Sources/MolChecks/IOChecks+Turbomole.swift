import Foundation
import MolCore
import MolSIMD
import MolIO

// Turbomole. TestData/io/turbomole comes from the cclib test files (BSD-3-Clause), without SCF iterations; dvb_aoforce.out
// keeps 12 of its 60 columns of modes; dvb_cation_dscf.out prints ten levels only. Host and user names are removed.

fileprivate func url(_ n: String) -> URL { testDataURL("io/turbomole/" + n) }
fileprivate func load(_ n: String, _ f: MoleculeFileFormat = .turbomoleOutput) throws -> LoadedMolecularFile {
    let l = try MolecularFileLoader.load(url: url(n))
    try expect(l.format == f, "\(n): \(l.format)")
    return l
}

extension Checks {
    static let ioTurbomole: [Check] = [
        Check("io.turbomole.dscf_uhf") {
            let r = try unwrapResult(try load("co_uhf_dscf.out"))
            try expect(r.steps.count == 1 && r.steps[0].atoms.map(\.atomicNumber).sorted() == [6, 8], "CO")
            try expectClose(r.energies.first ?? 0, -112.76995414402, tol: 1e-10)
            try expect(r.orbitals.contains { $0.spin == .beta } && r.steps[0].multiplicity == 1, "levels of both spins, singlet")
            try expectClose(simd_length(r.dipole ?? .zero), 0.2886, tol: 1e-3)
        },
        Check("io.turbomole.level_window") {
            // Only the levels 31a…40a are printed: 35 α and 34 β electrons still give a doublet.
            let r = try unwrapResult(try load("dvb_cation_dscf.out"))
            try expect(r.steps[0].charge == 1 && r.steps[0].multiplicity == 2, "charge \(r.steps[0].charge), multiplicity \(r.steps[0].multiplicity)")
            let homo = r.orbitals.filter { $0.spin == .alpha && $0.occupied }.max { $0.energy < $1.energy }
            try expect(homo?.index == 35, "HOMO \(homo?.index ?? 0)")
            try expectClose(homo?.energy ?? 0, -0.35411, tol: 1e-9)
        },
        Check("io.turbomole.cc2_step") {
            let r = try unwrapResult(try load("water_cc2_job.last.out"))
            // SCF −76.026 first, then CC2.
            try expectClose(r.energies.last ?? 0, -76.2279772374, tol: 1e-9)
            try expect(r.extras?.info?.method == "CC2" && r.extras?.optimizationConverged == true, "\(String(describing: r.extras?.info))")
        },
        Check("io.turbomole.aoforce") {
            let r = try unwrapResult(try load("dvb_aoforce.out"))
            try expect(r.steps.count == 1 && r.steps[0].atoms.count == 20 && r.energies.isEmpty, "a structure, no energy")
            let f = r.normalModes.map(\.frequency)
            try expect(f.count == 12, "12 modes, got \(f)")   // the six zeros are translations and rotations
            for (a, b) in zip(f, [53.33, 88.32, 146.85, 171.70, 251.75, 289.44, 3370.96]) { try expectClose(a, b, tol: 1e-9) }
            try expectClose(r.normalModes[2].irIntensity, 0.39, tol: 1e-9)
            try expectClose(r.extras?.thermochemistry?.zeroPointEnergy ?? 0, 0.1725247, tol: 1e-6)
        },
        Check("io.turbomole.coord_gradient_control") {
            for n in ["coord", "gradient", "control"] { try expect(MoleculeFileFormat.detect(url: url("water_cc2/" + n)) == .turbomoleData, n) }
            let c = try load("water_cc2/coord", .turbomoleData)
            try expect(c.molecules.count == 1 && c.molecule.atoms.map(\.atomicNumber) == [8, 1, 1], "coord")
            try expectClose(c.molecule.atoms[1].position.y, 1.41819042384244 * 0.529177210903, tol: 1e-9)
            // Seven cycles of the optimisation; `control` names both files.
            for n in ["gradient", "control"] {
                let r = try unwrapResult(try load("water_cc2/" + n, .turbomoleData))
                try expectClose(r.energies.first ?? 0, -76.2219355233, tol: 1e-10)
                try expectClose(r.energies.last ?? 0, -76.2279772374, tol: 1e-10)
                try expect(r.energies.count >= 6 && r.energies.count == r.steps.count, "\(n): \(r.energies.count) cycles")
                try expectClose(r.extras?.stepInfo?.first?.gradientNorm ?? 0, 0.094, tol: 1e-9)
            }
            // GAMESS inputs begin with a "$" group as well.
            try expect(!TurbomoleData.looksLike(" $CONTRL SCFTYP=RHF $END\n $DATA\nwater\nC1\n $END\n"), "GAMESS input")
        },
        Check("io.turbomole.coord_periodic") {
            let text = "$coord frac\n 0.0 0.0 0.0 na\n 0.5 0.5 0.5 cl\n$periodic 3\n$cell angs\n 4.0 4.0 4.0 90.0 90.0 90.0\n$end\n"
            let m = try TurbomoleData.parse(text).frames[0]
            try expectClose(m.atoms[1].position.x, 2, tol: 1e-9)
            try expectClose(m.cell?.volume ?? 0, 64, tol: 1e-6)
        },
        Check("io.turbomole.damaged") {
            for f in ["co_uhf_dscf.out", "water_cc2_job.last.out", "dvb_aoforce.out"] {
                try expectSurvivesDamage(try readText(url(f)), f) { try TurbomoleOutput.parse($0).result }
            }
            try expectSurvivesDamage(try readText(url("water_cc2/gradient")), "gradient") {
                let r = try TurbomoleData.parse($0)
                var alone = CalculationResult()
                alone.steps = r.frames
                return r.result ?? alone
            }
        },
    ]
}
