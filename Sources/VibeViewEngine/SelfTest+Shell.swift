import Foundation

// `--selftest` checks for the Files browser's format detection and Convert To (files.list / files.convert,
// Methods+Files.swift), the console's `convert`, and pasting bare coordinates (edit.parseFragment, macOS 412ed36).

extension SelfTest {
    static func runShell(call: Call, check: Report, err: (JSON) -> String, waterXYZ: String, dataDirectory: String?) async {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("vv-shell-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let water = root.appendingPathComponent("water.xyz")
        try? waterXYZ.write(to: water, atomically: true, encoding: .utf8)
        if let dir = dataDirectory {
            // An ORCA and a Gaussian output both named .out: told apart by content.
            try? fm.copyItem(atPath: dir + "/io/orca/h2co_optfreq.out", toPath: root.appendingPathComponent("a.out").path)
            try? fm.copyItem(atPath: dir + "/io/gaussian/water_optfreq_td.log", toPath: root.appendingPathComponent("b.out").path)
        }

        let ls = await call("files.list", ["folder": .string(root.path)])
        let entries = ls["result"]?["entries"]?.arrayValue ?? []
        func format(_ name: String) -> String? { entries.first { $0["name"]?.stringValue == name }?["format"]?.stringValue }
        let writable = ls["result"]?["writable"]?.arrayValue?.compactMap { $0["ext"]?.stringValue } ?? []
        check("files.list writable formats", ["xyz", "pdb", "mol", "sdf", "cml", "gjf", "inp"].allSatisfy(writable.contains), "\(writable) \(err(ls))")
        if dataDirectory != nil {
            check("files.list detects .out by content", format("a.out") == "orcaOutput" && format("b.out") == "gaussianOutput",
                  "\(String(describing: format("a.out"))) \(String(describing: format("b.out")))")
        }

        let c1 = await call("files.convert", ["path": .string(water.path), "format": "sdf"])
        check("files.convert xyz → sdf", c1["result"]?["name"]?.stringValue == "water.sdf" && c1["result"]?["atoms"]?.intValue == 3
              && fm.fileExists(atPath: root.appendingPathComponent("water.sdf").path), err(c1))
        let c2 = await call("files.convert", ["path": .string(water.path), "format": "sdf"])
        check("files.convert never overwrites", c2["result"]?["name"]?.stringValue == "water_2.sdf", err(c2))
        let c3 = await call("files.convert", ["path": .string(water.path), "format": "gaussianInput"])
        check("files.convert → Gaussian input", c3["result"]?["name"]?.stringValue == "water.gjf", err(c3))
        let bad = await call("files.convert", ["path": .string(water.path), "format": "log"])
        check("files.convert refuses outputs", bad["error"]?["code"]?.stringValue == "bad_request", err(bad))
        let missing = await call("files.convert", ["path": .string(root.appendingPathComponent("nope.xyz").path), "format": "pdb"])
        check("files.convert missing file", missing["error"]?["code"]?.stringValue == "not_found", err(missing))

        // Console: convert <file> <format|out.ext>
        let n = await call("doc.new", [:])
        let id: JSON = .string(n["result"]?["docId"]?.stringValue ?? "")
        _ = await call("command.execute", ["docId": id, "line": .string("cd \"\(root.path)\"")])
        let cmd = await call("command.execute", ["docId": id, "line": "convert water.xyz pdb"])
        let ok = cmd["result"]?["results"]?.arrayValue?.first?["success"]?.boolValue == true
        check("console convert", ok && fm.fileExists(atPath: root.appendingPathComponent("water.pdb").path), err(cmd))
        let cmd2 = await call("command.execute", ["docId": id, "line": "convert water.xyz named.mol"])
        check("console convert to a named file", fm.fileExists(atPath: root.appendingPathComponent("named.mol").path), err(cmd2))

        // Paste: bare coordinates (no count line) and a single coordinate line.
        let bare = await call("edit.parseFragment", ["text": "O 0.0 0.0 0.0\nH 0.96 0 0\nH -0.24 0.93 0\n"])
        check("edit.parseFragment bare coordinates", bare["result"]?["source"]?.stringValue == "coordinates"
              && bare["result"]?["formula"]?.stringValue == "H2O", err(bare))
        let one = await call("edit.parseFragment", ["text": "Cl 0 0 0"])
        check("edit.parseFragment one coordinate line", one["result"]?["atomCount"]?.intValue == 1, err(one))
    }
}
