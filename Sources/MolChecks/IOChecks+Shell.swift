import Foundation
import MolCore
import MolIO

// File conversion (macOS 705440a FileConversion), clipboard text classification and drop routing
// (macOS 412ed36 ClipboardStructure / DropKind). Windows engine: files.convert, `convert`, edit.parseFragment.
extension Checks {
    static let ioShell: [Check] = [
        Check("io.convert.formatsAndFrames") {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("vv-convert-\(UUID().uuidString)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }
            // An XYZ trajectory keeps every frame in SDF and gets bonds; MOL holds one structure.
            let traj = dir.appendingPathComponent("traj.xyz")
            try fm.copyItem(at: testDataURL("io/xyz_traj.xyz"), to: traj)
            let nIn = try MolecularFileLoader.load(url: traj).molecules.count
            let sdf = try FileConversion.convert(traj, to: .sdf)
            try expect(sdf.url.lastPathComponent == "traj.sdf" && sdf.frameCount == nIn, "\(sdf)")
            let back = try MolecularFileLoader.load(url: sdf.url)
            try expect(back.format == .sdf && back.molecules.count == nIn && !(back.molecules.first?.bonds.isEmpty ?? true), "sdf frames/bonds")
            let mol = try FileConversion.convert(traj, to: .mol)
            try expect(mol.frameCount == 1, "mol one frame")
            // Never overwrites: a second conversion gets "_2".
            let again = try FileConversion.convert(traj, to: .sdf)
            try expect(again.url.lastPathComponent == "traj_2.sdf", again.url.lastPathComponent)
            // A Gaussian output gives its final geometry, with the job's charge/multiplicity, as an ORCA input.
            let log = dir.appendingPathComponent("water.log")
            try fm.copyItem(at: testDataURL("io/gaussian/water_optfreq_td.log"), to: log)
            let inp = try FileConversion.convert(log, to: .orcaInput)
            try expect(inp.url.pathExtension == "inp" && inp.frameCount == 1 && inp.atomCount == 3, "\(inp)")
            let orca = try MolecularFileLoader.load(url: inp.url)
            try expect(orca.format == .orcaInput && orca.molecules.last?.atoms.count == 3, "orca input reads back")
            // Names the command accepts; outputs are not writable targets.
            try expect(FileConversion.format(named: ".gjf") == .gaussianInput && FileConversion.format(named: "orca") == .orcaInput)
            try expect(FileConversion.format(named: "log") == nil && FileConversion.format(named: "png") == nil)
            try expect(!FileConversion.targets(from: .xyz).contains(.xyz) && FileConversion.targets(from: .gaussianOutput).contains(.xyz))
            // An explicit destination is used (and also never overwritten).
            let named = try FileConversion.convert(traj, to: .pdb, destination: dir.appendingPathComponent("out.pdb"))
            try expect(named.url.lastPathComponent == "out.pdb" && fm.fileExists(atPath: named.url.path), named.url.lastPathComponent)
        },
        Check("io.detect.orcaInputWithCommentLine") {
            // ORCA inputs may open with "# comment" lines (705440a fix; the Windows sniffer already skipped them).
            let text = "# water single point\n# by hand\n! B3LYP def2-SVP\n* xyz 0 1\nO 0 0 0\nH 0.96 0 0\nH -0.24 0.93 0\n*\n"
            try expect(MoleculeFileFormat.detect(contents: text) == .orcaInput, "\(String(describing: MoleculeFileFormat.detect(contents: text)))")
            try expect(MoleculeFileFormat.detect(contents: "#p B3LYP/6-31G(d) opt\n\ntitle\n\n0 1\nO 0 0 0\n\n") == .gaussianInput)
        },
        Check("io.clipboard.bareCoordinates") {
            guard case .coordinates(let m)? = ClipboardStructure.classify("O 0.0 0.0 0.0\nH 0.96 0 0\nH -0.24 0.93 0\n") else { throw CheckFailure(description: "not coordinates") }
            try expect(m.atoms.map(\.atomicNumber) == [8, 1, 1])
            // Gaussian: charge/multiplicity line, freeze codes, numbered labels, fragment tags.
            guard case .coordinates(let g)? = ClipboardStructure.classify("0 2\nC1 0 0.0 0.0 0.0\nCl(Fragment=1)  -1  1.8 0 0\n") else { throw CheckFailure(description: "gaussian") }
            try expect(g.atoms.map(\.atomicNumber) == [6, 17] && g.multiplicity == 2, "\(g.atoms.map(\.atomicNumber))")
            try expectClose(g.atoms[1].position.x, 1.8)
            // ORCA block and atomic numbers.
            guard case .coordinates(let o)? = ClipboardStructure.classify("* xyz -1 1\n8 0 0 0\n1 0.97 0 0\n*\n") else { throw CheckFailure(description: "orca") }
            try expect(o.charge == -1 && o.atoms.count == 2)
            // XYZ with its count and comment line.
            guard case .coordinates(let x)? = ClipboardStructure.classify("2\nhydrogen\nH 0 0 0\nH 0.74 0 0") else { throw CheckFailure(description: "xyz") }
            try expect(x.atoms.count == 2)
            // One coordinate line is an atom, not methane from the SMILES "C".
            guard case .coordinates(let one)? = ClipboardStructure.classify("C 0 0 0") else { throw CheckFailure(description: "single line") }
            try expect(one.atoms.count == 1)
        },
        Check("io.clipboard.smilesAndRejects") {
            for s in ["CCO", "c1ccccc1", "CC(=O)Oc1ccccc1C(=O)O aspirin", "[Na+].[Cl-]", "N#N"] {
                guard case .smiles? = ClipboardStructure.classify(s) else { throw CheckFailure(description: "\(s) not SMILES") }
            }
            guard case .smiles(let a)? = ClipboardStructure.classify("CC(=O)Oc1ccccc1C(=O)O aspirin") else { return }
            try expect(a == "CC(=O)Oc1ccccc1C(=O)O", "name dropped")
            for s in ["Hello", "Caffeine", "the quick brown fox", "", "1 2 3", "C 0 0", "X 0 0 0"] {
                try expect(ClipboardStructure.classify(s) == nil, "'\(s)' accepted")
            }
        },
        Check("io.clipboard.fileText") {
            let mol = try String(contentsOf: testDataURL("io/mol_ethanol.mol"), encoding: .utf8)
            guard case .file(let f)? = ClipboardStructure.classify(mol) else { throw CheckFailure(description: "molfile not recognised") }
            try expect(f.format == .mol && f.molecule.atoms.count == 9, "\(f.molecule.atoms.count)")
            // A whole Gaussian output pasted as text.
            let log = try String(contentsOf: testDataURL("io/gaussian/water_optfreq_td.log"), encoding: .utf8)
            guard case .file(let g)? = ClipboardStructure.classify(log) else { throw CheckFailure(description: "gaussian output text") }
            try expect(g.format == .gaussianOutput && g.molecules.last?.atoms.count == 3, "\(g.format)")
        },
        Check("io.dropKind") {
            try expect(DropKind.classify(fileExtension: "vibeview") == .session)
            try expect(DropKind.classify(fileExtension: "SMI") == .collection && DropKind.classify(fileExtension: "csv") == .collection)
            try expect(DropKind.classify(fileExtension: "log") == .structure && DropKind.classify(fileExtension: "") == .structure)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-drop-\(UUID().uuidString).d")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try expect(DropKind.classify(dir) == .folder, "folder with a dot in its name")
            try expect(DropKind.classify(testDataURL("io/mol_ethanol.mol")) == .structure)
        },
    ]
}
