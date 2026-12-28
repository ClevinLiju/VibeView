import Foundation
import MolCompute
#if os(Windows)
import WinSDK
#endif

// Regressions from the review of the process code: several programs at once, stopping whole process trees, output pieces.
#if os(Windows)
extension Checks {
    private static let cmd = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\cmd.exe")

    /// `cmd /c ping` waits about `seconds` without a console. The full path, here and below: cmd finds no program
    /// by name when PATH is longer than 8191 characters, as it can be on a build server.
    private static func sleeper(_ seconds: Int) -> [String] { ["/d", "/c", "%SystemRoot%\\System32\\ping.exe -n \(seconds + 1) 127.0.0.1 >nul"] }

    /// Ids of running processes whose command line holds `mark`.
    private static func running(_ mark: String) throws -> [String] {
        let ps = cmd.deletingLastPathComponent().appendingPathComponent("WindowsPowerShell\\v1.0\\powershell.exe")
        let out = try computeRunAsync(timeout: 60) {
            try await ProgramRunner.run(executable: ps, arguments: ["-NoProfile", "-Command",
                "Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*\(mark)*' -and $_.Name -ne 'powershell.exe' } | ForEach-Object { $_.Name + ':' + $_.ProcessId }"])
        }
        return out.stdout.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static let computeAudit: [Check] = [
        Check("compute.audit.short_program_beside_long") {
            // A program started while another one starts must not hold that one's output pipe open.
            let took = try computeRunAsync(timeout: 60) {
                try await withThrowingTaskGroup(of: Double.self) { g in
                    for k in 0..<12 {
                        g.addTask {
                            let t0 = Date()
                            let r = try await ProgramRunner.run(executable: cmd, arguments: k % 2 == 0 ? sleeper(8) : ["/d", "/c", "echo short"], throwOnFailure: false)
                            if k % 2 == 1, !r.stdout.contains("short") { throw CheckFailure(description: "output \(r)") }
                            return k % 2 == 0 ? 0 : Date().timeIntervalSince(t0)
                        }
                    }
                    return try await g.reduce(0) { max($0, $1) }
                }
            }
            try expect(took < 6, "the short program took \(took) s")
        },
        Check("compute.audit.many_programs_leave_the_pool_free") {
            // Three waiting programs per processor: other work still runs, and they can all be stopped at once (their
            // waits used to queue up in the global pool, which took half a minute).
            let begun = Date()
            let n = 3 * ProcessInfo.processInfo.activeProcessorCount
            let delay = try computeRunAsync(timeout: 90) {
                try await withThrowingTaskGroup(of: Double.self) { g in
                    for _ in 0..<n { g.addTask { _ = try await ProgramRunner.run(executable: cmd, arguments: sleeper(12), throwOnFailure: false); return -1 } }
                    g.addTask {
                        try await Task.sleep(nanoseconds: 2_000_000_000)
                        let t0 = Date()
                        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in DispatchQueue.global().async { c.resume() } }
                        return Date().timeIntervalSince(t0)
                    }
                    var d = -1.0
                    while let r = try await g.next() { if r >= 0 { d = r; break } }
                    g.cancelAll()
                    do { while try await g.next() != nil {} } catch {}
                    return d
                }
            }
            try expect(delay >= 0 && delay < 2, "work waited \(delay) s behind \(n) programs")
            try expect(Date().timeIntervalSince(begun) < 15, "stopping \(n) programs took \(Date().timeIntervalSince(begun)) s")
        },
        Check("compute.audit.batch_arguments") {
            let bat = FileManager.default.temporaryDirectory.appendingPathComponent("vv-\(UUID().uuidString).cmd")
            try "@echo got %1\r\n".write(to: bat, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: bat) }
            guard case .processFailed? = computeAsyncError(timeout: 30, { _ = try await ProgramRunner.run(executable: bat, arguments: ["a&echo.chk"]) }) as? ComputeError
            else { throw CheckFailure(description: "a & reached cmd.exe") }
            try expect(computeAsyncError(timeout: 30) { _ = try await ProgramRunner.run(executable: bat, arguments: ["a b.chk"]) } == nil, "a plain name is fine")
        },
        Check("compute.audit.cancel_stops_the_tree") {
            // Cancel at different moments of the start: no child or grandchild survives.
            let mark = String(Int.random(in: 100_000_000...999_999_999))
            let script = FileManager.default.temporaryDirectory.appendingPathComponent("vv-\(mark).cmd")
            // The batch file starts another shell, which starts ping (its -w carries the mark).
            try "@echo off\r\ncmd /d /c \"%SystemRoot%\\System32\\ping.exe -n 60 -w \(mark) 127.0.0.1 >nul & rem \(mark)\"\r\n".write(to: script, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: script) }
            for ms in [0, 1, 5, 20, 60, 150, 400] {
                let e = computeAsyncError(timeout: 30) {
                    let t = Task { try await ProgramRunner.run(executable: cmd, arguments: ["/d", "/c", script.path.replacingOccurrences(of: "/", with: "\\")]) }
                    try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                    t.cancel()
                    _ = try await t.value
                }
                guard case .cancelled? = e as? ComputeError else { throw CheckFailure(description: "after \(ms) ms: \(String(describing: e))") }
            }
            Thread.sleep(forTimeInterval: 0.3)
            let left = try running(mark)
            try expect(left.isEmpty, "still running: \(left)")
        },
        Check("compute.audit.no_handles_left") {
            func handles() -> Int { var n: DWORD = 0; _ = GetProcessHandleCount(GetCurrentProcess(), &n); return Int(n) }
            func round(_ n: Int) throws {
                for _ in 0..<n { _ = try computeRunAsync { try await ProgramRunner.run(executable: cmd, arguments: ["/d", "/c", "echo x"]) } }
            }
            try round(10)
            let before = handles()
            try round(60)
            Thread.sleep(forTimeInterval: 0.5)
            let after = handles()
            try expect(after - before < 60, "\(before) handles before, \(after) after 60 programs")
        },
        Check("compute.audit.split_characters") {
            // "Å" sent byte by byte, and a stray lead byte at the end.
            final class Box: @unchecked Sendable { let l = NSLock(); var s = ""; func add(_ x: String) { l.withLock { s += x } } }
            let box = Box()
            let ps = cmd.deletingLastPathComponent().appendingPathComponent("WindowsPowerShell\\v1.0\\powershell.exe")
            let script = "$o=[Console]::OpenStandardOutput(); foreach($b in 0x31,0xC3,0x85,0xE2,0x82,0xAC,0x32,0xC3){$o.WriteByte($b);$o.Flush();Start-Sleep -Milliseconds 40}"
            _ = try computeRunAsync(timeout: 60) {
                try await ProgramRunner.runStreaming(executable: ps, arguments: ["-NoProfile", "-Command", script], onOutput: { box.add($0) })
            }
            try expect(box.s == "1\u{C5}\u{20AC}2\u{FFFD}", box.s.debugDescription)
        },
        Check("compute.audit.long_output") {
            // A burst of many lines in one piece took quadratic time to split.
            let text = String(repeating: "a line of output\n", count: 300_000)
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("vv-audit-\(UUID().uuidString).txt")
            try text.write(to: f, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: f) }
            let t0 = Date()
            let n = try computeRunAsync(timeout: 60) {
                let h = ProgramRunner.stream(executable: cmd, arguments: ["/d", "/c", "type", f.path.replacingOccurrences(of: "/", with: "\\")])
                for await _ in h.events {}   // the live log keeps the newest 20,000 lines
                return try await h.value.stdout.utf8.filter { $0 == 10 }.count
            }
            try expect(n == 300_000, "\(n) lines")
            try expect(Date().timeIntervalSince(t0) < 20, "\(Date().timeIntervalSince(t0)) s")
        },
    ]
}
#else
extension Checks { static let computeAudit: [Check] = [] }
#endif
