import Foundation
import MolCore
import MolIO

/// What the front end remembers from the Calculation Setup dialog (`calc.setDefaults`), for the inputs written outside it:
/// Save As, Convert To and the console's `convert` and `save`. Cores and memory are left out of the file until chosen, as
/// in the dialog, and a Gaussian input suits the installed Gaussian (32-bit memory limit, names before G09 D.01).
final class CalcDefaults: @unchecked Sendable {
    static let shared = CalcDefaults()
    private let lock = NSLock()
    private var levels: [QCProgram: (method: String?, basis: String?)] = [:]
    private var nprocs = 0
    private var memoryMB = 0
    private var programs: ProgramPaths?

    /// Called once, before the first request: `CalcSetup.rememberedDefaults` is an unsynchronised global.
    static func install(_ programs: ProgramPaths) {
        shared.lock.withLock { shared.programs = programs }
        CalcSetup.rememberedDefaults = { shared.apply(&$0) }
    }

    func set(levels l: [QCProgram: (method: String?, basis: String?)], nprocs n: Int, memoryMB m: Int) {
        lock.withLock { levels = l; nprocs = n; memoryMB = m }
    }

    func apply(_ s: inout CalcSetup) {
        let (level, n, m, paths) = lock.withLock { (levels[s.program], nprocs, memoryMB, programs) }
        if let v = level?.method { s.method = v }
        if let v = level?.basis { s.basis = v }
        s.nprocs = n
        s.memoryMB = m
        if s.program == .gaussian, let p = paths?.gaussianProfile() { _ = p.adapt(&s) }
    }
}

extension Engine {
    /// `calc.setDefaults {programs?: {gaussian|orca|qchem|xtb: {method?, basis?}}, nprocs?, memoryMB?}`: replaces what was set before.
    func calcSetDefaults(_ p: Params) throws -> JSON {
        func keyword(_ o: Params, _ key: String) throws -> String? {
            guard let v = o.optString(key)?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
            guard v.count <= 80, !v.contains(where: \.isNewline) else { throw RPCError.badRequest("\(key) must be one keyword") }
            return v
        }
        var levels: [QCProgram: (method: String?, basis: String?)] = [:]
        for (name, v) in p["programs"]?.objectValue ?? [:] {
            guard let prog = QCProgram(rawValue: name) else { throw RPCError.badRequest("unknown program '\(name)'") }
            let o = Params(v)
            levels[prog] = (try keyword(o, "method"), try keyword(o, "basis"))
        }
        let n = p.optInt("nprocs") ?? 0, m = p.optInt("memoryMB") ?? 0
        guard (0...4096).contains(n), (0...100_000_000).contains(m) else { throw RPCError.badRequest("nprocs or memoryMB is out of range") }
        CalcDefaults.shared.set(levels: levels, nprocs: n, memoryMB: m)
        return [:]
    }
}
