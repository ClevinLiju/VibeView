import Foundation
import MolIO

// `convert <file> <format|out.ext>` (macOS 705440a FeatureCommands `convert`): writes a structure file as xyz, pdb,
// mol, sdf, cml, cif, vasp, gjf, inp or qcin next to it (never overwriting: "name 2.ext"), or to the file named. Uses
// MolIO FileConversion, like the Files sidebar's Convert To. Refused to AI agents in View & build mode
// (windows/main/agent-server.js).

extension CommandRegistry {
    static let convertCommand = CommandDefinition(
        name: "convert", aliases: [], usage: "convert <file> <format|out.ext>",
        summary: "Write a structure file in another format (xyz, pdb, mol, sdf, cml, cif, vasp, gjf, inp, qcin) next to it, or to the file named."
    ) { inv in
        let args = inv.arguments
        guard args.count == 2 else { throw CommandError("usage: convert <file> <format|out.ext>  e.g. convert opt.log xyz") }
        let src = inv.url(args[0])
        guard FileManager.default.fileExists(atPath: src.path) else { throw CommandError("no such file: \(src.path)") }
        let target = args[1]
        let format: MoleculeFileFormat, dest: URL?
        if let f = FileConversion.format(named: target), !target.contains("/"), !target.contains("\\"),
           target.split(separator: ".").count <= 1 || target.hasPrefix(".") {
            format = f; dest = nil
        } else {
            let u = inv.url(target)
            guard let f = FileConversion.format(named: u.pathExtension) else {
                throw CommandError("can't write “\(target)”: use xyz, pdb, mol, sdf, cml, cif, vasp, gjf, inp or qcin")
            }
            format = f; dest = u
        }
        try inv.context.checkWrite(dest ?? src.deletingPathExtension().appendingPathExtension(format.rawValue))
        do {
            let out = try FileConversion.convert(src, to: format, destination: dest)
            return CommandOutput("wrote \(out.url.lastPathComponent): \(out.frameCount) frame\(out.frameCount == 1 ? "" : "s"), \(out.atomCount) atoms",
                                 value: .text(out.url.path))
        } catch {
            throw CommandError("could not convert \(src.lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
        }
    }
}
