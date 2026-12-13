import Foundation
import MolCore
import MolIO
import simd

// Content sniffing for program outputs with generic extensions (.out/.log/.txt/none), and the
// one-call loader on top of it (Lead A, round 2).

fileprivate func detText(_ name: String) throws -> String { try String(contentsOf: testDataURL("io/" + name), encoding: .utf8) }

extension Checks {
    static let ioDetect: [Check] = [
        Check("io.detect.program_outputs_by_content") {
            let cases: [(String, MoleculeFileFormat)] = [
                ("orca/water_optfreq.out", .orcaOutput), ("orca/h2co_tddft.out", .orcaOutput), ("orca/oh_uhf.out", .orcaOutput),
                ("orca/water_optfreq.hess", .orcaHessian), ("orca/water_optfreq.inp", .orcaInput),
                ("orca/water_optfreq.molden.input", .molden),
                ("qchem/water_optfreq.out", .qchemOutput), ("qchem/h2co_tddft.out", .qchemOutput), ("qchem/water_optfreq.in", .qchemInput),
                ("xtb/xtb_water.out", .xtbOutput), ("gaussian/water_optfreq_td.log", .gaussianOutput),
            ]
            for (name, f) in cases {
                let t = try detText(name)
                try expect(MoleculeFileFormat.detect(contents: t) == f, "\(name): \(String(describing: MoleculeFileFormat.detect(contents: t)))")
                // a generic extension must not override the content
                for ext in ["out", "log", "txt", ""] {
                    try expect(MoleculeFileFormat.detect(contents: t, fileName: ext.isEmpty ? "job" : "job." + ext) == f, "\(name) as .\(ext)")
                }
            }
        },
        Check("io.detect.by_url_with_generic_extension") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-det-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let cases: [(String, String, MoleculeFileFormat, QCProgram)] = [
                ("orca/water_optfreq.out", "a.log", .orcaOutput, .orca),
                ("qchem/water_optfreq.out", "b.out", .qchemOutput, .qchem),
                ("xtb/xtb_water.out", "c.txt", .xtbOutput, .xtb),
                ("gaussian/water_optfreq_td.log", "d.out", .gaussianOutput, .gaussian),
                ("orca/water_optfreq.out", "noext", .orcaOutput, .orca),
            ]
            for (src, name, f, prog) in cases {
                let u = dir.appendingPathComponent(name)
                try detText(src).write(to: u, atomically: true, encoding: .utf8)
                try expect(MoleculeFileFormat.detect(url: u) == f, "\(src) as \(name): \(String(describing: MoleculeFileFormat.detect(url: u)))")
                let l = try MolecularFileLoader.load(url: u)
                try expect(l.format == f && l.program == prog, "\(name) loader \(l.format) \(String(describing: l.program))")
                if f != .xtbOutput { try expect(!l.molecule.atoms.isEmpty && l.result != nil, "\(name) has geometry + result") }
            }
        },
        Check("io.detect.loader_program_outputs") {
            let o = try MolecularFileLoader.load(text: try detText("orca/water_optfreq.out"))
            try expect(o.format == .orcaOutput && o.molecules.count > 1 && o.result?.normalModes.count == 3, "orca")
            let q = try MolecularFileLoader.load(text: try detText("qchem/water_optfreq.out"))
            try expect(q.format == .qchemOutput && q.result?.extras?.finalEnergy != nil, "qchem")
            let m = try MolecularFileLoader.load(text: try detText("orca/h2co_tddft.molden.input"))
            try expect(m.format == .molden && m.wavefunction != nil && m.molecule.atoms.count == 4, "molden wavefunction")
            let x = try MolecularFileLoader.load(text: try detText("xtb/xtb_water.out"))
            try expect(x.format == .xtbOutput && x.result?.extras?.finalEnergy != nil, "xtb")
        },
        Check("io.detect.prose_mentioning_programs_is_not_output") {
            try expect(MoleculeFileFormat.detect(contents: "notes: compare ORCA and Q-Chem and xtb results\n") == nil, "prose")
        },
    ]
}
