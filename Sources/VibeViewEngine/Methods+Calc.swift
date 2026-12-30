import Foundation
import MolCore
import MolIO
import MolCompute
import enum MolBuild.XTBInputPreview
import enum MolBuild.GeometryPreflight

// MARK: - Program discovery

/// Finds xtb / ORCA / Gaussian / Q-Chem. Order: path set with `calc.setProgramPath`, `VIBEVIEW_<NAME>` env var,
/// then MolCompute's search (PATH, conda, …) plus common Windows install folders.
final class ProgramPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var overrides: [QCProgram: String] = [:]

    /// Results of `locate` for a few seconds: a search through PATH and the usual folders takes a while when the program
    /// isn't there, and the setup dialog's preview and every saved Gaussian input ask for it.
    private var found: [QCProgram: (at: Date, url: URL?)] = [:]
    private static let keep: TimeInterval = 10

    func set(_ p: QCProgram, path: String?) {
        lock.lock(); overrides[p] = path; found = [:]; lock.unlock()
    }

    private func override(_ p: QCProgram) -> String? { lock.lock(); defer { lock.unlock() }; return overrides[p] }

    private var formchkPath: String?
    /// `calc.setProgramPath {program: "formchk"}`.
    var formchkOverride: String? {
        get { lock.lock(); defer { lock.unlock() }; return formchkPath }
        set { lock.lock(); formchkPath = newValue; lock.unlock() }
    }

    /// A file path for display and for child processes: on Windows with backslashes, no doubled separators
    /// ("C://G09W/g09.exe" → "C:\G09W\g09.exe") and no leading slash before the drive letter. Unchanged elsewhere.
    static func nativePath(_ u: URL) -> String { nativePath(u.path) }

    static func nativePath(_ path: String) -> String {
        #if os(Windows)
        var s = path.replacingOccurrences(of: "/", with: "\\")
        let c = Array(s)
        if c.count >= 3, c[0] == "\\", c[2] == ":", c[1].isLetter { s.removeFirst() }
        let unc = s.hasPrefix("\\\\")
        var body = unc ? String(s.dropFirst(2)) : s
        while body.contains("\\\\") { body = body.replacingOccurrences(of: "\\\\", with: "\\") }
        if body.count > 3, body.hasSuffix("\\") { body.removeLast() }
        return (unc ? "\\\\" : "") + body
        #else
        return path
        #endif
    }

    static func isRunnable(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        #if os(Windows)
        guard ProgramLocator.attributes(path) != nil else { return false }
        #endif
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return false }
        #if os(Windows)
        return ["exe", "bat", "cmd", "com"].contains((path as NSString).pathExtension.lowercased())
        #else
        return FileManager.default.isExecutableFile(atPath: path)
        #endif
    }

    static func executableNames(_ p: QCProgram) -> [String] {
        switch p {
        case .xtb: return ["xtb"]
        case .orca: return ["orca"]
        case .gaussian: return ["g16", "g09"]
        case .qchem: return ["qchem"]
        }
    }

    static func envName(_ p: QCProgram) -> String {
        switch p {
        case .xtb: return "XTB"
        case .orca: return "ORCA"
        case .gaussian: return "GAUSSIAN"
        case .qchem: return "QCHEM"
        }
    }

    func locate(_ p: QCProgram) -> URL? {
        lock.lock()
        let known = found[p], setting = overrides[p]
        lock.unlock()
        if let k = known, abs(k.at.timeIntervalSinceNow) < Self.keep, k.url.map({ Self.isRunnable($0.path) }) ?? true { return k.url }
        let u = search(p)
        lock.lock()
        if overrides[p] == setting { found[p] = (Date(), u) }   // else the path was changed during the search
        lock.unlock()
        return u
    }

    private func search(_ p: QCProgram) -> URL? {
        if let o = override(p), Self.isRunnable(o) { return URL(fileURLWithPath: o) }
        let env = ProcessInfo.processInfo.environment
        for key in ["VIBEVIEW_" + Self.envName(p), "MOLSCOPE_" + Self.envName(p)] {
            if let v = env[key], !v.isEmpty, Self.isRunnable(v) { return URL(fileURLWithPath: v) }
        }
        if p == .xtb, let u = XTBRunner.locate() { return u }
        for name in Self.executableNames(p) {
            if let u = ProgramLocator.find(name) { return u }
            #if os(Windows)
            for d in Self.windowsSearchDirectories(p) where ProgramLocator.attributes(d) != nil {
                for ext in ["exe", "bat", "cmd"] {
                    let path = (d as NSString).appendingPathComponent(name + "." + ext)
                    if Self.isRunnable(path) { return URL(fileURLWithPath: path) }
                }
            }
            #endif
        }
        return nil
    }

    #if os(Windows)
    /// PATH entries plus typical install folders (C:\ORCA_6_1_1, C:\Program Files\ORCA…, conda envs).
    static func windowsSearchDirectories(_ p: QCProgram) -> [String] {
        let env = ProcessInfo.processInfo.environment
        var dirs = (env["PATH"] ?? env["Path"] ?? "").split(separator: ";").map(String.init)
        let fm = FileManager.default
        var roots = ["C:\\", env["ProgramFiles"] ?? "C:\\Program Files", env["LOCALAPPDATA"].map { $0 + "\\Programs" } ?? ""]
        roots = roots.filter { !$0.isEmpty }
        let prefixes: [String]
        switch p {
        case .orca: prefixes = ["orca"]
        case .gaussian: prefixes = ["g16", "g09"]   // C:\G16W, C:\G09W
        case .qchem: prefixes = ["qchem"]
        case .xtb: prefixes = ["xtb"]
        }
        for r in roots {
            let names = ((try? fm.contentsOfDirectory(atPath: r)) ?? []).filter { n in prefixes.contains { n.lowercased().hasPrefix($0) } }
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            for n in names {
                let base = (r as NSString).appendingPathComponent(n)
                dirs += [base, (base as NSString).appendingPathComponent("bin")]
            }
        }
        let home = NSHomeDirectory()
        for c in ["miniconda3", "miniforge3", "anaconda3", "mambaforge"] {
            let root = (home as NSString).appendingPathComponent(c)
            dirs += [(root as NSString).appendingPathComponent("Library\\bin"), (root as NSString).appendingPathComponent("Scripts")]
            let envs = (root as NSString).appendingPathComponent("envs")
            for e in ((try? fm.contentsOfDirectory(atPath: envs)) ?? []).sorted() {
                dirs.append(((envs as NSString).appendingPathComponent(e) as NSString).appendingPathComponent("Library\\bin"))
            }
        }
        return dirs
    }
    #endif

    /// Adapting inputs to the located Gaussian is off in the self-test, which checks the writer rather than the Gaussian installed on the machine.
    nonisolated(unsafe) static var adaptToInstalledGaussian = true

    /// What the located Gaussian can do (32-bit memory limit, G09 before rev. D.01); nil when none is found or adaptation is off.
    func gaussianProfile() -> GaussianInstallProfile? {
        guard Self.adaptToInstalledGaussian else { return nil }
        guard let exe = locate(.gaussian) else { return nil }
        let info = ExecutableInfo.read(exe)
        return GaussianInstallProfile.detect(executableName: exe.lastPathComponent, is32Bit: info?.is32Bit ?? false,
                                             linkYear: info?.linkYear)
    }

    func json() -> JSON {
        var o: [String: JSON] = [:]
        lock.lock(); found = [:]; lock.unlock()   // the user may just have installed one
        for p in QCProgram.allCases { o[p.rawValue] = locate(p).map { .string(Self.nativePath($0)) } ?? .null }
        o["formchk"] = Formchk.locate(self).map { .string(Self.nativePath($0)) } ?? .null
        return .object(o)
    }
}

// MARK: - Jobs

actor JobRegistry {
    struct Info {
        var kind: String
        var docId: String?
        var directory: String
        var task: Task<Void, Never>?
        var status: String
        var commandLine: String
        var cancelRequested = false
        /// Job files, relative to `directory` (job.files / job.readFile): the input as written, the main output, the
        /// stderr copy, and the Molden file made by orca_2mkl.
        var program: String = ""
        var inputFile: String? = nil
        var outputFile: String? = nil
        var errorFile: String? = nil
        var moldenFile: String? = nil
        var inputEdited = false
    }
    private var jobs: [String: Info] = [:]
    private var next = 1

    func newId() -> String { defer { next += 1 }; return "j\(next)" }
    func add(_ id: String, _ info: Info) { jobs[id] = info }
    func setTask(_ id: String, _ t: Task<Void, Never>) {
        jobs[id]?.task = t
        if jobs[id]?.cancelRequested == true { t.cancel() }   // calc.cancel arrived before the task was registered
    }
    func setStatus(_ id: String, _ s: String) { jobs[id]?.status = s }
    func setCommandLine(_ id: String, _ s: String) { jobs[id]?.commandLine = s }
    func update(_ id: String, _ f: (inout Info) -> Void) { if var j = jobs[id] { f(&j); jobs[id] = j } }
    func info(_ id: String) -> Info? { jobs[id] }

    func cancel(_ id: String) throws {
        guard let j = jobs[id] else { throw RPCError.notFound("no job '\(id)'") }
        jobs[id]?.cancelRequested = true
        j.task?.cancel()
    }

    func cancel(kind: String, docId: String) {
        for (id, j) in jobs where j.kind == kind && j.docId == docId {
            jobs[id]?.cancelRequested = true
            j.task?.cancel()
        }
    }

    func cancelAll() async {
        let ts = jobs.values.compactMap(\.task)
        for t in ts { t.cancel() }
        for t in ts { await t.value }
    }

    func waitAll() async {
        for t in jobs.values.compactMap(\.task) { await t.value }
    }

    func list() -> JSON {
        ["jobs": .array(jobs.keys.sorted().map { k in
            let j = jobs[k]!
            return obj(["jobId": k, "kind": j.kind, "docId": j.docId, "directory": j.directory, "status": j.status,
                        "commandLine": j.commandLine, "program": j.program, "inputFile": j.inputFile, "outputFile": j.outputFile,
                        "errorFile": j.errorFile, "moldenFile": j.moldenFile, "inputEdited": j.inputEdited])
        })]
    }
}

extension Engine {
    func calcSetProgramPath(_ p: Params) throws -> JSON {
        let name = try p.string("program")
        let path = p.optString("path").flatMap { $0.isEmpty ? nil : $0 }
        if let path, !ProgramPaths.isRunnable(path) { throw RPCError.notFound("not an executable: \(path)") }
        if name == "formchk" { programs.formchkOverride = path; return programs.json() }
        guard let prog = QCProgram(rawValue: name) else { throw RPCError.badRequest("unknown program '\(name)'") }
        programs.set(prog, path: path)
        return programs.json()
    }

    /// `CalcSpecJSON` → `CalcSpec` for the document's molecule.
    static func calcSpec(_ s: Params, molecule m0: Molecule) throws -> CalcSpec {
        let progName = try s.string("program")
        guard let program = QCProgram(rawValue: progName) else { throw RPCError.badRequest("unknown program '\(progName)'") }
        var m = m0
        if let c = s.optInt("charge") { m.charge = c }
        if let mult = s.optInt("multiplicity") { m.multiplicity = mult }
        let taskName = s.optString("task") ?? "energy"
        guard let task = CalcTask(rawValue: taskName) else { throw RPCError.badRequest("unknown task '\(taskName)'") }
        let method = s.optString("method") ?? (program == .xtb ? "GFN2-xTB" : "")
        var spec = CalcSpec(program: program, task: task, method: method, basis: s.optString("basis") ?? "", molecule: m,
                            title: s.optString("title") ?? "")
        if let d = s.optString("dispersion"), !d.isEmpty, d != "none" {
            guard let dd = DispersionCorrection(rawValue: d) else { throw RPCError.badRequest("unknown dispersion '\(d)'") }
            spec.dispersion = dd
        }
        if let sol = s.optObject("solvation") {
            let mn = try sol.string("model")
            guard let model = SolvationModel(rawValue: mn) else { throw RPCError.badRequest("unknown solvation model '\(mn)'") }
            spec.solvation = SpecSolvation(model: model, solvent: sol.optString("solvent") ?? "water",
                                            custom: sol.optObject("custom").map {
                CustomSolvent(epsilon: $0.optDouble("epsilon"), refractiveIndex: $0.optDouble("refractiveIndex"), acidity: $0.optDouble("acidity"),
                              basicity: $0.optDouble("basicity"), surfaceTension: $0.optDouble("surfaceTension"),
                              aromaticity: $0.optDouble("aromaticity"), halogenicity: $0.optDouble("halogenicity"))
            })
        }
        spec.unrestricted = s.optBool("unrestricted")
        if let es = s.optObject("excitedStates") {
            spec.excitedStates = ExcitedStatesSpec(roots: es.optInt("roots") ?? 10, triplets: es.bool("triplets", default: false),
                                                   tammDancoff: es.bool("tammDancoff", default: false), root: es.optInt("root"),
                                                   rootTriplet: es.bool("rootTriplet", default: false), followRoot: es.bool("followRoot", default: false))
        }
        if let sc = s.optObject("scan") {
            let atoms = try sc.ints("atoms")
            spec.scan = SpecScan(atoms: atoms, start: try sc.double("start"), end: try sc.double("end"), steps: try sc.int("steps"))
        }
        spec.frozenAtoms = try s.optInts("frozenAtoms") ?? []
        spec.frozenCoordinates = try (s["frozenCoordinates"]?.arrayValue ?? []).map { try $0.decode([Int].self) }
        if let o = s.optObject("irc") {
            func word<T: RawRepresentable>(_ key: String, _ standard: T) throws -> T where T.RawValue == String {
                guard let w = o.optString(key) else { return standard }
                guard let v = T(rawValue: w) else { throw RPCError.badRequest("unknown IRC \(key) '\(w)'") }
                return v
            }
            spec.irc.direction = try word("direction", .both)
            spec.irc.hessian = try word("hessian", .calculate)
            spec.irc.maxPoints = o.optInt("maxPoints") ?? 20
            spec.irc.stepSize = o.optDouble("stepSize")
            spec.irc.hessianFile = o.optString("hessianFile") ?? ""
            spec.irc.massWeighted = o.optBool("massWeighted")
            spec.irc.algorithm = o.optString("algorithm").flatMap { $0.isEmpty ? nil : $0 }
        }
        spec.tightOptimization = s.bool("tightOptimization", default: false)
        spec.computeFrequenciesAfterTS = s.bool("computeFrequenciesAfterTS", default: true)
        // Left out = not set: the input gets no %pal / %nprocshared / %maxcore / %mem / MEM_TOTAL (the program's defaults).
        spec.nprocs = s.optInt("nprocs").map { max(1, $0) } ?? 0
        spec.memoryMB = s.optInt("memoryMB").map { max(100, $0) } ?? 0
        if let arr = s["extraKeywords"]?.arrayValue {
            spec.extraKeywords = arr.compactMap(\.stringValue).filter { !$0.isEmpty }
        } else if let str = s.optString("extraKeywords") {
            spec.extraKeywords = str.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        }
        spec.extraInput = s.optString("extraInput") ?? ""
        if let c = s.optString("checkpointName"), !c.isEmpty { spec.checkpointName = c }
        return spec
    }

    static func commandLine(_ plan: CalcJobPlan, executable: String? = nil) -> String {
        var s = shellQuoted([executable ?? plan.executableName] + plan.arguments)
        if plan.captureStdout { s += " > " + plan.outputFileName }
        return s
    }

    /// Adapts a Gaussian spec to the installed program (GaussianInstallProfile.adapt): a %mem that a 32-bit build can't
    /// allocate (G09W stops right after Link 1, so the job "has no atoms") is lowered; builds before G09 D.01 get the
    /// older Ahlrichs basis names for def2 and no EmpiricalDispersion (both are syntax errors there). One note per change.
    static func adaptGaussian(_ spec: inout CalcSpec, profile: GaussianInstallProfile?) -> [String] {
        guard spec.program == .gaussian, let p = profile else { return [] }
        return p.adapt(&spec)
    }

    static func issuesJSON(_ issues: [InputIssue]) -> JSON {
        .array(issues.map { obj(["severity": $0.severity.rawValue, "line": $0.line, "message": $0.message, "fixable": $0.fixable]) })
    }

    static func profileJSON(_ p: GaussianInstallProfile?) -> JSON {
        guard let p else { return .null }
        return obj(["name": p.name, "maxMemoryMB": p.maxMemoryMB, "hasDef2AndGD3": p.hasDef2AndGD3])
    }

    func calcPreview(_ p: Params) async throws -> JSON {
        let src = try await calcSource(p)
        var spec = try Engine.calcSpec(try p.object("spec"), molecule: src.molecule)
        let errors = spec.validationErrors()
        guard errors.isEmpty else {
            return obj(["input": "", "errors": errors, "files": [String](), "commandLine": "", "warnings": [String](), "check": JSON.array([])])
        }
        // `remote`: for a cluster, so the Gaussian of this computer doesn't matter.
        let profile = spec.program == .gaussian && !p.bool("remote", default: false) ? programs.gaussianProfile() : nil
        var warnings = Engine.adaptGaussian(&spec, profile: profile)
        let plan = try CalcJobPlanner.plan(spec, baseName: p.optString("baseName") ?? "job")
        // The command line names the executable that calc.run will start (g09 vs g16, a configured path, …).
        let exe = programs.locate(spec.program)
        let issues = spec.program == .gaussian ? GaussianInputCheck.check(plan.inputText, profile: profile) : []
        warnings += issues.map(\.message)
        let notes = spec.notes()
        // xtb reads its options from the command line: the editable preview is that command line (as a comment) followed
        // by the XYZ file, and calc.run reads both back (XTBInputPreview).
        let input = spec.program == .xtb
            ? XTBInputPreview.compose(arguments: plan.arguments, inputFileName: plan.inputFileName, xyz: plan.inputText)
            : plan.inputText
        return obj([
            "input": input, "inputFile": plan.inputFileName, "errors": [String](), "files": plan.files.map(\.name),
            "fileContents": JSON.array(plan.files.map { obj(["name": $0.name, "contents": $0.contents]) }),
            "commandLine": Engine.commandLine(plan, executable: exe.map(ProgramPaths.nativePath)), "outputFile": plan.outputFileName,
            "executable": exe.map(ProgramPaths.nativePath),
            "warnings": warnings, "notes": notes, "check": Engine.issuesJSON(issues), "gaussian": Engine.profileJSON(profile),
        ])
    }

    /// `calc.solvents {program, model, method?, solvent?}`: the solvents the program knows by name for the model, as its manual
    /// spells them, and `match`: its name for `solvent` (given in any program's spelling), or null.
    static func calcSolvents(_ p: Params) throws -> JSON {
        guard let program = QCProgram(rawValue: try p.string("program")) else { throw RPCError.badRequest("unknown program") }
        guard let model = SolvationModel(rawValue: try p.string("model")) else { throw RPCError.badRequest("unknown solvation model") }
        let method = p.optString("method") ?? ""
        let list = CalcSolvents.names(program, model, method: method).sorted { $0.name.lowercased() < $1.name.lowercased() }
        return obj(["solvents": JSON.array(list.map { obj(["name": $0.name, "aliases": $0.aliases, "epsilon": $0.epsilon]) }),
                    "match": p.optString("solvent").flatMap { CalcSolvents.match($0, program, model, method: method)?.name }])
    }

    /// `calc.checkInput {program, text}`: structural check of an (edited) input file against the installed program.
    func calcCheckInput(_ p: Params) async throws -> JSON {
        let name = p.optString("program") ?? "gaussian"
        guard let prog = QCProgram(rawValue: name) else { throw RPCError.badRequest("unknown program '\(name)'") }
        let text = try p.string("text")
        if prog == .xtb {
            // The edited xtb preview must still name xtb and the input file, and hold a geometry.
            var issues: [InputIssue] = []
            do { _ = try XTBInputPreview.parse(text, inputFileName: p.optString("inputFile") ?? "job.xyz") } catch {
                issues.append(InputIssue(severity: .error, line: 1, message: error.localizedDescription, fixable: false))
            }
            return obj(["issues": Engine.issuesJSON(issues), "repaired": JSON.null, "fixes": [String](), "gaussian": JSON.null])
        }
        guard prog == .gaussian else { return obj(["issues": JSON.array([]), "repaired": JSON.null, "fixes": [String](), "gaussian": JSON.null]) }
        let profile = p.bool("remote", default: false) ? nil : programs.gaussianProfile()
        let issues = GaussianInputCheck.check(text, profile: profile)
        let r = issues.contains(where: \.fixable) ? GaussianInputCheck.repair(text, profile: profile) : nil
        return obj(["issues": Engine.issuesJSON(issues), "repaired": r?.text, "fixes": r?.fixes ?? [], "gaussian": Engine.profileJSON(profile)])
    }

    /// A one-line reason from a failed program's stderr: a crash signal ("crashed: Segmentation fault - invalid memory
    /// reference"), an error line, or nil when stderr says nothing useful (backtrace addresses, blank lines).
    static func stderrFailureReason(_ text: String?) -> String? {
        guard let text else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let sig = lines.first(where: { $0.hasPrefix("Program received signal") }) {
            // gfortran: "Program received signal SIGSEGV: Segmentation fault - invalid memory reference."
            let detail = sig.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? sig
            return "crashed (\(detail.hasSuffix(".") ? String(detail.dropLast()) : detail))"
        }
        let useful = lines.filter { l in
            !l.hasPrefix("#") && !l.hasPrefix("Backtrace") && !l.hasPrefix("Note: The following floating-point exceptions")
                && !l.hasPrefix("VibeView:")
        }
        if let e = useful.last(where: { $0.range(of: "error", options: .caseInsensitive) != nil || $0.contains("abnormal") }) {
            return String(e.prefix(200))
        }
        return nil
    }

    /// Default job folder: <calculations folder>\<name>-<program>-<timestamp> (%USERPROFILE%\calcs\vibeview unless
    /// Settings ▸ Calculations names another; CalcFolders in Methods+AutoOptimize.swift). No spaces in the names.
    static func defaultJobDirectory(name: String? = nil, program: String) -> URL {
        let stamp = CalcFolders.stamp()
        let root = CalcFolders.root
        let prefix = (name.map { CalcFolders.safeName($0) + "-" } ?? "") + program
        var dir = root.appendingPathComponent("\(prefix)-\(stamp)", isDirectory: true)
        // Created here: two jobs started in the same second would otherwise both find the name free and share the folder.
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var k = 2
        while k < 10_000 {
            do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false); break } catch {
                guard FileManager.default.fileExists(atPath: dir.path) else { break }   // not writable: reported when the input is written
                dir = root.appendingPathComponent("\(prefix)-\(stamp)_\(k)", isDirectory: true); k += 1
            }
        }
        return dir
    }

    func forward(_ jobId: String, _ ev: RunLogEvent) async {
        switch ev {
        case .started(let dir, let cmd):
            await jobs.setCommandLine(jobId, cmd)
            notify("job.started", obj(["jobId": jobId, "directory": dir.path, "commandLine": cmd]))
        case .stdout(let l): notify("job.log", obj(["jobId": jobId, "stream": "stdout", "file": JSON.null, "line": l]))
        case .stderr(let l): notify("job.log", obj(["jobId": jobId, "stream": "stderr", "file": JSON.null, "line": l]))
        case .file(let n, let l): notify("job.log", obj(["jobId": jobId, "stream": "file", "file": n, "line": l]))
        case .finished: break
        }
    }

    /// The `%chk=` file named in a (hand-edited) Gaussian input, or nil. Relative names are relative to the job folder.
    static func gaussianCheckpoint(in text: String, directory: URL) -> URL? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { break }   // Link 0 ends at the route
            guard line.lowercased().hasPrefix("%chk=") else { continue }
            var name = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
            guard !name.isEmpty else { return nil }
            if !name.lowercased().hasSuffix(".chk") { name += ".chk" }
            let isAbsolute = name.hasPrefix("/") || name.hasPrefix("\\") || (name.count > 2 && name.dropFirst().hasPrefix(":"))
            return isAbsolute ? URL(fileURLWithPath: name) : directory.appendingPathComponent(name)
        }
        return nil
    }

    /// A calculation ready to be written and started, here (calc.run) or on a cluster (cluster.submit).
    struct PreparedCalculation {
        var spec: CalcSpec
        var plan: CalcJobPlan
        var docId: String?
        var title: String
        var editedText: String?
        var warnings: [String]
        var repairs: [String]
        var issues: [InputIssue]
    }

    /// Checks the request and makes the input. `remote`: it runs on a cluster, so this computer's Gaussian and its
    /// limits don't matter. Throws `needs_approval` for inputs that start programs or read from other computers.
    func prepareCalculation(_ p: Params, remote: Bool) async throws -> PreparedCalculation {
        let src = try await calcSource(p)   // a document, or `geometry` text when the setup has no document
        var spec = try Engine.calcSpec(try p.object("spec"), molecule: src.molecule)
        let errors = spec.validationErrors()
        guard errors.isEmpty else { throw RPCError.badRequest(errors.joined(separator: "; ")) }
        let profile = spec.program == .gaussian && !remote ? programs.gaussianProfile() : nil
        var warnings = Engine.adaptGaussian(&spec, profile: profile)
        var plan0 = try CalcJobPlanner.plan(spec, baseName: p.optString("baseName") ?? "job")
        // `inputText`: the input file as the user edited it in the setup dialog; written verbatim instead of the generated one.
        // A Gaussian input gets the safe repairs of GaussianInputCheck (missing title section, missing blank line after a
        // section or at the end, %mem above a 32-bit build's limit), which are listed in `repairs`.
        let editedText = p.optString("inputText")
        var repairs: [String] = []
        var inputIssues: [InputIssue] = []
        if let text = editedText {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw RPCError.badRequest("inputText is empty") }
            var t = text
            if spec.program == .gaussian {
                (t, repairs) = GaussianInputCheck.repair(text, profile: profile)
                inputIssues = GaussianInputCheck.check(t, profile: profile)
            }
            if spec.program == .xtb {
                // "# xtb job.xyz --opt …" then the XYZ file (calc.preview): the command line supplies the arguments.
                do {
                    let parsed = try XTBInputPreview.parse(text, inputFileName: plan0.inputFileName)
                    t = parsed.xyz
                    plan0.arguments = parsed.arguments
                } catch { throw RPCError.badRequest("xtb input: \(error.localizedDescription)") }
            }
            plan0.files[0].contents = t.hasSuffix("\n") ? t : t + "\n"
        } else if spec.program == .gaussian {
            inputIssues = GaussianInputCheck.check(plan0.inputText, profile: profile)
        }
        // Asked before anything is written or started; the setup repeats the request with the user's answer.
        let written = plan0.files.first?.contents ?? "", typedArguments = plan0.arguments.joined(separator: " ")
        let folder = p.optString("directory")
        let asks = InputPrograms.found(in: spec.program == .xtb ? typedArguments : written, program: spec.program)
            + ReferencedPath.networkPaths(in: written + "\n" + typedArguments).filter { !ReferencedPath.isTrusted($0, namedBy: folder) }
                .map { "\($0) (on another computer)" }
        if !asks.isEmpty, !p.bool("allowPrograms", default: false) { throw RPCError.needsApproval(asks.joined(separator: ", ")) }
        if editedText != nil { warnings = [] }   // the edited text has its own %mem (checked below)
        warnings += repairs.map { "Fixed: " + $0 } + inputIssues.map(\.message)
        return PreparedCalculation(spec: spec, plan: plan0, docId: src.docId, title: src.title, editedText: editedText,
                                   warnings: warnings, repairs: repairs, issues: inputIssues)
    }

    func calcRun(_ p: Params) async throws -> JSON {
        let prepared = try await prepareCalculation(p, remote: false)
        let (spec, plan, docId, editedText) = (prepared.spec, prepared.plan, prepared.docId, prepared.editedText)
        let (warnings, repairs, inputIssues) = (prepared.warnings, prepared.repairs, prepared.issues)
        guard let exe = programs.locate(spec.program) else {
            throw RPCError.notInstalled("\(spec.program.displayName) was not found. Set its path in Settings (calc.setProgramPath) or add it to PATH.")
        }
        let dir = p.optString("directory").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Engine.defaultJobDirectory(name: prepared.title, program: spec.program.rawValue)
        do { try plan.write(to: dir) } catch { throw RPCError.io("could not write job files to \(dir.path): \(error.localizedDescription)") }
        // A hand-edited Gaussian input may name another checkpoint: run formchk on that one.
        let chkOverride = spec.program == .gaussian ? editedText.flatMap { Engine.gaussianCheckpoint(in: $0, directory: dir) } : nil
        var env = ProcessInfo.processInfo.environment
        // Case-insensitive on Windows: an inherited "Omp_Num_Threads" is replaced, not left beside the plan's value.
        for (k, v) in plan.environment { ProgramLocator.setEnvironmentValue(v, forKey: k, in: &env) }
        if spec.program == .xtb, let share = XTBRunner.parameterDirectory(for: exe), ProgramLocator.environmentValue("XTBPATH", in: env) == nil {
            env["XTBPATH"] = ProgramPaths.nativePath(share)   // release-layout xtb: <prefix>\bin\xtb.exe + <prefix>\share\xtb
        }
        if spec.program == .gaussian {
            if (env["GAUSS_EXEDIR"] ?? "").isEmpty { env["GAUSS_EXEDIR"] = ProgramPaths.nativePath(exe.deletingLastPathComponent()) }
            if (env["GAUSS_SCRDIR"] ?? "").isEmpty { env["GAUSS_SCRDIR"] = ProgramPaths.nativePath(dir) }
        }
        let jobId = await jobs.newId()
        let cmd = Engine.commandLine(plan, executable: ProgramPaths.nativePath(exe))
        let notes = warnings
        let inputEdited = p.bool("inputEdited", default: false)
        let errName = plan.baseName + ".stderr.txt"
        await jobs.add(jobId, .init(kind: "calc", docId: docId, directory: dir.path, task: nil, status: "running", commandLine: cmd,
                                    program: spec.program.rawValue, inputFile: plan.inputFileName, outputFile: plan.outputFileName,
                                    inputEdited: inputEdited))
        // ORCA: orca_2mkl -molden after the job so the result has orbitals (on unless the request turns it off).
        let orcaMolden = spec.program == .orca && p.bool("orcaMolden", default: true)
        let env2 = env
        // Capture only what the job needs: EngineDocument holds CalculationResult (inline SIMD3 dipole), which must
        // not be captured by an async closure (Windows codegen bug, see MolSIMD/AsyncCapture.swift).
        let sourceTitle = prepared.title
        let gate = ResponseGate.current
        let task = Task.detached { [self] in
            await gate?.wait()
            for n in notes { self.notify("job.log", obj(["jobId": jobId, "stream": "stderr", "file": JSON.null, "line": "VibeView: " + n])) }
            let handle = ProgramRunner.stream(executable: exe, arguments: plan.arguments, workingDirectory: dir, environment: env2,
                                              stdin: nil, timeout: nil, throwOnFailure: false,
                                              tailFiles: plan.captureStdout ? (spec.program == .xtb ? ["xtbopt.log"] : []) : CalcJobResults.outputFileCandidates(plan),
                                              stdoutFile: plan.captureStdout ? plan.outputFileName : nil)
            let stderrLines = LineCollector()
            await withTaskCancellationHandler {
                for await ev in handle.events {
                    if case .stderr(let l) = ev { stderrLines.append(l) }
                    await self.forward(jobId, ev)
                }
            } onCancel: { handle.cancel() }
            var exitCode = -1
            var errorText: String? = nil
            do { exitCode = Int(try await handle.value.exitCode) } catch { errorText = RPCError.from(error).message }
            var cancelled = Task.isCancelled
            if cancelled { errorText = "cancelled" }
            // The program's stderr, kept with the job files (job.files role "error").
            let errText = stderrLines.text()
            if let errText {
                try? errText.write(to: dir.appendingPathComponent(errName), atomically: true, encoding: .utf8)
                await self.jobs.update(jobId) { $0.errorFile = errName }
            }
            // xtb prints its "normal termination of xtb" line (and any error) on stderr, so the captured stdout alone
            // always read as unfinished. Append stderr, as `xtb … > job.out 2>&1` would, before the output is parsed.
            if spec.program == .xtb, plan.captureStdout, let errText {
                let outURL = dir.appendingPathComponent(plan.outputFileName)
                if let h = try? FileHandle(forWritingTo: outURL) {
                    _ = try? h.seekToEnd()
                    try? h.write(contentsOf: Data(("\n" + errText).utf8))
                    try? h.close()
                }
            }
            if let out = CalcJobResults.resolvedOutputFileName(plan, directory: dir) { await self.jobs.update(jobId) { $0.outputFile = out } }
            // ORCA: <base>.gbw -> <base>.molden.input, which CalcJobResults.collect then loads as the wavefunction.
            var molden: URL? = nil
            var moldenError: String? = nil
            if orcaMolden, !cancelled, OrcaMoldenConversion.hasWavefunction(baseName: plan.baseName, in: dir) {
                (molden, moldenError) = await self.moldenAfterOrcaJob(jobId: jobId, baseName: plan.baseName, directory: dir, orca: exe)
            }
            // Gaussian: make <checkpoint>.fchk from the .chk so the result document has orbitals.
            var fchk: URL? = nil
            var formchkError: String? = nil
            if spec.program == .gaussian, !cancelled {
                var stem = spec.checkpointName ?? plan.baseName
                if stem.lowercased().hasSuffix(".chk") { stem = String(stem.dropLast(4)) }
                let chk = chkOverride ?? dir.appendingPathComponent(stem + ".chk")
                (fchk, formchkError) = await self.formchkAfterGaussianJob(jobId: jobId, chk: chk)
            }
            // Load whatever the job produced (works for failed/partial runs too) into a new document.
            var newDoc: EngineDocument?
            var normal = false
            do {
                let file = try CalcJobResults.collect(plan, directory: dir)
                normal = file.result?.normalTermination ?? (exitCode == 0)
                let nid = await self.store.newId()
                let outName = CalcJobResults.resolvedOutputFileName(plan, directory: dir) ?? plan.outputFileName   // G09W writes job.out
                var nd = Preparation.document(id: nid, file: file, path: dir.appendingPathComponent(outName).path, fileName: outName)
                nd.displayTitle = "\(spec.program.displayName) \(spec.task.rawValue) – \(sourceTitle)"
                // ORCA GOAT: the conformer ensemble (lowest energy first, each energy in its comment line) is the result;
                // the output stays in the job folder.
                let ensemble = dir.appendingPathComponent(plan.baseName + ".finalensemble.xyz")
                if spec.task == .conformerSearch, FileManager.default.fileExists(atPath: ensemble.path),
                   let ens = try? MolecularFileLoader.load(url: ensemble) {
                    nd = Preparation.document(id: nid, file: ens, path: ensemble.path, fileName: ensemble.lastPathComponent)
                    nd.displayTitle = "Conformers (GOAT) – \(sourceTitle)"
                }
                await self.store.insert(nd)
                newDoc = nd
                // A custom checkpoint name doesn't share the log's stem, so the companion merge can't find its .fchk.
                if let f = fchk, nd.wavefunction == nil {
                    do { newDoc = try await self.attachFormattedCheckpoint(docId: nid, fchk: f, note: "made by formchk") } catch {
                        if formchkError == nil { formchkError = RPCError.from(error).message }
                    }
                }
            } catch {
                if errorText == nil { errorText = "could not read results: \(RPCError.from(error).message)" }
            }
            // Cancelled while formchk or orca_2mkl ran.
            if !cancelled, Task.isCancelled { cancelled = true; errorText = "cancelled" }
            let ok = !cancelled && exitCode == 0 && normal && errorText == nil
            // Gaussian's own reason ("End of file in ZSymb", "stopped right after Link 1", …) instead of "no atoms".
            if !ok, !cancelled, spec.program == .gaussian,
               let out = CalcJobResults.resolvedOutputFileName(plan, directory: dir),
               let text = try? readText(dir.appendingPathComponent(out)),
               let reason = GaussianInputCheck.failureReason(output: text) {
                // "could not read results: … no atoms" only repeats that Gaussian stopped early.
                let keep = errorText.flatMap { $0.hasPrefix("could not read results") ? nil : $0 }
                errorText = "Gaussian: " + reason + (keep.map { " — " + $0 } ?? "")
            }
            await self.jobs.setStatus(jobId, cancelled ? "cancelled" : (ok ? "finished" : "failed"))
            if !ok, errorText == nil { errorText = exitCode == 0 ? "the program did not terminate normally" : "exit code \(exitCode)" }
            // A crash or error the program printed on stderr says more than "exit code 3".
            if !ok, !cancelled, let reason = Engine.stderrFailureReason(errText) {
                errorText = "\(spec.program.displayName): \(reason)" + (errorText.map { " (\($0); see \(errName))" } ?? "")
            }
            self.notify("job.finished", obj([
                "jobId": jobId, "exitCode": exitCode, "ok": ok, "error": errorText, "cancelled": cancelled,
                "docId": newDoc?.id, "summary": newDoc?.summary() ?? JSON.null, "directory": dir.path,
                "fchk": fchk?.path, "formchkError": formchkError,
                "molden": molden?.path, "moldenError": moldenError, "errorFile": errText == nil ? nil : errName,
            ]))
        }
        await jobs.setTask(jobId, task)
        return obj(["jobId": jobId, "directory": dir.path, "commandLine": cmd, "inputFile": plan.inputFileName,
                    "outputFile": plan.outputFileName, "orcaMolden": orcaMolden, "warnings": warnings, "repairs": repairs,
                    "check": Engine.issuesJSON(inputIssues)])
    }

    func calcCancel(_ p: Params) async throws -> JSON {
        try await jobs.cancel(try p.string("jobId"))
        return [:]
    }

    /// Starts an xtb run on a document (also used by the console `xtb opt`). Returns the job id and directory.
    func startXTB(docId: String, settings: XTBSettings, directory: URL?, deleteLogs: Bool = false) async throws -> (String, URL) {
        let d = try await store.get(docId)
        let mol = d.molecule
        guard !mol.atoms.isEmpty else { throw RPCError.badRequest("the document has no atoms") }
        let problems = settings.validationErrors(molecule: mol)
        guard problems.isEmpty else { throw RPCError.badRequest(problems.joined(separator: " ")) }
        guard let exe = programs.locate(.xtb) else {
            throw RPCError.notInstalled("xtb was not found. Install it (conda install -c conda-forge xtb) or set its path in Settings.")
        }
        let dir = directory ?? Engine.defaultJobDirectory(name: d.displayTitle, program: "xtb")
        let jobId = await jobs.newId()
        await jobs.add(jobId, .init(kind: "xtb", docId: docId, directory: dir.path, task: nil, status: "running",
                                    commandLine: settings.commandLine(molecule: mol, executable: ProgramPaths.nativePath(exe)),
                                    program: "xtb", inputFile: "input.xyz", outputFile: "xtb.out"))
        let gate = ResponseGate.current
        let task = Task.detached { [self] in
            await gate?.wait()
            let handle = XTBRunner(executable: exe).stream(mol, settings: settings, runDirectory: dir)
            let stderrLines = LineCollector()
            await withTaskCancellationHandler {
                for await ev in handle.events {
                    if case .stderr(let l) = ev { stderrLines.append(l) }
                    await self.forward(jobId, ev)
                }
            } onCancel: { handle.cancel() }
            let crash = Engine.stderrFailureReason(stderrLines.text())
            var payload: [String: JSON] = ["jobId": .string(jobId), "docId": .string(docId), "directory": .string(dir.path),
                                           "cancelled": false, "error": .null]
            do {
                let r = try await handle.value
                if Task.isCancelled { throw CancellationError() }
                if settings.task != .singlePoint {
                    // Adopt the optimized coordinates (one undo step) when the topology is unchanged.
                    let newPositions = r.molecule.atoms.map(\.position)
                    // In turn with the edits of the document, so none that is being computed is overwritten or overwrites this.
                    let ticket = self.docQueue.ticket(docId)
                    await self.docQueue.wait(docId, ticket)
                    let applied = (try? await self.store.mutate(docId) { doc -> Bool in
                        guard doc.molecule.atoms.count == newPositions.count, doc.molecule.bonds == mol.bonds,
                              zip(doc.molecule.atoms, mol.atoms).allSatisfy({ $0.atomicNumber == $1.atomicNumber }) else { return false }
                        var m = doc.molecule
                        for i in m.atoms.indices { m.atoms[i].position = newPositions[i] }
                        doc.model.perform("xtb Optimization") { $0 = m }
                        return true
                    }) ?? false
                    self.docQueue.done(docId)
                    payload["applied"] = .bool(applied)
                    if !applied {
                        self.notify("job.log", obj(["jobId": jobId, "stream": "stderr", "file": JSON.null,
                            "line": "VibeView: atoms or bonds changed while xtb ran, so the optimised geometry was not applied (it is in the job folder)."]))
                    }
                }
                let ok = r.exitCode == 0 && r.converged != false
                let err: String? = ok ? nil : (r.converged == false && r.exitCode == 0 ? "optimization did not converge"
                    : crash.map { "xtb: \($0) (exit code \(r.exitCode))" } ?? "xtb exit code \(r.exitCode)")
                payload["exitCode"] = Int(r.exitCode).json
                payload["ok"] = .bool(ok)
                payload["error"] = err.json
                // Optional clean-up after a successful run (Methods+XTBOutput.swift): xtbopt.log, xtbsiman.log…
                if ok && deleteLogs { payload["removedLogs"] = XTBOutput.removeLogs(in: dir).json }
                payload["summary"] = (try? await self.store.summary(docId)) ?? .null
                payload["energy"] = .number(r.energy)
                payload["gradientNorm"] = r.gradientNorm.json
                payload["homoLumoGapEV"] = r.homoLumoGap.json
                payload["converged"] = r.converged.json
                payload["cycles"] = r.optimizationCycles.json
                payload["frequencies"] = r.frequencies.json
                await self.jobs.setStatus(jobId, ok ? "finished" : "failed")
            } catch {
                let e = Task.isCancelled ? RPCError.cancelled : RPCError.from(error)
                payload["exitCode"] = -1
                payload["ok"] = false
                payload["error"] = .string(crash.map { e.code == "cancelled" ? e.message : "xtb: \($0) — \(e.message)" } ?? e.message)
                payload["errorCode"] = .string(e.code)
                payload["cancelled"] = .bool(e.code == "cancelled")
                payload["summary"] = (try? await self.store.summary(docId)) ?? .null
                await self.jobs.setStatus(jobId, e.code == "cancelled" ? "cancelled" : "failed")
            }
            self.notify("job.finished", .object(payload))
        }
        await jobs.setTask(jobId, task)
        return (jobId, dir)
    }

    func xtbRun(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        var settings = XTBSettings()
        if let sj = p["settings"] {
            do { settings = try sj.decode(XTBSettings.self) } catch { throw RPCError.badRequest("invalid xtb settings: \(error)") }
        }
        let (jobId, dir) = try await startXTB(docId: docId, settings: settings,
                                              directory: p.optString("directory").map { URL(fileURLWithPath: $0, isDirectory: true) },
                                              deleteLogs: p.optBool("deleteLogs") ?? false)
        return obj(["jobId": jobId, "directory": dir.path])
    }
}

// MARK: - Geometry text (Calculation Setup without a document)

/// A geometry typed or pasted into the Calculation Setup, or read from a text / input file, for a calculation that
/// has no document: an XYZ file, bare Cartesian lines ("El x y z", optionally after a "charge multiplicity" line and
/// with a Gaussian freeze flag "El 0 x y z"), a Z-matrix (Gaussian, with variables, or ORCA "* int"), or a whole
/// Gaussian / ORCA / Q-Chem input (any format MolecularFileLoader reads). Errors carry 1-based line numbers of `text`.
struct CalcGeometryText {
    struct Issue: Error { var line: Int?; var message: String }

    var molecule: Molecule
    /// "xyz", "cartesian", "zmatrix", "orcaInput", "orcaInternal", or a MoleculeFileFormat raw value ("gaussianInput", …).
    var format: String
    var formatLabel: String
    var chargeGiven: Bool
    var dummyCount = 0
    var warnings: [String] = []
    /// From an input file: the program, title, method / basis / task (CalcTask raw value) and the route or "!" keywords.
    var program: QCProgram?
    var title = ""
    var method: String?
    var basis: String?
    var task: String?
    var route: String?
    var keywords: [String] = []
    /// The other setup options of an input file (cores, memory, solvation, excited states, extra keywords, …).
    var setup: CalcInputSetup?

    static func normalized(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        return t
    }

    private static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init)
    }

    private static func finish(_ m0: Molecule) -> Molecule {
        var m = m0
        m.renumberAtomIDs()
        if m.bonds.isEmpty, m.atoms.count > 1 {
            m.perceiveBonds()
            if m.atoms.count < 2000 { m.perceiveBondOrders() }
        }
        return m
    }

    static func parse(_ text0: String, fileName: String? = nil) throws(Issue) -> CalcGeometryText {
        let text = normalized(text0)
        let lines = text.components(separatedBy: "\n")
        guard let firstIndex = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            throw Issue(line: nil, message: "No geometry: type or paste XYZ, Cartesian lines (El x y z) or a Z-matrix, or import a file.")
        }
        let first = lines[firstIndex].trimmingCharacters(in: .whitespaces)
        // An ORCA "* int" block on its own is a Z-matrix (ZMatrixText); with "!" keywords it is an ORCA input.
        let orcaIntBlock = lines.contains { l in
            let t = tokens(l.lowercased().replacingOccurrences(of: "*", with: "* "))
            return t.count >= 2 && t[0] == "*" && (t[1] == "int" || t[1] == "gzmt")
        }
        let ext = fileName.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        let named = ["txt", "dat", ""].contains(ext) ? nil : fileName
        if !(orcaIntBlock && !first.hasPrefix("!") && !first.hasPrefix("%")),
           let fmt = MoleculeFileFormat.detect(contents: text, fileName: named) {
            return try fromFile(text, fmt)
        }
        if orcaIntBlock { return try zmatrixText(text, lines) }
        // Bare Cartesian lines, or a Z-matrix.
        var body = firstIndex
        var charge: Int?, mult: Int?
        let t0 = tokens(lines[firstIndex])
        if t0.count == 2, let c = Int(t0[0]), let s = Int(t0[1]) {
            guard s >= 1 else { throw Issue(line: firstIndex + 1, message: "multiplicity must be 1 or more (\"\(first)\" is read as charge and multiplicity)") }
            guard statedCharge(t0[0]) != nil, statedMultiplicity(t0[1]) != nil else {
                throw Issue(line: firstIndex + 1, message: "charge \(c) or multiplicity \(s) is out of range")
            }
            charge = c; mult = s; body += 1
        }
        func isNum(_ s: String) -> Bool { parseFortranDouble(s).map(\.isFinite) ?? false }
        func cartesian(_ t: [String]) -> Bool {
            guard let f = t.first, Int(f) == nil, !isNum(f) else { return false }
            return (t.count == 4 && t[1...3].allSatisfy(isNum)) || (t.count == 5 && (t[1] == "0" || t[1] == "-1") && t[2...4].allSatisfy(isNum))
        }
        let rows = (body..<lines.count).filter { k in
            let s = lines[k].trimmingCharacters(in: .whitespaces)
            return !s.isEmpty && !s.hasPrefix("!") && !s.hasPrefix("//")
        }
        guard !rows.isEmpty else { throw Issue(line: body + 1, message: "no atoms after the charge and multiplicity line") }
        // Z-matrix labels may go on with letters, so any word that begins like an element would be an atom ("garbage": Ga).
        if rows.count == 1, let word = tokens(lines[rows[0]]).first, Int(word) == nil, IOElements.atomicNumber(exact: String(word.prefix { $0.isLetter })) == nil {
            throw Issue(line: rows[0] + 1, message: "unknown element '\(word)'")
        }
        let cart = rows.filter { cartesian(tokens(lines[$0])) }.count
        // A Z-matrix starts with a lone element and has variable lines; mostly-Cartesian text is read as Cartesian so
        // that each bad line is named.
        if tokens(lines[rows[0]]).count == 1 || cart * 2 < rows.count { return try zmatrixText(text, lines) }
        var m = Molecule()
        var dummies = 0
        for k in rows {
            let t = tokens(lines[k])
            guard cartesian(t) else {
                throw Issue(line: k + 1, message: "expected \"Element x y z\", found \"\(lines[k].trimmingCharacters(in: .whitespaces))\"")
            }
            let c = t.count == 5 ? Array(t[2...4]) : Array(t[1...3])
            guard let z = IOElements.atomicNumber(label: t[0]) else { throw Issue(line: k + 1, message: "unknown element '\(t[0])'") }
            if z == 0 { dummies += 1; continue }
            m.atoms.append(Atom(id: m.atoms.count, atomicNumber: z,
                                position: Vec3(parseFortranDouble(c[0])!, parseFortranDouble(c[1])!, parseFortranDouble(c[2])!)))
            m.atoms[m.atoms.count - 1].isotope = IsotopeInput.massNumber(label: t[0], z: z)
        }
        guard !m.atoms.isEmpty else { throw Issue(line: rows[0] + 1, message: "only dummy atoms") }
        if let c = charge { m.charge = c }
        if let s = mult { m.multiplicity = s }
        var r = CalcGeometryText(molecule: finish(m), format: "cartesian", formatLabel: "Cartesian coordinates", chargeGiven: charge != nil)
        r.dummyCount = dummies
        if dummies > 0 { r.warnings.append("\(dummies) dummy / ghost atom\(dummies == 1 ? "" : "s") left out") }
        return r
    }

    /// Z-matrix text (ZMatrixText: Gaussian with variables, ORCA "* int" or internal rows). A failure is mapped to a
    /// line of `text` by parsing the Gaussian body here.
    private static func zmatrixText(_ text: String, _ lines: [String]) throws(Issue) -> CalcGeometryText {
        let p: ZMatrixText.Parsed
        do { p = try ZMatrixText.parse(text) } catch let e as MolIOError { throw zmatrixIssue(lines) ?? issue(e) } catch {
            throw zmatrixIssue(lines) ?? Issue(line: nil, message: "\(error)")
        }
        let label = p.source == "orcaInput" ? "Z-matrix (ORCA * int)" : p.source == "orcaInternal" ? "Z-matrix (ORCA internal)" : "Z-matrix"
        var r = CalcGeometryText(molecule: p.molecule, format: p.source == "gaussian" ? "zmatrix" : p.source, formatLabel: label, chargeGiven: p.chargeGiven)
        r.dummyCount = p.dummyCount
        if p.dummyCount > 0 { r.warnings.append("\(p.dummyCount) dummy atom\(p.dummyCount == 1 ? "" : "s") left out") }
        return r
    }

    /// Re-parses a Gaussian Z-matrix body with ZMatrix.parse to find the failing line.
    private static func zmatrixIssue(_ lines: [String]) -> Issue? {
        var skip = 0
        while skip < lines.count, lines[skip].trimmingCharacters(in: .whitespaces).isEmpty { skip += 1 }
        guard skip < lines.count else { return nil }
        let t0 = tokens(lines[skip])
        if t0.count == 2, Int(t0[0]) != nil, Int(t0[1]) != nil { skip += 1 }
        guard skip < lines.count else { return nil }
        let body = Array(lines[skip...])
        // Row lines: non-blank lines up to the first blank line after a row (ZMatrix.parse's rule), "!" comments cut.
        var rowLines: [Int] = []
        for (i, l) in body.enumerated() {
            let s = (l.firstIndex(of: "!").map { String(l[..<$0]) } ?? l).trimmingCharacters(in: .whitespaces)
            if s.isEmpty { if rowLines.isEmpty { continue } else { break } }
            rowLines.append(skip + i + 1)
        }
        func rowLine(_ r: Int) -> Int? { rowLines.indices.contains(r) ? rowLines[r] : nil }
        do {
            _ = try ZMatrix.parse(body.joined(separator: "\n")).molecule()
            return nil
        } catch let e as ZMatrixError {
            switch e {
            case .parse(let l, let m): return Issue(line: skip + l, message: m)
            case .badReference(let r): return Issue(line: rowLine(r), message: "bad atom reference in Z-matrix row \(r + 1)")
            case .geometry(let r, let m): return Issue(line: rowLine(r), message: "cannot place Z-matrix row \(r + 1): \(m)")
            case .unknownElement(let el):
                return Issue(line: rowLines.first { tokens(lines[$0 - 1]).first == el }, message: "unknown element '\(el)'")
            case .unknownVariable(let v):
                let k = rowLines.first { tokens(lines[$0 - 1]).dropFirst().contains { $0 == v || $0 == "-" + v } }
                return Issue(line: k, message: "the variable '\(v)' has no value (define it as \"\(v) <value>\" after a blank line)")
            }
        } catch { return nil }
    }

    private static func issue(_ e: MolIOError) -> Issue {
        switch e {
        case .parse(_, let line, let message): return Issue(line: line, message: message)
        case .unsupported(let s): return Issue(line: nil, message: s)
        case .unreadable(let s): return Issue(line: nil, message: "cannot read \(s)")
        }
    }

    private static func fromFile(_ text: String, _ fmt: MoleculeFileFormat) throws(Issue) -> CalcGeometryText {
        let file: LoadedMolecularFile
        do { file = try MolecularFileLoader.load(text: text, format: fmt) } catch let e as MolIOError { throw issue(e) } catch {
            throw Issue(line: nil, message: "\(error)")
        }
        var m = file.molecule
        let dummies = m.atoms.filter { $0.atomicNumber == 0 }.count
        if dummies > 0 { m.atoms.removeAll { $0.atomicNumber == 0 }; m.bonds = [] }
        guard !m.atoms.isEmpty else { throw Issue(line: nil, message: "the file contains no atoms") }
        let input = [.gaussianInput, .orcaInput, .qchemInput].contains(fmt)
        var r = CalcGeometryText(molecule: finish(m), format: fmt.rawValue, formatLabel: fmt == .xyz ? "XYZ" : fmt.displayName,
                                 chargeGiven: input || fmt.isCalculationOutput)
        r.dummyCount = dummies
        if dummies > 0 { r.warnings.append("\(dummies) dummy / ghost atom\(dummies == 1 ? "" : "s") left out") }
        if file.molecules.count > 1 { r.warnings.append("\(file.molecules.count) geometries in the file: the last one is used") }
        r.program = file.program
        r.title = m.title
        switch fmt {
        case .gaussianInput:
            if let jobs = try? GaussianInputReader.parse(text), let j = jobs.first {
                r.title = j.title
                r.method = j.route.method.isEmpty ? nil : j.route.method
                r.basis = j.route.basis
                r.route = j.route.text
                r.setup = CalcInputSetup.gaussian(j)
                let types = jobs.flatMap(\.route.jobTypes).map { $0.lowercased() }
                let opt = types.first { $0.hasPrefix("opt") }
                let freq = types.contains { $0.hasPrefix("freq") }
                if types.contains(where: { $0.hasPrefix("irc") }) { r.task = "irc" }
                else if let o = opt, o.contains("ts") { r.task = "transitionState" }
                else if opt != nil { r.task = freq ? "optimizeAndFrequencies" : "optimize" }
                else if freq { r.task = "frequencies" }
                else if types.contains(where: { $0.hasPrefix("force") }) { r.task = "gradient" }
                else { r.task = "energy" }
                if jobs.count > 1 { r.warnings.append("\(jobs.count) Link1 steps: the first route is shown") }
            }
        case .orcaInput:
            if let o = try? OrcaInputFile.parse(text) {
                r.keywords = o.keywords
                r.route = o.keywordLines.joined(separator: " ")
                r.title = o.title
                r.setup = CalcInputSetup.orca(o)
                let k = Set(o.keywords.map { $0.lowercased() })
                let opt = !k.isDisjoint(with: ["opt", "copt", "zopt", "looseopt", "tightopt", "verytightopt"])
                let freq = !k.isDisjoint(with: ["freq", "numfreq", "anfreq"])
                if k.contains("irc") { r.task = "irc" }
                else if k.contains("optts") { r.task = "transitionState" }
                else if opt { r.task = freq ? "optimizeAndFrequencies" : "optimize" }
                else if freq { r.task = "frequencies" }
                else if k.contains("engrad") { r.task = "gradient" }
                else { r.task = "energy" }
            }
        case .qchemInput:
            if let q = try? QChemInputFile.parse(text), let j = q.jobs.first {
                func rem(_ k: String) -> String? { j.rem.first { $0.key.uppercased() == k }?.value }
                r.method = rem("METHOD") ?? rem("EXCHANGE")
                r.basis = rem("BASIS")
                let types = q.jobs.map(\.jobType)
                switch (types.contains("rpath") ? "rpath" : types.first ?? "sp", types.contains("freq")) {   // (a frequency job comes first)
                case ("opt", true): r.task = "optimizeAndFrequencies"
                case ("opt", false): r.task = "optimize"
                case ("ts", _): r.task = "transitionState"
                case ("freq", _), ("frequency", _): r.task = "frequencies"
                case ("rpath", _): r.task = "irc"
                case ("force", _): r.task = "gradient"
                default: r.task = "energy"
                }
                r.route = j.rem.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "; ")
                r.setup = CalcInputSetup.qchem(q)
            }
        default:
            if fmt.isCalculationOutput { r.warnings.append("\(fmt.displayName): the last geometry is used") }
        }
        if dummies > 0 { r.setup?.dropAtomNumbers() }
        return r
    }

    func json(text: String?) -> JSON {
        let m = molecule
        let nuclear = m.atoms.reduce(0) { $0 + $1.atomicNumber }
        let e = nuclear - m.charge
        let consistent = e >= 0 && (e + m.multiplicity - 1) % 2 == 0
        let preflight = GeometryPreflight.confirmationText(GeometryPreflight.check(m))
        return obj([
            "ok": true, "atomCount": m.atoms.count, "formula": m.formula, "format": format, "formatLabel": formatLabel,
            "charge": m.charge, "multiplicity": m.multiplicity, "chargeGiven": chargeGiven, "nuclearCharge": nuclear,
            "electrons": e, "consistent": consistent, "dummyCount": dummyCount, "warnings": warnings,
            "errors": JSON.array([]), "program": program?.rawValue, "title": title, "method": method, "basis": basis,
            "task": task, "route": route, "keywords": keywords, "setup": setup?.json, "maxZ": m.atoms.map(\.atomicNumber).max() ?? 0, "elements": JSON.array(m.atoms.map { JSON.number(Double($0.atomicNumber)) }),
            "xyz": m.hasIsotopes ? IsotopeInput.labelledXYZ(m) : XYZFormat.write(m), "preflight": preflight, "text": text,
        ])
    }
}

extension Engine {
    /// `calc.parseGeometry {text | path, fileName?, open?, title?}`: reads a geometry for the Calculation Setup when no
    /// document is open (CalcGeometryText). A parse failure is no RPC error: `ok` false and `errors` [{line, message}].
    /// `path` reads the file (its text comes back as `text`); `open` also opens the geometry as a new document
    /// (`docId`, `summary`).
    func calcParseGeometry(_ p: Params) async throws -> JSON {
        var text = p.optString("text")
        var fileName = p.optString("fileName")
        let fromPath = p.optString("path").flatMap { $0.isEmpty ? nil : $0 }
        if let path = fromPath {
            do { text = try readText(URL(fileURLWithPath: path)) } catch { throw RPCError.io("could not read \(path)") }
            if fileName == nil { fileName = (path as NSString).lastPathComponent }
        }
        guard let text else { throw RPCError.badRequest("text or path is required") }
        let g: CalcGeometryText
        do { g = try CalcGeometryText.parse(text, fileName: fileName) } catch {
            return obj(["ok": false, "atomCount": 0, "errors": JSON.array([obj(["line": error.line, "message": error.message])]),
                        "warnings": [String](), "text": fromPath == nil ? nil : text, "fileName": fileName])
        }
        var out = g.json(text: fromPath == nil ? nil : text)
        if case .object(var o) = out {
            o["fileName"] = fileName.map { .string($0) } ?? .null
            if p.bool("open", default: false) {
                var m = g.molecule
                let title = p.optString("title") ?? (g.title.isEmpty ? (fileName.map { ($0 as NSString).deletingPathExtension } ?? "Geometry") : g.title)
                if m.title.isEmpty { m.title = title }
                let id = await store.newId()
                let d = EngineDocument(id: id, molecule: m, title: title)
                await store.insert(d)
                o["docId"] = .string(id); o["summary"] = d.summary()
            }
            out = .object(o)
        }
        return out
    }

    /// The molecule a calc.preview / calc.run request is for: `geometry` {text, fileName?} (no document), or `docId`.
    func calcSource(_ p: Params) async throws -> (molecule: Molecule, docId: String?, title: String) {
        if let g = p.optObject("geometry") {
            let text = try g.string("text")
            do {
                let r = try CalcGeometryText.parse(text, fileName: g.optString("fileName"))
                let name = g.optString("fileName").map { ($0 as NSString).deletingPathExtension }
                return (r.molecule, nil, r.title.isEmpty ? (name ?? "geometry") : r.title)
            } catch {
                throw RPCError.parse("geometry\(error.line.map { " line \($0)" } ?? ""): \(error.message)")
            }
        }
        let d = try await store.get(try p.docId())
        return (d.molecule, d.id, d.displayTitle)
    }
}
