import Foundation
import MolCore
import MolSIMD
import MolIO

// MOPAC. TestData/io/mopac comes from the cclib test files (BSD-3-Clause), unchanged except for the site number.

fileprivate let kcal = 1 / 627.5094740631

fileprivate func load(_ n: String) throws -> CalculationResult {
    let l = try MolecularFileLoader.load(url: testDataURL("io/mopac/" + n))
    try expect(l.format == .mopacOutput, "\(n): \(l.format)")
    return try unwrapResult(l)
}

extension Checks {
    static let ioMopac: [Check] = [
        Check("io.mopac.vibrations") {
            let r = try load("h2o-force.out")
            try expect(r.steps.count == 1 && r.steps[0].atoms.map(\.atomicNumber).sorted() == [1, 1, 8], "water")
            try expectClose(r.energies.first ?? 0, -57.798979 * kcal, tol: 1e-8)
            try expect(r.extras?.info?.energyLabel?.contains("heat of formation") == true, "says that it is a heat of formation")
            let f = r.normalModes.filter { $0.frequency > 1000 }
            try expect(f.count == 3, "modes \(r.normalModes.map(\.frequency))")
            for (m, w) in zip(f, [1397.9, 2809.4, 2857.2]) { try expectClose(m.frequency, w, tol: 1e-6) }
            // In the bend both hydrogens move, and the molecule given is the one the modes belong to: a stretch goes along the bonds.
            let a = r.steps[0].atoms, o = a.firstIndex { $0.atomicNumber == 8 } ?? 0, s = f[2].displacements
            for h in a.indices where h != o {
                let u = simd_normalize(a[h].position - a[o].position), v = s[h] - s[o]
                try expect(abs(simd_dot(u, v)) > 0.8 * simd_length(v), "O–H stretch along the bond")
            }
            try expectClose(r.extras?.thermochemistry?.zeroPointEnergy ?? 0, 10.099 * kcal, tol: 1e-6)
        },
        Check("io.mopac.levels_charges") {
            let r = try load("benzene.out")
            try expect(r.steps.last?.atoms.count == 12, "benzene")
            try expectClose(r.energies.last ?? 0, 22.95653 * kcal, tol: 1e-8)
            let e = r.orbitals.filter(\.occupied).map(\.energy), v = r.orbitals.filter { !$0.occupied }.map(\.energy)
            try expect(e.count == 15, "15 filled levels, got \(e.count)")
            try expectClose((e.max() ?? 0) * 27.211386245988, -9.82366, tol: 1e-4)
            try expectClose((v.min() ?? 0) * 27.211386245988, 0.23578, tol: 1e-4)
            try expectClose(r.extras?.charges["Coulson"]?[0] ?? 0, -0.148087, tol: 1e-6)
        },
        Check("io.mopac.open_shell") {
            let r = try load("o2_trip.out")
            try expect(r.steps.last?.multiplicity == 3, "triplet, got \(r.steps.last?.multiplicity ?? 0)")
            try expectClose(r.energies.last ?? 0, -9.17144 * kcal, tol: 1e-8)
            try expect(r.orbitals.filter { $0.spin == .alpha && $0.occupied }.count == 7 && r.orbitals.filter { $0.spin == .beta && $0.occupied }.count == 5, "7 α, 5 β")
        },
        Check("io.mopac.archive") {
            // The archive holds a Z-matrix: O–H 0.95658454 Å, H–O–H 105.222726°.
            let r = try load("h2o.arc")
            let a = r.steps.last?.atoms ?? []
            try expect(a.count == 3, "3 atoms")
            let o = a.firstIndex { $0.atomicNumber == 8 } ?? 0, h = a.indices.filter { $0 != o }
            let u = a[h[0]].position - a[o].position, v = a[h[1]].position - a[o].position
            try expectClose(simd_length(u), 0.95658454, tol: 1e-4)
            try expectClose(acos(simd_dot(u, v) / simd_length(u) / simd_length(v)) * 180 / .pi, 105.222726, tol: 1e-3)
            try expectClose(r.energies.last ?? 0, -57.79898 * kcal, tol: 1e-8)
        },
        Check("io.mopac.damaged") {
            for f in ["h2o-force.out", "benzene.out", "o2_trip.out", "h2o.arc"] {
                try expectSurvivesDamage(try readText(testDataURL("io/mopac/" + f)), f) { try MopacOutput.parse($0).result }
            }
        },
    ]
}
