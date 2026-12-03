import Foundation
import MolCore
import MolBuild
import MolIO
import MolCompute

// Linux port of VibeViewApp/Jobs/JobQueue.swift. Same queue semantics; @Published is replaced by explicit
// change notifications (`observe`), Finder/NSDocumentController by Desktop/DocumentOpener, and the default job
// root is $XDG_DATA_HOME/VibeView/Jobs (~/.local/share/VibeView/Jobs).

struct JobRunResult {
    var status: JobStatus
    var outputURL: URL
    /// xtb: `xtbopt.xyz`; ORCA: `job.xyz` when present; Q-Chem / Gaussian: nil.
    var finalGeometryURL: URL?
    var directory: URL
}

struct JobRun: Identifiable, Equatable {
    let id: UUID
    var program: QCProgram
    var name: String
    var directory: URL
    var inputURL: URL
    var outputURL: URL
    var setup: CalcSetup
    var xtbArguments: [String]? = nil
    var commandLine: String? = nil
    var inputEdited = false
    var postSteps: [String] = []
    var isPostProcessing = false
    var moldenURL: URL? = nil
    var status: JobStatus = .queued
    var startDate: Date? = nil
    var endDate: Date? = nil
    var liveLog: String = ""
    var energies: [Double] = []
    var message: String? = nil
    /// Why the program stopped, read from its output (Gaussian's own error message), when the job failed.
    var failureReason: String? = nil
    var autoOpen = true

    var lastEnergy: Double? { energies.last }
    var stepCount: Int { energies.count }

    func elapsed(at now: Date = Date()) -> TimeInterval {
        guard let s = startDate else { return 0 }
        return (endDate ?? now).timeIntervalSince(s)
    }

    var finalGeometryURL: URL? {
        let candidate: URL?
        switch program {
        case .xtb: candidate = directory.appendingPathComponent("xtbopt.xyz")
        case .orca: candidate = directory.appendingPathComponent("job.xyz")
        default: candidate = nil
        }
        if let c = candidate, FileManager.default.fileExists(atPath: c.path) { return c }
        return nil
    }

    var result: JobRunResult { JobRunResult(status: status, outputURL: outputURL, finalGeometryURL: finalGeometryURL, directory: directory) }
}

enum JobSubmitError: LocalizedError {
    case programMissing(QCProgram)
    case io(String)
    var errorDescription: String? {
        switch self {
        case .programMissing(let p): ProgramLocator.notFoundMessage(p)
        case .io(let m): m
        }
    }
}

/// Extra Linux install locations that the shared (macOS-oriented) ProgramLocator does not probe.
enum LinuxProgramLocations {
    private static func isExecutableFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    /// `<parent>/<prefix>*/<sub>`, newest name first.
    private static func glob(_ parent: String, prefix: String, _ sub: String) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return [] }
        return names.filter { $0.lowercased().hasPrefix(prefix) }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { "\(parent)/\($0)/\(sub)" }
    }

    static var condaRoots: [String] {
        let home = NSHomeDirectory()
        var roots = ["miniconda3", "miniforge3", "mambaforge", "anaconda3", "micromamba", ".conda"].map { "\(home)/\($0)" }
        roots += ["/opt/conda", "/opt/miniconda3", "/opt/miniforge3"]
        if let p = ProcessInfo.processInfo.environment["CONDA_PREFIX"], !p.isEmpty { roots.insert(p, at: 0) }
        if let p = ProcessInfo.processInfo.environment["MAMBA_ROOT_PREFIX"], !p.isEmpty { roots.insert(p, at: 0) }
        return roots
    }

    static func condaBins(_ exe: String) -> [String] {
        var out: [String] = []
        for r in condaRoots {
            out.append("\(r)/bin/\(exe)")
            for e in ((try? FileManager.default.contentsOfDirectory(atPath: "\(r)/envs")) ?? []).sorted() { out.append("\(r)/envs/\(e)/bin/\(exe)") }
        }
        return out
    }

    /// Linux-only candidates, in priority order (after the shared ProgramLocator ones).
    static func candidatePaths(_ p: QCProgram) -> [String] {
        let home = NSHomeDirectory()
        let local = "\(home)/.local/bin"
        var c: [String] = []
        switch p {
        case .gaussian:
            c += ["\(local)/g16", "\(local)/g09", "/usr/bin/g16", "\(home)/g16/g16", "\(home)/g09/g09", "/opt/g09/g09", "/usr/local/g09/g09"]
        case .orca:
            c += ["\(local)/orca", "/usr/bin/orca"]
            c += glob(home, prefix: "orca", "orca")
            // One level deeper, e.g. ~/Software/orca_6_1_1/orca or ~/TCCM/orca_6_1_1/orca.
            let fm = FileManager.default
            for d in ((try? fm.contentsOfDirectory(atPath: home)) ?? []).sorted() where !d.hasPrefix(".") {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: "\(home)/\(d)", isDirectory: &isDir), isDir.boolValue else { continue }
                c += glob("\(home)/\(d)", prefix: "orca", "orca")
            }
            c += glob("\(home)/.local", prefix: "orca", "orca")
            c += glob("\(home)/opt", prefix: "orca", "orca")
            c += glob("/usr/local", prefix: "orca", "orca")
            c += glob("/opt", prefix: "orca", "bin/orca")
        case .qchem:
            c += ["\(local)/qchem", "\(home)/qchem/bin/qchem"]
        case .xtb:
            c += ["\(local)/xtb", "/usr/bin/xtb", "\(home)/.local/share/VibeView/xtb/bin/xtb"]
            c += glob("/opt", prefix: "xtb", "bin/xtb")
            c += glob(home, prefix: "xtb", "bin/xtb")
            c += condaBins("xtb")
        }
        return c
    }

    /// Shared candidates plus the Linux ones (for Preferences).
    static func allCandidates(_ p: QCProgram, settingsPath: String? = nil) -> [(path: String, found: Bool)] {
        var seen = Set<String>()
        var out: [(path: String, found: Bool)] = []
        for c in ProgramLocator.candidates(p, settingsPath: settingsPath) where seen.insert(c.path).inserted { out.append(c) }
        for c in candidatePaths(p) where seen.insert(c).inserted { out.append((c, isExecutableFile(c))) }
        return out
    }

    static func locate(_ p: QCProgram, settingsPath: String? = nil) -> URL? {
        if let u = ProgramLocator.locate(p, settingsPath: settingsPath) { return u }
        for c in candidatePaths(p) where isExecutableFile(c) { return URL(fileURLWithPath: c) }
        return nil
    }
}

/// Sequential local job queue for Gaussian, ORCA, Q-Chem and xtb (one job at a time).
@MainActor
final class JobQueue {
    static let shared = JobQueue()

    private(set) var jobs: [JobRun] = [] { didSet { changed() } }
    /// Located executables per program (nil = not found).
    private(set) var locations: [QCProgram: URL] = [:] { didSet { if locations != oldValue { changed() } } }

    /// Test hook: use this executable instead of locating the program.
    var executableOverride: [QCProgram: URL] = [:]
    var pollInterval: TimeInterval = 0.5

    private var runner: JobProcess?
    private var runningID: UUID?
    private var completions: [UUID: (JobRunResult) -> Void] = [:]
    private var externalCancels: [UUID: () -> Void] = [:]

    init() {
        refreshAvailability()
        UITestHooks.scheduleIfRequested()
    }

    // MARK: Change notifications (coalesced to one call per main-loop turn)

    private var observers: [(id: Int, f: () -> Void)] = []
    private var nextObserver = 0
    private var notifyScheduled = false

    @discardableResult
    func observe(_ f: @escaping () -> Void) -> Int {
        nextObserver += 1
        observers.append((nextObserver, f))
        return nextObserver
    }
    func removeObserver(_ id: Int) { observers.removeAll { $0.id == id } }

    private func changed() {
        guard !notifyScheduled else { return }
        notifyScheduled = true
        MainLoop.idle { [weak self] in
            guard let self else { return }
            self.notifyScheduled = false
            for o in self.observers { o.f() }
        }
    }

    var hasActiveJobs: Bool { jobs.contains { $0.status.isActive } }

    /// Test hook: treat these programs as not installed.
    var hiddenPrograms: Set<QCProgram> = []

    func resolveExecutable(_ p: QCProgram) -> URL? {
        if hiddenPrograms.contains(p) { return nil }
        return executableOverride[p] ?? LinuxProgramLocations.locate(p)
    }

    func refreshAvailability() {
        var m: [QCProgram: URL] = [:]
        for p in QCProgram.allCases { if let u = resolveExecutable(p) { m[p] = u } }
        locations = m
    }

    func isAvailable(_ p: QCProgram) -> Bool { locations[p] != nil }

    // MARK: Job folders

    /// `$XDG_DATA_HOME/VibeView/Jobs` (default `~/.local/share/VibeView/Jobs`).
    static var defaultJobRoot: URL {
        let env = ProcessInfo.processInfo.environment
        let data: URL
        if let x = env["XDG_DATA_HOME"], x.hasPrefix("/") { data = URL(fileURLWithPath: x, isDirectory: true) }
        else { data = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".local/share", isDirectory: true) }
        return data.appendingPathComponent("VibeView/Jobs", isDirectory: true)
    }

    private static func jobBase(_ documentURL: URL?) -> URL {
        if let d = documentURL {
            let parent = d.deletingLastPathComponent()
            // Documents in read-only places (e.g. /usr/share examples) still get a writable job folder.
            if FileManager.default.isWritableFile(atPath: parent.path) { return parent }
        }
        return defaultJobRoot
    }

    /// The default job folder for a document (xtb ▸ Output uses it when no folder is chosen).
    static func defaultJobBase(_ documentURL: URL?) -> URL { jobBase(documentURL) }

    static func newJobDirectory(name: String, program: QCProgram, documentURL: URL? = nil) -> URL {
        // xtb ▸ Output chooses the folder for xtb jobs.
        let base = program == .xtb ? XTBOutputOptions.folder(documentURL: documentURL) : jobBase(documentURL)
        return base.appendingPathComponent("\(safeName(name))-\(program.rawValue)-\(stamp())", isDirectory: true)
    }

    // MARK: Submit

    @discardableResult
    func submit(setup: CalcSetup, molecule: Molecule, name: String, documentURL: URL?, autoOpen: Bool = true,
                iterations: CalcIterations = CalcIterations(),
                inputOverride: String? = nil, xtbArguments: [String]? = nil,
                completion: ((JobRunResult) -> Void)? = nil) throws -> UUID {
        let program = setup.program
        guard let exe = resolveExecutable(program) else { throw JobSubmitError.programMissing(program) }
        let safe = Self.safeName(name)
        let fm = FileManager.default
        let dir = Self.newJobDirectory(name: name, program: program, documentURL: documentURL)
        var effective = setup
        var note: String? = nil
        if program == .orca, effective.nprocs > 1, ProgramLocator.mpirun(orca: exe) == nil {
            effective.nprocs = 1
            note = "mpirun not found \u{2014} running ORCA on 1 core."
        }
        let input = dir.appendingPathComponent("job." + program.inputExtension)
        let output = dir.appendingPathComponent("job." + program.outputExtension)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let text = inputOverride ?? iterations.apply(to: effective.inputText(molecule: molecule), program: program, jobType: effective.jobType)
            try text.write(to: input, atomically: true, encoding: .utf8)
        } catch {
            throw JobSubmitError.io("Could not write the job files: \(error.localizedDescription)")
        }
        var run = JobRun(id: UUID(), program: program, name: safe, directory: dir, inputURL: input, outputURL: output, setup: effective)
        run.message = note
        run.autoOpen = autoOpen
        run.inputEdited = inputOverride != nil
        if program == .xtb {
            let args = xtbArguments ?? effective.commandArguments(inputFileName: input.lastPathComponent)
            run.xtbArguments = args
            run.commandLine = XTBInputPreview.shellJoin(["xtb"] + args)
        }
        jobs.append(run)
        if let completion { completions[run.id] = completion }
        refreshAvailability()
        startNextIfIdle()
        return run.id
    }

    // MARK: Externally driven jobs (xtb runs started from the xtb settings sheet)

    @discardableResult
    func registerExternal(program: QCProgram, name: String, directory: URL, outputURL: URL, setup: CalcSetup,
                          commandLine: String? = nil, message: String? = nil, cancel: @escaping () -> Void) -> UUID {
        var run = JobRun(id: UUID(), program: program, name: Self.safeName(name), directory: directory,
                         inputURL: directory.appendingPathComponent("input.xyz"), outputURL: outputURL, setup: setup)
        run.commandLine = commandLine
        run.status = .running
        run.startDate = Date()
        run.autoOpen = false
        run.message = message
        jobs.append(run)
        externalCancels[run.id] = cancel
        return run.id
    }

    func updateExternal(_ id: UUID, tail: String, energies: [Double]) {
        guard let i = index(id) else { return }
        jobs[i].liveLog = tail
        jobs[i].energies = energies
    }

    func finishExternal(_ id: UUID, status: JobStatus, message: String? = nil) {
        externalCancels[id] = nil
        guard let i = index(id) else { return }
        jobs[i].status = status
        jobs[i].endDate = Date()
        if let message { jobs[i].message = message }
        notify(jobs[i])
    }

    static func safeName(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = String(t.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return cleaned.isEmpty ? "molecule" : cleaned
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    // MARK: Actions

    func cancel(_ id: UUID) {
        guard let i = index(id) else { return }
        switch jobs[i].status {
        case .queued:
            jobs[i].status = .cancelled
            jobs[i].endDate = Date()
            complete(jobs[i])
        case .running:
            if let c = externalCancels[id] { c() } else if runningID == id { runner?.cancel() }
        default: break
        }
    }

    func remove(_ id: UUID) {
        guard let i = index(id), !jobs[i].status.isActive else { return }
        jobs.remove(at: i)
        completions[id] = nil
        JobLogCenter.shared.forget(id)
    }

    func clearFinished() {
        for j in jobs where !j.status.isActive { completions[j.id] = nil; JobLogCenter.shared.forget(j.id) }
        jobs.removeAll { !$0.status.isActive }
    }

    func reveal(_ id: UUID) {
        guard let j = job(id) else { return }
        let target = FileManager.default.fileExists(atPath: j.outputURL.path) ? j.outputURL : j.directory
        Desktop.showInFileManager(target)
    }

    func job(_ id: UUID) -> JobRun? { jobs.first { $0.id == id } }

    func showInput(_ id: UUID) {
        guard let j = job(id) else { return }
        FileViewerWindow.show(url: j.inputURL, title: "\(j.name) \u{2014} input (\(j.inputURL.lastPathComponent))",
                              note: j.commandLine.map { "Command: " + $0 }, live: false, jobID: id)
    }

    func showOutput(_ id: UUID) {
        guard let j = job(id) else { return }
        FileViewerWindow.show(url: j.outputURL, title: "\(j.name) \u{2014} output (\(j.outputURL.lastPathComponent))",
                              note: nil, live: j.status.isActive, jobID: id)
    }

    func openResult(_ id: UUID) {
        guard let j = job(id) else { return }
        open(j.result)
    }

    private func open(_ r: JobRunResult) {
        let fm = FileManager.default
        if fm.fileExists(atPath: r.outputURL.path) {
            if DocumentOpener.open(r.outputURL) == nil, let g = r.finalGeometryURL { DocumentOpener.open(g) }
        } else if let g = r.finalGeometryURL {
            DocumentOpener.open(g)
        }
    }

    // MARK: Internals

    private func index(_ id: UUID) -> Int? { jobs.firstIndex { $0.id == id } }

    private func complete(_ job: JobRun) {
        if let c = completions.removeValue(forKey: job.id) { c(job.result) }
    }

    private func launch(for job: JobRun, exe: URL) -> JobLaunch {
        let dir = job.directory
        let s = job.setup
        switch job.program {
        case .gaussian:
            let scratch = UserDefaults.standard.string(forKey: AppSettings.scratchDirKey)
            return JobLaunch(program: .gaussian, executable: exe, stdinFile: job.inputURL, outputFile: job.outputURL,
                             workingDirectory: dir, environment: ProgramLocator.gaussianEnvironment(exe: exe, scratchSetting: scratch, jobDirectory: dir))
        case .orca:
            var extra = [exe.deletingLastPathComponent().path]
            if let m = ProgramLocator.mpirun(orca: exe) { extra.append(m.deletingLastPathComponent().path) }
            var env = ProgramLocator.baseEnvironment(extraDirs: extra)
            // ORCA's own shared libraries live next to the binary on Linux.
            let orcaDir = exe.deletingLastPathComponent().path
            env["LD_LIBRARY_PATH"] = ([orcaDir] + (env["LD_LIBRARY_PATH"].map { [$0] } ?? [])).joined(separator: ":")
            return JobLaunch(program: .orca, executable: exe, arguments: [job.inputURL.lastPathComponent], outputFile: job.outputURL,
                             workingDirectory: dir, environment: env)
        case .qchem:
            var env = ProgramLocator.baseEnvironment()
            if (env["QC"] ?? "").isEmpty { env["QC"] = exe.deletingLastPathComponent().deletingLastPathComponent().path }
            return JobLaunch(program: .qchem, executable: exe,
                             arguments: ["-nt", String(max(1, s.nprocs)), job.inputURL.lastPathComponent, job.outputURL.lastPathComponent],
                             outputFile: job.outputURL, stdoutFile: dir.appendingPathComponent("job.stdout"),
                             workingDirectory: dir, environment: env)
        case .xtb:
            var env = ProgramLocator.baseEnvironment(extraDirs: [exe.deletingLastPathComponent().path])
            env["OMP_NUM_THREADS"] = String(max(1, s.nprocs))
            env["OMP_STACKSIZE"] = "1G"
            env["MKL_NUM_THREADS"] = String(max(1, s.nprocs))
            return JobLaunch(program: .xtb, executable: exe, arguments: job.xtbArguments ?? s.commandArguments(inputFileName: job.inputURL.lastPathComponent),
                             outputFile: job.outputURL, workingDirectory: dir, environment: env)
        }
    }

    private func startNextIfIdle() {
        guard runner == nil, let i = jobs.firstIndex(where: { $0.status == .queued }) else { return }
        let id = jobs[i].id
        guard let exe = resolveExecutable(jobs[i].program) else {
            jobs[i].status = .failed(ProgramLocator.notFoundMessage(jobs[i].program))
            jobs[i].endDate = Date()
            complete(jobs[i])
            startNextIfIdle()
            return
        }
        let p = JobProcess(launch: launch(for: jobs[i], exe: exe), interval: pollInterval,
                           onUpdate: { snap in Task { @MainActor [weak self] in self?.apply(snap, to: id) } },
                           onExit: { outcome, snap in Task { @MainActor [weak self] in self?.finish(id, outcome, snap) } })
        do {
            try p.start()
            runner = p; runningID = id
            jobs[i].status = .running
            jobs[i].startDate = Date()
        } catch {
            jobs[i].status = .failed("Could not launch \(jobs[i].program.title): \(error.localizedDescription)")
            jobs[i].endDate = Date()
            complete(jobs[i])
            startNextIfIdle()
        }
    }

    func apply(_ snap: JobSnapshot, to id: UUID) {
        guard let i = index(id), jobs[i].status == .running else { return }
        if jobs[i].liveLog == snap.tail && jobs[i].energies == snap.energies { return }
        jobs[i].liveLog = snap.tail
        jobs[i].energies = snap.energies
    }

    func finish(_ id: UUID, _ outcome: JobOutcome, _ snap: JobSnapshot) {
        if let i = index(id) {
            jobs[i].liveLog = snap.tail
            jobs[i].energies = snap.energies
            jobs[i].endDate = Date()
            switch outcome {
            case .finished(let n):
                jobs[i].status = .finished(normal: n)
                // xtb ▸ Output ▸ "Delete .log files after a successful run" (failed runs keep their logs).
                if n, jobs[i].program == .xtb, XTBOutputOptions.deleteLogs { XTBOutputOptions.removeLogs(in: jobs[i].directory) }
            case .failed(let m): jobs[i].status = .failed(m)
            case .cancelled: jobs[i].status = .cancelled
            }
            if jobs[i].program == .gaussian, jobs[i].status != .cancelled, jobs[i].status != .finished(normal: true) {
                jobs[i].failureReason = Self.gaussianFailureReason(jobs[i].outputURL)
            }
            let job = jobs[i]
            if job.program == .orca, job.status != .cancelled, Self.orcaMoldenEnabled,
               OrcaMoldenConversion.hasWavefunction(baseName: job.inputURL.deletingPathExtension().lastPathComponent, in: job.directory) {
                jobs[i].isPostProcessing = true
                Task { @MainActor in
                    await self.convertOrbitals(id)
                    self.finalize(id)
                }
            } else if job.program == .gaussian, job.status != .cancelled, Self.gaussianFormchkEnabled, let chk = Self.checkpointURL(job),
                      GaussianFormchk.needsConversion(chk: chk, fchk: Self.fchkURL(job)) {
                jobs[i].isPostProcessing = true
                Task { @MainActor in
                    await self.convertCheckpoint(id, chk: chk)
                    self.finalize(id)
                }
            } else {
                finalize(id)
            }
        }
        if runningID == id { runner = nil; runningID = nil }
        startNextIfIdle()
    }

    private func finalize(_ id: UUID) {
        guard let i = index(id) else { return }
        jobs[i].isPostProcessing = false
        let job = jobs[i]
        if job.autoOpen, case .finished = job.status { open(job.result) }
        notify(job)
        complete(job)
    }

    /// Records the job's outcome in the notification centre, with "Open Result" for jobs that produced output.
    private func notify(_ job: JobRun) {
        let id = job.id
        let open: (label: String, run: () -> Void) = ("Open Result", { [weak self] in self?.openResult(id) })
        switch job.status {
        case .finished(let normal):
            if normal { AppNotifications.shared.record("\(job.name) finished", kind: .ok, action: open) }
            else {
                let why = job.failureReason.map { ": \($0)" } ?? ""
                AppNotifications.shared.record("\(job.name) ended abnormally\(why)", kind: .warn, action: open)
            }
        case .failed(let m): AppNotifications.shared.record("\(job.name) failed: \(m)", kind: .error)
        case .cancelled: AppNotifications.shared.record("\(job.name) cancelled", kind: .info)
        default: break
        }
    }

    // MARK: ORCA orbitals → Molden

    static var orcaMoldenEnabled: Bool {
        UserDefaults.standard.object(forKey: AppSettings.orcaAutoMoldenKey) as? Bool ?? true
    }

    func convertOrbitals(_ id: UUID) async {
        guard let j = job(id) else { return }
        let base = j.inputURL.deletingPathExtension().lastPathComponent
        let orca = resolveExecutable(.orca)
        let tool = orcaMoldenToolOverride ?? orca.flatMap(OrcaMoldenConversion.locateTool(nextTo:))
        guard let tool else {
            postStep(id, "Orbital conversion skipped: orca_2mkl not found next to \(orca?.path ?? "orca"). Run \u{201C}orca_2mkl \(base) -molden\u{201D} in the job folder to see orbitals.")
            return
        }
        postStep(id, "Converting orbitals: \(tool.lastPathComponent) \(base) -molden \u{2026}")
        do {
            let r = try await OrcaMoldenConversion.convert(baseName: base, in: j.directory, tool: tool)
            if let i = index(id) { jobs[i].moldenURL = r.moldenURL }
            postStep(id, "Orbitals converted: \(r.moldenURL.lastPathComponent) (loaded with the results)")
        } catch {
            postStep(id, "Orbital conversion failed: \(error.localizedDescription). The results open without orbitals.")
        }
    }

    var orcaMoldenToolOverride: URL?

    // MARK: Gaussian .chk → .fchk

    static var gaussianFormchkEnabled: Bool {
        UserDefaults.standard.object(forKey: AppSettings.gaussianAutoFormchkKey) as? Bool ?? true
    }

    static func checkpointURL(_ j: JobRun) -> URL? {
        guard let text = try? String(contentsOf: j.inputURL, encoding: .utf8), let name = GaussianFormchk.checkpointName(inGaussianInput: text) else { return nil }
        let p = (name as NSString).expandingTildeInPath
        return p.hasPrefix("/") ? URL(fileURLWithPath: p) : j.directory.appendingPathComponent(p)
    }

    static func fchkURL(_ j: JobRun) -> URL { j.directory.appendingPathComponent(j.outputURL.deletingPathExtension().lastPathComponent + ".fchk") }

    func convertCheckpoint(_ id: UUID, chk: URL) async {
        guard let j = job(id) else { return }
        let target = Self.fchkURL(j)
        guard let tool = formchkToolOverride ?? GaussianFormchk.locate(gaussian: resolveExecutable(.gaussian)) else {
            postStep(id, "Orbital conversion skipped: formchk not found (GAUSS_EXEDIR, the Gaussian folder or PATH). Run \u{201C}formchk \(chk.lastPathComponent) \(target.lastPathComponent)\u{201D} in the job folder to see orbitals.")
            return
        }
        postStep(id, "Converting checkpoint: formchk \(chk.lastPathComponent) \(target.lastPathComponent) \u{2026}")
        do {
            let o = try await GaussianFormchk.convert(chk: chk, to: target, executable: tool)
            if let i = index(id) { jobs[i].moldenURL = o.url }
            switch o {
            case .keptNewer: postStep(id, "Kept the newer \(target.lastPathComponent) (formchk output discarded)")
            default: postStep(id, "Orbitals converted: \(target.lastPathComponent) (loaded with the results)")
            }
        } catch {
            postStep(id, "Checkpoint conversion failed: \(error.localizedDescription). The results open without orbitals.")
        }
    }

    var formchkToolOverride: URL?

    private func postStep(_ id: UUID, _ line: String) {
        guard let i = index(id) else { return }
        jobs[i].postSteps.append(line)
        jobs[i].liveLog += (jobs[i].liveLog.isEmpty ? "" : "\n") + "[VibeView] " + line
        JobLogCenter.shared.existing(for: id)?.enqueue("[VibeView] " + line)
    }
}

extension JobQueue {
    /// Gaussian's own explanation from the end of its output (MolIO `GaussianInputCheck.failureReason`), also
    /// looking at `<base>.out`, which the Windows builds write.
    static func gaussianFailureReason(_ output: URL) -> String? {
        let alt = output.deletingPathExtension().appendingPathExtension(output.pathExtension == "log" ? "out" : "log")
        for u in [output, alt] {
            guard let h = try? FileHandle(forReadingFrom: u) else { continue }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            try? h.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
            let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
            if let r = GaussianInputCheck.failureReason(output: text) { return r }
        }
        return nil
    }
}
