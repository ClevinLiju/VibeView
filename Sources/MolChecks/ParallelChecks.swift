import Foundation

// `molscope-check [filter …] [--jobs N] [--times]`
//
// With --jobs the program starts N copies of itself. Each copy takes the next check nobody has taken yet (it creates a
// folder named after the check's number, which only one process can do), so a slow check never holds up the others.
// Separate processes, not threads: checks may change the current folder or the environment, and a crash costs one check.
// Checks that measure time run after the others, one by one, because a busy computer would fail them.

struct CheckOptions {
    var filters: [String] = []
    var jobs = 1
    var times = false
    /// Set in the copies: the folder they share, and whether they run the timed checks or the rest.
    var claims: String?
    var timed = false

    init(_ arguments: [String]) {
        var i = 0
        func value() -> String? { i += 1; return i < arguments.count ? arguments[i] : nil }
        while i < arguments.count {
            switch arguments[i] {
            case "--jobs":
                let n = value().flatMap { Int($0) } ?? 0   // 0: half the processors, 2 to 8
                jobs = n > 0 ? n : min(8, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
            case "--times": times = true
            case "--claims": claims = value()
            case "--timed": timed = true
            default: filters.append(arguments[i])
            }
            i += 1
        }
    }

    func selects(_ c: Check) -> Bool { filters.isEmpty || filters.contains { c.name.contains($0) } }
}

enum ParallelChecks {
    /// Checks that compare elapsed times.
    static func isTimed(_ c: Check) -> Bool {
        ["speed", "Speed", "interruptible", "short_program", "large50k", "huge", "timeout"].contains { c.name.contains($0) }
    }

    // MARK: A copy

    /// Lines between `begin` and `end` belong to one check.
    private static let begin = "\u{1}begin ", end = "\u{1}end "

    static func work(_ options: CheckOptions, claims: String) -> Never {
        let dir = URL(fileURLWithPath: claims, isDirectory: true)
        for (i, c) in allChecks.enumerated() where options.selects(c) && isTimed(c) == options.timed {
            guard (try? FileManager.default.createDirectory(at: dir.appendingPathComponent("\(i)"), withIntermediateDirectories: false)) != nil else { continue }
            print(begin + "\(i)"); fflush(stdout)
            let t0 = Date()
            var ok = true
            do { try c.body(); print("PASS \(c.name)") } catch { ok = false; print("FAIL \(c.name): \(error)") }
            print(end + "\(i) \(ok ? 1 : 0) " + String(format: "%.2f", Date().timeIntervalSince(t0))); fflush(stdout)
        }
        exit(0)
    }

    // MARK: The process that starts them

    private struct Outcome { var ok = false; var seconds = 0.0; var lines: [String] = [] }

    static func run(_ options: CheckOptions) -> Bool {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("vv-checks-\(UUID().uuidString)", isDirectory: true)
        guard let exe = Bundle.main.executableURL, (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else {
            print("cannot start the parallel run"); return false
        }
        defer { try? fm.removeItem(at: dir) }
        let chosen = allChecks.enumerated().filter { options.selects($0.element) }
        var outcomes: [Int: Outcome] = [:]
        var ends: [String] = []
        for timed in [false, true] {
            let count = chosen.filter { isTimed($0.element) == timed }.count
            guard count > 0 else { continue }
            var copies: [(Process, URL)] = []
            for k in 0..<(timed ? 1 : min(options.jobs, count)) {
                let out = dir.appendingPathComponent("out-\(timed)-\(k).txt")
                fm.createFile(atPath: out.path, contents: nil)
                guard let handle = try? FileHandle(forWritingTo: out) else { continue }
                let p = Process()
                p.executableURL = exe
                p.arguments = options.filters + ["--claims", dir.path] + (timed ? ["--timed"] : [])
                p.standardOutput = handle
                p.standardError = handle
                p.standardInput = FileHandle.nullDevice
                do { try p.run(); copies.append((p, out)) } catch { ends.append("a copy did not start: \(error)") }
                try? handle.close()
            }
            for (p, out) in copies {
                p.waitUntilExit()
                let text = String(decoding: (try? Data(contentsOf: out)) ?? Data(), as: UTF8.self)
                var current: Int?
                for line in text.split(whereSeparator: \.isNewline) {
                    if line.hasPrefix(begin) { current = Int(line.dropFirst(begin.count)); if let c = current { outcomes[c] = Outcome() } } else if line.hasPrefix(end) {
                        let f = line.dropFirst(end.count).split(separator: " ")
                        if f.count == 3, let i = Int(f[0]) { outcomes[i]?.ok = f[1] == "1"; outcomes[i]?.seconds = Double(f[2]) ?? 0 }
                        current = nil
                    } else if let c = current { outcomes[c]?.lines.append(String(line)) }
                }
                if let c = current { outcomes[c]?.lines.append("FAIL \(allChecks[c].name): the process ended in this check (exit code \(p.terminationStatus))") }
            }
        }
        var passed = 0
        for (i, c) in chosen {
            guard let o = outcomes[i] else { print("FAIL \(c.name): was not run"); continue }
            o.lines.forEach { print($0) }
            if o.ok { passed += 1 }
        }
        if options.times {
            print("slowest:")
            for (i, o) in outcomes.sorted(by: { $0.value.seconds > $1.value.seconds }).prefix(15) { print(String(format: "  %6.2f s  ", o.seconds) + allChecks[i].name) }
        }
        ends.forEach { print($0) }
        print("\(passed)/\(chosen.count) checks passed")
        fflush(stdout)
        return passed == chosen.count
    }
}
