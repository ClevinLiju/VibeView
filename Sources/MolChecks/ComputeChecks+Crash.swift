import Foundation
@testable import MolCompute

// Crash reporting (offer to open a GitHub issue after VibeView quits unexpectedly). Offline.
extension Checks {
    /// A small `.ips` in the macOS 12+ layout: header line, then the report with the triggered thread.
    static let crashFixture = #"""
    {"app_name":"VibeView","timestamp":"2026-12-04 16:27:24.00 +0100","app_version":"0.6.4","build_version":"","os_version":"macOS 26.7.3 (25G342)","bug_type":"309","name":"VibeView"}
    {"procName":"VibeView","faultingThread":0,"exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
     "asi":{"libswiftCore.dylib":["Fatal error: Index out of range"]},
     "usedImages":[{"name":"VibeView"},{"name":"libswiftCore.dylib"},{"name":"SwiftUI"}],
     "threads":[{"triggered":true,"frames":[
       {"imageIndex":1,"symbol":"closure #1 in _assertionFailure(_:_:file:line:flags:)","imageOffset":100},
       {"imageIndex":1,"symbol":"_assertionFailure(_:_:file:line:flags:)","imageOffset":200},
       {"imageIndex":1,"symbol":"Array.subscript.getter","imageOffset":300},
       {"imageIndex":0,"symbol":"AtomSection.body.getter","sourceFile":"InspectorView.swift","sourceLine":92,"imageOffset":6682560},
       {"imageIndex":2,"symbol":"ViewBodyAccessor.updateBody(of:changed:)","imageOffset":400},
       {"imageIndex":0,"imageOffset":4096}]}]}
    """#

    static let computeCrash: [Check] = [
        Check("compute.crash.parse") {
            guard let r = CrashReport.parse(crashFixture) else { throw CheckFailure(description: "not parsed") }
            try expect(r.appName == "VibeView" && r.appVersion == "0.6.4" && r.osVersion.hasPrefix("macOS 26"))
            try expect(r.exception == "EXC_BREAKPOINT / SIGTRAP" && r.message == "Fatal error: Index out of range", "\(r.exception) \(r.message ?? "")")
            try expect(r.frames.count == 6 && r.date != nil)
            try expect(r.headline == "Crash in AtomSection.body.getter (InspectorView.swift:92)", r.headline)
            // Assertion frames above the app's own frame are trimmed to two lines of context.
            try expect(r.relevantFrames.first?.symbol == "_assertionFailure(_:_:file:line:flags:)", "\(r.relevantFrames.map(\.text))")
            try expect(r.frames[5].text == "VibeView + 0x1000", r.frames[5].text)
            try expect(CrashReport.parse("not a crash report") == nil)
        },
        Check("compute.crash.issueURL") {
            let r = CrashReport.parse(crashFixture)!
            guard let u = r.issueURL(repository: "ClevinLiju/VibeView") else { throw CheckFailure(description: "no URL") }
            let s = u.absoluteString
            try expect(s.hasPrefix("https://github.com/ClevinLiju/VibeView/issues/new?") && s.count <= 7500, "\(s.count)")
            let q = URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!
            let body = q.first { $0.name == "body" }!.value!
            try expect(body.contains("InspectorView.swift:92") && body.contains("0.6.4") && body.contains("Index out of range"))
            try expect(q.first { $0.name == "labels" }?.value == "crash")
            // "+" must survive (GitHub reads a bare "+" as a space).
            let plus = CrashReport.newIssueURL(repository: "a/b", title: "C++ crash", body: "1+1")!
            try expect(URLComponents(url: plus, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "title" }!.value == "C++ crash")
            try expect(!plus.absoluteString.contains("C++"), plus.absoluteString)
            // A very long stack is shortened to fit.
            var big = r
            big.frames = Array(repeating: CrashReport.Frame(image: "VibeView", symbol: String(repeating: "x", count: 400), file: "F.swift", line: 1, offset: 0), count: 40)
            try expect((big.issueURL(repository: "a/b")?.absoluteString.count ?? .max) <= 7500)
        },
        Check("compute.crash.latestAndRedaction") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-crash-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let before = Date().addingTimeInterval(-60)
            try crashFixture.write(to: dir.appendingPathComponent("VibeView-2026-12-04-162724.ips"), atomically: true, encoding: .utf8)
            try "{}\n{}".write(to: dir.appendingPathComponent("Other-2026-12-04-162724.ips"), atomically: true, encoding: .utf8)
            try expect(CrashReport.latest(since: before, in: dir)?.appVersion == "0.6.4")
            try expect(CrashReport.latest(since: Date().addingTimeInterval(60), in: dir) == nil, "older reports are ignored")
            try expect(CrashReport.latest(app: "Other", since: before, in: dir) == nil, "unparseable report skipped")
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            try expect(!CrashReport.redacted("open \(home)/Desktop/x.mol").contains(home))
        },
    ]
}
