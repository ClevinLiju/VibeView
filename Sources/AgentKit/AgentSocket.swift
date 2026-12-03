import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// Platform-neutral plumbing for the AI-agent socket (Settings ▸ Agents on macOS, Preferences ▸ Agents on Linux):
// where the socket lives, a Unix-domain listener that only the same user can open (mode 0600 in a 0700 folder,
// peer uid checked), and the line-delimited JSON wire format shared by the app and `vibeview-mcp`.
//
// Wire format (see AGENTS.md): one JSON object per line. Request {"id": 1, "method": "run", "params": {...}};
// reply {"id": 1, "result": {...}} or {"id": 1, "error": {"code": "...", "message": "..."}}.

// MARK: - Socket path

public enum AgentSocketPath {
    /// Largest path a `sockaddr_un` can hold (107 bytes on Linux, 103 on macOS).
    public static var maxLength: Int { MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1 }

    /// The socket path both the app and `vibeview-mcp` use. `VIBEVIEW_SOCKET` overrides it.
    /// Linux: `$XDG_RUNTIME_DIR/VibeView/agent.sock` (a per-user tmpfs, mode 0700), else
    /// `$XDG_DATA_HOME/VibeView/agent.sock` (default `~/.local/share/VibeView/agent.sock`).
    /// macOS: `~/Library/Application Support/VibeView/agent.sock` (as upstream).
    public static func resolve(environment env: [String: String] = ProcessInfo.processInfo.environment,
                               home: String = NSHomeDirectory()) -> String {
        if let p = env["VIBEVIEW_SOCKET"], !p.isEmpty { return p }
        return folder(environment: env, home: home) + "/agent.sock"
    }

    /// The folder holding the socket (created 0700 by `AgentSocketServer`).
    public static func folder(environment env: [String: String] = ProcessInfo.processInfo.environment,
                              home: String = NSHomeDirectory()) -> String {
        #if os(Linux)
        if let r = env["XDG_RUNTIME_DIR"], r.hasPrefix("/"), isDirectory(r) { return trimSlash(r) + "/VibeView" }
        if let d = env["XDG_DATA_HOME"], d.hasPrefix("/") { return trimSlash(d) + "/VibeView" }
        return trimSlash(home) + "/.local/share/VibeView"
        #else
        return trimSlash(home) + "/Library/Application Support/VibeView"
        #endif
    }

    private static func trimSlash(_ s: String) -> String { s.count > 1 && s.hasSuffix("/") ? String(s.dropLast()) : s }
    private static func isDirectory(_ p: String) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }
}

// MARK: - Unix-domain sockets

public struct AgentSocketError: Error, CustomStringConvertible {
    public let description: String
    public init(_ d: String) { description = d }
}

public enum UnixSocket {
    #if os(Linux)
    static let streamType = Int32(SOCK_STREAM.rawValue)
    #else
    static let streamType = SOCK_STREAM
    #endif

    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count <= AgentSocketPath.maxLength else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
            raw[bytes.count] = 0
        }
        return addr
    }

    /// Connect to a listening socket; nil when nothing listens there.
    public static func connect(path: String) -> Int32? {
        guard var addr = address(path) else { return nil }
        let fd = socket(AF_UNIX, streamType, 0)
        guard fd >= 0 else { return nil }
        let ok = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                #if os(Linux)
                Glibc.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                #else
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                #endif
            }
        }
        if ok != 0 { close(fd); return nil }
        return fd
    }

    /// Bind and listen on `path`: the parent folder is created with mode 0700 and the socket file is created 0600
    /// (umask 0177 while binding, then chmod). A stale socket file is replaced; a live one (another VibeView
    /// already listening) is an error, so one instance never steals another's socket.
    public static func listen(path: String) throws -> Int32 {
        guard let addrValue = address(path) else {
            throw AgentSocketError("socket path too long (\(path.utf8.count) bytes, limit \(AgentSocketPath.maxLength)); set VIBEVIEW_SOCKET to a shorter path")
        }
        var addr = addrValue
        let dir = (path as NSString).deletingLastPathComponent
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir) {
            do { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
            catch { throw AgentSocketError("can't create \(dir): \(error.localizedDescription)") }
        }
        if fm.fileExists(atPath: path) {
            if let fd = connect(path: path) { close(fd); throw AgentSocketError("another VibeView is already listening on \(path)") }
            var st = stat()
            if lstat(path, &st) == 0, (st.st_mode & S_IFMT) != S_IFSOCK {
                throw AgentSocketError("\(path) exists and is not a socket; not replacing it")
            }
            unlink(path)
        }
        let fd = socket(AF_UNIX, streamType, 0)
        guard fd >= 0 else { throw AgentSocketError("socket() failed: \(String(cString: strerror(errno)))") }
        let old = umask(0o177)
        let ok = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        let bindErr = errno
        umask(old)
        guard ok == 0 else { close(fd); throw AgentSocketError("bind failed: \(String(cString: strerror(bindErr)))") }
        chmod(path, 0o600)
        #if os(Linux)
        let lr = Glibc.listen(fd, 8)
        #else
        let lr = Darwin.listen(fd, 8)
        #endif
        guard lr == 0 else { close(fd); unlink(path); throw AgentSocketError("listen failed") }
        return fd
    }

    /// The user id of the process at the other end of a connected Unix socket.
    public static func peerUID(_ fd: Int32) -> uid_t? {
        #if os(Linux)
        // struct ucred {pid_t pid; uid_t uid; gid_t gid;} (Glibc only exposes it under _GNU_SOURCE).
        var cred: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
        var len = socklen_t(MemoryLayout<(Int32, UInt32, UInt32)>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) == 0, len == 12 else { return nil }
        return uid_t(cred.uid)
        #else
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 ? uid : nil
        #endif
    }

    /// Write all of `data`; false when the peer went away.
    @discardableResult
    public static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { p -> Bool in
            guard let base = p.baseAddress else { return true }
            var off = 0
            while off < data.count {
                #if os(Linux)
                let w = Glibc.send(fd, base + off, data.count - off, Int32(MSG_NOSIGNAL))
                #else
                let w = write(fd, base + off, data.count - off)
                #endif
                if w < 0 && errno == EINTR { continue }
                if w <= 0 { return false }
                off += w
            }
            return true
        }
    }

    /// Read one newline-terminated line (without the newline); nil at end of stream.
    public static func readLine(_ fd: Int32, buffer: inout Data, limit: Int = 64 << 20) -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
                return line
            }
            if buffer.count > limit { return nil }
            let n = read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

// MARK: - Server

/// Listens on the agent socket; each connection is served on its own thread. `handler` gets one request line and
/// returns the reply line (no newline); it runs on the connection's thread, so app handlers hop to the main thread.
public final class AgentSocketServer: @unchecked Sendable {
    public let path: String
    private let handler: @Sendable (Data) -> Data
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false

    public init(path: String, handler: @escaping @Sendable (Data) -> Data) {
        self.path = path
        self.handler = handler
    }

    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    public func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        let fd = try UnixSocket.listen(path: path)
        listenFD = fd
        running = true
        let t = Thread { [weak self] in self?.acceptLoop(fd) }
        t.name = "VibeView agent socket"
        t.start()
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        guard running else { return }
        running = false
        shutdown(listenFD, Int32(SHUT_RDWR))
        close(listenFD)
        listenFD = -1
        unlink(path)
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if !isRunning { return }
                if errno == EINTR || errno == ECONNABORTED { continue }
                usleep(50_000)
                if !isRunning { return }
                continue
            }
            // Only the same user may talk to us (the socket is 0600 already; this double-checks).
            guard UnixSocket.peerUID(client) == getuid() else { close(client); continue }
            let t = Thread { [weak self] in self?.serve(client) }
            t.start()
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var buffer = Data()
        while let line = UnixSocket.readLine(fd, buffer: &buffer) {
            guard !line.isEmpty else { continue }
            var out = handler(line)
            out.append(0x0A)
            if !UnixSocket.writeAll(fd, out) { return }
        }
    }
}

// MARK: - Client

public enum AgentSocketClient {
    /// Send one request on a new connection and wait for its reply object.
    public static func call(path: String, id: Int, method: String, params: [String: Any] = [:]) throws -> [String: Any] {
        guard let fd = UnixSocket.connect(path: path) else { throw AgentSocketError("can't connect to \(path)") }
        defer { close(fd) }
        var data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        data.append(0x0A)
        guard UnixSocket.writeAll(fd, data) else { throw AgentSocketError("lost the connection") }
        var buffer = Data()
        guard let line = UnixSocket.readLine(fd, buffer: &buffer) else { throw AgentSocketError("the app closed the connection") }
        guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw AgentSocketError("bad reply") }
        return obj
    }
}
