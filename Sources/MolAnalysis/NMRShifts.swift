import Foundation
import MolCore

// Chemical shifts from computed shieldings: δ = σ_ref − σ per nucleus, reference shieldings (built-in tables per
// level of theory, generic approximate values, user values, or averaged from a reference calculation), grouping of
// equivalent nuclei (methyl rotation, topological equivalence), first-order multiplets from J couplings and the
// broadened spectrum. Program-neutral and UI-free so every front end can reuse it.

// MARK: - Nuclei

/// The NMR-active isotope VibeView uses for an element and its frequency ratio Ξ (% of the ¹H frequency in the
/// same field, IUPAC 2001 recommendations).
public struct NMRIsotope: Sendable, Equatable {
    public var element: Int
    /// Mass number, e.g. 13 for ¹³C.
    public var mass: Int
    /// Ξ in % (¹H = 100).
    public var xi: Double
    /// Natural abundance (fraction). Homonuclear couplings are only visible for abundant isotopes.
    public var abundance: Double
    /// Usual reference compound for δ = 0, e.g. "TMS".
    public var referenceCompound: String

    /// "¹³C"
    public var label: String { NMRIsotope.superscript(mass) + Elements.symbol(element) }

    /// Larmor frequency (MHz) of this nucleus on a spectrometer whose ¹H frequency is `protonMHz`.
    public func frequencyMHz(protonMHz: Double) -> Double { protonMHz * xi / 100 }

    static func superscript(_ n: Int) -> String {
        let map: [Character: Character] = ["0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹"]
        return String(String(n).map { map[$0] ?? $0 })
    }

    public static let table: [Int: NMRIsotope] = [
        1: .init(element: 1, mass: 1, xi: 100.0, abundance: 0.99985, referenceCompound: "TMS"),
        3: .init(element: 3, mass: 7, xi: 38.863797, abundance: 0.9241, referenceCompound: "LiCl (aq)"),
        5: .init(element: 5, mass: 11, xi: 32.083974, abundance: 0.801, referenceCompound: "BF₃·OEt₂"),
        6: .init(element: 6, mass: 13, xi: 25.145020, abundance: 0.0107, referenceCompound: "TMS"),
        7: .init(element: 7, mass: 15, xi: 10.136767, abundance: 0.00364, referenceCompound: "NH₃ (l)"),
        8: .init(element: 8, mass: 17, xi: 13.556457, abundance: 0.00038, referenceCompound: "H₂O"),
        9: .init(element: 9, mass: 19, xi: 94.094011, abundance: 1.0, referenceCompound: "CFCl₃"),
        14: .init(element: 14, mass: 29, xi: 19.867187, abundance: 0.0468, referenceCompound: "TMS"),
        15: .init(element: 15, mass: 31, xi: 40.480742, abundance: 1.0, referenceCompound: "H₃PO₄ (85 %)"),
        34: .init(element: 34, mass: 77, xi: 19.071513, abundance: 0.0763, referenceCompound: "Me₂Se"),
        50: .init(element: 50, mass: 119, xi: 37.290632, abundance: 0.0859, referenceCompound: "Me₄Sn"),
    ]

    /// The isotope for an element; spin-½ / common nuclei above, otherwise a placeholder with Ξ = 0 (no Hz
    /// conversion possible).
    public static func forElement(_ z: Int) -> NMRIsotope {
        table[z] ?? NMRIsotope(element: z, mass: Elements.isotopeMass(z), xi: 0, abundance: 0, referenceCompound: "")
    }
}

private extension Elements {
    /// Rounded standard atomic mass as a stand-in mass number for elements without a table entry.
    static func isotopeMass(_ z: Int) -> Int { Int(Elements.element(z).mass.rounded()) }
}

// MARK: - Reference shieldings

/// A set of reference shieldings σ_ref (ppm) per element, valid for one level of theory.
public struct NMRReferenceSet: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    /// Menu title, e.g. "B3LYP/def2-SVP (ORCA 6.1, computed)".
    public var title: String
    /// σ_ref by atomic number.
    public var values: [Int: Double]
    /// Provenance / caveats shown as a tooltip.
    public var note: String

    public init(id: String, title: String, values: [Int: Double], note: String) {
        self.id = id; self.title = title; self.values = values; self.note = note
    }

    public func shift(_ sigma: Double, element: Int) -> Double? { values[element].map { $0 - sigma } }

    /// Generic approximate values, used when nothing better is known. They are typical, not exact: σ_ref
    /// depends on the method and basis set by several ppm (¹³C: ≈ 182 with B3LYP/large basis … 189–192 with
    /// small Pople bases; ¹H: ≈ 31.6–32.2). For ¹⁵N, ¹⁹F, ³¹P and ²⁹Si the values are the experimental absolute
    /// shielding scale of the reference compound (NH₃ (l) 244.6, CFCl₃ 188.7, 85 % H₃PO₄ 328.4, TMS 29Si 368.5);
    /// DFT shieldings for those nuclei can differ from experiment by tens of ppm, so compute the reference at the
    /// same level or load one from a file whenever accuracy matters.
    public static let generic = NMRReferenceSet(
        id: "generic", title: "Generic (approximate)",
        values: [1: 31.8, 6: 184.0, 7: 244.6, 9: 188.7, 14: 368.5, 15: 328.4],
        note: "Typical values, not level-specific: ¹H 31.8, ¹³C 184.0 (DFT, triple-ζ), ¹⁵N 244.6 (NH₃ liq.), ¹⁹F 188.7 (CFCl₃), ²⁹Si 368.5 (TMS), ³¹P 328.4 (85 % H₃PO₄); experimental absolute scale for the heteronuclei. Expect errors of several ppm.")

    /// Reference shieldings computed with ORCA 6.1.1 for this project (gas phase, geometry optimised at the same
    /// level, GIAO, RIJCOSX default, TightSCF). TMS gives ¹H/¹³C/²⁹Si, CFCl₃ ¹⁹F, NH₃ ¹⁵N (gas-phase NH₃, so
    /// δ is on a gas-NH₃ scale, ≈ 20 ppm off the liquid-NH₃ scale), H₃PO₄ (isolated molecule) ³¹P. The ¹H/¹³C/¹⁹F/
    /// ²⁹Si values are the mean σ over the equivalent nuclei of the reference molecule.
    public static let computed: [NMRReferenceSet] = [
        NMRReferenceSet(id: "b3lyp-def2svp", title: "B3LYP/def2-SVP (computed)",
                        values: NMRReferenceTables.b3lypDef2SVP,
                        note: "Computed with ORCA 6.1.1: B3LYP/def2-SVP opt + NMR (GIAO), gas phase. TMS (¹H, ¹³C, ²⁹Si), CFCl₃ (¹⁹F), NH₃ gas (¹⁵N), H₃PO₄ (³¹P)."),
        NMRReferenceSet(id: "b3lyp-pcsseg1", title: "B3LYP/pcSseg-1 (computed)",
                        values: NMRReferenceTables.b3lypPcSseg1,
                        note: "Computed with ORCA 6.1.1: B3LYP/pcSseg-1 opt + NMR (GIAO), gas phase. TMS (¹H, ¹³C, ²⁹Si), CFCl₃ (¹⁹F), NH₃ gas (¹⁵N), H₃PO₄ (³¹P)."),
    ]

    /// Built-in sets: the computed tables, then the generic fallback.
    public static var builtIn: [NMRReferenceSet] { computed + [generic] }

    /// The built-in set that matches a level-of-theory label ("B3LYP/def2-SVP", case- and dash-insensitive),
    /// else the generic one.
    public static func bestMatch(levelOfTheory: String?) -> NMRReferenceSet {
        guard let lot = levelOfTheory else { return generic }
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "/" } }
        let n = norm(lot)
        for s in computed {
            let key = norm(s.title.components(separatedBy: " ").first ?? "")
            if n == key || n.hasPrefix(key) || n.hasSuffix(key) { return s }
        }
        return generic
    }

    /// Reference set from a calculation on the reference compound (e.g. TMS at the same level): the mean σ per
    /// element over all its nuclei.
    public static func fromCalculation(_ nmr: NMRData, title: String) -> NMRReferenceSet {
        var sum: [Int: (Double, Int)] = [:]
        for s in nmr.shieldings { let v = sum[s.element] ?? (0, 0); sum[s.element] = (v.0 + s.isotropic, v.1 + 1) }
        var values: [Int: Double] = [:]
        for (z, v) in sum where v.1 > 0 { values[z] = v.0 / Double(v.1) }
        let lot = nmr.levelOfTheory.map { " at \($0)" } ?? ""
        return NMRReferenceSet(id: "file:" + title, title: title, values: values,
                               note: "Mean shielding per element from \(title)\(lot).")
    }
}

/// Values for `NMRReferenceSet.computed` (filled from the ORCA runs documented in
/// Sources/MolChecks/TestData/io/orca/README-nmr.md).
enum NMRReferenceTables {
    static let b3lypDef2SVP: [Int: Double] = [1: 31.352, 6: 188.958, 7: 266.212, 9: 204.123, 14: 402.922, 15: 379.981]
    static let b3lypPcSseg1: [Int: Double] = [1: 31.500, 6: 180.112, 7: 263.261, 9: 157.579, 14: 337.707, 15: 294.370]
}

// MARK: - Equivalent nuclei

public enum NMREquivalence: String, Sendable, Codable, CaseIterable {
    /// Every nucleus on its own.
    case none
    /// Hydrogens of each freely rotating CH₃ (and NH₃⁺ / SiH₃ …) group averaged.
    case methyl
    /// Topologically equivalent atoms (same constitution environment) averaged; includes the methyl rule.
    case topological

    public var title: String {
        switch self { case .none: "None"; case .methyl: "Methyl groups"; case .topological: "Equivalent atoms" }
    }

    /// Bonds of the molecule, perceived from the coordinates when it has none.
    static func bonds(_ m: Molecule) -> Molecule {
        var mol = m
        if mol.bonds.isEmpty { mol.bonds = mol.perceivedBonds() }
        return mol
    }

    /// Groups of atom indices treated as one signal (every atom of `molecule` appears in exactly one group).
    public static func groups(_ molecule: Molecule, mode: NMREquivalence) -> [[Int]] {
        let n = molecule.atoms.count
        switch mode {
        case .none:
            return (0..<n).map { [$0] }
        case .methyl:
            let mol = bonds(molecule)
            var group = Array(0..<n)
            for g in methylGroups(mol) { for a in g { group[a] = g[0] } }
            return collect(group)
        case .topological:
            let classes = topologicalClasses(bonds(molecule))
            return collect(classes)
        }
    }

    /// Hydrogen triples on an atom bearing exactly three terminal H and one other neighbour (CH₃, NH₃⁺, SiH₃).
    public static func methylGroups(_ m: Molecule) -> [[Int]] {
        let adj = m.adjacency()
        var out: [[Int]] = []
        for (i, a) in m.atoms.enumerated() where a.atomicNumber > 1 {
            let hs = adj[i].filter { m.atoms[$0].atomicNumber == 1 && adj[$0].count == 1 }
            if hs.count == 3, adj[i].count == 4 { out.append(hs.sorted()) }
        }
        return out
    }

    /// Topological symmetry classes: iterative refinement of (element, degree, sorted neighbour classes) until
    /// stable, without tie breaking. Atoms with the same class are constitutionally equivalent (homotopic or
    /// enantiotopic; diastereotopic protons are also merged, a documented limitation of a 2-D criterion).
    public static func topologicalClasses(_ m: Molecule) -> [Int] {
        let n = m.atoms.count
        guard n > 0 else { return [] }
        let adj = m.adjacency()
        var order: [Int64: Int] = [:]
        for b in m.bonds { order[Int64(min(b.a, b.b)) << 32 | Int64(max(b.a, b.b))] = Int((b.order.rawValue * 2).rounded()) }
        func bo(_ i: Int, _ j: Int) -> Int { order[Int64(min(i, j)) << 32 | Int64(max(i, j))] ?? 2 }
        func dense(_ keys: [[Int]]) -> [Int] {
            let uniq = Array(Set(keys.map { $0 })).sorted { a, b in
                for t in 0..<min(a.count, b.count) where a[t] != b[t] { return a[t] < b[t] }
                return a.count < b.count
            }
            var idx: [[Int]: Int] = [:]
            for (k, u) in uniq.enumerated() { idx[u] = k }
            return keys.map { idx[$0]! }
        }
        var cls = dense((0..<n).map { [m.atoms[$0].atomicNumber, adj[$0].count, m.atoms[$0].formalChargeHint] })
        var count = Set(cls).count
        for _ in 0..<n {
            let keys = (0..<n).map { i in [cls[i]] + adj[i].map { cls[$0] * 16 + bo(i, $0) }.sorted() }
            let next = dense(keys)
            let c = Set(next).count
            cls = next
            if c == count { break }
            count = c
        }
        return cls
    }

    /// Groups from a per-atom key (atoms with the same key together), ordered by first atom.
    static func collect(_ key: [Int]) -> [[Int]] {
        var map: [Int: [Int]] = [:]
        var firsts: [Int] = []
        for (i, k) in key.enumerated() {
            if map[k] == nil { firsts.append(k) }
            map[k, default: []].append(i)
        }
        return firsts.map { map[$0]! }
    }
}

private extension Atom {
    /// Atoms carry partial charges only; formal charges are not stored, so this is a constant placeholder that keeps
    /// the invariant vector extensible.
    var formalChargeHint: Int { 0 }
}

// MARK: - Shift table

/// One row of the shift table: a nucleus, its σ and δ, and the signal (group) it belongs to.
public struct NMRShiftEntry: Sendable, Equatable {
    public var atomIndex: Int
    public var element: Int
    public var sigma: Double
    /// δ (ppm) of this nucleus alone; nil without a reference for its element.
    public var delta: Double?
    /// Index into `NMRShiftTable.signals`.
    public var signal: Int
}

/// One NMR signal: equivalent nuclei averaged.
public struct NMRSignal: Sendable, Equatable {
    public var element: Int
    public var atoms: [Int]
    public var sigma: Double
    public var delta: Double?
    /// Integration = number of nuclei.
    public var count: Int { atoms.count }
}

/// Shifts and signals for a calculation's shieldings.
public struct NMRShiftTable: Sendable, Equatable {
    public var entries: [NMRShiftEntry]
    public var signals: [NMRSignal]

    /// - Parameters:
    ///   - molecule: the geometry the shieldings belong to (bonds perceived when missing); used for grouping.
    ///   - reference: σ_ref per element (elements without one get δ = nil).
    ///   - equivalence: how nuclei are grouped into signals (only atoms of the same element are grouped).
    public init(shieldings: [NMRNucleusShielding], molecule: Molecule?, reference: [Int: Double],
                equivalence: NMREquivalence) {
        let byAtom = Dictionary(shieldings.map { ($0.atomIndex, $0) }, uniquingKeysWith: { _, b in b })
        var groups: [[Int]]
        if let m = molecule, equivalence != .none, shieldings.allSatisfy({ $0.atomIndex < m.atoms.count && m.atoms[$0.atomIndex].atomicNumber == $0.element }) {
            groups = NMREquivalence.groups(m, mode: equivalence).map { $0.filter { byAtom[$0] != nil } }.filter { !$0.isEmpty }
        } else {
            groups = shieldings.map { [$0.atomIndex] }
        }
        // Split any group that mixes elements (defensive) and order by element then first atom.
        var split: [[Int]] = []
        for g in groups {
            var byZ: [Int: [Int]] = [:]
            for a in g { byZ[byAtom[a]!.element, default: []].append(a) }
            for z in byZ.keys.sorted() { split.append(byZ[z]!) }
        }
        groups = split.sorted { (byAtom[$0[0]]!.element, $0[0]) < (byAtom[$1[0]]!.element, $1[0]) }
        var signals: [NMRSignal] = []
        var entries: [NMRShiftEntry] = []
        for g in groups {
            let z = byAtom[g[0]]!.element
            let sigma = g.map { byAtom[$0]!.isotropic }.reduce(0, +) / Double(g.count)
            let ref = reference[z]
            signals.append(NMRSignal(element: z, atoms: g, sigma: sigma, delta: ref.map { $0 - sigma }))
            for a in g {
                let s = byAtom[a]!
                entries.append(NMRShiftEntry(atomIndex: a, element: z, sigma: s.isotropic, delta: ref.map { $0 - s.isotropic },
                                             signal: signals.count - 1))
            }
        }
        entries.sort { $0.atomIndex < $1.atomIndex }
        self.entries = entries
        self.signals = signals
    }

    public func signals(element: Int) -> [Int] { signals.indices.filter { signals[$0].element == element } }

    /// Tab-separated table (Atom, Element, σ, δ, Signal, Equivalent atoms), 1-based atom numbers.
    public func tsv(separator: String = "\t") -> String {
        var lines = [["Atom", "Element", "Shielding (ppm)", "Shift (ppm)", "Signal shift (ppm)", "Equivalent atoms"].joined(separator: separator)]
        for e in entries {
            let s = signals[e.signal]
            let eq = s.atoms.map { "\($0 + 1)" }.joined(separator: " ")
            lines.append(["\(e.atomIndex + 1)", Elements.symbol(e.element), String(format: "%.4f", e.sigma),
                          e.delta.map { String(format: "%.4f", $0) } ?? "", s.delta.map { String(format: "%.4f", $0) } ?? "",
                          eq].joined(separator: separator))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

// MARK: - Spectrum

/// One line of a (possibly split) NMR spectrum.
public struct NMRLine: Sendable, Equatable {
    /// δ (ppm).
    public var delta: Double
    /// Intensity in nuclei (the lines of one multiplet sum to the signal's nucleus count).
    public var intensity: Double
    /// Index into `NMRShiftTable.signals`.
    public var signal: Int
    public init(delta: Double, intensity: Double, signal: Int) { self.delta = delta; self.intensity = intensity; self.signal = signal }
}

/// One coupling of a signal: `count` equivalent partner nuclei with the same J.
public struct NMRSplitting: Sendable, Equatable {
    /// Hz, with its sign.
    public var j: Double
    public var count: Int
    /// The partner: an index into `NMRShiftTable.signals`.
    public var partner: Int
}

/// A signal with its first-order pattern.
public struct NMRMultiplet: Sendable, Equatable {
    public var signal: Int
    /// Largest |J| first.
    public var splittings: [NMRSplitting]
    public var lines: [NMRLine]
    /// "s", "d", "t", "q", "dd", "dt" … , "m" for more than four different couplings.
    public var pattern: String
    /// |J| in Hz, one per letter of `pattern`, largest first.
    public var constants: [Double]
    /// "d, J = 7.2 Hz"
    public var label: String {
        constants.isEmpty || pattern == "m" ? pattern
            : pattern + ", J = " + constants.map { String(format: "%.1f", $0) }.joined(separator: ", ") + " Hz"
    }
}

public enum NMRSpectrum {
    /// Sticks for one element: one line per signal, or first-order multiplets when `couplings` are given.
    public static func lines(_ table: NMRShiftTable, element: Int, couplings: [NMRCoupling] = [], protonMHz: Double = 400,
                             minimumJ: Double = 0.5, molecule: Molecule? = nil, protonDecoupled: Bool = true) -> [NMRLine] {
        multiplets(table, element: element, couplings: couplings, protonMHz: protonMHz, minimumJ: minimumJ,
                   molecule: molecule, protonDecoupled: protonDecoupled).flatMap(\.lines)
    }

    /// First-order (weak coupling) patterns of the signals of one element: n equivalent partners with the same J give n + 1
    /// lines with binomial intensities, and several couplings multiply. Second-order effects (roofing, extra lines when
    /// Δν is not much larger than J, magnetic inequivalence within a signal) are not in it.
    /// - Parameters:
    ///   - couplings: J (Hz) between atoms. The partners are nuclei with spin ½ that nearly every molecule has (¹H, ¹⁹F, ³¹P):
    ///     couplings to rare isotopes (¹³C, ¹⁵N, ²⁹Si …) only give satellites. Couplings inside one signal don't show.
    ///   - protonDecoupled: nuclei other than ¹H are observed without their couplings to ¹H (the usual ¹³C{¹H} spectrum).
    ///   - protonMHz: spectrometer ¹H frequency, converts Hz to ppm with the nucleus' Ξ.
    ///   - minimumJ: |J| below this (Hz) is ignored.
    ///   - molecule: its bonds tell equivalent partners at different distances apart (ortho and meta H of a para-substituted
    ///     ring are one signal, but couple with their own J); J is averaged over partners the same number of bonds away.
    public static func multiplets(_ table: NMRShiftTable, element: Int, couplings: [NMRCoupling] = [], protonMHz: Double = 400,
                                  minimumJ: Double = 0.5, molecule: Molecule? = nil, protonDecoupled: Bool = true) -> [NMRMultiplet] {
        let idx = table.signals(element: element).filter { table.signals[$0].delta != nil }
        let mhz = NMRIsotope.forElement(element).frequencyMHz(protonMHz: protonMHz)
        func singlet(_ s: Int) -> NMRMultiplet {
            let g = table.signals[s]
            return NMRMultiplet(signal: s, splittings: [], lines: [NMRLine(delta: g.delta!, intensity: Double(g.count), signal: s)], pattern: "s", constants: [])
        }
        let partners = table.signals.indices.filter {
            let z = table.signals[$0].element
            return [1, 9, 15].contains(z) && !(z == 1 && element != 1 && protonDecoupled)
        }
        guard !couplings.isEmpty, mhz > 0, !partners.isEmpty else { return idx.map(singlet) }
        var jmap: [Int64: Double] = [:]
        for c in couplings { jmap[Int64(c.a) << 32 | Int64(c.b)] = c.j }
        func j(_ a: Int, _ b: Int) -> Double? { jmap[Int64(min(a, b)) << 32 | Int64(max(a, b))] }
        let adj = molecule.map { NMREquivalence.bonds($0).adjacency() }

        return idx.map { s in
            let sig = table.signals[s]
            let bondsAway = adj.map { a in Dictionary(uniqueKeysWithValues: sig.atoms.map { ($0, distances(from: $0, in: a)) }) }
            var splittings: [NMRSplitting] = []
            for t in partners where t != s {
                // Partners by their distance in bonds (0 without bonds): mean J, and how many of them one nucleus sees.
                var sums: [Int: (sum: Double, pairs: Int, all: Int)] = [:]
                for a in sig.atoms { for b in table.signals[t].atoms {
                    let away = bondsAway.flatMap { d in d[a].flatMap { $0.indices.contains(b) ? $0[b] : nil } } ?? 0
                    var v = sums[away] ?? (0, 0, 0)
                    v.all += 1
                    if let x = j(a, b) { v.sum += x; v.pairs += 1 }
                    sums[away] = v
                } }
                for away in sums.keys.sorted() {
                    let v = sums[away]!
                    guard v.pairs > 0, abs(v.sum / Double(v.pairs)) >= minimumJ else { continue }
                    let count = max(1, Int((Double(v.all) / Double(sig.count)).rounded()))
                    splittings.append(NMRSplitting(j: v.sum / Double(v.pairs), count: count, partner: t))
                }
            }
            guard !splittings.isEmpty else { return singlet(s) }
            splittings.sort { abs($0.j) > abs($1.j) }
            var pattern: [(Double, Double)] = [(0, 1)]   // offsets in Hz with relative weights
            for c in splittings {
                var next: [(Double, Double)] = []
                next.reserveCapacity(pattern.count * (c.count + 1))
                for (off, w) in pattern {
                    for m in 0...c.count {
                        next.append((off + (Double(m) - Double(c.count) / 2) * c.j, w * binomial(c.count, m) / pow(2, Double(c.count))))
                    }
                }
                pattern = merge(next)
            }
            let (name, constants) = describe(splittings)
            return NMRMultiplet(signal: s, splittings: splittings,
                                lines: pattern.map { NMRLine(delta: sig.delta! + $0.0 / mhz, intensity: $0.1 * Double(sig.count), signal: s) },
                                pattern: name, constants: constants)
        }
    }

    /// The pattern's name and constants. Couplings within 0.3 Hz of each other count as equal (a CH between two CH₃ groups
    /// with J = 6.8 and 6.9 Hz reads as a septet).
    static func describe(_ splittings: [NMRSplitting]) -> (String, [Double]) {
        var groups: [(sum: Double, count: Int)] = []
        for c in splittings {
            let j = abs(c.j)
            if let g = groups.last, abs(g.sum / Double(g.count) - j) <= 0.3 {
                groups[groups.count - 1] = (g.sum + j * Double(c.count), g.count + c.count)
            } else { groups.append((j * Double(c.count), c.count)) }
        }
        let names = ["d", "t", "q", "quint", "sext", "sept", "oct", "non"]
        let constants = groups.map { $0.sum / Double($0.count) }
        guard groups.count <= 4, groups.allSatisfy({ $0.count <= names.count }) else { return ("m", constants) }
        return (groups.map { names[$0.count - 1] }.joined(), constants)
    }

    /// Pairs of coupled signals of one element whose shift difference is less than ten times their J: their real pattern is
    /// not first order at this field.
    public static func stronglyCoupled(_ multiplets: [NMRMultiplet], in table: NMRShiftTable, element: Int, protonMHz: Double) -> [(a: Int, b: Int, ratio: Double)] {
        let mhz = NMRIsotope.forElement(element).frequencyMHz(protonMHz: protonMHz)
        var out: [(a: Int, b: Int, ratio: Double)] = []
        for m in multiplets {
            for c in m.splittings where c.partner > m.signal && table.signals[c.partner].element == element {
                guard let x = table.signals[m.signal].delta, let y = table.signals[c.partner].delta else { continue }
                let ratio = abs(x - y) * mhz / abs(c.j)
                if ratio < 10, !out.contains(where: { $0.a == m.signal && $0.b == c.partner }) { out.append((m.signal, c.partner, ratio)) }
            }
        }
        return out
    }

    /// Number of bonds from `start` to every atom (−1: not connected).
    static func distances(from start: Int, in adj: [[Int]]) -> [Int] {
        var d = [Int](repeating: -1, count: adj.count)
        guard adj.indices.contains(start) else { return d }
        d[start] = 0
        var front = [start]
        while !front.isEmpty {
            var next: [Int] = []
            for i in front { for j in adj[i] where d[j] < 0 { d[j] = d[i] + 1; next.append(j) } }
            front = next
        }
        return d
    }

    /// Lorentzian curve (peak-height normalised per line, so with equal widths the area is proportional to the
    /// intensity) on `count` points over `range` (ppm).
    public static func curve(_ lines: [NMRLine], fwhm: Double, range: ClosedRange<Double>, count: Int = 2000) -> [SpectrumPoint] {
        let n = max(2, count)
        let step = (range.upperBound - range.lowerBound) / Double(n - 1)
        let g = max(fwhm, 1e-6) / 2
        let g2 = g * g
        var ys = [Double](repeating: 0, count: n)
        for l in lines {
            // only evaluate where the line contributes > 1e-5 of its height (limited before Int(…), which traps far outside)
            let reach = g * 300
            let lo = Int(max(0, min(Double(n), ((l.delta - reach) - range.lowerBound) / step)))
            let hi = min(n - 1, Int(max(-2, min(Double(n), ((l.delta + reach) - range.lowerBound) / step))) + 1)
            guard lo <= hi else { continue }
            for i in lo...hi {
                let d = range.lowerBound + Double(i) * step - l.delta
                ys[i] += l.intensity * g2 / (d * d + g2)
            }
        }
        return (0..<n).map { SpectrumPoint(x: range.lowerBound + Double($0) * step, y: ys[$0]) }
    }

    /// Default display window (ppm) for an element: the usual chemical-shift range, widened to include all lines.
    public static func defaultRange(element: Int, lines: [NMRLine]) -> ClosedRange<Double> {
        var lo: Double, hi: Double
        let ds = lines.map(\.delta).filter(\.isFinite)
        switch element {
        case 1: lo = -1; hi = 13
        case 6: lo = -10; hi = 230
        case 9: lo = -250; hi = 50
        case 15: lo = -200; hi = 250
        default:
            lo = (ds.min() ?? 0); hi = (ds.max() ?? 10)
            let pad = max(5, (hi - lo) * 0.1)
            lo -= pad; hi += pad
        }
        if let mn = ds.min(), mn < lo { lo = mn - (hi - lo) * 0.05 }
        if let mx = ds.max(), mx > hi { hi = mx + (hi - lo) * 0.05 }
        return lo...hi
    }

    static func binomial(_ n: Int, _ k: Int) -> Double {
        var r = 1.0
        if k < 0 || k > n { return 0 }
        for i in 0..<min(k, n - k) { r = r * Double(n - i) / Double(i + 1) }
        return r
    }

    /// Merges lines closer than 0.01 Hz (far below any line width) at their mean position, which also keeps the number of
    /// lines of a signal with many couplings small.
    static func merge(_ p: [(Double, Double)]) -> [(Double, Double)] {
        let s = p.sorted { $0.0 < $1.0 }
        var out: [(Double, Double)] = []
        for x in s {
            if let l = out.last, abs(l.0 - x.0) < 0.01 {
                let w = l.1 + x.1
                out[out.count - 1] = (w > 0 ? (l.0 * l.1 + x.0 * x.1) / w : l.0, w)
            } else { out.append(x) }
        }
        return out
    }
}

// MARK: - Bridge to the older SpectrumBuilder API

extension NMRShielding {
    public init(_ s: NMRNucleusShielding) { self.init(atomIndex: s.atomIndex, element: s.element, isotropic: s.isotropic) }
}
