import Foundation
import MolCore
@testable import MolIO
import enum MolCompute.ProgramLocator

// I/O team checks (Lead 2). Sub-arrays live in IOChecks+<Area>.swift, one per worker.
extension Checks {
    // A list of lists: one long chain of + is too much for the type checker.
    private static let ioLists: [[Check]] = [
        ioCommon, ioGaussianInput, ioGaussianOutput, ioFormats, ioOrca, ioXTB, ioMolden, ioQChem, ioCalcSpec,
        ioDetect, ioRunInfo, ioRunInfo2, ioCompanions, ioPDBOrders, ioPDBProtein, ioCatalog, ioGaussianInputCheck,
        ioMMCIF, ioOptTrajectory, ioZMatrixTable, ioPrograms, ioCharges, ioCrystal, ioDisorder, ioShell, ioMD, ioDemon,
        ioXYZText, ioProfile, ioNWChem, ioSearch, ioGuessedOrders, ioFuzz, ioReaderFuzz, ioReaderLimits,
        ioGaussianResave, ioCalcSetup, ioDocking, ioQChemOrbitals, ioCalcOptions,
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
        Check("io.folderListing.linksAndLockedFolders") {
            // One broken link, or one folder that may not be opened (every drive has one), used to empty the whole list; a folder that is
            // itself a link was always empty.
            #if os(Windows)
            let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("vv-links-\(UUID().uuidString)")
            let target = root.appendingPathComponent("target"), via = root.appendingPathComponent("via")
            let box = root.appendingPathComponent("box"), locked = box.appendingPathComponent("locked")
            func system(_ program: String, _ arguments: [String]) throws {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\" + program)
                p.arguments = arguments
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                try p.run(); p.waitUntilExit()
                try expect(p.terminationStatus == 0, "\(program) \(arguments.joined(separator: " "))")
            }
            func link(_ at: URL, to: URL) throws { try system("cmd.exe", ["/d", "/c", "mklink", "/J", ProgramLocator.nativePath(at), ProgramLocator.nativePath(to)]) }
            func names(_ u: URL) -> [String] { FolderListing.entries(in: u).map { ($0.isFolder ? "/" : "") + $0.name } }
            for u in [target, locked] { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
            defer { try? fm.removeItem(at: root) }
            let (m, t) = fuzzTrajectory(waters: 4, frames: 2)
            try XTCFormat.write(t).write(to: target.appendingPathComponent("run.xtc"))
            try Data(GROFormat.write(m).utf8).write(to: target.appendingPathComponent("system.gro"))
            try Data("x".utf8).write(to: box.appendingPathComponent("a.xyz"))
            try link(via, to: target)
            try link(box.appendingPathComponent("linked"), to: target)
            try link(box.appendingPathComponent("broken"), to: root.appendingPathComponent("nowhere"))
            try system("icacls.exe", [ProgramLocator.nativePath(locked), "/deny", "*S-1-1-0:(RD)"])   // Everyone: not to be listed
            defer { try? system("icacls.exe", [ProgramLocator.nativePath(locked), "/remove:d", "*S-1-1-0"]) }
            try expect(names(box) == ["/linked", "/locked", "a.xyz"], "\(names(box))")
            try expect(names(via) == ["system.gro"] && names(target) == ["system.gro"], "through a link: \(names(via))")
            try expect(MDTrajectoryLoader.findTopology(for: via.appendingPathComponent("run.xtc"))?.lastPathComponent == "system.gro", "the structure of a trajectory in a linked folder")
            let nowhere = root.appendingPathComponent("nowhere")
            try expect(FolderListing.items(in: locked) == nil && FolderListing.items(in: nowhere) == nil, "locked and missing folders")
            try expect(FolderListing.isFolder(locked) && FolderListing.isFolder(via) && !FolderListing.isFolder(nowhere)
                       && !FolderListing.isFolder(box.appendingPathComponent("a.xyz")), "a locked folder is there")
            // A folder whose path is longer than the 260 characters of old Windows programs.
            var deep = root.appendingPathComponent("deep")
            for _ in 0..<6 { deep = deep.appendingPathComponent(String(repeating: "long folder name ", count: 3) + "x") }
            try fm.createDirectory(at: deep, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: deep.appendingPathComponent("b.xyz"))
            try expect(deep.path.count > 300 && names(deep) == ["b.xyz"], "a long path: \(deep.path.count) characters, \(names(deep))")
            #else
            print("    SKIP (Windows)")
            #endif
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
