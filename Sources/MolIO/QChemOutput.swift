import Foundation
import MolCore
import MolSIMD

// Q-Chem output parser, written from the public Q-Chem output layout; the fixtures are hand-written. Geometries, orbital
// energies (with symmetries, restricted open shells) and printed orbitals (QChemOutputOrbitals.swift) were also
// checked against published outputs of Q-Chem 4.2, 5.1, 5.4 and 6.

public struct QChemOutput: Sendable {
    public struct OrbitalEnergy: Sendable, Equatable {
        public var energy: Double
        public var occupied: Bool
    }

    public struct Job: Sendable {
        /// Geometries from "Standard Nuclear Orientation (Angstroms)" tables, in order (charge/mult applied).
        public var geometries: [Molecule] = []
        /// "Total energy in the final basis set" values in order of appearance.
        public var scfEnergies: [Double] = []
        public var finalEnergy: Double?
        public var optimizationCycles: Int = 0
        public var optimizationConverged: Bool?
        /// Optimizer criteria table ("Gradient / Displacement / Energy change ... Cnvgd?") by index into `geometries`.
        public var stepInfo: [Int: OptimizationStepInfo] = [:]
        public var normalModes: [NormalMode] = []
        public var alphaOrbitals: [OrbitalEnergy] = []
        public var betaOrbitals: [OrbitalEnergy] = []
        public var mullikenCharges: [Double] = []
        public var mullikenSpins: [Double] = []
        public var dipoleDebye: Vec3?
        public var excitedStates: [ExcitedState] = []
        public var zeroPointKcal: Double?
        public var enthalpyKcal: Double?
        public var entropyCalPerMolK: Double?
        public var temperature: Double?
        public var pressure: Double?
        public var rem: [String: String] = [:]
        public var charge: Int = 0
        public var multiplicity: Int = 1
        public var jobType: String { (rem["JOBTYPE"] ?? "").lowercased() }
    }

    public var jobs: [Job] = []
    public var version: String?
    public var normalTermination: Bool = false
    public var messages: [String] = []
    public var result: CalculationResult = CalculationResult()

    /// The list under "Orbital Energies (a.u.)" (from the line after it): "Alpha MOs", "-- Occupied --", rows of energies and,
    /// with "and Symmetries", a row of labels under each ("  1 B1    1 A1"). Restricted open shells print
    /// "-- Doubly Occupied --", "-- Singly Occupied (Occupied) --" and, for beta, "-- Singly Occupied (Vacant) --".
    static func orbitalEnergies(_ lines: [Substring], from start: Int, end: Int) -> (alpha: [OrbitalEnergy], beta: [OrbitalEnergy], next: Int) {
        var alpha: [OrbitalEnergy] = [], beta: [OrbitalEnergy] = []
        var inBeta = false, occupied = true, j = start
        while j < end {
            let s = trimBlanks(lines[j])
            if s.isEmpty { j += 1; continue }
            if s.hasPrefix("---") { if alpha.isEmpty && beta.isEmpty { j += 1; continue } else { break } }
            if s.hasPrefix("Alpha MOs") || s.hasPrefix("Beta MOs") { inBeta = s.hasPrefix("Beta"); j += 1; continue }
            if s.hasPrefix("-- ") { occupied = s.fastContains("Occupied") && !s.fastContains("(Vacant)"); j += 1; continue }
            let tk = tokens(s)
            // An energy has a decimal point, a symmetry label ("1 B1") has none.
            var row: [Double] = []
            for x in tk where x.contains(".") {
                if let v = parseFortranDouble(x) { row.append(v) }
                else if let v = OrcaOutputOrbitals.fixedDecimalValues(x, count: x.filter { $0 == "." }.count) { row += v }   // "-100.123-20.456"
            }
            if row.isEmpty { if tk.count % 2 == 0, Int(tk[0]) != nil { j += 1; continue } else { break } }
            for v in row {
                if inBeta { beta.append(OrbitalEnergy(energy: v, occupied: occupied)) } else { alpha.append(OrbitalEnergy(energy: v, occupied: occupied)) }
            }
            j += 1
        }
        return (alpha, beta, j)
    }

    static func fail(_ m: String) -> MolIOError { .parse(format: "Q-Chem output", line: nil, message: m) }

    public static func read(url: URL) throws -> QChemOutput { try parse(try readText(url)) }

    public static func parse(_ text: String) throws -> QChemOutput {
        let lines = splitLines(text)
        guard lines.contains(where: { $0.fastContains("Q-Chem") || $0.fastContains("Nuclear Orientation") || $0.fastContains("Total energy in the final basis set") }) else {
            throw fail("not a Q-Chem output (no recognizable content)")
        }
        var out = QChemOutput()
        for l in lines.prefix(400) {
            if let r = l.fastRange(of: "Q-Chem "), let v = l[r.upperBound...].split(whereSeparator: { $0 == " " || $0 == "," }).first,
               let c = v.first, c.isNumber { out.version = String(v); break }
        }
        // Split into jobs at "Running Job N of M".
        var starts: [Int] = []
        for (i, l) in lines.enumerated() where l.fastContains("Running Job") && l.fastContains(" of ") { starts.append(i) }
        var segments: [ArraySlice<Substring>] = []
        if starts.isEmpty { segments = [lines[...]] } else {
            for (k, s) in starts.enumerated() {
                let lo = k == 0 ? 0 : s
                segments.append(lines[lo..<(k + 1 < starts.count ? starts[k + 1] : lines.count)])
            }
        }
        out.jobs = try segments.map { try parseJob(Array($0), offset: $0.startIndex, total: lines.count) }
        let tail = lines.suffix(80)
        out.normalTermination = tail.contains { $0.fastContains("Thank you very much for using Q-Chem") }
        for l in lines where l.fastContains("Q-Chem fatal error") || l.fastContains("Q-Chem error") {
            out.messages.append(l.trimmingCharacters(in: .whitespaces))
            if out.messages.count >= 5 { break }
        }
        out.buildResult()
        out.result.extras?.info = runInfo(lines: lines)
        return out
    }

    private static func number(after marker: String, in l: Substring) -> Double? {
        guard let r = l.fastRange(of: marker) else { return nil }
        let tk = tokens(l[r.upperBound...])
        return tk.first.flatMap { parseFortranDouble($0) }
    }

    /// One optimizer criterion row: "Gradient   0.012345   0.000300   NO" (value, tolerance, YES/NO). The value may
    /// overflow its field ("********" on the first cycle's energy change): nil value, still a row.
    private static func criterion(_ t: String) -> (value: Double?, converged: Bool)? {
        let tk = tokens(Substring(t))
        guard tk.count >= 4, let yn = tk.last, yn == "YES" || yn == "NO", parseFortranDouble(tk[tk.count - 2]) != nil else { return nil }
        let v = tk[tk.count - 3]
        guard parseFortranDouble(v) != nil || v.allSatisfy({ $0 == "*" }) else { return nil }
        return (parseFortranDouble(v), yn == "YES")
    }

    /// `offset` / `total`: where the job starts in the whole output, for the "Opening …" bar.
    private static func parseJob(_ lines: [Substring], offset: Int = 0, total: Int = 0) throws -> Job {
        var job = Job()
        var i = 0
        var nextReport = 0
        var stateBlocks: [(n: Int, ev: Double, mult: Int?, f: Double)] = []
        var echoedMolecule = false
        func isDash(_ s: Substring) -> Bool { s.trimmingCharacters(in: .whitespaces).hasPrefix("---") }
        func parseCharge(_ i: Int) {
            // "$molecule" echoed in the user input: next line "charge mult".
            guard i + 1 < lines.count else { return }
            let tk = tokens(lines[i + 1])
            if tk.count == 2, let q = statedCharge(tk[0]), let m = statedMultiplicity(tk[1]) { job.charge = q; job.multiplicity = m }
        }
        while i < lines.count {
            let l = lines[i]
            let t = l.trimmingCharacters(in: .whitespaces)
            if i >= nextReport { try ReadProgress.report(offset + i, of: max(total, lines.count)); nextReport = i + 4096 }
            defer { i += 1 }
            if t.isEmpty { continue }
            if t.lowercased() == "$molecule" && !echoedMolecule { echoedMolecule = true; parseCharge(i); continue }
            if t.lowercased() == "$rem" && job.rem.isEmpty {
                var j = i + 1
                while j < lines.count {
                    let r = lines[j].trimmingCharacters(in: .whitespaces)
                    if r.lowercased() == "$end" { break }
                    let tk = tokens(r.replacingOccurrences(of: "=", with: " "))
                    if tk.count >= 2 { job.rem[tk[0].uppercased()] = tk.dropFirst().joined(separator: " ") }
                    j += 1
                }
                i = j; continue
            }
            if t.fastContains("Nuclear Orientation (Angstroms)") {
                var j = i + 1
                while j < lines.count, !isDash(lines[j]) { j += 1 }
                j += 1
                var m = Molecule(atoms: [], bonds: [], charge: job.charge, multiplicity: job.multiplicity, title: "")
                while j < lines.count {
                    let tk = tokens(lines[j])
                    guard tk.count >= 5, Int(tk[0]) != nil, let x = parseFortranDouble(tk[2]), let y = parseFortranDouble(tk[3]),
                          let z = parseFortranDouble(tk[4]) else { break }
                    m.atoms.append(Atom(id: m.atoms.count, atomicNumber: IOElements.atomicNumber(label: String(tk[1])) ?? 0, position: Vec3(x, y, z)))
                    j += 1
                }
                if !m.atoms.isEmpty { job.geometries.append(m) }
                i = j - 1; continue
            }
            if t.fastContains("Total energy in the final basis set"), let v = number(after: "=", in: l) {
                job.scfEnergies.append(v); job.finalEnergy = v; continue
            }
            if t.hasPrefix("Optimization Cycle:") { job.optimizationCycles += 1; continue }
            if t.hasPrefix("Gradient") || t.hasPrefix("Displacement") || t.hasPrefix("Energy change"), !job.geometries.isEmpty,
               let c = criterion(t) {
                var s = job.stepInfo[job.geometries.count - 1] ?? OptimizationStepInfo()
                if t.hasPrefix("Gradient") { s.maxForce = c.value } else if t.hasPrefix("Displacement") { s.maxStep = c.value } else { s.energyChange = c.value }
                s.converged = (s.converged ?? true) && c.converged
                job.stepInfo[job.geometries.count - 1] = s
                continue
            }
            if t.fastContains("OPTIMIZATION CONVERGED") { job.optimizationConverged = true; continue }
            if t.hasPrefix("Final energy is"), let v = number(after: "is", in: l) { job.finalEnergy = v; continue }
            if t.fastContains("Zero point vibrational energy:"), let v = number(after: ":", in: l) { job.zeroPointKcal = v; continue }
            if t.hasPrefix("Total Enthalpy:"), let v = number(after: ":", in: l) { job.enthalpyKcal = v; continue }
            if t.hasPrefix("Total Entropy:"), let v = number(after: ":", in: l) { job.entropyCalPerMolK = v; continue }
            if t.fastContains("STANDARD THERMODYNAMIC QUANTITIES AT") {
                let tk = tokens(t)
                if let k = tk.firstIndex(of: "AT"), k + 1 < tk.count { job.temperature = Double(tk[k + 1]) }
                if let k = tk.firstIndex(of: "AND"), k + 1 < tk.count { job.pressure = Double(tk[k + 1]) }
                continue
            }
            if t.hasPrefix("Orbital Energies (a.u.)") {
                let o = orbitalEnergies(lines, from: i + 1, end: lines.count)
                job.alphaOrbitals = o.alpha; job.betaOrbitals = o.beta
                i = o.next; continue
            }
            if t.fastContains("Ground-State Mulliken Net Atomic Charges") {
                job.mullikenCharges = []; job.mullikenSpins = []
                var j = i + 1, seen = false
                while j < lines.count {
                    let s = lines[j].trimmingCharacters(in: .whitespaces)
                    j += 1
                    if s.hasPrefix("---") { if seen { break } else { continue } }
                    let tk = tokens(s)
                    if tk.count >= 3, Int(tk[0]) != nil, let c = parseFortranDouble(tk[2]) {
                        job.mullikenCharges.append(c); seen = true
                        if tk.count >= 4, let sp = parseFortranDouble(tk[3]) { job.mullikenSpins.append(sp) }
                    }
                }
                i = max(i, j - 2); continue   // an output that ends at this line must not be read from here again
            }
            if t.hasPrefix("Dipole Moment (Debye)"), i + 1 < lines.count {
                let tk = tokens(lines[i + 1])
                if tk.count >= 6, let x = Double(tk[1]), let y = Double(tk[3]), let z = Double(tk[5]) { job.dipoleDebye = Vec3(x, y, z) }
                continue
            }
            if t.hasPrefix("Excited state"), let colon = t.firstIndex(of: ":"),
               let n = Int(t[t.index(t.startIndex, offsetBy: 13)..<colon].trimmingCharacters(in: .whitespaces)),
               let ev = number(after: "=", in: l) {
                var mult: Int? = nil, f = 0.0
                var j = i + 1
                while j < lines.count {
                    let s = lines[j].trimmingCharacters(in: .whitespaces)
                    if s.hasPrefix("Excited state") || s.hasPrefix("---") { break }
                    if s.hasPrefix("Multiplicity:") { mult = s.lowercased().fastContains("trip") ? 3 : (s.lowercased().fastContains("sing") ? 1 : nil) }
                    if s.hasPrefix("Strength"), let v = number(after: ":", in: lines[j]) { f = v }
                    j += 1
                }
                stateBlocks.append((n, ev, mult, f))
                i = j - 1; continue
            }
            if t.hasPrefix("Mode:") {
                var j = i
                var ms: [NormalMode] = []
                while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("Mode:") {
                    let r = parseVibBlock(lines, &j, natoms: job.geometries.last?.atoms.count)
                    ms += r
                }
                job.normalModes += ms
                i = j - 1; continue
            }
        }
        // Excited states: a new "state 1" of the same multiplicity as an earlier first state starts a fresh set.
        var current: [(n: Int, ev: Double, mult: Int?, f: Double)] = []
        var firstMults: [Int?] = []
        for b in stateBlocks {
            if b.n == 1 {
                if firstMults.contains(where: { $0 == b.mult }) { current = []; firstMults = [] }
                firstMults.append(b.mult)
            }
            current.append(b)
        }
        job.excitedStates = current.map {
            var s = ExcitedState(energyEV: $0.ev, wavelengthNM: $0.ev > 0 ? 1239.841984 / $0.ev : 0, oscillatorStrength: $0.f)
            s.multiplicity = $0.mult
            return s
        }
        if job.optimizationConverged == nil && job.optimizationCycles > 0 { job.optimizationConverged = false }
        return job
    }

    /// Parses one block of up to three modes starting at the "Mode:" line; advances `j` past it.
    private static func parseVibBlock(_ lines: [Substring], _ j: inout Int, natoms: Int?) -> [NormalMode] {
        let count = tokens(lines[j]).dropFirst().filter { Int($0) != nil }.count
        j += 1
        var freqs: [Double] = [], ir: [Double] = [], raman: [Double] = [], force: [Double] = [], redMass: [Double] = []
        while j < lines.count {
            let s = lines[j].trimmingCharacters(in: .whitespaces)
            let tk = tokens(s)
            if tk.first == "X" || tk.first == "Mode:" { break }
            func vals() -> [Double] { tk.dropFirst(tk.count > 1 && Double(tk[1]) == nil ? 2 : 1).compactMap { parseFortranDouble($0) } }
            if s.hasPrefix("Frequency:") { freqs = vals() }
            else if s.hasPrefix("IR Intens:") { ir = vals() }
            else if s.hasPrefix("Raman Intens:") || s.hasPrefix("Raman Activ:") { raman = vals() }
            else if s.hasPrefix("Force Cnst:") { force = vals() }
            else if s.hasPrefix("Red. Mass:") { redMass = vals() }
            j += 1
        }
        guard j < lines.count, tokens(lines[j]).first == "X" else { return [] }
        j += 1
        let n = min(count > 0 ? count : freqs.count, freqs.count)
        guard n > 0 else { return [] }
        var disp = [[Vec3]](repeating: [], count: n)
        while j < lines.count {
            let tk = tokens(lines[j])
            // The atoms are followed by " TransDip  -0.000 …", which looks like one more.
            guard tk.count == 1 + 3 * n, Double(tk[0]) == nil, tk[0] != "TransDip" else { break }
            let v = tk.dropFirst().compactMap { parseFortranDouble($0) }
            guard v.count == 3 * n else { break }
            for m in 0..<n { disp[m].append(Vec3(v[3 * m], v[3 * m + 1], v[3 * m + 2])) }
            j += 1
        }
        if let na = natoms, disp.contains(where: { $0.count != na }) { return [] }
        return (0..<n).map { m in
            var mode = NormalMode(frequency: freqs[m], irIntensity: m < ir.count ? ir[m] : 0,
                                  ramanActivity: m < raman.count ? raman[m] : nil, displacements: disp[m])
            mode.forceConstant = m < force.count ? force[m] : nil   // mDyne/Å
            mode.reducedMass = m < redMass.count ? redMass[m] : nil  // amu
            return mode
        }
    }

    private mutating func buildResult() {
        var r = CalculationResult()
        var steps: [Molecule] = [], energies: [Double] = [], info: [OptimizationStepInfo] = []
        let anyEnergy = jobs.contains { !$0.scfEnergies.isEmpty }
        for job in jobs {
            for (k, g) in job.geometries.enumerated() {
                let e = k < job.scfEnergies.count ? job.scfEnergies[k] : nil
                // A geometry without its SCF energy is an unfinished step (running or cut job): keep the arrays parallel.
                if anyEnergy && e == nil { continue }
                if let last = steps.last, last.atoms.count == g.atoms.count,
                   zip(last.atoms, g.atoms).allSatisfy({ simd_length($0.position - $1.position) < 1e-6 }) {
                    if let s = job.stepInfo[k], info[info.count - 1].isEmpty { info[info.count - 1] = s }
                    continue
                }
                steps.append(g)
                if let e { energies.append(e) }
                info.append(job.stepInfo[k] ?? OptimizationStepInfo())
            }
        }
        r.steps = steps; r.energies = energies
        let jobsCopy = jobs
        func lastWith(_ p: (Job) -> Bool) -> Job? { jobsCopy.last(where: p) }
        if let j = lastWith({ !$0.normalModes.isEmpty }) { r.normalModes = j.normalModes }
        var ex = CalculationExtras()
        ex.program = "Q-Chem"; ex.programVersion = version
        if let j = lastWith({ !$0.alphaOrbitals.isEmpty }) {
            let unres = !j.betaOrbitals.isEmpty
            for (k, o) in j.alphaOrbitals.enumerated() {
                r.orbitals.append(OrbitalInfo(index: k + 1, energy: o.energy, occupied: o.occupied, spin: unres ? .alpha : .restricted))
            }
            for (k, o) in j.betaOrbitals.enumerated() { r.orbitals.append(OrbitalInfo(index: k + 1, energy: o.energy, occupied: o.occupied, spin: .beta)) }
            if let h = j.alphaOrbitals.last(where: { $0.occupied }), let l = j.alphaOrbitals.first(where: { !$0.occupied }) {
                ex.homoLumoGapEV = (l.energy - h.energy) * 27.211386245988
            }
        }
        if let j = lastWith({ !$0.excitedStates.isEmpty }) { r.excitedStates = j.excitedStates }
        if let j = lastWith({ !$0.mullikenCharges.isEmpty }) {
            r.mullikenCharges = j.mullikenCharges
            ex.charges["Mulliken"] = j.mullikenCharges
            if !j.mullikenSpins.isEmpty { ex.spinDensities["Mulliken"] = j.mullikenSpins }
        }
        r.dipole = jobs.last(where: { $0.dipoleDebye != nil })?.dipoleDebye
        ex.finalEnergy = jobs.last(where: { $0.finalEnergy != nil })?.finalEnergy
        if let j = jobs.first(where: { !$0.rem.isEmpty }) {
            r.routeSection = j.rem.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " ")
        }
        if let opt = jobs.last(where: { $0.optimizationConverged != nil }) { ex.optimizationConverged = opt.optimizationConverged }
        if info.contains(where: { !$0.isEmpty }) { ex.stepInfo = info }
        if let j = jobs.last(where: { $0.zeroPointKcal != nil || $0.enthalpyKcal != nil }) {
            let k = 627.5094740631
            var th = ThermochemistrySummary()
            th.temperature = j.temperature; th.pressure = j.pressure
            th.electronicEnergy = j.finalEnergy
            th.zeroPointEnergy = j.zeroPointKcal.map { $0 / k }
            th.enthalpyCorrection = j.enthalpyKcal.map { $0 / k }
            if let s = j.entropyCalPerMolK, let T = j.temperature {
                let ts = s * T / 1000 / k
                th.entropy = ts
                if let h = th.enthalpyCorrection { th.gibbsCorrection = h - ts }
            }
            if let e = th.electronicEnergy {
                th.totalEnthalpy = th.enthalpyCorrection.map { e + $0 }
                th.totalGibbs = th.gibbsCorrection.map { e + $0 }
            }
            ex.thermochemistry = th
        }
        ex.messages = messages
        r.extras = ex
        r.normalTermination = normalTermination
        result = r
    }
}
