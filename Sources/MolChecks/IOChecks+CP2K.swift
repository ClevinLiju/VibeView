import Foundation
import MolCore
import MolSIMD
import MolIO

// CP2K. TestData/io/cp2k: water_opt.out with H2O-pos-1.xyz (2.6.2) come from the test files of the NOMAD electronic parsers
// (Apache-2.0), without the SCF iterations; water_freq.out is synthetic, in the layout of 2024.1.

fileprivate func url(_ n: String) -> URL { testDataURL("io/cp2k/" + n) }

extension Checks {
    static let ioCP2K: [Check] = [
        Check("io.cp2k.optimization") {
            var l = try MolecularFileLoader.load(url: url("water_opt.out"))
            try expect(l.format == .cp2kOutput, "\(l.format)")
            // The output alone holds the starting structure and says where the others are.
            let alone = try CP2KOutput.parse(try readText(url("water_opt.out"))).result
            try expect(alone.steps.count == 1, "\(alone.steps.count) structures in the output")
            try expectClose(alone.energies.first ?? 0, -17.163667082526786, tol: 1e-10)
            try expect(alone.extras?.messages.contains { $0.contains("H2O-pos-1.xyz") } == true, "names the trajectory")
            // With H2O-pos-1.xyz next to it: the start and the 12 steps, for converting and aligning as well.
            try expect(l.molecules.count == 13, "\(l.molecules.count) structures")
            let report = CompanionFiles.merge(into: &l, primaryURL: url("water_opt.out"))
            try expect(report.contains { $0.used && $0.url.lastPathComponent == "H2O-pos-1.xyz" }, "named as loaded")
            let r = try unwrapResult(l)
            try expect(r.steps.count == 13 && r.energies.count == 13, "\(r.steps.count) structures: \(report)")
            try expectClose(r.energies[0], -17.163667082526786, tol: 1e-10)
            try expectClose(r.energies[1], -17.1643447508, tol: 1e-9)
            try expectClose(r.energies[12], -17.1646347711, tol: 1e-9)
            try expectClose(r.steps[12].atoms[1].position.x, 12.4754916182, tol: 1e-9)
            try expect(r.extras?.optimizationConverged == true, "converged")
            try expectClose(r.extras?.stepInfo?[1].maxForce ?? 0, 0.0182785685, tol: 1e-10)
            try expectClose(r.extras?.charges["Hirshfeld"]?[0] ?? 0, -0.554, tol: 1e-9)
            try expect(r.extras?.messages.contains { $0.contains("pos-1.xyz") } == false, "nothing missing any more")
        },
        Check("io.cp2k.vibrations") {
            let l = try MolecularFileLoader.load(url: url("water_freq.out")), r = try unwrapResult(l)
            try expect(l.format == .cp2kOutput && r.steps.count == 1, "\(l.format)")
            try expectClose(r.energies.first ?? 0, -17.221012345678, tol: 1e-9)
            try expect(r.steps[0].cell == nil, "a molecule without periodicity has no cell")
            try expect(r.normalModes.count == 3, "\(r.normalModes.count) modes")
            for (m, w) in zip(r.normalModes, [(-1605.25, 61.25), (3650.5, 3.5), (3755.75, 44.75)]) {
                try expectClose(m.frequency, w.0, tol: 1e-6)
                try expectClose(m.irIntensity, w.1, tol: 1e-6)
            }
            try expectClose(r.normalModes[0].displacements[1].y, 0.43, tol: 1e-9)
            let t = r.extras?.thermochemistry
            try expectClose(t?.zeroPointEnergy ?? 0, 44.3 / 2625.4996394799, tol: 1e-8)
            try expectClose(t?.entropy ?? 0, 0.189 * 298.15 / 2625.4996394799, tol: 1e-7)
            try expectClose(t?.pressure ?? 0, 1, tol: 1e-9)
            let i = r.extras?.info
            try expect(i?.method == "BLYP" && i?.dispersion == "D3BJ" && i?.basisSet == "TZV2P-GTH" && r.extras?.programVersion == "2024.1", "\(String(describing: i))")
        },
        Check("io.cp2k.damaged") {
            for f in ["water_opt.out", "water_freq.out"] {
                try expectSurvivesDamage(try readText(url(f)), f) { try CP2KOutput.parse($0).result }
            }
            // The share of exact exchange as a number too large for an integer.
            let text = try readText(url("water_freq.out"))
            func method(_ share: String) throws -> String? {
                try CP2KOutput.parse(text.replacingOccurrences(of: " FUNCTIONAL| BECKE88:", with: " HFX_INFO| FRACTION:      \(share)\n FUNCTIONAL| BECKE88:")).result.extras?.info?.method
            }
            try expect(try method("0.2000000000") == "B3LYP", "\(try method("0.2000000000") ?? "none")")
            try expect(try method("1.0E+300") == "BLYP", "\(try method("1.0E+300") ?? "none")")
        },
    ]
}
