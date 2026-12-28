import Foundation
#if os(Windows)
import WinSDK
#endif

/// A server's public key as ssh wrote it into a known_hosts file.
public struct SSHHostKey: Sendable, Equatable {
    /// First field: "host", "[host]:port", or the HostKeyAlias of the ssh config.
    public var names: String
    public var type: String
    public var blob: String   // base64
    public var line: String { "\(names) \(type) \(blob)" }

    static let types: Set<String> = ["ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
                                     "sk-ssh-ed25519@openssh.com", "sk-ecdsa-sha2-nistp256@openssh.com"]

    /// Strict: the line goes into VibeView's own known_hosts file once the user has accepted it.
    public init?(line: String) {
        let f = line.split(separator: " ").map(String.init)
        guard f.count >= 3, Self.types.contains(f[1]), f[0].utf8.count <= 600, !f[0].isEmpty,
              f[0].utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || ".-_:[],".utf8.contains($0) }),
              f[2].utf8.count <= 16_000, let d = Data(base64Encoded: f[2]), d.count > 4 + f[1].utf8.count,
              // The key names its own type.
              Data(d.prefix(4)) == Data([0, 0, 0, UInt8(f[1].utf8.count)]), Data(d.dropFirst(4).prefix(f[1].utf8.count)) == Data(f[1].utf8)
        else { return nil }
        names = f[0]; type = f[1]; blob = f[2]
    }

    /// As ssh shows it: "SHA256:" and the unpadded base64 of the digest.
    public var fingerprint: String {
        let digest = SHA256.digest(Data(base64Encoded: blob) ?? Data())
        return "SHA256:" + Data(digest).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
    /// "ED25519", as in ssh's own question.
    public var typeName: String {
        type.hasPrefix("sk-") ? (type.contains("ed25519") ? "ED25519-SK" : "ECDSA-SK") : type.hasPrefix("ecdsa") ? "ECDSA" : type == "ssh-rsa" ? "RSA" : "ED25519"
    }
}

/// FIPS 180-4, for host key fingerprints.
enum SHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

    static func digest(_ data: Data) -> [UInt8] {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var m = [UInt8](data)
        let bits = UInt64(m.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for s in stride(from: 56, through: 0, by: -8) { m.append(UInt8(truncatingIfNeeded: bits >> UInt64(s))) }
        func r(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }
        var w = [UInt32](repeating: 0, count: 64)
        for block in stride(from: 0, to: m.count, by: 64) {
            for i in 0..<16 {
                let j = block + 4 * i
                w[i] = UInt32(m[j]) << 24 | UInt32(m[j + 1]) << 16 | UInt32(m[j + 2]) << 8 | UInt32(m[j + 3])
            }
            for i in 16..<64 {
                let a = w[i - 15], b = w[i - 2]
                let s0 = r(a, 7) ^ r(a, 18) ^ (a >> 3), s1 = r(b, 17) ^ r(b, 19) ^ (b >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var v = h
            for i in 0..<64 {
                let s1 = r(v[4], 6) ^ r(v[4], 11) ^ r(v[4], 25), ch = (v[4] & v[5]) ^ (~v[4] & v[6])
                let t1 = v[7] &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = r(v[0], 2) ^ r(v[0], 13) ^ r(v[0], 22), maj = (v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2])
                v = [t1 &+ s0 &+ maj, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
            }
            for i in 0..<8 { h[i] = h[i] &+ v[i] }
        }
        return h.flatMap { x in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: x >> UInt32($0)) } }
    }
}

/// Windows' own ssh.exe, run once per step. Keys, the ssh-agent and the user's ssh config are used as they are; nothing
/// is ever asked for (BatchMode), and host keys are always checked.
public struct SSHClient: Sendable {
    public struct Exit: Sendable {
        public var code: Int32
        public var stderr: String
        public init(code: Int32, stderr: String) { self.code = code; self.stderr = stderr }
    }
    /// Runs ssh with these arguments and this standard input; hands on standard output until `onOutput` returns false.
    public typealias Transport = @Sendable (_ arguments: [String], _ input: String, _ timeout: TimeInterval,
                                            _ onOutput: @escaping @Sendable (Data) -> Bool) async throws -> Exit

    /// VibeView's own file with the host keys accepted in VibeView. The user's own known_hosts counts as well and is never written.
    public var knownHosts: URL
    /// Tests: a config file in place of the user's.
    public var configFile: String?
    public var transport: Transport

    public init(knownHosts: URL, configFile: String? = nil, transport: @escaping Transport) {
        self.knownHosts = knownHosts; self.configFile = configFile; self.transport = transport
    }

    // MARK: Program

    /// Not looked up on PATH: a program of the same name there could be anything.
    public static var systemProgram: URL? {
        #if os(Windows)
        var buf = [WCHAR](repeating: 0, count: 1024)
        let n = Int(GetSystemDirectoryW(&buf, UINT(buf.count)))
        guard n > 0, n < buf.count else { return nil }
        let u = URL(fileURLWithPath: String(decoding: buf[..<n], as: UTF16.self), isDirectory: true).appendingPathComponent("OpenSSH/ssh.exe")
        #else
        let u = URL(fileURLWithPath: "/usr/bin/ssh")
        #endif
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }
    public static let missingProgram = ClusterError("not_installed", "Windows' OpenSSH client is not installed. Turn it on in Windows Settings ▸ System ▸ Optional features ▸ Add an optional feature ▸ OpenSSH Client.")

    public static func process(_ program: URL?) -> Transport {
        { arguments, input, timeout, onOutput in
            guard let program else { throw missingProgram }
            var env = ProcessInfo.processInfo.environment
            // No window that asks for a password or a passphrase.
            for k in env.keys where ["SSH_ASKPASS", "DISPLAY"].contains(k.uppercased()) { env[k] = nil }
            env["SSH_ASKPASS_REQUIRE"] = "never"
            let environment = env
            let tooMuch = UncheckedBox(false)
            let task = Task {
                try await ProgramRunner.runCore(executable: program, arguments: arguments, workingDirectory: nil, environment: environment,
                                                stdin: input, timeout: timeout, throwOnFailure: false, keepOutput: false,
                                                onChunk: { isOut, d in if isOut, !tooMuch.value, !onOutput(d) { tooMuch.value = true } })
            }
            let watch = Task {   // stops ssh when the answer is longer than agreed
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 200_000_000)
                    if tooMuch.value { task.cancel(); return }
                }
            }
            defer { watch.cancel() }
            do {
                let o = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                return Exit(code: o.exitCode, stderr: o.stderr)
            } catch ComputeError.cancelled {
                if tooMuch.value { throw ClusterError("bad_answer", "The cluster sent an answer that doesn't make sense, so it was not read further.") }
                throw ComputeError.cancelled
            } catch ComputeError.timeout {
                throw ClusterError("connection_lost", "The cluster did not answer in time.")
            }
        }
    }

    // MARK: Arguments

    /// Every option is given here, so that a line in the user's config can't add a forwarding, a command or a terminal.
    /// The first value counts in ssh, and the command line comes before the config.
    private static func common(_ c: ClusterConfig, config: String?) -> [String] {
        var a = ["-T"]
        for o in ["BatchMode=yes", "UpdateHostKeys=no", "CheckHostIP=no", "RemoteCommand=none", "RequestTTY=no", "PermitLocalCommand=no",
                  "ClearAllForwardings=yes", "ForwardAgent=no", "ForwardX11=no", "Tunnel=no", "ControlMaster=no", "ControlPath=none",
                  "LogLevel=ERROR", "ConnectTimeout=20", "ConnectionAttempts=1", "ServerAliveInterval=15", "ServerAliveCountMax=3"] { a += ["-o", o] }
        if let config { a += ["-F", config] }
        if !c.user.isEmpty { a += ["-l", c.user] }
        if let p = c.port { a += ["-p", String(p)] }
        return a
    }
    /// "--" ends the options: a host can't be read as one (and ClusterRules.isHost refuses a leading hyphen).
    private static func target(_ c: ClusterConfig, _ command: [String]) -> [String] { ["--", c.host] + command }

    private static func quotedPath(_ p: String) -> String { "\"" + p.replacingOccurrences(of: "\\", with: "/") + "\"" }

    public static func arguments(_ c: ClusterConfig, knownHosts: String, config: String?) -> [String] {
        // A list: the two system-wide files that ssh reads by default, and VibeView's.
        let global = "GlobalKnownHostsFile=\"__PROGRAMDATA__/ssh/ssh_known_hosts\" \"__PROGRAMDATA__/ssh/ssh_known_hosts2\" " + quotedPath(knownHosts)
        return common(c, config: config) + ["-o", "StrictHostKeyChecking=yes", "-o", global] + target(c, ["/bin/sh", "-s"])
    }

    /// Only fetches the key of a host that ssh has just refused as unknown, into an empty file of its own, to show its
    /// fingerprint. It logs nobody in: every way to log in is turned off.
    public static func probeArguments(_ c: ClusterConfig, into file: String, config: String?) -> [String] {
        let path = quotedPath(file)
        return common(c, config: config)
            + ["StrictHostKeyChecking=accept-new", "HashKnownHosts=no", "UserKnownHostsFile=" + path.replacingOccurrences(of: "%", with: "%%"),
               "GlobalKnownHostsFile=" + path, "PreferredAuthentications=none", "PubkeyAuthentication=no", "PasswordAuthentication=no",
               "KbdInteractiveAuthentication=no", "HostbasedAuthentication=no", "GSSAPIAuthentication=no", "IdentityAgent=none"].flatMap { ["-o", $0] }
            + target(c, ["true"])
    }

    // MARK: Running

    public func run(_ c: ClusterConfig, _ script: ClusterScript, timeout: TimeInterval = 120,
                    onFile: (@Sendable (ClusterReplyReader.FileEvent) -> Void)? = nil) async throws -> ClusterReplyReader.Reply {
        if let p = c.connectionProblems.first { throw ClusterError("bad_request", p) }
        let reader = ClusterReplyReader(nonce: script.nonce, onFile: onFile)
        let exit = try await transport(Self.arguments(c, knownHosts: knownHosts.path, config: configFile), script.text, timeout) { reader.feed($0) }
        let reply = reader.finish()
        if reply.complete { return reply }
        if exit.code == 255, reply.sections.isEmpty { throw Self.explain(exit.stderr, c) }
        if reply.sections.isEmpty {
            let said = ServerText.line(exit.stderr, max: 300)
            throw ClusterError("no_shell", "\(c.name) let you in, but did not run the commands\(said.isEmpty ? "." : ": \(said)")")
        }
        throw ClusterError("connection_lost", "The connection to \(c.name) was lost before the answer was complete.")
    }

    /// The key of an unknown host; nil when it could not be read.
    public func hostKey(_ c: ClusterConfig) async throws -> SSHHostKey? {
        if let p = c.connectionProblems.first { throw ClusterError("bad_request", p) }
        let folder = knownHosts.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("host-key-\(ClusterScript.random(8)).tmp")
        defer { for f in [file, file.appendingPathExtension("old")] { try? FileManager.default.removeItem(at: f) } }
        let exit = try await transport(Self.probeArguments(c, into: file.path, config: configFile), "", 60) { _ in true }
        if let d = try? Data(contentsOf: file), d.count <= 64_000 {
            let keys = String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { SSHHostKey(line: String($0)) }
            if keys.count == 1 { return keys[0] }
        }
        if exit.code == 255, exit.stderr.range(of: "permission denied", options: .caseInsensitive) == nil { throw Self.explain(exit.stderr, c) }
        return nil
    }

    // MARK: known_hosts

    public static func addingKey(_ key: SSHHostKey, to text: String) -> String {
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)
        if !lines.contains(key.line) { lines.append(key.line) }
        return lines.joined(separator: "\n") + "\n"
    }
    public static func removingKeys(_ names: [String], from text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { l in
            !names.contains(String(l.prefix(while: { $0 != " " })))
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    // MARK: Errors

    public static let keyHint = "VibeView logs in with an SSH key and never asks for a password. If you normally type a password or a passphrase, set up a key, or add yours to the Windows ssh-agent, and check it with \"ssh\" in a terminal."

    /// ssh's own messages (exit code 255) in words that say what to do. Texts: OpenSSH sshconnect.c, ssh.c, readconf.c.
    public static func explain(_ stderr: String, _ c: ClusterConfig) -> ClusterError {
        func has(_ s: String) -> Bool { stderr.range(of: s, options: .caseInsensitive) != nil }
        let said = ServerText.line(stderr, max: 300)
        if has("revoked host key") || has("marked as revoked") {
            return ClusterError("host_key_changed", "The host key of \(c.name) has been revoked. VibeView does not connect. Ask the cluster's support.")
        }
        if has("host identification has changed") || (has("host key for") && has("has changed")) {
            return ClusterError("host_key_changed", "The host key of \(c.name) is not the one you accepted before. Someone could be intercepting the connection, or the cluster was set up anew. VibeView does not connect. Ask the cluster's support whether the key has changed; only then remove the old key.")
        }
        if has("client_loop") || has("read from remote host") || has("not responding") || has("broken pipe") {
            return ClusterError("connection_lost", "The connection to \(c.name) was lost.")
        }
        if has("host key is known for") { return ClusterError("host_key_unknown", "The host key of \(c.name) is not known yet.") }
        if has("host key verification failed") {
            return ClusterError("host_key_other", "The host key could not be checked, perhaps that of a jump host in your ssh config. Connect once with \"ssh \(c.host)\" in a terminal.")
        }
        if has("unprotected private key file") || has("bad permissions") {
            return ClusterError("login_refused", "Windows' ssh does not use your key, because other accounts can read the key file. Allow only your own account in its security settings.")
        }
        if has("bad configuration option") || has("bad owner or permissions") || has("terminating,") {
            return ClusterError("ssh_config", "ssh can't use your ssh config: \(said)")
        }
        if has("permission denied") || has("too many authentication failures") || has("no supported authentication methods") {
            return ClusterError("login_refused", "\(c.name) refused the login. \(keyHint)")
        }
        if has("could not resolve hostname") { return ClusterError("unreachable", "There is no host \"\(c.host)\". Check the name, and whether you need the VPN of your institute.") }
        if has("connection refused") { return ClusterError("unreachable", "\(c.name) refused the connection. Check the port.") }
        if has("timed out") || has("network is unreachable") || has("no route to host") {
            return ClusterError("unreachable", "\(c.name) does not answer. Check the network, and whether you need the VPN of your institute.")
        }
        if has("connection reset") || has("connection closed") || has("kex_exchange_identification") {
            return ClusterError("connection_lost", "\(c.name) closed the connection.")
        }
        return ClusterError("connection_failed", said.isEmpty ? "The connection to \(c.name) failed." : "The connection to \(c.name) failed: \(said)")
    }

    // MARK: ssh config

    /// The names after "Host" in an ssh config, without patterns. Nothing else of the file is looked at.
    public static func aliases(inConfig text: String) -> [String] {
        var out: [String] = []
        for raw in text.split(whereSeparator: \.isNewline).prefix(20_000) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            guard l.count > 5, l.prefix(4).lowercased() == "host", let sep = l.dropFirst(4).first, sep == " " || sep == "\t" || sep == "=" else { continue }
            for w in l.dropFirst(4).split(whereSeparator: { " \t=\"".contains($0) }) {
                if w.hasPrefix("#") { break }
                let name = String(w)
                if ClusterRules.isHost(name), !out.contains(name), out.count < 300 { out.append(name) }
            }
        }
        return out
    }
}
