import Foundation
import SwiftUI
import UniformTypeIdentifiers
import MolCore
import MolIO

// SHARED APP CORE (owned by Lead 4). Reading/writing is delegated to IOBridge.

public extension UTType {
    static let gaussianInput = UTType(exportedAs: "io.github.clevinliju.vibeview.gaussian-input", conformingTo: .plainText)
    static let gaussianOutput = UTType(exportedAs: "io.github.clevinliju.vibeview.gaussian-output", conformingTo: .plainText)
    static let formattedCheckpoint = UTType(exportedAs: "io.github.clevinliju.vibeview.fchk", conformingTo: .plainText)
    static let cubeFile = UTType(exportedAs: "io.github.clevinliju.vibeview.cube", conformingTo: .plainText)
    static let xyzFile = UTType(exportedAs: "io.github.clevinliju.vibeview.xyz", conformingTo: .plainText)
    static let pdbFile = UTType(exportedAs: "io.github.clevinliju.vibeview.pdb", conformingTo: .plainText)
    static let mmcifFile = UTType(exportedAs: "io.github.clevinliju.vibeview.mmcif", conformingTo: .plainText)
    static let mdlMolFile = UTType(exportedAs: "io.github.clevinliju.vibeview.mol", conformingTo: .plainText)
    static let sdfFile = UTType(exportedAs: "io.github.clevinliju.vibeview.sdf", conformingTo: .plainText)
    static let cmlFile = UTType(exportedAs: "io.github.clevinliju.vibeview.cml", conformingTo: .xml)
    static let mol2File = UTType(exportedAs: "io.github.clevinliju.vibeview.mol2", conformingTo: .plainText)
    static let pdbqtFile = UTType(exportedAs: "io.github.clevinliju.vibeview.pdbqt", conformingTo: .plainText)
    static let orcaInput = UTType(exportedAs: "io.github.clevinliju.vibeview.orca-input", conformingTo: .plainText)
    static let moldenFile = UTType(exportedAs: "io.github.clevinliju.vibeview.molden", conformingTo: .plainText)
    static let orcaHessian = UTType(exportedAs: "io.github.clevinliju.vibeview.orca-hessian", conformingTo: .plainText)
    static let vaspFile = UTType(exportedAs: "io.github.clevinliju.vibeview.vasp", conformingTo: .plainText)
    static let groFile = UTType(exportedAs: "io.github.clevinliju.vibeview.gro", conformingTo: .plainText)
    static let aimWavefunction = UTType(exportedAs: "io.github.clevinliju.vibeview.aim-wavefunction", conformingTo: .plainText)
    static let mdTrajectory = UTType(exportedAs: "io.github.clevinliju.vibeview.md-trajectory", conformingTo: .data)
}

/// One entry per supported format. `ext` is the canonical extension passed to IOBridge.
public struct MolFormat: Sendable, Hashable {
    public let name: String
    public let type: UTType
    public let extensions: [String]
    public let canWrite: Bool
    public var ext: String { extensions[0] }

    public static let all: [MolFormat] = [
        MolFormat(name: "Gaussian Input", type: .gaussianInput, extensions: ["com", "gjf"], canWrite: true),
        MolFormat(name: "Calculation Output", type: .gaussianOutput, extensions: ["log", "out", "gamout", "gukout", "diracout", "nwout", "outcar", "pwo", "pwout", "cp2kout", "psi4out", "mopout", "arc", "tmout"], canWrite: false),
        MolFormat(name: "Formatted Checkpoint", type: .formattedCheckpoint, extensions: ["fchk", "fch"], canWrite: false),
        MolFormat(name: "Cube", type: .cubeFile, extensions: ["cube", "cub"], canWrite: false),
        MolFormat(name: "XYZ", type: .xyzFile, extensions: ["xyz"], canWrite: true),
        MolFormat(name: "PDB", type: .pdbFile, extensions: ["pdb", "ent"], canWrite: true),
        MolFormat(name: "PDBx/mmCIF", type: .mmcifFile, extensions: ["cif", "mmcif"], canWrite: false),
        MolFormat(name: "MDL Molfile", type: .mdlMolFile, extensions: ["mol"], canWrite: true),
        MolFormat(name: "SD File", type: .sdfFile, extensions: ["sdf", "sd"], canWrite: true),
        MolFormat(name: "CML", type: .cmlFile, extensions: ["cml"], canWrite: true),
        MolFormat(name: "Tripos MOL2", type: .mol2File, extensions: ["mol2"], canWrite: true),
        MolFormat(name: "AutoDock PDBQT", type: .pdbqtFile, extensions: ["pdbqt"], canWrite: false),
        MolFormat(name: "ORCA Input", type: .orcaInput, extensions: ["inp"], canWrite: false),
        MolFormat(name: "Molden", type: .moldenFile, extensions: ["molden"], canWrite: false),
        MolFormat(name: "AIM Wavefunction", type: .aimWavefunction, extensions: ["wfn", "wfx"], canWrite: false),
        MolFormat(name: "ORCA Hessian", type: .orcaHessian, extensions: ["hess"], canWrite: false),
        MolFormat(name: "VASP POSCAR", type: .vaspFile, extensions: ["vasp", "poscar"], canWrite: true),
        MolFormat(name: "GROMACS GRO", type: .groFile, extensions: ["gro"], canWrite: true),
        MolFormat(name: "MD Trajectory", type: .mdTrajectory, extensions: ["xtc", "trr", "dcd", "mdcrd"], canWrite: false),
    ]
    public static func forType(_ t: UTType) -> MolFormat? { all.first { t.conforms(to: $0.type) } }
    public static func forExtension(_ e: String) -> MolFormat? { all.first { $0.extensions.contains(e.lowercased()) } }
}

public struct MoleculeDocument: FileDocument {
    public var molecule: Molecule
    public var result: CalculationResult?
    /// Original text of the file (for e.g. showing the source of a log).
    public var sourceFormat: MolFormat?
    public var wavefunction: Wavefunction?
    /// MD frames carried by the file (multi-frame GRO).
    public var trajectory: MDTrajectory?
    /// The jobs of an opened Gaussian input: saving it again keeps their route, Link 0 lines, sections and further
    /// (Link1) jobs and replaces only the structure.
    public var gaussianJobs: [GaussianJob]?

    public init(molecule: Molecule = Molecule(title: "Untitled"), result: CalculationResult? = nil) {
        self.molecule = molecule
        self.result = result
    }

    /// Our own UTIs plus the generic types the system often assigns to these extensions (.log → com.apple.log,
    /// .out/.inp → plain text or data); the actual format is then decided from the extension and content.
    public static var readableContentTypes: [UTType] {
        MolFormat.all.map(\.type) + [.plainText, .text, UTType("com.apple.log"), .xml, .data].compactMap { $0 }
    }
    public static var writableContentTypes: [UTType] { MolFormat.all.filter(\.canWrite).map(\.type) }

    public init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        let byExt = configuration.file.filename.flatMap { MolFormat.forExtension(($0 as NSString).pathExtension) }
        let fmt = MolFormat.all.first { $0.type == configuration.contentType } ?? byExt ?? MolFormat.forType(configuration.contentType)
        let ext = fmt?.ext ?? ((configuration.file.filename ?? "") as NSString).pathExtension
        let t0 = CFAbsoluteTimeGetCurrent()
        // Big files were already read on a background thread while the "Opening …" panel showed (OpeningProgress).
        let folder = PreparsedFiles.takeFolder(fileName: configuration.file.filename, bytes: data.count)
        let loaded = try PreparsedFiles.take(fileName: configuration.file.filename, bytes: data.count)?.get()
            ?? IOBridge.read(data: data, ext: ext, fileName: configuration.file.filename, directory: folder)
        if AppEnv.isSet("PERF") {
            let line = "document read: \(configuration.file.filename ?? "?") (\(data.count) bytes, \(loaded.molecule.atoms.count) atoms) in \(String(format: "%.1f ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000))"
            let at = Date()
            DispatchQueue.main.async { PerfProbe.log(line, at: at) }
        }
        molecule = loaded.molecule
        result = loaded.result
        wavefunction = loaded.wavefunction
        trajectory = loaded.trajectory
        sourceFormat = fmt
        if fmt?.type == .gaussianInput, let jobs = try? GaussianInputReader.parse(String(decoding: data, as: UTF8.self)), !jobs.isEmpty {
            gaussianJobs = jobs
        }
    }

    public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        // Never write structure text over a calculation log or other read-only source file.
        guard let fmt = MolFormat.all.first(where: { $0.type == configuration.contentType }), fmt.canWrite else {
            throw CocoaError(.fileWriteUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey:
                "This file type is read-only in VibeView. Use File ▸ Save As… or Duplicate to save the structure as .com (Gaussian), .xyz, .mol, .pdb or .cml."])
        }
        // An opened Gaussian input keeps its own setup; only the structure is new.
        if fmt.type == .gaussianInput, var jobs = gaussianJobs, !jobs.isEmpty {
            jobs[0] = jobs[0].replacingStructure(with: molecule)
            return FileWrapper(regularFileWithContents: Data(GaussianInputWriter.write(jobs).utf8))
        }
        let data = try IOBridge.write(molecule, ext: fmt.ext)
        return FileWrapper(regularFileWithContents: data)
    }
}
