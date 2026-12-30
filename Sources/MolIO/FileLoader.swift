import Foundation
import MolCore

// One-call file loading for the app (Lead A, round 2): detect the format, parse it, and return
// geometry frames plus whatever results / wavefunction / volumes the file carries.

public struct LoadedMolecularFile: Sendable {
    public var format: MoleculeFileFormat
    /// Geometry frames in file order: opt/scan/IRC steps, trajectory frames, PDB models, SDF records.
    /// The last one is the one to show. Never empty.
    public var molecules: [Molecule]
    /// Calculation results (program outputs, fchk, molden, hess).
    public var result: CalculationResult?
    /// Basis set + MOs for orbital surfaces (fchk, molden).
    public var wavefunction: Wavefunction?
    /// Volumetric data (cube files): one grid per data set.
    public var volumes: [VolumeGrid] = []
    /// SD-file data items per record (parallel to `molecules` for .sdf).
    public var sdfProperties: [[SDFProperty]] = []
    /// Gaussian/ORCA/Q-Chem input: the program-neutral job when it could be recovered (best effort).
    public var program: QCProgram?
    /// Sibling files considered by `MolecularFileLoader.loadWithCompanions(url:)`
    /// (`used` marks the ones merged). Empty for a plain `load`.
    public var companions: [CompanionFile] = []

    public var molecule: Molecule { molecules.last ?? Molecule() }

    /// Leaves out what no calculation has and only a damaged file gives: impossible charges, multiplicities and electron counts
    /// (the arithmetic done with them later would overflow, which ends the process), vibrations of some of the atoms only, and
    /// orbitals in a basis with a negative exponent.
    mutating func dropDamagedCounts() {
        let charges = -9_999...9_999, multiplicities = 1...9_999, counts = 0...1_000_000_000
        func damaged(_ m: Molecule) -> Bool { !charges.contains(m.charge) || !multiplicities.contains(m.multiplicity) }
        func repair(_ ms: inout [Molecule]) {
            for k in ms.indices where damaged(ms[k]) {
                if !charges.contains(ms[k].charge) { ms[k].charge = 0 }
                if !multiplicities.contains(ms[k].multiplicity) { ms[k].multiplicity = 1 }
            }
        }
        repair(&molecules)
        if result?.steps.contains(where: damaged) == true { repair(&result!.steps) }
        // A vibration moves every atom of a structure in the file (the last job can be about another molecule), or its
        // displacements are not given: a damaged table can end before the last atom.
        if let r = result, !r.normalModes.isEmpty {
            let sizes = Set([0, molecule.atoms.count] + r.steps.map(\.atoms.count))
            if r.normalModes.contains(where: { !sizes.contains($0.displacements.count) }) { result!.normalModes.removeAll { !sizes.contains($0.displacements.count) } }
        }
        // Without that function the orbitals would look right and be wrong.
        if let shells = wavefunction?.basis.shells, shells.contains(where: { $0.exponents.contains { !($0 >= 0 && $0.isFinite) } }) { wavefunction = nil }
        if let old = result?.extras?.info {
            var i = old
            i.charge = i.charge.flatMap { charges.contains($0) ? $0 : nil }
            i.multiplicity = i.multiplicity.flatMap { multiplicities.contains($0) ? $0 : nil }
            i.electrons = i.electrons.flatMap { counts.contains($0) ? $0 : nil }
            i.basisFunctions = i.basisFunctions.flatMap { counts.contains($0) ? $0 : nil }
            if i != old { result!.extras!.info = i }
        }
    }
}

public enum MolecularFileLoader {
    /// Formats `write(_:format:)` can produce.
    public static let writableFormats: [MoleculeFileFormat] = [.xyz, .pdb, .mol, .sdf, .mol2, .cml, .poscar, .crystalCIF, .gaussianInput, .orcaInput, .qchemInput]

    public static func load(url: URL) throws -> LoadedMolecularFile {
        let text = try readText(url)
        ReadProgress.stage(0.1, 0.95)   // the readers of big outputs move the "Opening …" bar through this part
        guard let f = MoleculeFileFormat.detect(contents: text, fileName: url.lastPathComponent) ?? MoleculeFileFormat.detect(url: url) else {
            throw MolIOError.unsupported("unrecognized file format: \(url.lastPathComponent)")
        }
        var out = try load(text: f == .turbomoleData ? TurbomoleData.inlined(text, directory: url.deletingLastPathComponent()) : text, format: f)
        if f == .xtbOutput, out.molecules.first?.atoms.isEmpty ?? true {
            // xtb writes the geometry to separate files next to the log
            let dir = url.deletingLastPathComponent()
            for name in ["xtbopt.xyz", "xtbopt.coord.xyz", "xtblast.xyz"] {
                let u = dir.appendingPathComponent(name)
                if let t = try? readText(u), let ms = try? XYZFormat.parse(t), !ms.isEmpty { out.molecules = ms; break }
            }
            if let m = out.molecules.last, !m.atoms.isEmpty, var r = out.result {
                r.steps = [m]
                out.result = r
            }
        }
        // CP2K writes the steps to <project>-pos-1.xyz: without them converting or aligning would take the starting structure.
        if f == .cp2kOutput { out.companions = CompanionFiles.mergeCP2K(into: &out, primaryURL: url) }
        if f == .xtbOutput || f == .cp2kOutput { try checkPositions(out) }   // (their geometries come from other files)
        ReadProgress.stage(0.95, 1)
        return out
    }

    /// Parse `text` as `format`; with `format == nil` the content (and `fileName`) decide.
    public static func load(text: String, format: MoleculeFileFormat? = nil, fileName: String? = nil) throws -> LoadedMolecularFile {
        guard let f = format ?? MoleculeFileFormat.detect(contents: text, fileName: fileName) else {
            throw MolIOError.unsupported("unrecognized file format\(fileName.map { ": " + $0 } ?? "")")
        }
        var out = try parse(text: text, format: f)
        out.dropDamagedCounts()
        try checkPositions(out)
        // Readers that join atoms by distance leave every bond single: perceive the orders (GuessedBondOrders.swift).
        if f.guessesConnectivity {
            GuessedBondOrders.perceive(frames: &out.molecules)
            if var r = out.result, !r.steps.isEmpty { GuessedBondOrders.perceive(frames: &r.steps); out.result = r }
        }
        return out
    }

    /// Atoms at undefined or absurd positions (a damaged file, columns run together) can't be drawn or computed with. The
    /// file is refused: leaving out single structures would move energies and steps out of line.
    private static func checkPositions(_ file: LoadedMolecularFile) throws {
        for frames in [file.molecules, file.result?.steps ?? []] {
            for (k, m) in frames.enumerated() {
                guard let a = m.firstMisplacedAtom else { continue }
                let place = frames.count > 1 ? "structure \(k + 1), atom \(a + 1)" : "atom \(a + 1)"
                throw MolIOError.parse(format: file.format.rawValue, line: nil, message: "\(place) has an impossible position")
            }
        }
    }

    private static func parse(text: String, format f: MoleculeFileFormat) throws -> LoadedMolecularFile {
        func done(_ ms: [Molecule], result: CalculationResult? = nil, wf: Wavefunction? = nil, program: QCProgram? = nil) throws -> LoadedMolecularFile {
            let frames = ms.filter { !$0.atoms.isEmpty }
            guard !frames.isEmpty || f == .xtbOutput else { throw MolIOError.parse(format: f.rawValue, line: nil, message: "file contains no atoms") }
            return LoadedMolecularFile(format: f, molecules: frames.isEmpty ? [Molecule()] : frames, result: result, wavefunction: wf, program: program)
        }
        switch f {
        case .xyz:
            return try done(try XYZFormat.parse(text))
        case .pdb:
            // PDBx/mmCIF (.cif, .mmcif) is read into the same PDBFile model.
            if CrystalCIFFormat.looksLikeCrystalCIF(text) {
                // a crystal CIF whose cell lines sit past the 4 KB the sniffer reads
                var o = try done([try CrystalCIFFormat.parse(text)]); o.format = .crystalCIF; return o
            }
            if MMCIFFormat.looksLikeMMCIF(text) { return try done(try MMCIFFormat.parse(text).pdb.withPerceivedBondOrders().models) }
            return try done(try PDBFormat.parse(text).withPerceivedBondOrders().models)
        case .mol, .sdf:
            let recs = try MDLMolFormat.parse(text)
            var o = try done(recs.map(\.molecule))
            o.sdfProperties = recs.map(\.properties)
            return o
        case .mol2:
            return try done(try Mol2Format.parse(text))
        case .pdbqt:
            return try done(try PDBQTFormat.parse(text).withPerceivedBondOrders().models)
        case .cml:
            return try done(try CMLFormat.parse(text))
        case .cube:
            let c = try CubeFile.parse(text)
            var o = try done([c.molecule])
            o.volumes = c.grids
            return o
        case .gaussianInput:
            let jobs = try GaussianInputReader.parse(text)
            return try done(jobs.map(\.molecule), program: .gaussian)
        case .gaussianOutput:
            // pop=full coefficients are read in a second pass over the text (like ORCA's printed orbitals).
            let printsOrbitals = text.fastContains("Molecular Orbital Coefficients:")
            if printsOrbitals { ReadProgress.stage(0.1, 0.5) }
            let log = try GaussianLog.parse(text)
            let r = log.result
            if printsOrbitals { ReadProgress.stage(0.5, 0.95) }
            // pop=full coefficients (+ gfinput basis or a library basis): orbitals without the checkpoint (GaussianLogOrbitals.swift)
            return try done(r.steps.isEmpty ? log.standardOrientations + log.inputOrientations : r.steps, result: r,
                            wf: GaussianLogOrbitals.read(text)?.wavefunction, program: .gaussian)
        case .formattedCheckpoint:
            let fc = try FormattedCheckpoint.parse(text)
            return try done([fc.molecule], result: fc.calculationResult, wf: fc.wavefunction, program: .gaussian)
        case .orcaInput:
            let i = try OrcaInputFile.parse(text)
            return try done([i.molecule], program: .orca)
        case .orcaOutput:
            // Printed orbitals (when present) take most of the reading time.
            let printsOrbitals = text.fastContains("MOLECULAR ORBITALS")
            if printsOrbitals { ReadProgress.stage(0.1, 0.4) }
            let o = try OrcaOutput.parse(text)
            let r = o.result
            if printsOrbitals { ReadProgress.stage(0.4, 0.95) }
            // Print[P_MOs] + PrintBasis: orbitals without the .gbw (OrcaOutputOrbitals.swift)
            return try done(r.steps.isEmpty ? o.geometries : r.steps, result: r, wf: OrcaOutputOrbitals.read(text)?.wavefunction, program: .orca)
        case .orcaHessian:
            let h = try OrcaHessian.parse(text)
            var r = CalculationResult()
            r.steps = [h.molecule]; r.normalModes = h.normalModes
            var x = CalculationExtras(); x.program = "orca"; r.extras = x
            return try done([h.molecule], result: r, program: .orca)
        case .qchemInput:
            let q = try QChemInputFile.parse(text)
            return try done(q.jobs.compactMap(\.molecule), program: .qchem)
        case .qchemOutput:
            let printsOrbitals = QChemOutputOrbitals.hasOrbitals(text)
            if printsOrbitals { ReadProgress.stage(0.1, 0.4) }
            let q = try QChemOutput.parse(text)
            if printsOrbitals { ReadProgress.stage(0.4, 0.95) }
            // MOLDEN_FORMAT, SCF_FINAL_PRINT or PRINT_ORBITALS: orbitals without the checkpoint (QChemOutputOrbitals.swift)
            return try done(q.result.steps, result: q.result, wf: QChemOutputOrbitals.read(text)?.wavefunction, program: .qchem)
        case .xtbOutput:
            let x = try XTBOutput.parse(text)
            return try done([], result: x.result, program: .xtb)
        case .poscar:
            return try done([try POSCARFormat.parse(text)])
        case .crystalCIF:
            return try done([try CrystalCIFFormat.parse(text)])
        case .gro:
            // First frame only: the engine's md.load reads the frames of a multi-frame GRO (Methods+MD.swift).
            return try done([try GROFormat.parse(text, maxFrames: 1).molecule])
        case .molden:
            let m = try MoldenFile.parse(text)
            let frames = m.geometries.isEmpty ? [m.molecule] : m.geometries
            return try done(frames, result: m.result, wf: m.wavefunction)
        case .aimWavefunction:
            let w = try AIMWavefunctionFile.parse(text)
            return try done([w.molecule], result: w.result, wf: w.wavefunction)
        case .gamessUKOutput, .diracOutput, .gamessOutput, .nwchemOutput, .vaspOutput,
             .espressoOutput, .cp2kOutput, .psi4Output, .mopacOutput, .turbomoleOutput:
            let r = try ProgramOutputs.parse(text, format: f)   // ProgramOutputCommon.swift
            return try done(r.steps, result: r)
        case .turbomoleData:
            let t = try TurbomoleData.parse(text)
            return try done(t.frames, result: t.result)
        }
    }

    /// Serialize a molecule. Program inputs are written exactly as the Calculation Setup sheet would write them with its
    /// remembered settings (`CalcSetup.forFile`); callers wanting a particular job build a `CalcSetup` themselves.
    public static func write(_ molecule: Molecule, format: MoleculeFileFormat) throws -> String {
        switch format {
        case .xyz: return XYZFormat.write(molecule)
        case .pdb: return PDBFormat.write(molecule)
        case .mol: return MDLMolFormat.write(molecule)
        case .sdf: return MDLMolFormat.writeSDF([SDFRecord(molecule: molecule)])
        case .mol2: return Mol2Format.write(molecule)
        case .cml: return CMLFormat.write(molecule)
        case .poscar: return POSCARFormat.write(molecule)
        case .crystalCIF: return CrystalCIFFormat.write(molecule)
        case .gro: return GROFormat.write(molecule)
        case .gaussianInput:
            return CalcSetup.forFile(molecule: molecule, program: .gaussian).inputText(molecule: molecule)
        case .orcaInput:
            return CalcSetup.forFile(molecule: molecule, program: .orca).inputText(molecule: molecule)
        case .qchemInput:
            return CalcSetup.forFile(molecule: molecule, program: .qchem).inputText(molecule: molecule)
        default:
            throw MolIOError.unsupported("writing \(format.displayName)")
        }
    }
}
