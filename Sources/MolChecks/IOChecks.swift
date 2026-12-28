import Foundation
import MolCore
import MolIO

// I/O team checks (Lead 2). Sub-arrays live in IOChecks+<Area>.swift, one per worker.
extension Checks {
    static let ioCore: [Check] = ioCommon + ioGaussianInput + ioGaussianOutput + ioFormats + ioOrca + ioXTB + ioMolden + ioQChem + ioFchkAndSetup + ioDetect + ioRunInfo + ioRunInfo2 + ioCompanions + ioPDBOrders + ioZMatrixTable + ioPDBProtein + ioGaussianInputCheck + ioMMCIF + ioOptTrajectory + ioCrystal + ioClipboard + ioCharges + ioMD + ioDemon + ioXYZText + ioNWChem + ioProfile + ioPreview + ioSearch + ioGuessedOrders + ioFuzz + ioGaussianResave
    /// Added after 0.8.0; in a list of its own because one long chain of + is too much for the type checker.
    static let ioMore: [[Check]] = [ioDocking, ioQChemOrbitals, ioPrograms, ioPolymer,
                                      ioVasp, ioEspresso, ioCP2K, ioPsi4, ioMopac, ioTurbomole]
    static let io: [Check] = ioCore + ioMore.flatMap { $0 }

    static let ioCommon: [Check] = [
        Check("io.folderListing.foldersFirstOpenableOnly") {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("vv-folder-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: root) }
            for d in ["b_sub", "a_sub", "pkg.app"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
            for f in ["mol10.xyz", "mol2.xyz", "run.OUT", "notes.txt", "fig.png", ".hidden.xyz", "h2co.molden.input", "w.gjf"] {
                try Data("x".utf8).write(to: root.appendingPathComponent(f))
            }
            let names = FolderListing.entries(in: root).map { ($0.isFolder ? "/" : "") + $0.name }
            try expect(names == ["/a_sub", "/b_sub", "h2co.molden.input", "mol2.xyz", "mol10.xyz", "run.OUT", "w.gjf"], "\(names)")
            try expect(FolderListing.entries(in: root.appendingPathComponent("missing")).isEmpty, "missing folder")
            // Real data: every file the browser lists in the ORCA folder detects as a format.
            let orca = FolderListing.entries(in: testDataURL("io/orca")).filter { !$0.isFolder }
            try expect(!orca.isEmpty && orca.allSatisfy { MoleculeFileFormat.detect(url: $0.url) != nil }, "orca files detect")
        },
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
            // Never overwrites: a second conversion gets "_2" (no spaces in generated names).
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
        },
        Check("io.common.elements") {
            try expect(IOElements.atomicNumber(label: "C1") == 6)
            try expect(IOElements.atomicNumber(label: "Cl-CL-0.1") == 17)
            try expect(IOElements.atomicNumber(label: "8") == 8)
            try expect(IOElements.symbol(26) == "Fe")
        },
        Check("io.common.fortranDouble") {
            try expectClose(parseFortranDouble("1.5D-02")!, 0.015)
        },
        Check("io.basis.counts") {
            let sp = BasisSet.Shell(atomIndex: 0, center: .zero, angularMomentum: 1, isSP: true, isPure: false, exponents: [1], coefficients: [1], spCoefficients: [1])
            let d5 = BasisSet.Shell(atomIndex: 0, center: .zero, angularMomentum: 2, isPure: true, exponents: [1], coefficients: [1])
            let f10 = BasisSet.Shell(atomIndex: 0, center: .zero, angularMomentum: 3, isPure: false, exponents: [1], coefficients: [1])
            let b = BasisSet(shells: [sp, d5, f10])
            try expect(b.functionCount == 19 && b.shellOffsets == [0, 4, 9])
            try expect(BasisSet.cartesianOrder(4).count == 15 && BasisSet.pureOrder(2) == [0, 1, -1, 2, -2])
        },
    ]
}
