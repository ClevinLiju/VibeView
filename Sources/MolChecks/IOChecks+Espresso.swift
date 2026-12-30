import Foundation
import MolCore
import MolSIMD
import MolIO

// Quantum ESPRESSO pw.x. TestData/io/espresso: relaxation.pwo (TiO₂, 7.3) and ho_spin.out (spin-polarised molecule) come from
// the test files of the NOMAD electronic parsers (Apache-2.0), without iterations and k-point tables; si_vcrelax.pwo is
// synthetic, in the layout of 6.8.

fileprivate func load(_ n: String) throws -> CalculationResult {
    let l = try MolecularFileLoader.load(url: testDataURL("io/espresso/" + n))
    try expect(l.format == .espressoOutput, "\(n): \(l.format)")
    return try unwrapResult(l)
}

extension Checks {
    static let ioEspresso: [Check] = [
        Check("io.espresso.relaxation") {
            let r = try load("relaxation.pwo")
            // Ry → Hartree; the final SCF repeats the last structure with its own basis, and its energy counts.
            let ry = [-406.00177990, -406.00239098, -406.00248094, -406.00250805, -406.00260887]
            try expect(r.energies.count == ry.count, "\(r.energies.map { $0 * 2 })")
            for (e, w) in zip(r.energies, ry) { try expectClose(e, w / 2, tol: 1e-9) }
            try expect(r.steps[0].atoms.map(\.atomicNumber) == [22, 22, 8, 8, 8, 8], "TiO2")
            let alat = 8.680892 * 0.529177210903
            try expectClose(r.steps[0].cell?.a.x ?? 0, alat, tol: 1e-6)
            try expectClose(r.steps[0].cell?.c.z ?? 0, 0.643947 * alat, tol: 1e-6)
            try expectClose(r.steps[0].atoms[2].position.x, 0.8053 * alat, tol: 1e-6)
            // Crystal coordinates of the last structure, in the last cell.
            let last = r.steps[r.steps.count - 1]
            try expectClose(last.atoms[2].position.x, 0.8046912130 * (last.cell?.a.x ?? 0), tol: 1e-5)
            try expect(r.extras?.optimizationConverged == true && r.normalTermination, "converged, finished")
            try expect(r.extras?.stepInfo?.count == r.steps.count, "optimiser's values per step")
            let i = r.extras?.info
            try expect(r.extras?.programVersion == "7.3" && i?.method == "PBE" && i?.electrons == 48 && i?.charge == 0, "\(String(describing: i))")
        },
        Check("io.espresso.spin") {
            let r = try load("ho_spin.out")
            try expect(r.steps.count == 1, "one structure")
            try expectClose(r.energies.first ?? 0, -34.39414368 / 2, tol: 1e-9)
            try expectClose(r.steps[0].atoms[1].position.x, 0.5866250 * 20 * 0.529177210903, tol: 1e-6)
            try expect(r.orbitals.count == 4 && r.orbitals.allSatisfy(\.occupied), "4 filled levels, got \(r.orbitals.count)")
            for (o, w) in zip(r.orbitals, [-25.5020, -13.6158, -8.8896, -7.2055]) { try expectClose(o.energy * 27.211386245988, w, tol: 1e-6) }
        },
        Check("io.espresso.cell_relaxation") {
            let r = try load("si_vcrelax.pwo")
            try expect(r.steps.count == 3, "\(r.steps.count) steps")
            let alat = 10.2 * 0.529177210903
            for (s, k) in zip(r.steps, [1, 1.02, 1.025]) {
                try expectClose(s.cell?.volume ?? 0, pow(alat * k, 3) / 4, tol: 1e-3)
                // The atoms stay at ¼ ¼ ¼ of a growing cell.
                try expectClose(simd_length(s.atoms[1].position), alat * k * 3.squareRoot() / 4, tol: 1e-5)
            }
            try expectClose(r.energies[1], -22.64 / 2, tol: 1e-9)
            try expectClose(r.energies[2], -22.64131 / 2, tol: 1e-9)
            try expect(r.extras?.info?.jobTypes == ["Cell relaxation"], "\(r.extras?.info?.jobTypes ?? [])")
            try expectClose(r.extras?.info?.wallTimeSeconds ?? 0, 63.25, tol: 1e-9)
        },
        Check("io.espresso.damaged") {
            for f in ["relaxation.pwo", "ho_spin.out", "si_vcrelax.pwo"] {
                try expectSurvivesDamage(try readText(testDataURL("io/espresso/" + f)), f) { try EspressoOutput.parse($0).result }
            }
            // A number too large for an integer ends the process if it is converted as it is.
            let text = try readText(testDataURL("io/espresso/ho_spin.out"))
            let changed = text.replacingOccurrences(of: "JOB DONE", with: "total magnetization       =     1.0E+300 Bohr mag/cell\n     JOB DONE")
            let r = try EspressoOutput.parse(changed).result
            try expect(changed != text && r.orbitals.count == 4 && r.steps[0].multiplicity < 10, "\(r.orbitals.count) levels, multiplicity \(r.steps[0].multiplicity)")
        },
    ]
}
