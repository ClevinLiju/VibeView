import Foundation
import MolCore
import MolIO

// I/O team checks (Lead 2). Sub-arrays live in IOChecks+<Area>.swift, one per worker.
extension Checks {
    // A list of lists: one long chain of + is too much for the type checker.
    private static let ioLists: [[Check]] = [
        ioCommon, ioGaussianInput, ioGaussianOutput, ioFormats, ioOrca, ioXTB, ioMolden, ioQChem, ioCalcSpec,
        ioDetect, ioRunInfo, ioRunInfo2, ioCompanions, ioPDBOrders, ioPDBProtein, ioCatalog, ioGaussianInputCheck,
        ioMMCIF, ioOptTrajectory, ioZMatrixTable, ioPrograms, ioCharges, ioCrystal, ioShell, ioMD, ioDemon,
        ioXYZText, ioProfile, ioNWChem, ioSearch, ioGuessedOrders, ioFuzz, ioReaderFuzz, ioReaderLimits,
        ioGaussianResave, ioCalcSetup, ioDocking, ioQChemOrbitals,
        ioPolymer,
        ioVasp, ioEspresso, ioCP2K, ioPsi4, ioMopac, ioTurbomole,
    ]
    static let io: [Check] = ioLists.flatMap { $0 }

    static let ioCommon: [Check] = [
        // macOS 0.6.1 Files browser (FolderListing.swift; Windows engine method files.list).
        Check("io.folderListing.foldersFirstOpenableOnly") {
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appendingPathComponent("vv-folder-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: root) }
            for d in ["b_sub", "a_sub", "pkg.app"] { try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true) }
            for f in ["mol10.xyz", "mol2.xyz", "run.OUT", "notes.txt", "fig.png", ".hidden.xyz", "h2co.molden.input", "w.gjf", "s.vibeview"] {
                try Data("x".utf8).write(to: root.appendingPathComponent(f))
            }
            let names = FolderListing.entries(in: root).map { ($0.isFolder ? "/" : "") + $0.name }
            #if os(macOS)
            let folders = ["/a_sub", "/b_sub"]            // pkg.app is a package
            #else
            let folders = ["/a_sub", "/b_sub", "/pkg.app"] // no packages on Windows/Linux
            #endif
            try expect(names == folders + ["h2co.molden.input", "mol2.xyz", "mol10.xyz", "run.OUT", "w.gjf"], "\(names)")
            let extra = FolderListing.entries(in: root, extraExtensions: ["vibeview"]).map(\.name)
            try expect(extra.contains("s.vibeview"), "extra extensions \(extra)")
            try expect(FolderListing.entries(in: root.appendingPathComponent("missing")).isEmpty, "missing folder")
            try expect(FolderListing.naturalLess("File2", "file10") && !FolderListing.naturalLess("b", "A") && FolderListing.naturalLess("a", "b"))
            // Real data: every file the browser lists in the ORCA folder detects as a format.
            let orca = FolderListing.entries(in: testDataURL("io/orca")).filter { !$0.isFolder }
            try expect(!orca.isEmpty && orca.allSatisfy { MoleculeFileFormat.detect(url: $0.url) != nil }, "orca files detect")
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
