import Foundation
import MolCore
import MolIO
import MolAnalysis

// Pipek–Mezey localised orbitals (OrbitalLocalization) on real ORCA wavefunctions.

private func locWF(_ path: String) throws -> Wavefunction {
    guard let wf = try MoldenFile.read(url: testDataURL(path)).wavefunction else { throw CheckFailure(description: "no wavefunction in \(path)") }
    return wf
}

extension Checks {
    static let analysisLocalization: [Check] = [
        Check("analysis.localize.formaldehyde") {
            // H2CO, B3LYP/def2-SVP (ORCA 6.1.1): 8 occupied → C and O cores, two O lone pairs, the C=O σ and π, two C–H.
            let wf = try locWF("io/orca/h2co_tddft.molden.input")
            let t0 = Date()
            guard let r = OrbitalLocalization.pipekMezey(wf) else { throw CheckFailure(description: "nil") }
            print(String(format: "    %d sweeps in %.0f ms, objective %.4f → %.4f", r.sweeps, Date().timeIntervalSince(t0) * 1000, r.objectiveBefore, r.objectiveAfter))
            for o in r.orbitals { print(String(format: "      %-22@ %9.4f Eh  ", o.label as NSString, o.energy) + o.atoms.prefix(3).map { String(format: "%d:%.2f", $0.atom + 1, $0.population) }.joined(separator: " ")) }
            try expect(r.converged && r.objectiveAfter > r.objectiveBefore, "converged and more local")
            let labels = r.orbitals.map(\.label)
            let el = wf.atomicNumbers.enumerated().map { (Elements.symbol($0.element), $0.offset + 1) }
            let c = el.first { $0.0 == "C" }!.1, o = el.first { $0.0 == "O" }!.1
            try expect(labels.filter { $0.contains("core") }.count == 2, "two cores: \(labels)")
            try expect(labels.filter { $0.contains("O\(o) lone pair") }.count == 2, "two O lone pairs: \(labels)")
            try expect(labels.filter { $0.hasPrefix("C\(c)–O\(o) bond") }.count == 2, "C=O σ and π: \(labels)")
            try expect(labels.filter { $0.contains("bond") && $0.contains("H") }.count == 2, "two C–H: \(labels)")
            // Same occupied space: orthonormal, same density, same Σ⟨F⟩ (the trace is invariant).
            let basis = AnalysisBasis(wf.basis), n = basis.functionCount
            let S = AOIntegrals.overlap(basis)
            func dot(_ a: [Double], _ b: [Double]) -> Double {
                var t = 0.0; for mu in 0..<n { var s = 0.0; for nu in 0..<n { s += S[mu * n + nu] * b[nu] }; t += a[mu] * s }; return t
            }
            for i in r.orbitals.indices { for j in r.orbitals.indices {
                try expectClose(dot(r.orbitals[i].coefficients, r.orbitals[j].coefficients), i == j ? 1 : 0, tol: 1e-8)
            } }
            try expectClose(r.orbitals.map(\.energy).reduce(0, +), wf.alpha.energies.prefix(8).reduce(0, +), tol: 1e-8)
            let canon = WavefunctionSurfaces.densityMatrix(wf, spin: .alpha), loc = WavefunctionSurfaces.densityMatrix(r.wavefunction, spin: .alpha)
            try expect(zip(canon, loc).allSatisfy { abs($0 - $1) < 1e-8 }, "density unchanged")
            // Virtual orbitals untouched.
            try expect(Array(r.wavefunction.alpha.orbital(8)) == Array(wf.alpha.orbital(8)), "LUMO unchanged")
        },
        Check("analysis.localize.openShellAndEdge") {
            // OH radical (UHF/def2-SVP): alpha and beta sets localise separately; beta has one electron fewer.
            let wf = try locWF("analysis/oh_uhf_svp.molden")
            guard let a = OrbitalLocalization.pipekMezey(wf, spin: .alpha), let b = OrbitalLocalization.pipekMezey(wf, spin: .beta) else {
                throw CheckFailure(description: "nil") }
            try expect(a.orbitals.count == wf.alphaElectrons && b.orbitals.count == wf.betaElectrons, "\(a.orbitals.count)/\(b.orbitals.count)")
            try expect(a.wavefunction.beta == wf.beta && b.wavefunction.alpha == wf.alpha, "the other set is kept")
            try expect(a.orbitals.contains { $0.label.contains("–H") || $0.label.contains("H2") }, "an O–H bond: \(a.orbitals.map(\.label))")
            // Cancelled: nil.
            try expect(OrbitalLocalization.pipekMezey(wf, isCancelled: { true }) == nil, "cancel")
        },
    ]
}
