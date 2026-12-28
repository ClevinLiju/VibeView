import Foundation

// Calculations on a computing cluster over SSH (Slurm, PBS Pro / OpenPBS, Torque).
//   ClusterConfig.swift     what the user sets up, the rules for every value, and quoting for the remote shell
//   ClusterTemplate.swift   the job scripts and their placeholders
//   ClusterScripts.swift    the commands sent to the cluster and the frames of its answers
//   ClusterQueue.swift      what squeue, sacct and qstat print → the state of a job
//   SSHClient.swift         Windows' own ssh.exe: options, host keys, errors
// Whatever comes back from the cluster is untrusted: it is parsed strictly, cut to a size, and never names a local file.

public enum ClusterScheduler: String, Codable, Sendable, CaseIterable {
    case slurm, pbspro, torque

    public var displayName: String {
        switch self {
        case .slurm: return "Slurm"
        case .pbspro: return "PBS Pro / OpenPBS"
        case .torque: return "Torque"
        }
    }
    /// The program that submits a job.
    public var submitProgram: String { self == .slurm ? "sbatch" : "qsub" }
}

/// A cluster as the user set it up (clusters.json).
public struct ClusterConfig: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// A host name, an address, or an alias of the user's ssh config.
    public var host: String
    public var user: String
    public var port: Int?
    public var scheduler: ClusterScheduler
    /// Working folder on the cluster: "~/…" or an absolute path. Every job gets a folder of its own in it.
    public var folder: String
    /// Folder of sbatch / qsub, when a login without a terminal doesn't find them ("": search).
    public var binPath: String
    public var cores: Int
    public var memoryMB: Int
    public var wallTime: String
    public var partition: String
    public var account: String
    /// Modules to load and the job script by program (QCProgram raw value). Without an entry the default script is used.
    public var modules: [String: String]
    public var templates: [String: String]
    /// Names under which this cluster's host key was accepted in VibeView (first field of the known_hosts lines).
    public var hostKeyNames: [String]

    public init(id: String, name: String, host: String, user: String = "", port: Int? = nil, scheduler: ClusterScheduler = .slurm,
                folder: String = "~/vibeview", binPath: String = "", cores: Int = 4, memoryMB: Int = 8000, wallTime: String = "24:00:00",
                partition: String = "", account: String = "", modules: [String: String] = [:], templates: [String: String] = [:],
                hostKeyNames: [String] = []) {
        self.id = id; self.name = name; self.host = host; self.user = user; self.port = port; self.scheduler = scheduler
        self.folder = folder; self.binPath = binPath; self.cores = cores; self.memoryMB = memoryMB; self.wallTime = wallTime
        self.partition = partition; self.account = account; self.modules = modules; self.templates = templates
        self.hostKeyNames = hostKeyNames
    }

    public var resources: ClusterResources {
        ClusterResources(cores: cores, memoryMB: memoryMB, wallTime: wallTime, partition: partition, account: account, modules: "")
    }

    /// What is wrong with the values, in words for the user; empty when all may be used.
    public var problems: [String] {
        var out: [String] = []
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { out.append("Give the cluster a name.") }
        if n.count > 60 || n.unicodeScalars.contains(where: ClusterRules.isControl) { out.append("The name is too long or has invisible characters.") }
        out += connectionProblems
        if !ClusterRules.isRemoteFolder(folder) { out.append(ClusterRules.folderHelp) }
        if !binPath.isEmpty, !(binPath.hasPrefix("/") && ClusterRules.isRemoteFolder(binPath)) {
            out.append("The folder of sbatch / qsub must be a full path such as /opt/slurm/bin.")
        }
        out += resources.problems
        for (p, m) in modules where !ClusterRules.isModuleList(m) { out.append("The modules for \(p) may only have names separated by spaces, such as orca/6.1 openmpi/4.1.") }
        for (_, t) in templates where t.utf8.count > ClusterRules.maxScriptBytes || t.unicodeScalars.contains("\0") { out.append("A job script is too long.") }
        return out
    }

    /// Only what a connection needs (Test connection before the rest is filled in).
    public var connectionProblems: [String] {
        var out: [String] = []
        if host.isEmpty { out.append("Give the host name or an alias from your ssh config.") }
        else if !ClusterRules.isHost(host) { out.append("The host may only have letters, digits, dots, hyphens and underscores, and can't start with a hyphen.") }
        if !user.isEmpty, !ClusterRules.isUser(user) { out.append("The user name may only have letters, digits and . _ - @ +, and can't start with a hyphen.") }
        if let p = port, !(1...65535).contains(p) { out.append("The port must be between 1 and 65535.") }
        return out
    }
}

/// What a job asks the queue for.
public struct ClusterResources: Codable, Sendable, Equatable {
    public var cores: Int
    public var memoryMB: Int
    public var wallTime: String
    public var partition: String
    public var account: String
    public var modules: String

    public init(cores: Int, memoryMB: Int, wallTime: String, partition: String = "", account: String = "", modules: String = "") {
        self.cores = cores; self.memoryMB = memoryMB; self.wallTime = wallTime
        self.partition = partition; self.account = account; self.modules = modules
    }

    public var problems: [String] {
        var out: [String] = []
        if !(1...100_000).contains(cores) { out.append("The number of cores must be 1 or more.") }
        if !(10...100_000_000).contains(memoryMB) { out.append("The memory must be 10 MB or more.") }
        if ClusterRules.wallTime(wallTime) == nil { out.append("Give the wall time as hours:minutes:seconds, such as 24:00:00, or days-hours:minutes:seconds.") }
        if !partition.isEmpty, !ClusterRules.isQueueWord(partition) { out.append("The partition or queue has characters that can't be used.") }
        if !account.isEmpty, !ClusterRules.isQueueWord(account) { out.append("The account or project has characters that can't be used.") }
        if !ClusterRules.isModuleList(modules) { out.append("Modules may only be names separated by spaces, such as orca/6.1 openmpi/4.1.") }
        return out
    }
}

/// Which text may be used where. Everything is quoted as well (ShellQuote); these rules also keep values from being
/// read as options, and from changing meaning in the lines of a job script.
public enum ClusterRules {
    public static let maxScriptBytes = 256 << 10

    static func isControl(_ c: Unicode.Scalar) -> Bool {
        // Control characters, and the ones that reorder or hide text.
        c.value < 32 || (127...159).contains(c.value) || (0x200B...0x200F).contains(c.value) || (0x202A...0x202E).contains(c.value)
            || (0x2060...0x2069).contains(c.value) || c.value == 0xFEFF
    }

    private static func only(_ s: String, _ extra: String, max: Int) -> Bool {
        !s.isEmpty && s.utf8.count <= max && s.utf8.allSatisfy { b in
            (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || extra.utf8.contains(b)
        }
    }

    public static func isHost(_ s: String) -> Bool {
        if s.hasPrefix("-") || s.hasPrefix(".") { return false }
        if only(s, "._-", max: 253) { return true }
        // IPv6
        return s.utf8.count <= 45 && s.filter { $0 == ":" }.count >= 2 && s.allSatisfy { $0 == ":" || $0 == "." || ($0.isASCII && $0.isHexDigit) }
    }
    public static func isUser(_ s: String) -> Bool { !s.hasPrefix("-") && only(s, "._-@+", max: 128) }
    public static func isQueueWord(_ s: String) -> Bool { !s.hasPrefix("-") && only(s, "._-@+:,/", max: 200) }
    public static func isModuleList(_ s: String) -> Bool {
        s.utf8.count <= 1000 && s.split(separator: " ").allSatisfy { !$0.hasPrefix("-") && only(String($0), "._-+=/:@", max: 200) }
    }
    /// A plain file name for either side: no folders, no option, nothing Windows treats specially.
    public static func isFileName(_ s: String) -> Bool {
        guard only(s, "._-", max: 150), !s.hasPrefix("-"), !s.hasPrefix("."), !s.hasSuffix(".") else { return false }
        let stem = s.prefix(while: { $0 != "." }).lowercased()
        return !["con", "prn", "aux", "nul"].contains(stem) && !(stem.count == 4 && (stem.hasPrefix("com") || stem.hasPrefix("lpt")) && stem.last!.isNumber)
    }

    static let folderHelp = "The working folder must be a path such as ~/vibeview or /scratch/yourname, with only letters, digits and . _ - + = @ , (no spaces, variables or '..')."
    /// "~/a/b", "/a/b"; no "..", no spaces (ORCA and Gaussian don't take them), nothing the shell would expand.
    public static func isRemoteFolder(_ s: String) -> Bool {
        guard only(s, "~/._-+=@,", max: 500), s.hasPrefix("/") || s.hasPrefix("~/"), s != "/", s != "~/" else { return false }
        let parts = s.dropFirst(s.hasPrefix("~") ? 2 : 1).split(separator: "/", omittingEmptySubsequences: false)
        return parts.enumerated().allSatisfy { i, p in
            (!p.isEmpty || (i == parts.count - 1 && i > 0)) && p != ".." && p != "." && !p.hasPrefix("-") && !p.contains("~")
        }
    }

    /// A job's folder: a name within the cluster's working folder (jobs of 0.9.0), or a path the user chose.
    public static func isJobFolder(_ s: String) -> Bool { s.contains("/") ? isRemoteFolder(s) : isFileName(s) }

    /// "24:00:00", "1-12:00:00" → "24:00:00", "36:00:00" (hours:minutes:seconds, read by Slurm, PBS Pro and Torque alike).
    public static func wallTime(_ s: String) -> String? {
        var rest = Substring(s.trimmingCharacters(in: .whitespaces)), days = 0
        if let dash = rest.firstIndex(of: "-") {
            guard let d = number(rest[..<dash], max: 365) else { return nil }
            days = d; rest = rest[rest.index(after: dash)...]
        }
        let p = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 3, let h = number(p[0], max: 9999), let m = number(p[1], max: 59), let sec = number(p[2], max: 59) else { return nil }
        let hours = days * 24 + h
        guard hours + m + sec > 0 else { return nil }
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return "\(two(hours)):\(two(m)):\(two(sec))"
    }
    private static func number(_ s: Substring, max: Int) -> Int? {
        guard (1...4).contains(s.utf8.count), s.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(s), n <= max else { return nil }
        return n
    }

    /// A job id as sbatch or qsub prints it: "65541" or "123.server" (PBS).
    public static func isJobId(_ s: String, _ scheduler: ClusterScheduler) -> Bool {
        let digits = s.prefix(while: { $0.isASCII && $0.isNumber })
        guard (1...18).contains(digits.count) else { return false }
        let rest = s.dropFirst(digits.count)
        return rest.isEmpty || (scheduler != .slurm && rest.hasPrefix(".") && only(String(rest), ".-_", max: 253))
    }

    /// The name of a job in the queue. PBS allows 15 characters in its older versions, the first a letter.
    public static func jobName(_ s: String, _ scheduler: ClusterScheduler) -> String {
        var t = String(s.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        while t.contains("__") { t = t.replacingOccurrences(of: "__", with: "_") }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if t.isEmpty { t = "vibeview" }
        if !t.first!.isLetter { t = "j" + t }
        return String(t.prefix(scheduler == .slurm ? 60 : 15))
    }
}

public enum ShellQuote {
    /// `'text'` for a POSIX shell: nothing inside is expanded.
    public static func single(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// A folder that passed ClusterRules.isJobFolder, for a script in which vv_base is the cluster's working folder.
    static func jobFolder(_ s: String) -> String { s.contains("/") ? folder(s) : "\"$vv_base\"/" + single(s) }

    /// A folder that passed ClusterRules.isRemoteFolder; "~/" stands for the home folder.
    static func folder(_ s: String) -> String {
        var t = s
        while t.count > 1, t.hasSuffix("/") { t.removeLast() }
        return t.hasPrefix("~/") ? "\"$HOME\"/" + single(String(t.dropFirst(2))) : single(t)
    }
}

/// Text that came from the cluster, for showing: UTF-8 with replacement, no control or reordering characters, cut to a size.
public enum ServerText {
    public static func clean(_ s: String, max: Int = 400) -> String {
        var out = String.UnicodeScalarView(), n = 0
        for c in s.unicodeScalars {
            if n >= max { break }
            if c == "\n" || c == "\t" { out.append(c); n += 1 } else if !ClusterRules.isControl(c) { out.append(c); n += 1 }
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// A line of a program's output, for the job log: its spacing stays.
    public static func outputLine(_ s: Substring) -> String {
        if s.utf8.count < 4000, s.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) { return String(s) }
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars.prefix(4000) where c == "\t" || !ClusterRules.isControl(c) { out.append(c) }
        return String(out)
    }
    /// One line of it.
    public static func line(_ s: String, max: Int = 200) -> String {
        clean(s, max: max * 4).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ").prefix(max).description
    }
}

/// Why something on a cluster did not work. `code` goes to the front end (RPCError).
public struct ClusterError: Error, LocalizedError, Sendable, Equatable {
    public var code: String
    public var message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
    public var errorDescription: String? { message }
}
