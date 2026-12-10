import Foundation
import MolCore

/// Converts a structure file on disk to another writable format (Files sidebar ▸ Convert To, `convert` command).
///
/// Ensembles (multi-frame XYZ, multi-model PDB, multi-record SDF) keep every frame when the target holds several;
/// a calculation output gives its final geometry. Bonds are perceived for formats that store them, and the
/// charge and multiplicity of a calculation carry over to program inputs.
public enum FileConversion {
    public struct Output: Sendable, Equatable {
        public var url: URL
        public var format: MoleculeFileFormat
        public var frameCount: Int
        public var atomCount: Int
    }

    /// Formats `source` can be converted to: every writable format except its own.
    public static func targets(from source: MoleculeFileFormat?) -> [MoleculeFileFormat] {
        MolecularFileLoader.writableFormats.filter { $0 != source }
    }

    /// The converted text and frame/atom counts, without touching the disk.
    public static func text(of url: URL, as format: MoleculeFileFormat) throws -> (text: String, frames: Int, atoms: Int) {
        let loaded = try MolecularFileLoader.load(url: url)
        var frames = loaded.molecules.filter { !$0.atoms.isEmpty }
        guard !frames.isEmpty else { throw MolIOError.unsupported("\(url.lastPathComponent) holds no atoms") }
        var energies: [Double?] = []
        if loaded.format.isCalculationOutput {
            frames = [frames[frames.count - 1]]
            if let e = loaded.result?.energies.last { energies = [e] }
        }
        let x = loaded.result?.extras?.info
        for k in frames.indices {
            if let c = x?.charge { frames[k].charge = c }
            if let s = x?.multiplicity { frames[k].multiplicity = s }
            if frames[k].bonds.isEmpty && frames[k].atoms.count > 1 && frames[k].atoms.count < 20_000 {
                frames[k].perceiveBonds()
                if frames[k].atoms.count < 2000 && frames[k].cell == nil { frames[k].perceiveBondOrders() }
            }
            if frames[k].title.isEmpty { frames[k].title = url.deletingPathExtension().lastPathComponent }
        }
        let out = try StructureExport.text(frames: frames, format: format, energies: energies,
                                           title: frames.count > 1 ? url.deletingPathExtension().lastPathComponent : "")
        return (out.text, out.frameCount, out.atomCount)
    }

    /// Writes `url` as `format` next to it (or to `destination`) and returns where it went. Never overwrites:
    /// an existing name gets " 2", " 3"… like the Finder.
    @discardableResult
    public static func convert(_ url: URL, to format: MoleculeFileFormat, destination: URL? = nil) throws -> Output {
        let r = try text(of: url, as: format)
        let ext = format.fileExtensions.first ?? "txt"
        let target = destination ?? url.deletingPathExtension().appendingPathExtension(ext)
        let free = availableURL(target)
        try r.text.write(to: free, atomically: true, encoding: .utf8)
        return Output(url: free, format: format, frameCount: r.frames, atomCount: r.atoms)
    }

    /// `url` if nothing is there, else "name_2.ext", "name_3.ext"… (no spaces in generated names)
    public static func availableURL(_ url: URL, fileManager fm: FileManager = .default) -> URL {
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent(), base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while true {
            let u = dir.appendingPathComponent("\(base)_\(n)").appendingPathExtension(ext)
            if !fm.fileExists(atPath: u.path) { return u }
            n += 1
        }
    }

    /// A format named by the user: an extension ("xyz", ".gjf") or a short name ("gaussian", "orca", "qchem").
    public static func format(named s: String) -> MoleculeFileFormat? {
        let k = s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        switch k {
        case "gaussian", "g16": return .gaussianInput
        case "orca": return .orcaInput
        case "qchem", "q-chem": return .qchemInput
        case "molfile": return .mol
        case "cif", "crystal": return .crystalCIF
        case "vasp", "poscar", "contcar": return .poscar
        default:
            guard let f = MoleculeFileFormat.format(forExtension: k), MolecularFileLoader.writableFormats.contains(f) else { return nil }
            return f
        }
    }
}
