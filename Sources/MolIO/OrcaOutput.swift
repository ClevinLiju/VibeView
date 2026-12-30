import Foundation
import MolCore

// ORCA output (.out) parser, written from the public ORCA output layout (ORCA 5/6/7 text).
//
// Truncation policy (documented for job monitoring):
//  * Text that does not look like an ORCA output (no ORCA banner / "Program Version" line) throws `MolIOError`.
//  * A log cut cleanly between blocks parses; `normalTermination` is false.
//  * A log cut inside a structured table (coordinates, orbital energies, charges, normal-mode column
//    blocks, frequency list, IR/Raman tables, excited-state spectrum, gradient) throws `MolIOError.parse`.
//  * A trailing line without newline terminator is treated as possibly cut and ignored (except for
//    the termination marker), so half-printed numbers never leak into results.

public struct OrcaConvergenceItem: Sendable, Codable, Equatable {
    public var name: String
    public var value: Double
    public var tolerance: Double
    public var converged: Bool
}

public struct OrcaOptimizationCycle: Sendable, Codable, Equatable {
    public var cycle: Int
    public var items: [OrcaConvergenceItem]
    /// Index into `geometries` of the structure this table judges (the last one printed before it).
    public var geometryIndex: Int? = nil
}

public struct OrcaTransition: Sendable, Codable, Equatable {
    public var from: String
    public var to: String
    public var weight: Double
    /// The signed amplitude "(c= …)" when printed.
    public var coefficient: Double? = nil
}

public struct OrcaExcitedState: Sendable, Codable, Equatable {
    public var index: Int
    public var multiplicity: Int
    public var energyEV: Double
    public var energyCm1: Double
    public var wavelengthNM: Double?
    public var oscillatorStrength: Double?
    public var transitions: [OrcaTransition]
    /// Rotatory strengths, 1e-40 cgs (erg·esu·cm/G).
    public var rotatoryLength: Double? = nil
    public var rotatoryVelocity: Double? = nil
}

extension OrcaOutput {
    /// ORCA numbers MOs from 0 ("7a" = alpha MO 7 = the 8th); amplitudes use the 1-based orbital list numbering.
    static func amplitudes(_ ts: [OrcaTransition], unrestricted: Bool) -> [ExcitationAmplitude]? {
        func mo(_ s: String) -> (Int, ExcitationAmplitude.Spin?)? {
            guard let last = s.last, let n = Int(s.dropLast()), n >= 0, n < 10_000_000 else {
                return Int(s).flatMap { $0 >= 0 && $0 < 10_000_000 ? ($0 + 1, nil) : nil }
            }
            let spin: ExcitationAmplitude.Spin? = unrestricted ? (last == "b" ? .beta : .alpha) : nil
            return (n + 1, spin)
        }
        let out = ts.compactMap { t -> ExcitationAmplitude? in
            guard let a = mo(t.from), let b = mo(t.to) else { return nil }
            return ExcitationAmplitude(from: a.0, to: b.0, coefficient: t.coefficient ?? t.weight.squareRoot(), spin: a.1 ?? b.1)
        }
        return out.isEmpty ? nil : out
    }
}

public struct OrcaScanPoint: Sendable, Codable, Equatable {
    public var coordinate: Double
    public var energy: Double
}

/// One row of ORCA's "IRC PATH SUMMARY" (step, energy, signed displacement; the TS row is marked "<= TS").
public struct OrcaIRCPoint: Sendable, Codable, Equatable {
    public var step: Int
    public var energy: Double
    public var displacement: Double
    public var isTS: Bool
}

public struct OrcaOutput: Sendable, Codable, Equatable {
    public var programVersion: String?
    public var inputLines: [String] = []
    public var keywordLines: [String] = []
    public var charge: Int = 0
    public var multiplicity: Int = 1
    public var geometries: [Molecule] = []
    public var energies: [Double] = []
    public var finalEnergy: Double?
    /// "DE(CIS) = … Eh (Root 1)", when the final energy is that of an excited state.
    public var excitationInFinalEnergy: Double?
    public var optimizationCycles: [OrcaOptimizationCycle] = []
    public var optimizationConverged: Bool?
    /// All 3N frequencies including translation/rotation zeros.
    public var allFrequencies: [Double] = []
    /// All 3N modes (zeros included), displacements as printed (mass-weighted 1/sqrt(m) Cartesian).
    public var allNormalModes: [NormalMode] = []
    public var firstVibrationIndex: Int = 0
    public var orbitals: [OrbitalInfo] = []
    public var mullikenCharges: [Double] = []
    public var mullikenSpins: [Double] = []
    public var loewdinCharges: [Double] = []
    public var loewdinSpins: [Double] = []
    public var hirshfeldCharges: [Double] = []
    public var hirshfeldSpins: [Double] = []
    /// %chelpg block: charges fitted to the electrostatic potential.
    public var chelpgCharges: [Double] = []
    public var dipoleDebye: Vec3?
    public var spinSquared: Double?
    public var excitedStates: [OrcaExcitedState] = []
    public var thermochemistry: ThermochemistrySummary?
    public var gradients: [[Vec3]] = []
    public var scanSurface: [OrcaScanPoint] = []
    /// `geometries.count` when each "RELAXED SURFACE SCAN STEP n" began (its converged geometry is the last one before the next).
    public var scanStepStarts: [Int] = []
    public var ircPath: [OrcaIRCPoint] = []
    public var messages: [String] = []
    public var normalTermination = false
    public var errorTermination = false
    /// Calculation setup (method, basis, solvation, resources); see OrcaRunInfo.swift.
    public var info: CalculationInfo?
    /// NMR shieldings / couplings (see NMROutputParsing.swift).
    public var nmr: NMRData?

    public static let debyePerAU = 2.541746

    public static func read(url: URL) throws -> OrcaOutput { try parse(try readText(url)) }

    /// Relaxed scan (the converged geometry of each scan step) or IRC path (geometries come from the
    /// `<job>_IRC_Full_trj.xyz` companion, see Companions.swift).
    public var reactionProfile: ReactionProfile? {
        if !ircPath.isEmpty {
            return ReactionProfile(kind: .irc, coordinateLabel: "Reaction coordinate",
                                   points: ircPath.map { ReactionProfile.Point(coordinate: $0.displacement, energy: $0.energy) })
        }
        guard !scanSurface.isEmpty else { return nil }
        var label = "Scan coordinate"
        if let atoms = scanAtoms(), let m = geometries.first { label = ScanCoordinateLabel.label(atoms: atoms, in: m) }
        let ends = scanStepStarts.count == scanSurface.count ? Array(scanStepStarts.dropFirst()) + [geometries.count] : []
        let pts = scanSurface.enumerated().map { k, p -> ReactionProfile.Point in
            let g = k < ends.count && ends[k] > 0 && ends[k] <= geometries.count ? geometries[ends[k] - 1] : nil
            return ReactionProfile.Point(coordinate: p.coordinate, energy: p.energy, geometry: g)
        }
        return ReactionProfile(kind: .scan, coordinateLabel: label, points: pts)
    }

    /// 0-based atoms of the first scanned coordinate in the %geom Scan block ("B 0 1 = 0.9, 1.0, 3").
    func scanAtoms() -> [Int]? {
        guard let start = inputLines.firstIndex(where: { $0.lowercased().fastContains("scan") }) else { return nil }
        for l in inputLines[start...] {
            let t = l.replacingOccurrences(of: "=", with: " = ").split(separator: " ").map(String.init)
            guard let kind = t.first?.uppercased(), let eq = t.firstIndex(of: "=") else { continue }
            let n = ["B": 2, "A": 3, "D": 4][kind]
            let ids = t[1..<eq].compactMap { Int($0) }
            if let n, ids.count == n { return ids }
        }
        return nil
    }

    /// Detailed vibrational modes without translation/rotation.
    public var vibrationalModes: [NormalMode] {
        Array(allNormalModes.dropFirst(min(firstVibrationIndex, allNormalModes.count)))
    }

    /// Program-neutral result.
    public var result: CalculationResult {
        var r = CalculationResult()
        var n = geometries.count
        if !energies.isEmpty { n = min(n, energies.count) }
        r.steps = Array(geometries.prefix(n))
        r.energies = Array(energies.prefix(n))
        r.normalModes = vibrationalModes
        r.orbitals = orbitals
        r.mullikenCharges = mullikenCharges
        r.dipole = dipoleDebye
        r.routeSection = keywordLines.joined(separator: "\n")
        r.normalTermination = normalTermination
        var ex: [ExcitedState] = []
        for s in excitedStates {
            guard let f = s.oscillatorStrength else { continue }
            var e = ExcitedState(energyEV: s.energyEV, wavelengthNM: s.wavelengthNM ?? (s.energyEV > 0 ? 1239.84193 / s.energyEV : 0), oscillatorStrength: f)
            e.multiplicity = s.multiplicity
            e.rotatoryLength = s.rotatoryLength; e.rotatoryVelocity = s.rotatoryVelocity
            e.amplitudes = Self.amplitudes(s.transitions, unrestricted: excitedStates.contains { $0.transitions.contains { $0.from.hasSuffix("b") } })
            ex.append(e)
        }
        r.excitedStates = ex
        var x = CalculationExtras()
        x.program = "orca"
        x.programVersion = programVersion
        x.finalEnergy = finalEnergy
        x.excitationInFinalEnergy = excitationInFinalEnergy
        if !mullikenCharges.isEmpty { x.charges["Mulliken"] = mullikenCharges }
        if !loewdinCharges.isEmpty { x.charges["Loewdin"] = loewdinCharges }
        if !hirshfeldCharges.isEmpty { x.charges["Hirshfeld"] = hirshfeldCharges }
        if !chelpgCharges.isEmpty { x.charges["ChelpG"] = chelpgCharges }
        if !mullikenSpins.isEmpty { x.spinDensities["Mulliken"] = mullikenSpins }
        if !loewdinSpins.isEmpty { x.spinDensities["Loewdin"] = loewdinSpins }
        if !hirshfeldSpins.isEmpty, hirshfeldSpins.contains(where: { abs($0) > 1e-9 }) { x.spinDensities["Hirshfeld"] = hirshfeldSpins }
        x.gradients = gradients
        x.thermochemistry = thermochemistry
        x.optimizationConverged = optimizationConverged
        if !optimizationCycles.isEmpty {
            var byGeometry: [Int: OrcaOptimizationCycle] = [:]
            for c in optimizationCycles { if let g = c.geometryIndex { byGeometry[g] = c } }
            x.stepInfo = (0..<r.steps.count).map { g in
                guard let c = byGeometry[g] else { return OptimizationStepInfo() }
                func v(_ name: String) -> Double? { c.items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }
                return OptimizationStepInfo(maxForce: v("MAX gradient"), rmsForce: v("RMS gradient"), maxStep: v("MAX step"),
                                            rmsStep: v("RMS step"), energyChange: v("Energy change"),
                                            converged: c.items.isEmpty ? nil : c.items.allSatisfy(\.converged))
            }
        }
        x.messages = messages
        x.info = info
        if !orbitals.isEmpty {
            func gap(_ o: [OrbitalInfo]) -> Double? {
                guard let h = o.last(where: { $0.occupied }), let l = o.first(where: { !$0.occupied }) else { return nil }
                return (l.energy - h.energy) * 27.211386
            }
            let a = orbitals.filter { $0.spin != .beta }, b = orbitals.filter { $0.spin == .beta }
            if b.isEmpty { x.homoLumoGapEV = gap(a) }
            else if let ga = gap(a), let gb = gap(b) { x.homoLumoGapEV = min(ga, gb) }
        }
        x.profile = reactionProfile
        r.extras = x
        if var n = nmr {
            if n.levelOfTheory == nil { n.levelOfTheory = info?.levelOfTheory }
            r.nmr = n
        }
        r.dropRepeatedSteps()
        return r
    }

    // MARK: parsing

    private static func fail(_ line: Int, _ msg: String) -> MolIOError { .parse(format: "orca", line: line + 1, message: msg) }

    private static func isDashes(_ s: Substring) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.count >= 3 && t.allSatisfy { $0 == "-" }
    }

    public static func parse(_ text: String) throws -> OrcaOutput {
        var lines = splitLines(text)
        guard text.fastContains("O   R   C   A") || text.fastContains("Program Version") else {
            throw MolIOError.parse(format: "orca", line: nil, message: "not an ORCA output")
        }
        let lastTerminated = text.hasSuffix("\n") || text.hasSuffix("\r") || text.hasSuffix("\r\n")
        let tailLine = lines.last.map(String.init) ?? ""
        if !lastTerminated, !lines.isEmpty { lines.removeLast() }
        // Trailing blank lines cannot close a table: in a cut (still running) file the block is incomplete.
        while let l = lines.last, tokens(l).isEmpty { lines.removeLast() }
        var out = OrcaOutput()
        let L = lines
        var i = 0
        var inInput = false
        var inputDone = false
        var lastStatesMult = 1
        var stateHeaders = Set<String>()      // the state lists seen for this geometry (singlets, triplets)
        var statesFromSpectrum = false        // EOM/STEOM-CCSD, CASSCF, NEVPT2, spin flip: states known from the spectrum only
        var spectrumRows: [String: (nm: Double?, f: Double, ev: Double?)] = [:]
        var energyForStepPending = false
        var rootExcitation: Double? = nil     // DE(CIS) since the last final energy
        var thermo = ThermochemistrySummary()
        var haveThermo = false
        var vibCount = 0

        func trimmed(_ k: Int) -> Substring { trimBlanks(L[k]) }
        func header(_ k: Int, _ title: String) -> Bool {
            k + 1 < L.count && L[k + 1].fastHasPrefix("---") && trimmed(k) == title
        }
        func doubles(_ toks: [Substring]) -> [Double]? {
            var r: [Double] = []
            for t in toks { guard let d = parseFortranDouble(t) else { return nil }; r.append(d) }
            return r
        }
        func eh(_ s: String) -> Double? {
            let t = tokens(s)
            guard let k = t.firstIndex(of: "Eh"), k > 0 else { return nil }
            return parseFortranDouble(t[k - 1])
        }
        func chargeBlock(_ start: Int, spin: Bool) throws -> (q: [Double], s: [Double], next: Int) {
            var k = start
            var q: [Double] = [], s: [Double] = []
            while k < L.count {
                var t = tokens(L[k])
                // "   1 N :   -0.130164" but "   0 Ir:    1.053772" (two-letter elements touch the colon)
                if t.count >= 3, t[1].count > 1, t[1].hasSuffix(":") { t.insert(":", at: 2); t[1] = t[1].dropLast() }
                if t.count >= 4, Int(t[0]) != nil, t[2] == ":", let c = parseFortranDouble(t[3]) {
                    q.append(c)
                    if t.count >= 5, let sp = parseFortranDouble(t[4]) { s.append(sp) }
                    k += 1
                } else if t.first == "Sum" { return (q, s, k) }
                else { return (q, s, k) }
            }
            throw fail(L.count - 1, "truncated atomic charge table")
        }
        func commitGeometry(_ m: Molecule) { out.geometries.append(m); energyForStepPending = true }

        var nextReport = 0
        while i < L.count {
            if i >= nextReport { try ReadProgress.report(i, of: L.count); nextReport = i + 4096 }
            let line = L[i]
            // Input echo
            if !inputDone && line.fastContains("INPUT FILE") { inInput = true }
            if inInput {
                if line.fastContains("****END OF INPUT****") { inInput = false; inputDone = true }
                else if let r = line.range(of: "> "), line.fastHasPrefix("|") {
                    let content = String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                    out.inputLines.append(content)
                    if content.fastHasPrefix("!") { out.keywordLines.append(content) }
                }
            }
            if out.programVersion == nil, let r = line.range(of: "Program Version ") {
                out.programVersion = tokens(line[r.upperBound...]).first.map(String.init)
            }
            if line.fastHasPrefix(" Total Charge"), let v = tokens(line).last, let c = Int(v) { out.charge = c }
            if line.fastHasPrefix(" Multiplicity"), let v = tokens(line).last, let c = Int(v) { out.multiplicity = c }

            if header(i, "CARTESIAN COORDINATES (ANGSTROEM)") {
                var k = i + 2
                var atoms: [Atom] = []
                var closed = false
                while k < L.count {
                    let t = tokens(L[k])
                    if t.isEmpty { closed = true; break }
                    guard t.count >= 4, let x = Double(t[1]), let y = Double(t[2]), let z = Double(t[3]),
                          let z0 = IOElements.atomicNumber(label: String(t[0])) else {
                        throw fail(k, "bad coordinate line '\(L[k])'")
                    }
                    atoms.append(Atom(id: atoms.count, atomicNumber: z0, position: Vec3(x, y, z)))
                    k += 1
                }
                guard closed, !atoms.isEmpty else { throw fail(min(k, L.count - 1), "truncated or empty coordinate block") }
                var m = Molecule(atoms: atoms, charge: out.charge, multiplicity: out.multiplicity)
                m.perceiveBonds()
                commitGeometry(m)
                i = k; continue
            }
            if line.fastHasPrefix("FINAL SINGLE POINT ENERGY"), let v = tokens(line).last.flatMap({ Double($0) }) {
                out.finalEnergy = v
                out.excitationInFinalEnergy = rootExcitation; rootExcitation = nil
                if energyForStepPending { out.energies.append(v); energyForStepPending = false }
            }
            if line.fastContains("(Root "), trimmed(i).fastHasPrefix("DE("), let v = eh(String(line)) { rootExcitation = v }
            if line.fastContains("Geometry convergence|") {
                // header, "Item ..." row, dashes, items..., dashes
                var k = i + 1
                guard k + 2 < L.count else { throw fail(L.count - 1, "truncated convergence table") }
                k += 2
                var items: [OrcaConvergenceItem] = []
                var closed = false
                while k < L.count {
                    if isDashes(L[k]) || L[k].trimmingCharacters(in: .whitespaces).fastHasPrefix("....") { closed = true; break }
                    let t = tokens(L[k])
                    if t.count >= 4, let yn = t.last, yn == "YES" || yn == "NO",
                       let tol = Double(t[t.count - 2]), let val = Double(t[t.count - 3]) {
                        items.append(OrcaConvergenceItem(name: t[0..<(t.count - 3)].joined(separator: " "), value: val, tolerance: tol, converged: yn == "YES"))
                    }
                    k += 1
                }
                guard closed else { throw fail(L.count - 1, "truncated convergence table") }
                out.optimizationCycles.append(OrcaOptimizationCycle(cycle: out.optimizationCycles.count + 1, items: items,
                                                                    geometryIndex: out.geometries.isEmpty ? nil : out.geometries.count - 1))
                i = k; continue
            }
            if line.fastContains("THE OPTIMIZATION HAS CONVERGED") { out.optimizationConverged = true }
            if line.fastContains("ptimization did not converge") || line.fastContains("PTIMIZATION DID NOT CONVERGE") { out.optimizationConverged = false }

            if header(i, "ORBITAL ENERGIES") {
                var k = i + 2
                var spin: OrbitalInfo.Spin = .restricted
                var rows: [OrbitalInfo] = []
                var ended = false
                var sawRows = false
                while k < L.count {
                    let s = trimmed(k)
                    if s.fastHasPrefix("SPIN UP") { spin = .alpha; k += 1; continue }
                    if s.fastHasPrefix("SPIN DOWN") { spin = .beta; k += 1; continue }
                    if s.fastHasPrefix("NO ") { k += 1; continue }
                    let t = tokens(L[k])
                    if t.count >= 3, let idx = Int(t[0]), idx >= 0, idx < 10_000_000, let occ = Double(t[1]), let e = Double(t[2]) {
                        rows.append(OrbitalInfo(index: idx + 1, energy: e, occupied: occ > 0.0, spin: spin))
                        sawRows = true; k += 1; continue
                    }
                    if s.isEmpty && !sawRows { k += 1; continue }
                    if s.isEmpty, spin == .alpha, !rows.contains(where: { $0.spin == .beta }) {
                        // blank between spin-up and spin-down blocks (or before the *Only note)
                        var kk = k
                        while kk < L.count, trimmed(kk).isEmpty { kk += 1 }
                        if kk < L.count, trimmed(kk).fastHasPrefix("SPIN DOWN") { k = kk; continue }
                        if kk >= L.count { break }
                    }
                    ended = true; break
                }
                guard ended, !rows.isEmpty else { throw fail(L.count - 1, "truncated orbital energy table") }
                // Natural orbitals (CASSCF: 1.9317, 0.8181, 0.0656 …): keep the occupations; "occupied" = at least half full.
                let occs = L[(i + 2)..<k].compactMap { l -> Double? in
                    let t = tokens(l)
                    return t.count >= 3 && Int(t[0]) != nil ? Double(t[1]) : nil
                }
                if occs.count == rows.count, occs.contains(where: { abs($0 - $0.rounded()) > 0.02 }) {
                    for n in rows.indices {
                        rows[n].occupation = occs[n]
                        rows[n].occupied = occs[n] >= (rows[n].spin == .restricted ? 1 : 0.5)
                    }
                }
                out.orbitals = rows
                i = k; continue
            }
            // ORCA 7 prints "… AND SPIN DENSITIES" (ORCA 5/6: "… AND SPIN POPULATIONS").
            if header(i, "MULLIKEN ATOMIC CHARGES") || header(i, "MULLIKEN ATOMIC CHARGES AND SPIN POPULATIONS")
                || header(i, "MULLIKEN ATOMIC CHARGES AND SPIN DENSITIES") {
                let b = try chargeBlock(i + 2, spin: true)
                guard b.next < L.count else { throw fail(L.count - 1, "truncated Mulliken table") }
                out.mullikenCharges = b.q; out.mullikenSpins = b.s; i = b.next; continue
            }
            if header(i, "LOEWDIN ATOMIC CHARGES") || header(i, "LOEWDIN ATOMIC CHARGES AND SPIN POPULATIONS")
                || header(i, "LOEWDIN ATOMIC CHARGES AND SPIN DENSITIES") {
                let b = try chargeBlock(i + 2, spin: true)
                guard b.next < L.count else { throw fail(L.count - 1, "truncated Loewdin table") }
                out.loewdinCharges = b.q; out.loewdinSpins = b.s; i = b.next; continue
            }
            if header(i, "CHELPG Charges") {
                let b = try chargeBlock(i + 2, spin: false)
                out.chelpgCharges = b.q; i = b.next; continue
            }
            if header(i, "HIRSHFELD ANALYSIS") {
                var k = i + 2
                while k < L.count, !trimmed(k).fastHasPrefix("ATOM") { k += 1 }
                guard k < L.count else { throw fail(L.count - 1, "truncated Hirshfeld block") }
                k += 1
                var q: [Double] = [], s: [Double] = []
                var closed = false
                while k < L.count {
                    let t = tokens(L[k])
                    if t.count >= 4, Int(t[0]) != nil, let c = Double(t[2]), let sp = Double(t[3]) { q.append(c); s.append(sp); k += 1 }
                    else { closed = true; break }
                }
                guard closed else { throw fail(L.count - 1, "truncated Hirshfeld table") }
                out.hirshfeldCharges = q; out.hirshfeldSpins = s; i = k; continue
            }
            if line.fastHasPrefix("Expectation value of <S**2>"), let v = tokens(line).last.flatMap({ Double($0) }) { out.spinSquared = v }

            if header(i, "CARTESIAN GRADIENT") {
                var k = i + 2
                while k < L.count, trimmed(k).isEmpty { k += 1 }
                var g: [Vec3] = []
                var closed = false
                while k < L.count {
                    let t = tokens(L[k])
                    if t.isEmpty { closed = true; break }
                    guard t.count >= 6, t[2] == ":", let x = Double(t[3]), let y = Double(t[4]), let z = Double(t[5]) else {
                        throw fail(k, "bad gradient line '\(L[k])'")
                    }
                    g.append(Vec3(x, y, z)); k += 1
                }
                guard closed else { throw fail(L.count - 1, "truncated gradient block") }
                out.gradients.append(g); i = k; continue
            }
            if line.fastHasPrefix("Total Dipole Moment"), let c = line.firstIndex(of: ":") {
                let t = tokens(line[line.index(after: c)...])
                if t.count >= 3, let x = Double(t[0]), let y = Double(t[1]), let z = Double(t[2]) {
                    out.dipoleDebye = Vec3(x, y, z) * debyePerAU
                }
            }

            if header(i, "VIBRATIONAL FREQUENCIES") {
                var k = i + 2
                var f: [Double] = []
                var closed = false
                while k < L.count {
                    let t = tokens(L[k])
                    if t.count >= 2, t[0].hasSuffix(":"), Int(t[0].dropLast()) != nil {
                        guard let v = Double(t[1]) else { throw fail(k, "bad frequency line") }
                        f.append(v); k += 1
                    } else if t.isEmpty && !f.isEmpty { closed = true; break }
                    else if t.isEmpty || t.first == "Scaling" { k += 1
                    } else { closed = !f.isEmpty; break }
                }
                guard closed else { throw fail(L.count - 1, "truncated frequency list") }
                out.allFrequencies = f; vibCount = f.count
                out.firstVibrationIndex = f.prefix { abs($0) < 0.01 }.count
                i = k; continue
            }
            if header(i, "NORMAL MODES"), vibCount > 0 {
                var k = i + 2
                var cols: [[Double]] = Array(repeating: [], count: vibCount)
                var got = 0
                while k < L.count, got < vibCount {
                    let t = tokens(L[k])
                    if !t.isEmpty, t.count <= 6, t.allSatisfy({ Int($0) != nil }), Int(t[0]) == got {
                        let nc = t.count
                        guard got + nc <= vibCount else { throw fail(k, "normal mode table has more columns than the \(vibCount) frequencies") }
                        guard k + vibCount < L.count else { throw fail(L.count - 1, "truncated normal mode block") }
                        for r in 0..<vibCount {
                            let rt = tokens(L[k + 1 + r])
                            guard rt.count == nc + 1, Int(rt[0]) == r else { throw fail(k + 1 + r, "bad normal mode row '\(L[k + 1 + r])'") }
                            for c in 0..<nc {
                                guard let v = Double(rt[c + 1]) else { throw fail(k + 1 + r, "bad normal mode value") }
                                cols[got + c].append(v)
                            }
                        }
                        got += nc; k += vibCount + 1
                    } else { k += 1 }
                }
                guard got == vibCount else { throw fail(L.count - 1, "truncated normal mode table") }
                let natoms = vibCount / 3
                out.allNormalModes = (0..<vibCount).map { j in
                    let d = (0..<natoms).map { Vec3(cols[j][3 * $0], cols[j][3 * $0 + 1], cols[j][3 * $0 + 2]) }
                    return NormalMode(frequency: out.allFrequencies[j], irIntensity: 0, displacements: d)
                }
                i = k; continue
            }
            if header(i, "IR SPECTRUM") || header(i, "RAMAN SPECTRUM") {
                let raman = trimmed(i) == "RAMAN SPECTRUM"
                var k = i + 2
                var closed = false
                var rows = 0
                while k < L.count {
                    let t = tokens(L[k])
                    if t.count >= 4, t[0].hasSuffix(":"), let idx = Int(t[0].dropLast()), let v = Double(raman ? t[2] : t[3]) {
                        if out.allNormalModes.indices.contains(idx) {
                            if raman { out.allNormalModes[idx].ramanActivity = v } else { out.allNormalModes[idx].irIntensity = v }
                        }
                        rows += 1
                    } else if t.isEmpty, rows > 0 { closed = true; break }
                    k += 1
                }
                guard closed else { throw fail(L.count - 1, "truncated \(raman ? "Raman" : "IR") table") }
                i = k; continue
            }

            // VCD: "Mode  Freq (1/cm)  VCD-Intensity (1E-44*esu^2*cm^2)"
            if header(i, "VCD SPECTRUM CALCULATION") {
                var k = i + 2, rows = 0
                while k < L.count {
                    let t = tokens(L[k])
                    if t.count == 3, let idx = Int(t[0].hasSuffix(":") ? t[0].dropLast() : t[0]), Double(t[1]) != nil, let r = Double(t[2]) {
                        if out.allNormalModes.indices.contains(idx) { out.allNormalModes[idx].rotationalStrength = r }
                        rows += 1
                    } else if rows > 0 || k > i + 40 { break }
                    k += 1
                }
                i = k; continue
            }

            // Excited states
            if i + 1 < L.count && L[i + 1].fastHasPrefix("---") && (trimmed(i).fastHasPrefix("TD-DFT/TDA EXCITED STATES") || trimmed(i).fastHasPrefix("TD-DFT EXCITED STATES")) {
                lastStatesMult = trimmed(i).fastContains("TRIPLET") ? 3 : 1
                // The same list again: the next geometry of an optimisation. The last one counts.
                if statesFromSpectrum || !stateHeaders.insert(String(trimmed(i))).inserted {
                    out.excitedStates = []; spectrumRows = [:]; stateHeaders = [String(trimmed(i))]; statesFromSpectrum = false
                }
                var k = i + 2
                var cur: OrcaExcitedState?
                while k < L.count {
                    let t = tokens(L[k])
                    if t.isEmpty { k += 1; continue }
                    if t.first == "STATE", t.count >= 3 {
                        if let c = cur { out.excitedStates.append(c) }
                        guard let idx = Int(t[1].dropLast()), let ie = t.firstIndex(of: "eV"), ie > 0, let ev = Double(t[ie - 1]) else {
                            throw fail(k, "bad STATE line")
                        }
                        var cm = ev * 8065.54429
                        if let ic = t.firstIndex(where: { $0.fastHasPrefix("cm**") }), ic > 0, let v = Double(t[ic - 1]) { cm = v }
                        var mult = lastStatesMult
                        if let im = t.firstIndex(of: "Mult"), im + 1 < t.count, let m = Int(t[im + 1]) { mult = m }
                        cur = OrcaExcitedState(index: idx, multiplicity: mult, energyEV: ev, energyCm1: cm, wavelengthNM: nil, oscillatorStrength: nil, transitions: [])
                    } else if t.count >= 5, t[1] == "->", t[3] == ":", let w = Double(t[4]), cur != nil {
                        // "7a ->   8a  :     0.998017 (c= -0.99900782)"; the sign of c is kept when printed.
                        var c: Double? = nil
                        if let ic = t.firstIndex(where: { $0.fastHasPrefix("(c=") }) {
                            let inline = t[ic].dropFirst(3).trimmingCharacters(in: CharacterSet(charactersIn: ")"))
                            c = Double(inline) ?? (ic + 1 < t.count ? Double(t[ic + 1].trimmingCharacters(in: CharacterSet(charactersIn: ")"))) : nil)
                        }
                        cur?.transitions.append(OrcaTransition(from: String(t[0]), to: String(t[2]), weight: w, coefficient: c))
                    } else if t[0] == "the" || (cur == nil && k < i + 12) {   // notes before the first state, as in UHF/UKS
                    } else { break }
                    k += 1
                }
                if let c = cur { out.excitedStates.append(c) }
                i = k; continue
            }
            if line.fastContains("ABSORPTION SPECTRUM VIA TRANSITION ELECTRIC DIPOLE MOMENTS"),
               trimmed(i).fastHasPrefix("ABSORPTION SPECTRUM VIA") || trimmed(i).fastHasPrefix("SPIN FLIP ABSORPTION SPECTRUM VIA") {
                var k = i + 1
                var rows: [(from: String, state: OrcaExcitedState)] = []
                var hasEV = false
                var rowsSeen = 0
                var closed = false
                while k < L.count {
                    let s = L[k]
                    let t = tokens(s)
                    if s.fastContains("(eV)") { hasEV = true }
                    if t.isEmpty { if rowsSeen > 0 { closed = true; break }; k += 1; continue }
                    if isDashes(s) || !(t[0].first?.isNumber ?? false) { k += 1; continue }
                    var label: String; var rest: [Substring]
                    var mult = lastStatesMult
                    if t.count > 3, t[1] == "->" {
                        let dest = String(t[2])
                        let parts = dest.split(separator: "-")
                        label = String(parts.first ?? "")
                        if parts.count > 1, let m = Int(parts[1].prefix { $0.isNumber }) { mult = m }
                        rest = Array(t[3...])
                    } else { label = String(t[0]); rest = Array(t.dropFirst()) }
                    guard let idx = Int(label), let nums = doubles(Array(rest.prefix(hasEV ? 4 : 3))), nums.count == (hasEV ? 4 : 3) else {
                        throw fail(k, "bad spectrum row '\(s)'")
                    }
                    let ev: Double? = hasEV ? nums[0] : nil
                    let nm = hasEV ? nums[2] : nums[1]
                    let f = hasEV ? nums[3] : nums[2]
                    spectrumRows["\(mult)-\(idx)"] = (nm, f, ev)
                    if let ev, ev > 1e-6 {
                        rows.append((String(t[0]), OrcaExcitedState(index: idx, multiplicity: mult, energyEV: ev, energyCm1: nums[1], wavelengthNM: nm, oscillatorStrength: f, transitions: [])))
                    }
                    rowsSeen += 1; k += 1
                }
                guard closed else { throw fail(L.count - 1, "truncated absorption spectrum") }
                // No list of states before it: the rows from the first initial state are the states.
                if out.excitedStates.isEmpty || statesFromSpectrum, let from = rows.first?.from {
                    out.excitedStates = rows.filter { $0.from == from }.map(\.state)
                    statesFromSpectrum = true
                    i = k; continue
                }
                // ORCA 6 numbers STATE lines globally (triplets continue after the singlets) but labels spectrum
                // rows per multiplicity ("1-3A" = first triplet): match by rank within the multiplicity.
                var rank: [Int: Int] = [:]
                for n in out.excitedStates.indices {
                    let st = out.excitedStates[n]
                    rank[st.multiplicity, default: 0] += 1
                    // Open-shell runs label the rows with the global number instead ("6-1A" = state 6): take the row whose energy fits.
                    let r0 = [rank[st.multiplicity]!, st.index].compactMap { spectrumRows["\(st.multiplicity)-\($0)"] }.min { a, b in
                        func off(_ r: (nm: Double?, f: Double, ev: Double?)) -> Double {
                            abs((r.ev ?? r.nm.map { $0 > 0 ? 1239.84193 / $0 : 0 } ?? 0) - st.energyEV)
                        }
                        return off(a) < off(b)
                    }
                    if let r = r0 { out.excitedStates[n].wavelengthNM = r.nm; out.excitedStates[n].oscillatorStrength = r.f }
                }
                i = k; continue
            }
            // Rotatory strengths. ORCA ≤ 5: "CD SPECTRUM" (length) with State, cm⁻¹, nm, R; ORCA 6 and 7: "CD SPECTRUM VIA
            // TRANSITION ELECTRIC (length) | VELOCITY DIPOLE MOMENTS" with "0-1A -> 1-1A", eV, cm⁻¹, nm, R. The spin-orbit
            // corrected and full semi-classical tables have other states or formulas and are left alone.
            if line.fastContains("CD SPECTRUM"), i + 1 < L.count, L[i + 1].fastHasPrefix("---"),
               case let title = trimmed(i).fastHasPrefix("SPIN FLIP ") ? trimmed(i).dropFirst(10) : trimmed(i),
               title == "CD SPECTRUM" || title.fastHasPrefix("CD SPECTRUM VIA TRANSITION") {
                let velocity = title.fastContains("VELOCITY")
                var k = i + 1
                var rows: [String: (r: Double, ev: Double)] = [:]
                var first: Substring? = nil
                while k < L.count {
                    let t = tokens(L[k])
                    if t.isEmpty { if first != nil { break }; k += 1; continue }
                    guard t[0].first?.isNumber ?? false else { k += 1; continue }
                    var mult = lastStatesMult, label = t[0], c = 1   // c: the first number after the label
                    if t.count > 3, t[1] == "->" {
                        let parts = t[2].split(separator: "-")
                        label = parts.first ?? ""
                        if parts.count > 1, let m = Int(parts[1].prefix { $0.isNumber }) { mult = m }
                        c = 3
                        if first == nil { first = t[0] }
                        guard t[0] == first else { k += 1; continue }   // rows from another initial state (CASSCF)
                    } else { first = t[0] }
                    let at = c == 3 ? 6 : 3
                    if let idx = Int(label), t.count > at, let r = parseFortranDouble(t[at]), let e = Double(t[c]) {
                        rows["\(mult)-\(idx)"] = (r, c == 3 ? e : e / 8065.543937)
                    }
                    k += 1
                }
                // The same two numberings as in the absorption table; the energy must fit as well.
                var rank: [Int: Int] = [:]
                for n in out.excitedStates.indices {
                    let st = out.excitedStates[n]
                    rank[st.multiplicity, default: 0] += 1
                    let hit = [rank[st.multiplicity]!, st.index].compactMap { rows["\(st.multiplicity)-\($0)"] }
                        .min { abs($0.ev - st.energyEV) < abs($1.ev - st.energyEV) }
                    guard let hit, abs(hit.ev - st.energyEV) < 0.01 else { continue }
                    if velocity { out.excitedStates[n].rotatoryVelocity = hit.r } else { out.excitedStates[n].rotatoryLength = hit.r }
                }
                i = k; continue
            }

            // Thermochemistry (single-line items)
            if line.fastHasPrefix("Temperature         ..."), let v = tokens(line).dropLast().last.flatMap({ Double($0) }) { thermo.temperature = v; haveThermo = true }
            else if line.fastHasPrefix("Pressure            ..."), let v = tokens(line).dropLast().last.flatMap({ Double($0) }) { thermo.pressure = v }
            else if line.fastHasPrefix("Electronic energy  "), let v = eh(String(line)) { thermo.electronicEnergy = v }
            else if line.fastHasPrefix("Zero point energy"), let v = eh(String(line)) { thermo.zeroPointEnergy = v }
            else if line.fastHasPrefix("Total correction"), let v = eh(String(line)) { thermo.thermalEnergyCorrection = v }
            else if line.fastHasPrefix("Total Enthalpy"), let v = eh(String(line)) { thermo.totalEnthalpy = v }
            else if line.fastHasPrefix("Final entropy term"), let v = eh(String(line)) { thermo.entropy = v }
            else if line.fastHasPrefix("Final Gibbs free energy"), let v = eh(String(line)) { thermo.totalGibbs = v }
            else if line.fastHasPrefix("G-E(el)"), let v = eh(String(line)) { thermo.gibbsCorrection = v }

            if line.fastContains("RELAXED SURFACE SCAN STEP") { out.scanStepStarts.append(out.geometries.count) }
            if line.fastContains("IRC PATH SUMMARY") {
                // Step  E(Eh)  dE(kcal/mol)  max(|G|)  RMS(G)  SDispl.  [<= TS]   (checked against ORCA 7.0.0)
                var k = i + 1, pts: [OrcaIRCPoint] = []
                while k < L.count {
                    let t = tokens(L[k])
                    if t.count >= 6, let st = Int(t[0]), let e = Double(t[1]), let d = Double(t[5]) {
                        pts.append(OrcaIRCPoint(step: st, energy: e, displacement: d, isTS: L[k].fastContains("<= TS")))
                    } else if !pts.isEmpty { break }
                    k += 1
                }
                if !pts.isEmpty { out.ircPath = pts; i = k; continue }
            }
            if header(i, "RELAXED SURFACE SCAN RESULTS") {
                var k = i + 2
                var seen = false
                // One column per scanned coordinate: "%geom Scan … Simul true" moves them together, a 2D or 3D scan is a grid.
                var pts: [OrcaScanPoint] = []
                var others: [[Double]] = []
                var closed = false
                while k < L.count {
                    let s = trimmed(k)
                    if s.fastHasPrefix("The Calculated Surface using the 'Actual") { seen = true; k += 1; continue }
                    if seen {
                        let t = tokens(L[k])
                        if t.count >= 2, let v = doubles(Array(t)), v.count == t.count {
                            pts.append(OrcaScanPoint(coordinate: v[0], energy: v[v.count - 1]))
                            others.append(Array(v.dropFirst().dropLast()))
                        }
                        else if t.isEmpty, !pts.isEmpty { closed = true; break }
                    }
                    k += 1
                }
                guard closed else { throw fail(L.count - 1, "truncated scan surface table") }
                // A grid has no single coordinate to draw the energy against: its points stay as steps.
                if others.contains(where: { !$0.isEmpty }), Set(pts.map(\.coordinate)).count < pts.count { pts = [] }
                out.scanSurface = pts; i = k; continue
            }

            if line.fastContains("ORCA finished by error termination") || line.fastContains("aborting the run") {
                out.errorTermination = true
                let m = line.trimmingCharacters(in: .whitespaces)
                if !out.messages.contains(m) { out.messages.append(m) }
            }
            if line.fastContains("SCF NOT CONVERGED") || line.fastContains("SCF convergence failure") {
                let m = line.trimmingCharacters(in: CharacterSet(charactersIn: " *"))
                if !out.messages.contains(m) { out.messages.append(m) }
            }
            i += 1
        }
        if haveThermo || thermo.totalGibbs != nil {
            if let e = thermo.electronicEnergy {
                if let h = thermo.totalEnthalpy { thermo.enthalpyCorrection = h - e }
            }
            out.thermochemistry = thermo
        }
        // The first coordinate block comes before the SCF settings that state charge and multiplicity.
        for k in out.geometries.indices { out.geometries[k].charge = out.charge; out.geometries[k].multiplicity = out.multiplicity }
        out.normalTermination = (text.fastContains("ORCA TERMINATED NORMALLY") || tailLine.fastContains("ORCA TERMINATED NORMALLY")) && !out.errorTermination
        if out.optimizationConverged == nil, out.keywordLines.joined(separator: " ").uppercased().split(separator: " ").contains(where: { $0 == "OPT" || $0 == "TIGHTOPT" || $0 == "OPTTS" }) {
            out.optimizationConverged = false
        }
        guard !out.inputLines.isEmpty || !out.geometries.isEmpty || out.programVersion != nil else {
            throw MolIOError.parse(format: "orca", line: nil, message: "no recognizable ORCA content")
        }
        out.info = runInfo(text: text, inputLines: out.inputLines, keywordLines: out.keywordLines)
        out.nmr = NMROutputParser.orca(text)
        return out
    }
}

// MARK: - .engrad

/// ORCA `.engrad` file: energy, gradient (Hartree/Bohr) and atoms (positions converted Bohr -> Angstrom).
public struct OrcaEngrad: Sendable, Codable, Equatable {
    public var energy: Double
    public var gradient: [Vec3]
    public var molecule: Molecule

    public static func read(url: URL) throws -> OrcaEngrad { try parse(try readText(url)) }

    public static func parse(_ text: String) throws -> OrcaEngrad {
        func fail(_ m: String) -> MolIOError { .parse(format: "orca-engrad", line: nil, message: m) }
        // Sections are introduced by "# ..." comment lines; collect data lines per section.
        var sections: [[String]] = []
        var cur: [String] = []
        var inHeader = true
        for l in splitLines(text) {
            let s = l.trimmingCharacters(in: .whitespaces)
            if s.fastHasPrefix("#") {
                if !inHeader { if !cur.isEmpty { sections.append(cur); cur = [] }; inHeader = true }
                continue
            }
            if s.isEmpty { continue }
            inHeader = false
            cur.append(s)
        }
        if !cur.isEmpty { sections.append(cur) }
        guard sections.count >= 4, let n = Int(sections[0][0]), n > 0, n <= sections[2].count, let e = Double(sections[1][0]) else { throw fail("not an engrad file") }
        let g = sections[2].compactMap { parseFortranDouble($0) }
        guard g.count == 3 * n, sections[2].count == 3 * n else { throw fail("gradient has \(g.count) values, expected \(3 * n)") }
        guard sections[3].count == n else { throw fail("atom block has \(sections[3].count) rows, expected \(n)") }
        var atoms: [Atom] = []
        for (k, row) in sections[3].enumerated() {
            let t = tokens(row)
            guard t.count >= 4, let z = Int(t[0]), let x = Double(t[1]), let y = Double(t[2]), let w = Double(t[3]) else { throw fail("bad atom row '\(row)'") }
            atoms.append(Atom(id: k, atomicNumber: z, position: Vec3(x, y, w) * bohrToAngstrom))
        }
        var m = Molecule(atoms: atoms)
        m.perceiveBonds()
        let grad = (0..<n).map { Vec3(g[3 * $0], g[3 * $0 + 1], g[3 * $0 + 2]) }
        return OrcaEngrad(energy: e, gradient: grad, molecule: m)
    }
}
