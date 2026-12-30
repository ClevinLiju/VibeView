import Foundation

// `--selftest` checks for files.list (Methods+Files.swift, Files browser).

extension SelfTest {
    static func runFiles(call: Call, check: Report, err: (JSON) -> String, dataDirectory: String?) async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vv-files-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try? fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for f in ["b.xyz", "a.gjf", "notes.txt", "s.vibeview"] { try? Data("x".utf8).write(to: root.appendingPathComponent(f)) }
        let r = await call("files.list", ["folder": .string(root.path)])
        let names = r["result"]?["entries"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        let firstIsFolder = r["result"]?["entries"]?.arrayValue?.first?["isFolder"]?.boolValue == true
        check("files.list folders first, openable only", names == ["sub", "a.gjf", "b.xyz", "s.vibeview"] && firstIsFolder
              && r["result"]?["exists"]?.boolValue == true, "\(names) \(err(r))")
        let missing = await call("files.list", ["folder": .string(root.appendingPathComponent("nope").path)])
        check("files.list missing folder", missing["result"]?["exists"]?.boolValue == false
              && missing["result"]?["entries"]?.arrayValue?.isEmpty == true, err(missing))
        #if os(Windows)
        // The root of a drive has folders that nobody may open (System Volume Information): they used to empty the whole list.
        let drive = await call("files.list", ["folder": .string((ProcessInfo.processInfo.environment["SystemDrive"] ?? "C:") + "\\")])
        let top = Set(drive["result"]?["entries"]?.arrayValue?.compactMap { $0["name"]?.stringValue?.lowercased() } ?? [])
        check("files.list the root of a drive", top.isSuperset(of: ["windows", "users"]) && drive["result"]?["readable"]?.boolValue == true,
              "\(top.count) entries \(err(drive))")
        #endif
        let bad = await call("files.list", [:])
        check("files.list needs a folder", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))
        if let dir = dataDirectory {
            let io = await call("files.list", ["folder": .string(dir + "/io")])
            let e = io["result"]?["entries"]?.arrayValue ?? []
            check("files.list TestData/io", e.contains { $0["name"]?.stringValue == "orca" && $0["isFolder"]?.boolValue == true }
                  && e.contains { $0["name"]?.stringValue == "pdb_alanine.pdb" && $0["format"]?.stringValue != nil }, err(io))
        }
    }
}
