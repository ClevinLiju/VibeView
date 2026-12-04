import Foundation
import MolIO

// files.list: one folder's subfolders and openable files for the Files browser (right sidebar ▸ Files,
// windows/renderer/src/files-browser.js). Port of macOS 0.6.1 FolderListing; the Windows app also lists its
// .vibeview session files. Watching for changes is done by the Electron main process (fs.watch).

extension Engine {
    func filesList(_ p: Params) async throws -> JSON {
        let path = try p.string("folder")
        guard !path.isEmpty, !path.contains("\0") else { throw RPCError.badRequest("folder must be a path") }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        let entries = exists ? FolderListing.entries(in: url, extraExtensions: ["vibeview"]) : []
        let list: [JSON] = entries.map {
            obj(["name": $0.name, "path": ProgramPaths.nativePath($0.url), "isFolder": $0.isFolder,
                 "format": $0.isFolder ? JSON.null : (MoleculeFileFormat.format(forExtension: $0.url.pathExtension)?.rawValue).map { JSON.string($0) } ?? JSON.null])
        }
        return obj(["folder": ProgramPaths.nativePath(url), "exists": exists,
                    "readable": exists && FileManager.default.isReadableFile(atPath: url.path),
                    "entries": JSON.array(list)])
    }
}
