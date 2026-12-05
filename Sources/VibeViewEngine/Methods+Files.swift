import Foundation
import MolIO

// files.list: one folder's subfolders and openable files for the Files browser (right sidebar ▸ Files,
// windows/renderer/src/files-browser.js). Port of macOS 0.6.1 FolderListing; the Windows app also lists its
// .vibeview session files. Watching for changes is done by the Electron main process (fs.watch).
// Each file's `format` is detected by content where the extension is ambiguous (.out/.log/.inp: Gaussian, ORCA,
// Q-Chem or xtb), so the browser can draw an icon per program (macOS 705440a FileKind). `writable` lists the
// formats Convert To offers (MolIO FileConversion).
//
// files.convert {path, format | destination} → {path, name, format, frames, atoms}: writes the file as another
// format next to it (or to `destination`), never overwriting ("name 2.ext"). Also the console's `convert`.

extension Engine {
    func filesList(_ p: Params) async throws -> JSON {
        let path = try p.string("folder")
        guard !path.isEmpty, !path.contains("\0") else { throw RPCError.badRequest("folder must be a path") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        // + MD trajectories (Methods+MD.swift, renderer md.js)
        let entries = exists ? FolderListing.entries(in: url, extraExtensions: ["vibeview", "xtc", "trr", "dcd", "mdcrd"]) : []
        // Content sniffing reads ~4 KB per ambiguous file; a huge folder keeps to extensions.
        let sniff = entries.count <= 2000
        let list: [JSON] = entries.map { e in
            var fmt: MoleculeFileFormat?
            if !e.isFolder, MDTrajectoryFormat.forExtension(e.url.pathExtension) == nil {   // binary trajectories: no sniffing
                fmt = sniff ? MoleculeFileFormat.detect(url: e.url) : MoleculeFileFormat.format(forExtension: e.url.pathExtension)
            }
            return obj(["name": e.name, "path": ProgramPaths.nativePath(e.url), "isFolder": e.isFolder,
                        "format": fmt.map { JSON.string($0.rawValue) } ?? JSON.null,
                        "formatName": fmt.map { JSON.string($0.displayName) } ?? JSON.null])
        }
        return obj(["folder": ProgramPaths.nativePath(url), "exists": exists,
                    "readable": exists && FileManager.default.isReadableFile(atPath: url.path),
                    "entries": JSON.array(list), "writable": Engine.writableFormatsJSON])
    }

    static var writableFormatsJSON: JSON {
        JSON.array(FileConversion.targets(from: nil).map {
            obj(["format": $0.rawValue, "name": $0.displayName, "ext": $0.fileExtensions.first ?? ""])
        })
    }

    func filesConvert(_ p: Params) async throws -> JSON {
        let path = try p.string("path")
        guard !path.isEmpty, !path.contains("\0") else { throw RPCError.badRequest("path must be a file") }
        let src = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: src.path) else { throw RPCError.notFound("no such file: \(path)") }
        var dest: URL?
        let format: MoleculeFileFormat
        if let d = p.optString("destination"), !d.isEmpty {
            guard !d.contains("\0") else { throw RPCError.badRequest("bad destination") }
            dest = URL(fileURLWithPath: d)
            guard let f = p.optString("format").flatMap(FileConversion.format(named:)) ?? FileConversion.format(named: dest!.pathExtension) else {
                throw RPCError.badRequest("can't write “\(dest!.lastPathComponent)”: use xyz, pdb, mol, sdf, cml, cif, vasp, gjf, inp or qcin")
            }
            format = f
        } else {
            let name = try p.string("format")
            guard let f = MoleculeFileFormat(rawValue: name).flatMap({ MolecularFileLoader.writableFormats.contains($0) ? $0 : nil })
                    ?? FileConversion.format(named: name) else {
                throw RPCError.badRequest("unknown target format '\(name)': use xyz, pdb, mol, sdf, cml, cif, vasp, gjf, inp or qcin")
            }
            format = f
        }
        let out: FileConversion.Output
        do {
            out = try FileConversion.convert(src, to: format, destination: dest)
        } catch {
            throw RPCError.parse("could not convert \(src.lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
        }
        return obj(["path": ProgramPaths.nativePath(out.url), "name": out.url.lastPathComponent, "format": out.format.rawValue,
                    "formatName": out.format.displayName, "frames": out.frameCount, "atoms": out.atomCount])
    }
}
