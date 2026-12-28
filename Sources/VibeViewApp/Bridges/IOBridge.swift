import Foundation
import MolCore
import MolIO

// INTEGRATION BRIDGE (Lead C). The single place where the app talks to MolIO.

public struct LoadedFile: Sendable {
    public var molecule: Molecule
    public var result: CalculationResult?
    /// Basis + MO coefficients (from .fchk) for orbital surfaces.
    public var wavefunction: Wavefunction?
    /// MD frames carried by the file itself (multi-frame GRO).
    public var trajectory: MDTrajectory? = nil
}

public enum IOBridgeError: Error, LocalizedError {
    case unsupported(String), parse(String), empty
    public var errorDescription: String? {
        switch self {
        case .unsupported(let e): "VibeView can't read “.\(e)” files."
        case .parse(let m): "The file could not be read: \(m)"
        case .empty: "The file contains no atoms."
        }
    }
}

public enum IOBridge {
    /// Read any supported file. `ext` is a hint; the content is sniffed when it is ambiguous. `directory`: where the file
    /// is, for formats that keep parts in other files (Turbomole's control).
    public static func read(data: Data, ext: String, fileName: String? = nil, directory: URL? = nil) throws -> LoadedFile {
        // Binary MD trajectories hold no atoms: the window finds the topology next to the file once it knows its URL.
        if MDTrajectoryFormat.forExtension(ext) != nil || fileName.map({ MDTrajectoryFormat.forExtension(($0 as NSString).pathExtension) != nil }) == true {
            return LoadedFile(molecule: Molecule(title: ((fileName ?? "") as NSString).deletingPathExtension), result: nil)
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw IOBridgeError.parse("not a text file")
        }
        // Some programs echo the input before their banner (NWChem) or print pages of settings first (CP2K).
        let format = MoleculeFileFormat.detect(contents: String(text.prefix(65536)), fileName: fileName)
            ?? MoleculeFileFormat.format(forExtension: ext)
        do {
            // CP2K keeps the steps of a run in <project>-pos-1.xyz: without them this would be the starting structure.
            if format == .cp2kOutput, let directory, let fileName,
               let f = try? MolecularFileLoader.load(url: directory.appendingPathComponent(fileName)), f.companions.contains(where: \.used),
               let r = f.result, let last = r.steps.last {
                return try finish(LoadedFile(molecule: last, result: r), format: format)
            }
            if format == .turbomoleData, let directory {
                return try finish(try read(text: TurbomoleData.inlined(text, directory: directory), format: format, ext: ext), format: format)
            }
            return try finish(try read(text: text, format: format, ext: ext), format: format)
        } catch let e as MolIOError {
            throw IOBridgeError.parse(e.description)
        }
    }

    private static func finish(_ l: LoadedFile, format: MoleculeFileFormat?) throws -> LoadedFile {
        do {
            var loaded = l
            if loaded.molecule.atoms.isEmpty && (loaded.result?.steps.isEmpty ?? true) { throw IOBridgeError.empty }
            loaded.molecule = prepared(loaded.molecule)
            // ORCA outputs, inputs and Hessians come with the reader's own single bonds, so `prepared` has nothing
            // to do: perceive their orders here, or every ring draws single (GuessedBondOrders.swift).
            if format?.guessesConnectivity == true { GuessedBondOrders.perceive(&loaded.molecule) }
            if var r = loaded.result {
                r.steps = preparedSteps(r.steps)
                loaded.result = r
            }
            return loaded
        } catch let e as MolIOError {
            throw IOBridgeError.parse(e.description)
        }
    }

    public static func read(url: URL) throws -> LoadedFile {
        let data = try Data(contentsOf: url)
        return try read(data: data, ext: url.pathExtension, fileName: url.lastPathComponent, directory: url.deletingLastPathComponent())
    }

    private static func read(text: String, format: MoleculeFileFormat?, ext: String) throws -> LoadedFile {
        guard let format else { throw IOBridgeError.unsupported(ext) }
        switch format {
        case .xyz:
            let frames = try XYZFormat.parse(text)
            return multiFrame(frames)
        case .gaussianInput:
            guard let job = try GaussianInputReader.parse(text).first else { throw IOBridgeError.empty }
            var m = job.molecule
            if let cm = job.chargeMultiplicities.first { m.charge = cm.charge; m.multiplicity = cm.multiplicity }
            if m.title.isEmpty { m.title = job.title }
            return LoadedFile(molecule: m, result: nil)
        case .gaussianOutput:
            let log = try ParseProgress.phase(0...0.85) { try GaussianLog.parse(text) }
            var r = log.result
            if r.routeSection.isEmpty { r.routeSection = log.firstRoute }
            let m = r.steps.last ?? log.inputOrientations.last ?? Molecule()
            // pop=full coefficients: orbitals without the checkpoint (a companion .fchk/Molden replaces them)
            let wf = ParseProgress.phase(0.85...1) { GaussianLogOrbitals.read(text)?.wavefunction }
            return LoadedFile(molecule: m, result: r, wavefunction: wf)
        case .formattedCheckpoint:
            let f = try FormattedCheckpoint.parse(text)
            var m = f.molecule
            if m.title.isEmpty { m.title = f.title }
            return LoadedFile(molecule: m, result: f.calculationResult, wavefunction: f.wavefunction)
        case .cube:
            let c = try CubeFile.parse(text)
            var r = CalculationResult()
            r.steps = [c.molecule]
            for (k, g) in c.grids.enumerated() {
                let key = c.orbitalIndices.indices.contains(k) ? "MO \(c.orbitalIndices[k])" : (c.grids.count == 1 ? "cube" : "cube \(k + 1)")
                r.volumes[key] = g
            }
            var m = c.molecule
            if m.title.isEmpty { m.title = c.title }
            return LoadedFile(molecule: m, result: r)
        case .pdb:
            // PDBx/mmCIF (.cif) is read into the same PDBFile model; ligand bond orders are perceived.
            let p = MMCIFFormat.looksLikeMMCIF(text) ? try MMCIFFormat.parse(text).pdb : try PDBFormat.parse(text)
            return multiFrame(p.withPerceivedBondOrders().models)
        case .mol, .sdf:
            let recs = try MDLMolFormat.parse(text)
            return multiFrame(recs.map(\.molecule))
        case .cml:
            return multiFrame(try CMLFormat.parse(text))
        case .mol2:
            return multiFrame(try Mol2Format.parse(text))
        case .pdbqt:
            return multiFrame(try PDBQTFormat.parse(text).withPerceivedBondOrders().models)
        case .orcaOutput:
            // Two passes over the text: the output, then any printed orbitals (each gets part of the Opening bar).
            let r = try ParseProgress.phase(0...0.6) { try OrcaOutput.parse(text).result }
            let wf = ParseProgress.phase(0.6...1) { OrcaOutputOrbitals.read(text)?.wavefunction }
            try ParseProgress.step(0, of: 1)   // a Cancel during the orbitals stops here
            return LoadedFile(molecule: r.steps.last ?? Molecule(), result: r, wavefunction: wf)
        case .qchemOutput:
            // Two passes over the text when it prints orbitals (MOLDEN_FORMAT, SCF_FINAL_PRINT, PRINT_ORBITALS).
            let orbitals = QChemOutputOrbitals.hasOrbitals(text)
            let r = try ParseProgress.phase(0...(orbitals ? 0.45 : 1)) { try QChemOutput.parse(text).result }
            let wf = orbitals ? try ParseProgress.phase(0.45...1) { try QChemOutputOrbitals.read(text)?.wavefunction } : nil
            return LoadedFile(molecule: r.steps.last ?? Molecule(), result: r, wavefunction: wf)
        case .nwchemOutput, .gamessOutput, .gamessUKOutput, .diracOutput, .vaspOutput, .espressoOutput, .cp2kOutput, .psi4Output,
             .mopacOutput, .turbomoleOutput:
            let r = try ProgramOutputs.parse(text, format: format)
            return LoadedFile(molecule: r.steps.last ?? Molecule(), result: r)
        case .turbomoleData:
            let t = try TurbomoleData.parse(text)
            guard let last = t.frames.last else { throw IOBridgeError.empty }
            if let r = t.result { return LoadedFile(molecule: last, result: r) }
            return t.frames.count > 1 ? multiFrame(t.frames) : LoadedFile(molecule: last, result: nil)
        case .orcaInput:
            return LoadedFile(molecule: try OrcaInputFile.parse(text).molecule, result: nil)
        case .qchemInput:
            guard let m = try QChemInputFile.parse(text).jobs.compactMap(\.molecule).first else { throw IOBridgeError.empty }
            return LoadedFile(molecule: m, result: nil)
        case .molden:
            let f = try MoldenFile.parse(text)
            return LoadedFile(molecule: f.geometries.last ?? f.molecule, result: f.result, wavefunction: f.wavefunction)
        case .aimWavefunction:
            let w = try AIMWavefunctionFile.parse(text)
            return LoadedFile(molecule: w.molecule, result: w.result, wavefunction: w.wavefunction)
        case .orcaHessian:
            let h = try OrcaHessian.parse(text)
            var r = CalculationResult()
            r.steps = [h.molecule]
            if let e = h.energy { r.energies = [e] }
            r.normalModes = h.normalModes
            r.normalTermination = true
            return LoadedFile(molecule: h.molecule, result: r)
        case .poscar:
            return LoadedFile(molecule: try POSCARFormat.parse(text), result: nil)
        case .crystalCIF:
            return LoadedFile(molecule: try CrystalCIFFormat.parse(text), result: nil)
        case .gro:
            let g = try GROFormat.parse(text)
            var f = LoadedFile(molecule: g.molecule, result: nil)
            f.trajectory = g.trajectory
            return f
        case .xtbOutput:
            throw IOBridgeError.parse("an xtb log holds no coordinates — open xtbopt.xyz (or the input .xyz) from the same folder instead")
        }
    }

    /// One frame = plain structure; several = a trajectory the frame player can step through.
    private static func multiFrame(_ frames: [Molecule]) -> LoadedFile {
        guard let first = frames.first else { return LoadedFile(molecule: Molecule(), result: nil) }
        if frames.count == 1 { return LoadedFile(molecule: first, result: nil) }
        var r = CalculationResult()
        r.steps = frames
        // Energies in the comment lines (xtb/ORCA trajectories, GOAT ensembles) drive the energy chart.
        if let e = XYZFormat.frameEnergies(frames) { r.energies = e }
        r.normalTermination = true
        return LoadedFile(molecule: frames.last ?? first, result: r)
    }

    /// Ensure connectivity exists so the structure draws and edits sensibly.
    static func prepared(_ m: Molecule, perceiveOrders: Bool = true) -> Molecule {
        var m = m
        m.renumberAtomIDs()
        guard m.atoms.count > 1 && m.atoms.count < 200_000 else { return m }
        if m.bonds.isEmpty {
            m.perceiveBonds()
            // Periodic structures keep single bonds: atoms cut off at the cell faces would get bogus multiple bonds.
            if perceiveOrders && m.atoms.count < 2000 && m.cell == nil { m.perceiveBondOrders() }
        } else if hasUnbondedHeavyAtoms(m) {
            // Partial connectivity, e.g. a PDB whose CONECT records cover only HETATM groups:
            // keep every stated bond (orders included) and add the perceived ones of atoms that have none. Two atoms with
            // bonds of their own are left alone: the reader knows better (the oxygens of a carboxylate are close, not bonded).
            var stated = Set(m.bonds.map { Int64($0.a) << 32 | Int64($0.b) })
            var bonded = [Bool](repeating: false, count: m.atoms.count)
            for b in m.bonds { bonded[b.a] = true; bonded[b.b] = true }
            for b in m.perceivedBonds() where !(bonded[b.a] && bonded[b.b]) && stated.insert(Int64(b.a) << 32 | Int64(b.b)).inserted {
                m.bonds.append(b)
            }
        }
        return m
    }

    /// Frames of an optimization, scan or trajectory, with bond orders. Orders are perceived once on the
    /// final geometry and copied to every frame with the same connectivity (normally all of them); a frame
    /// whose bonds differ is perceived on its own when small enough.
    static func preparedSteps(_ steps: [Molecule]) -> [Molecule] {
        var out = steps.map { prepared($0, perceiveOrders: false) }
        guard var last = out.last, last.atoms.count < 2000, !last.bonds.isEmpty, last.cell == nil else { return out }
        last.perceiveBondOrders()
        func key(_ b: Bond) -> Int64 { Int64(b.a) << 32 | Int64(b.b) }
        let orders = Dictionary(last.bonds.map { (key($0), $0.order) }, uniquingKeysWith: { a, _ in a })
        let pairs = Set(orders.keys)
        for i in out.indices {
            if i == out.count - 1 { out[i].bonds = last.bonds; continue }
            if Set(out[i].bonds.map(key)) == pairs {
                for k in out[i].bonds.indices { out[i].bonds[k].order = orders[key(out[i].bonds[k])] ?? .single }
            } else if out[i].atoms.count < 300 {
                out[i].perceiveBondOrders()
            }
        }
        return out
    }

    /// True when some non-hydrogen atom has no bond although the molecule has bonds elsewhere.
    static func hasUnbondedHeavyAtoms(_ m: Molecule) -> Bool {
        var bonded = [Bool](repeating: false, count: m.atoms.count)
        for b in m.bonds where b.a < bonded.count && b.b < bonded.count { bonded[b.a] = true; bonded[b.b] = true }
        return m.atoms.indices.contains { !bonded[$0] && m.atoms[$0].atomicNumber > 1 }
    }

    // MARK: Writing

    public static func write(_ m: Molecule, ext: String) throws -> Data {
        let text: String
        switch MoleculeFileFormat.writeFormat(forExtension: ext) {
        case .poscar?: text = POSCARFormat.write(m)
        case .crystalCIF?: text = CrystalCIFFormat.write(m)
        case .gro?: text = GROFormat.write(m)
        case .xyz?: text = XYZFormat.write(m)
        case .pdb?: text = PDBFormat.write(m)
        case .mol?: text = MDLMolFormat.write(m)
        case .sdf?: text = MDLMolFormat.writeSDF([SDFRecord(molecule: m)])
        case .cml?: text = CMLFormat.write(m)
        case .mol2?: text = Mol2Format.write(m)
        case .gaussianInput?, nil:
            // The same input the Calculation Setup sheet writes (its remembered method, basis, cores and memory).
            text = try MolecularFileLoader.write(m, format: .gaussianInput)
        default: throw IOBridgeError.unsupported(ext)
        }
        return Data(text.utf8)
    }
}
