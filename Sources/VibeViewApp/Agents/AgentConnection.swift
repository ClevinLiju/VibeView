import Foundation
import AppKit
import MolCommand

/// One request of a connected agent. Set from the connection's reading thread, read by the one that answers.
final class AgentRequest: @unchecked Sendable {
    let id: Any
    let method: String
    let params: [String: Any]
    let wantsProgress: Bool
    let started = Date()
    private let lock = NSLock()
    private var _cancelled = false, _waiting = false
    var cancelled: Bool { lock.withLock { _cancelled } }
    /// Waiting for the user or for a computation, rather than being carried out.
    var waiting: Bool {
        get { lock.withLock { _waiting } }
        set { lock.withLock { _waiting = newValue } }
    }
    func cancel() { lock.withLock { _cancelled = true } }

    init(id: Any, method: String, params: [String: Any], wantsProgress: Bool) {
        self.id = id; self.method = method; self.params = params; self.wantsProgress = wantsProgress
    }

    /// For the log.
    var line: String {
        let detail = ["command", "smiles", "path", "format"].compactMap { params[$0] as? String }.first
        return detail.map { "\(method) \($0)" } ?? method
    }
}

/// A connected agent: requests are answered one after the other, while `cancel` is taken at any time.
final class AgentConnection: @unchecked Sendable {
    private let fd: Int32
    private let writing = NSLock()
    private let lock = NSLock()
    private var requests: [AgentRequest] = []
    private let worker = DispatchQueue(label: "vibeview.agent")
    /// How long the user has to answer in Ask me mode.
    static let answerTime = 110.0

    init(_ fd: Int32) { self.fd = fd }

    /// Reads requests until the agent hangs up.
    func serve() {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))   // an agent that left mustn't end the app
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        reading: while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            // Requests are small JSON lines: a client that sends this much without a newline is not speaking the protocol.
            if buffer.count > 64 << 20, buffer.firstIndex(of: 0x0A) == nil { break reading }
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
                if !line.isEmpty { take(line) }
            }
        }
        // Nobody is left to wait for. What was only sent is still carried out (a client may close its sending side first).
        for r in lock.withLock({ requests }) where r.waiting { r.cancel() }
        worker.async { close(self.fd) }
    }

    private func take(_ data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let method = o["method"] as? String else {
            send(["id": NSNull(), "error": ["code": "bad_request", "message": "expected {\"id\", \"method\", \"params\"}"]])
            return
        }
        let id = o["id"] ?? NSNull(), params = o["params"] as? [String: Any] ?? [:]
        if method == "cancel" {
            let target = (params["id"] as? NSObject) ?? NSNull()
            let found = lock.withLock { requests.first { ($0.id as? NSObject) == target } }
            found?.cancel()
            send(["id": id, "result": ["cancelled": found != nil]])
            return
        }
        let r = AgentRequest(id: id, method: method, params: params, wantsProgress: o["progress"] as? Bool == true)
        lock.withLock { requests.append(r) }
        worker.async {
            let result: Result<[String: Any], AgentFailure>
            do { result = .success(try self.answer(r)) }
            catch let f as AgentFailure { result = .failure(f) }
            catch { result = .failure(AgentFailure(code: "internal", message: "\(error)")) }
            self.lock.withLock { self.requests.removeAll { $0 === r } }
            let quiet = ["ping", "state", "commands"].contains(method)
            switch result {
            case .success(let v):
                if !quiet { AgentLog.write(r.line, v["success"] as? Bool == false ? "failed" : "done") }
                self.send(["id": id, "result": v])
            case .failure(let f):
                if !quiet { AgentLog.write(r.line, f.code) }
                self.send(["id": id, "error": ["code": f.code, "message": f.message]])
            }
        }
    }

    private func answer(_ r: AgentRequest) throws -> [String: Any] {
        func stopIfAsked() throws { if r.cancelled { throw AgentFailure(code: "cancelled", message: "cancelled") } }
        try stopIfAsked()
        let gate = try onMain { try AgentHandler.gate(r.method, r.params) }
        if case .ask(let command, let reason, let uid) = gate { try ask(r, command: command, reason: reason, uid: uid) }
        try stopIfAsked()
        let before = onMain { AgentHandler.running(uid: gate.uid) }
        let result = try onMain { () -> [String: Any] in
            let out = try AgentHandler.handle(r.method, r.params, uid: gate.uid)
            return AgentHandler.jsonSafe(out) as? [String: Any] ?? [:]
        }
        guard r.method == "run", r.params["wait"] as? Bool == true, result["success"] as? Bool == true else { return result }
        return try wait(r, result, uid: gate.uid, before: Set(before.map(\.id)))
    }

    /// Asks the user and waits for the answer.
    private func ask(_ r: AgentRequest, command: String, reason: String, uid: Int) throws {
        final class Box: @unchecked Sendable { var answer: AgentQuestion.Answer?; var question: AgentQuestion? }
        let box = Box(), answered = DispatchSemaphore(value: 0)
        r.waiting = true
        defer { r.waiting = false }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                box.question = AgentQuestion(command: command, reason: reason, in: AgentHandler.window(uid: uid)) { box.answer = $0; answered.signal() }
            }
        }
        let deadline = Date().addingTimeInterval(Self.answerTime)
        var told = Date.distantPast
        while answered.wait(timeout: .now() + 0.2) == .timedOut {
            if r.cancelled || Date() > deadline { DispatchQueue.main.async { MainActor.assumeIsolated { box.question?.withdraw() } } }
            if Date().timeIntervalSince(told) >= 1 { told = Date(); progress(r, "waiting for the user's OK in VibeView") }
        }
        if r.cancelled { throw AgentFailure(code: "cancelled", message: "cancelled") }
        switch box.answer {
        case .allowed: return
        case .refused:
            onMain { AgentHandler.blocked(command, "Not allowed: you said no.", uid: uid) }
            throw AgentFailure(code: "not_allowed", message: "the user did not allow '\(command)'")
        default: throw AgentFailure(code: "timeout", message: "the user did not answer whether '\(command)' may run")
        }
    }

    /// Waits for the computations a command started. Cancelling stops them.
    private func wait(_ r: AgentRequest, _ result: [String: Any], uid: Int, before: Set<UUID>) throws -> [String: Any] {
        let limit = min(max((r.params["timeout"] as? NSNumber)?.doubleValue ?? 600, 1), 86_400)
        let deadline = Date().addingTimeInterval(limit)
        r.waiting = true
        defer { r.waiting = false }
        var idle = 0, told = Date.distantPast
        while true {
            let mine = onMain { AgentHandler.running(uid: uid) }.filter { !before.contains($0.id) }
            if r.cancelled {
                onMain { AgentHandler.stop(mine, uid: uid) }
                throw AgentFailure(code: "cancelled", message: "cancelled")
            }
            idle = mine.isEmpty ? idle + 1 : 0
            if idle >= 3 { break }   // a command may start its work a moment later
            if Date() > deadline { return result.merging(["still_running": mine.map(\.title)]) { $1 } }
            if !mine.isEmpty, Date().timeIntervalSince(told) >= 1 {
                told = Date()
                progress(r, mine.map { $0.title + ($0.fraction.map { " \(Int(($0 * 100).rounded())) %" } ?? "") }.joined(separator: "; "))
            }
            usleep(200_000)
        }
        let status = onMain { AgentHandler.status(uid: uid) }
        return result.merging(["finished": true, "status": status]) { $1 }
    }

    private func progress(_ r: AgentRequest, _ message: String) {
        guard r.wantsProgress else { return }
        send(["id": r.id, "progress": ["seconds": (Date().timeIntervalSince(r.started) * 10).rounded() / 10, "message": message]])
    }

    private func send(_ o: [String: Any]) {
        var out = (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{\"error\":{\"code\":\"internal\",\"message\":\"encode\"}}".utf8)
        out.append(0x0A)
        writing.lock(); defer { writing.unlock() }
        out.withUnsafeBytes { p in
            var off = 0
            while off < out.count {
                let w = write(fd, p.baseAddress! + off, out.count - off)
                if w < 0, errno == EINTR { continue }
                if w <= 0 { return }
                off += w
            }
        }
    }

    private func onMain<T>(_ body: @MainActor () throws -> T) rethrows -> T {
        try DispatchQueue.main.sync { try MainActor.assumeIsolated { try UncheckedBox(value: body()) } }.value
    }
    private struct UncheckedBox<T>: @unchecked Sendable { let value: T }
}

/// Before a request is carried out.
enum AgentGate {
    case allow(uid: Int)
    case ask(command: String, reason: String, uid: Int)
    /// The window it is for (0: none), so that it stays the same while the user answers.
    var uid: Int { switch self { case .allow(let u), .ask(_, _, let u): u } }
}

/// Something running in a window: a computation in the app, or a job.
struct AgentRunning: Sendable { var id: UUID; var title: String; var fraction: Double?; var isJob = false }

@MainActor
extension AgentHandler {
    static func gate(_ method: String, _ p: [String: Any]) throws -> AgentGate {
        guard AgentSettings.enabled else { throw AgentFailure(code: "off", message: "the user turned off Settings ▸ AI Agents in VibeView") }
        guard method == "run", let line = p["command"] as? String else { return .allow(uid: 0) }
        let e = try editor(p)
        guard AgentSettings.permission != .full, let r = AgentCommandPolicy.restriction(line, registry: e.console.executor.registry) else { return .allow(uid: Int(e.uid)) }
        if AgentSettings.permission == .ask { return .ask(command: line, reason: r.reason, uid: Int(e.uid)) }
        let refusal = AgentCommandPolicy.refusal(r)
        blocked(line, refusal, uid: Int(e.uid))
        throw AgentFailure(code: "not_allowed", message: refusal)
    }

    static func editor(uid: Int) -> EditorModel? { uid == 0 ? nil : editors.first { Int($0.uid) == uid } }
    static func window(uid: Int) -> NSWindow? { editor(uid: uid)?.viewport.renderer.view.window }
    static func status(uid: Int) -> String { editor(uid: uid)?.statusMessage ?? "" }

    static func blocked(_ line: String, _ why: String, uid: Int) {
        guard let e = editor(uid: uid) else { return }
        note(e, "blocked: " + line)
        e.console.append(.input, "agent › " + line)
        e.console.append(.warning, why)
    }

    private static let busyID = UUID()
    static func running(uid: Int) -> [AgentRunning] {
        guard let e = editor(uid: uid) else { return [] }
        var out = e.activities.map { AgentRunning(id: $0.id, title: $0.title, fraction: $0.progress.fraction) }
        if let b = e.busyMessage { out.append(AgentRunning(id: busyID, title: b)) }
        for j in JobQueue.shared.jobs where j.status.isActive { out.append(AgentRunning(id: j.id, title: j.name, isJob: true)) }
        return out
    }

    static func stop(_ list: [AgentRunning], uid: Int) {
        for r in list {
            if r.isJob { JobQueue.shared.cancel(r.id) }
            else if let e = editor(uid: uid), let a = e.activities.first(where: { $0.id == r.id }) { e.cancelActivity(a) }
        }
    }
}
