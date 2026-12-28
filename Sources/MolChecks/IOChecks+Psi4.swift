import Foundation
import MolCore
import MolSIMD
import MolIO

// Psi4 1.7. TestData/io/psi4 comes from the cclib test files (BSD-3-Clause): water_ccsd_t.out, dvb_opt_rks.out and
// dvb_freq_rks.out, dvb_sp_uhf.out (p-divinylbenzene and its cation); water_mp2_grad.out from those of the NOMAD electronic
// parsers (Apache-2.0). The dvb files are shortened: iterations, basis-set and optimiser details, most of the
// displaced geometries and of the modes are left out.

fileprivate func load(_ n: String) throws -> CalculationResult {
    let l = try MolecularFileLoader.load(url: testDataURL("io/psi4/" + n))
    try expect(l.format == .psi4Output, "\(n): \(l.format)")
    return try unwrapResult(l)
}

extension Checks {
    static let ioPsi4: [Check] = [
        Check("io.psi4.coupled_cluster") {
            let r = try load("water_ccsd_t.out")
            // SCF, MP2, CCSD and CCSD(T) follow each other: the method of the input counts.
            try expect(r.steps.count == 1 && r.steps[0].atoms.map(\.atomicNumber).sorted() == [1, 1, 8], "water")
            try expectClose(r.energies.first ?? 0, -75.017834880709472, tol: 1e-10)
            let i = r.extras?.info
            try expect(i?.method == "CCSD(T)" && i?.reference == "RHF" && i?.electrons == 10, "\(String(describing: i))")
            try expect(r.extras?.programVersion == "1.7" && r.normalTermination, "version \(r.extras?.programVersion ?? "nil")")
            try expect(r.orbitals.filter(\.occupied).count == 5, "5 filled orbitals")
        },
        Check("io.psi4.optimization") {
            let r = try load("dvb_opt_rks.out")
            try expect(r.steps.count == 3, "\(r.steps.count) steps")
            for (e, w) in zip(r.energies, [-382.3082243932652773, -382.3082477665133752, -382.3082488195958035]) { try expectClose(e, w, tol: 1e-10) }
            try expect(r.steps[0].atoms.count == 20 && r.extras?.optimizationConverged == true, "20 atoms, converged")
            try expect(r.extras?.stepInfo?.count == 3 && (r.extras?.stepInfo?[0].maxForce ?? 0) > 0, "optimiser's values")
            try expect(r.extras?.info?.jobTypes == ["Optimization"], "\(r.extras?.info?.jobTypes ?? [])")
        },
        Check("io.psi4.frequencies") {
            let r = try load("dvb_freq_rks.out")
            // The displaced geometries are no steps; the reference structure and its energy stay.
            try expect(r.steps.count == 1, "\(r.steps.count) structures")
            try expectClose(r.energies.first ?? 0, -382.3109115643741234, tol: 1e-7)
            let f = r.normalModes.map(\.frequency)
            try expect(f.count == 9, "9 modes in the shortened file, got \(f.count)")
            for (a, b) in zip(f, [46.6838, 79.5765, 151.5663, 180.8397, 265.6301, 301.3208, 3473.8013, 3546.3872, 3546.3968]) { try expectClose(a, b, tol: 1e-6) }
            try expectClose(r.normalModes[2].irIntensity, 0.3505, tol: 1e-6)
            try expect(r.normalModes.allSatisfy { $0.displacements.count == 20 && ($0.reducedMass ?? 0) > 0.9 }, "displacements")
            let t = r.extras?.thermochemistry
            try expectClose(t?.zeroPointEnergy ?? 0, 0.17709102, tol: 1e-9)
            try expectClose(t?.gibbsCorrection ?? 0, 0.14317707, tol: 1e-9)
            try expectClose(t?.entropy ?? 0, 0.14674011e-3 * 298.15, tol: 1e-9)
        },
        Check("io.psi4.open_shell_charges") {
            let r = try load("dvb_sp_uhf.out")
            try expect(r.steps.last?.charge == 1 && r.steps.last?.multiplicity == 2, "cation, doublet")
            try expectClose(r.energies.last ?? 0, -379.6002544177928, tol: 1e-9)
            try expect(r.mullikenCharges.count == 20 && abs(r.mullikenCharges.reduce(0, +) - 1) < 1e-3, "charges add up to 1")
            try expectClose(r.mullikenCharges[0], 0.09124, tol: 1e-4)
            try expectClose(r.extras?.spinDensities["Mulliken"]?[0] ?? 0, 0.49128, tol: 1e-4)
            try expectClose(r.extras?.charges["Loewdin"]?[0] ?? 0, 0.12336, tol: 1e-4)
            try expect(r.orbitals.filter { $0.spin == .alpha && $0.occupied }.count == 35 && r.orbitals.filter { $0.spin == .beta && $0.occupied }.count == 34, "35 α, 34 β")
        },
        Check("io.psi4.mp2") {
            // "MP2 Total Energy (a.u.)" next to its spin-scaled variants, which don't count.
            let r = try load("water_mp2_grad.out")
            try expectClose(r.energies.last ?? 0, -76.23078033488324, tol: 1e-10)
            try expect(r.extras?.info?.method == "MP2", r.extras?.info?.method ?? "nil")
        },
        Check("io.psi4.damaged") {
            for f in ["water_ccsd_t.out", "dvb_opt_rks.out", "dvb_freq_rks.out"] {
                try expectSurvivesDamage(try readText(testDataURL("io/psi4/" + f)), pieces: 16, f) { try Psi4Output.parse($0).result }
            }
        },
    ]
}
