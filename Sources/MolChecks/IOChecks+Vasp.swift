import Foundation
import MolCore
import MolSIMD
import MolIO

// VASP. TestData/io/vasp: relaxation.outcar and relaxation_vasprun.xml are two runs of bcc lithium from the pymatgen test
// files (MIT licence), cut to the parts that are read (k-points, electronic iterations, densities of states removed);
// co_vibrations.outcar is synthetic, in the layout of VASP 6.3.

fileprivate func load(_ n: String) throws -> LoadedMolecularFile { try MolecularFileLoader.load(url: testDataURL("io/vasp/" + n)) }

/// eV per Hartree (CODATA 2018).
fileprivate let eV = 27.211386245988

/// The calculation of a file that must have one.
func unwrapResult(_ l: LoadedMolecularFile) throws -> CalculationResult {
    guard let r = l.result else { throw CheckFailure(description: "no calculation in \(l.format)") }
    return r
}

/// Cuts a text at many places and damages lines of it: each piece gives a result or a MolIOError, never a crash or wrong arrays.
func expectSurvivesDamage(_ text: String, pieces: Int = 24, _ label: String, _ parse: (String) throws -> CalculationResult) throws {
    let bytes = Array(text.utf8)
    func check(_ s: String, _ what: String) throws {
        let r: CalculationResult
        do { r = try parse(s) } catch is MolIOError { return } catch { throw CheckFailure(description: "\(label), \(what): \(error)") }
        try expect(r.energies.isEmpty || r.energies.count == r.steps.count, "\(label), \(what): \(r.energies.count) energies, \(r.steps.count) steps")
        try expect(r.energies.allSatisfy(\.isFinite), "\(label), \(what): energy not finite")
        try expect(r.steps.allSatisfy { m in m.atoms.allSatisfy { $0.position.x.isFinite && $0.position.y.isFinite && $0.position.z.isFinite } }, "\(label), \(what): position not finite")
        let n = r.steps.last?.atoms.count ?? 0
        try expect(r.normalModes.allSatisfy { $0.displacements.count == n }, "\(label), \(what): modes and atoms differ")
        for (k, q) in r.extras?.charges ?? [:] { try expect(q.count == n, "\(label), \(what): \(q.count) \(k) charges, \(n) atoms") }
    }
    for k in 1..<pieces { try check(String(decoding: bytes[..<(bytes.count * k / pieces)], as: UTF8.self), "cut at \(k)/\(pieces)") }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    for k in 0..<pieces {
        // every 7th line dropped, halved, or its numbers blown up
        let damaged = lines.enumerated().compactMap { i, l -> Substring? in
            guard (i + k) % 7 == 0 else { return l }
            switch k % 3 {
            case 0: return nil
            case 1: return l.prefix(l.count / 2)
            default: return Substring(l.replacingOccurrences(of: ".", with: "9999999"))
            }
        }
        try check(damaged.joined(separator: "\n"), "damage \(k)")
    }
}

extension Checks {
    static let ioVasp: [Check] = [
        Check("io.vasp.detect") {
            for f in ["relaxation.outcar", "co_vibrations.outcar", "relaxation_vasprun.xml"] {
                let text = try readText(testDataURL("io/vasp/" + f))
                try expect(MoleculeFileFormat.detect(contents: text) == .vaspOutput, "\(f) by content")
                try expect(MoleculeFileFormat.detect(url: testDataURL("io/vasp/" + f)) == .vaspOutput, "\(f) by url")
            }
            for n in ["OUTCAR", "OUTCAR.relax1", "job_OUTCAR", "vasprun.xml"] { try expect(VaspOutput.matchesFileName(n), n) }
            for n in ["POSCAR", "molecule.xml", "outcome.txt"] { try expect(!VaspOutput.matchesFileName(n), n) }
        },
        Check("io.vasp.outcar.relaxation") {
            let l = try load("relaxation.outcar"), r = try unwrapResult(l)
            try expect(l.molecules.count == 3 && r.steps.count == 3, "3 ionic steps, got \(r.steps.count)")
            for (e, want) in zip(r.energies, [-1.920020, -1.922180, -1.924600]) { try expectClose(e * eV, want, tol: 1e-6) }
            try expect(r.steps.allSatisfy { $0.atoms.map(\.atomicNumber) == [3] }, "lithium")
            // The cell relaxes: the last one is a = 3.439502660 Å.
            try expectClose(r.steps[2].cell?.b.y ?? 0, 3.439502660, tol: 1e-8)
            try expect((r.steps[0].cell?.b.y ?? 0) > 3.45, "first cell \(r.steps[0].cell?.b.y ?? 0)")
            try expect(r.extras?.optimizationConverged == true && r.normalTermination, "converged, finished")
            try expect(r.extras?.program == "VASP", "program")
            let i = r.extras?.info
            try expect(i?.energyLabel?.contains("sigma->0") == true && i?.jobTypes == ["Optimization"], "\(String(describing: i))")
        },
        Check("io.vasp.xml.relaxation") {
            let r = try unwrapResult(try load("relaxation_vasprun.xml"))
            // The last <calculation> gives e_0_energy as 0: the value of its last electronic step counts.
            try expect(r.steps.count == 3 && r.energies.count == 3, "\(r.steps.count) steps")
            try expectClose((r.energies.last ?? 0) * eV, -1.92459954, tol: 1e-7)
            try expect(r.steps.allSatisfy { $0.atoms.map(\.atomicNumber) == [3] && $0.cell != nil }, "lithium in a cell")
            try expect(r.normalTermination, "finished")
        },
        Check("io.vasp.outcar.vibrations") {
            let r = try unwrapResult(try load("co_vibrations.outcar"))
            // The displaced structures are not steps of anything.
            try expect(r.steps.count == 1, "\(r.steps.count) structures")
            try expect(r.steps[0].atoms.map(\.atomicNumber) == [6, 8], "CO")
            try expectClose(r.steps[0].atoms[0].position.z, 4.4279, tol: 1e-9)
            try expectClose((r.energies.first ?? 0) * eV, -14.7821, tol: 1e-6)
            // Six modes, three of them translations of the whole cell; f/i is imaginary.
            let f = r.normalModes.map(\.frequency)
            try expect(f.count == 3, "modes \(f)")
            try expectClose(f[0], -38.1, tol: 1e-9)
            try expectClose(f[1], 45.25, tol: 1e-9)
            try expectClose(f[2], 2100.5, tol: 1e-9)
            // Reduced mass 1/Σu² of the normalised displacements (Gaussian's convention): M/(m₁/m₂ + m₂/m₁); the carbon moves m(O)/m(C) times as far as the oxygen.
            let m = r.normalModes[2]
            try expectClose(m.reducedMass ?? 0, 28.011 / (12.011 / 16 + 16 / 12.011), tol: 2e-3)
            try expectClose(m.displacements[0].z / m.displacements[1].z, -16 / 12.011, tol: 1e-3)
        },
        Check("io.vasp.damaged") {
            for f in ["relaxation.outcar", "co_vibrations.outcar", "relaxation_vasprun.xml"] {
                try expectSurvivesDamage(try readText(testDataURL("io/vasp/" + f)), f) { try VaspOutput.parse($0).result }
            }
        },
    ]
}
