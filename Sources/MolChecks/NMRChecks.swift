import Foundation
import MolCore
import MolIO
import MolAnalysis

// NMR: parsing of shieldings / couplings (Gaussian, ORCA), shifts, equivalence grouping, multiplets, Codable.
// Fixtures: TestData/io/orca/{methanol_nmr,ethanol_nmr_sscc,tms_nmr}.out (real ORCA 6.1.1, trimmed) and
// TestData/io/gaussian/ethanol_nmr_spinspin.log (real Gaussian 03 output, trimmed); see the README files there.

fileprivate func nmrLoad(_ path: String) throws -> CalculationResult {
    let f = try MolecularFileLoader.load(url: testDataURL(path))
    guard let r = f.result else { throw CheckFailure(description: "no result in \(path)") }
    return r
}

fileprivate func hasGroup(_ groups: [[Int]], _ g: [Int]) -> Bool { groups.contains { Set($0) == Set(g) } }

extension Checks {
    static let nmr: [Check] = [
        Check("io.nmr.gaussian.shieldings") {
            let r = try nmrLoad("io/gaussian/ethanol_nmr_spinspin.log")
            guard let n = r.nmr else { throw CheckFailure(description: "no NMR data") }
            try expect(n.shieldings.count == 9, "count \(n.shieldings.count)")
            try expect(n.shieldings.map(\.element) == [6, 6, 8, 1, 1, 1, 1, 1, 1])
            try expect(n.shieldings.map(\.atomIndex) == Array(0..<9))
            try expectClose(n.shieldings[0].isotropic, 182.9692)
            try expectClose(n.shieldings[0].anisotropy ?? 0, 23.5352)
            try expectClose(n.shieldings[8].isotropic, 31.6950)
            try expect(n.method == "GIAO", "method \(n.method ?? "nil")")
            try expect(r.steps.last?.atoms.count == 9)
        },
        Check("io.nmr.gaussian.couplings") {
            let r = try nmrLoad("io/gaussian/ethanol_nmr_spinspin.log")
            guard let n = r.nmr else { throw CheckFailure(description: "no NMR data") }
            try expect(n.couplings.count == 36, "count \(n.couplings.count)")      // 9·8/2, both column blocks
            try expectClose(n.coupling(0, 1) ?? 0, 72.5506, tol: 1e-3)
            try expectClose(n.coupling(3, 0) ?? 0, 151.299, tol: 1e-3)
            try expectClose(n.coupling(7, 8) ?? 0, 0.500197, tol: 1e-5)        // second block (columns 6-9)
            try expectClose(n.coupling(5, 6) ?? 0, 12.7274, tol: 1e-3)
            try expect(n.couplings.allSatisfy { $0.a < $0.b })
        },
        Check("io.nmr.gaussian.lastBlockWins") {
            var text = try readText(testDataURL("io/gaussian/ethanol_nmr_spinspin.log"))
            let extra = """
             SCF GIAO Magnetic shielding tensor (ppm):
              1  C    Isotropic =   100.0000   Anisotropy =    1.0000
              2  C    Isotropic =   101.0000   Anisotropy =    2.0000

            """
            text = text.replacingOccurrences(of: " Normal termination", with: extra + " Normal termination")
            let n = try GaussianLog.parse(text).result.nmr
            try expect(n?.shieldings.count == 2, "count \(n?.shieldings.count ?? -1)")
            try expectClose(n?.shieldings[1].isotropic ?? 0, 101)
            try expect(n?.couplings.count == 36)
        },
        Check("io.nmr.orca.shieldings") {
            let r = try nmrLoad("io/orca/methanol_nmr.out")
            guard let n = r.nmr else { throw CheckFailure(description: "no NMR data") }
            try expect(n.shieldings.count == 6)
            try expect(n.shieldings.map(\.element) == [6, 8, 1, 1, 1, 1])
            try expectClose(n.shieldings[0].isotropic, 139.524)
            try expectClose(n.shieldings[1].anisotropy ?? 0, 95.225)
            try expect(n.couplings.isEmpty)
            try expect(n.levelOfTheory == "B3LYP/def2-SVP", "level \(n.levelOfTheory ?? "nil")")
            try expect(r.steps.last?.atoms.count == 6)
        },
        Check("io.nmr.orca.sscc") {
            let r = try nmrLoad("io/orca/ethanol_nmr_sscc.out")
            guard let n = r.nmr else { throw CheckFailure(description: "no NMR data") }
            try expect(n.shieldings.count == 9)
            // couplings among C0, C1, H3…H8 (O2 not requested): 8·7/2 pairs
            try expect(n.couplings.count == 28, "count \(n.couplings.count)")
            try expectClose(n.coupling(0, 1) ?? 0, 98.862)
            try expectClose(n.coupling(3, 4) ?? 0, -11.679)
            try expectClose(n.coupling(7, 8) ?? 0, 0.393)                      // second column block
            try expect(n.coupling(2, 3) == nil)
        },
        Check("io.nmr.orca.ssccPairs") {
            // Without the summary matrix the per-pair "J[a,b](Total) … iso=" lines are used.
            let text = try readText(testDataURL("io/orca/ethanol_nmr_sscc.out"))
            let cut = text.components(separatedBy: "SUMMARY OF ISOTROPIC COUPLING CONSTANTS")[0]
                + "\n                             ****ORCA TERMINATED NORMALLY****\n"
            guard let n = try OrcaOutput.parse(cut).result.nmr else { throw CheckFailure(description: "no NMR data") }
            try expect(n.couplings.count == 2, "count \(n.couplings.count)")
            try expectClose(n.coupling(0, 1) ?? 0, 98.862)
            try expectClose(n.coupling(0, 3) ?? 0, 167.208)
        },
        Check("io.nmr.codable") {
            let r = try nmrLoad("io/orca/ethanol_nmr_sscc.out")
            let data = try JSONEncoder().encode(r)
            let back = try JSONDecoder().decode(CalculationResult.self, from: data)
            try expect(back == r && back.nmr != nil && back.nmr == r.nmr)
            // A result saved before the field existed still decodes (nmr = nil).
            var old = r
            old.nmr = nil
            var obj = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(old)) as! [String: Any]
            obj.removeValue(forKey: "nmr")
            let legacy = try JSONDecoder().decode(CalculationResult.self, from: try JSONSerialization.data(withJSONObject: obj))
            try expect(legacy.nmr == nil && legacy.steps == old.steps)
        },
        Check("analysis.nmr.reference.fromFile") {
            // The built-in B3LYP/def2-SVP table is the mean σ of the checked-in TMS / reference runs.
            let tms = try nmrLoad("io/orca/tms_nmr.out")
            guard let n = tms.nmr else { throw CheckFailure(description: "no NMR data") }
            try expect(n.shieldings.count == 17)
            let ref = NMRReferenceSet.fromCalculation(n, title: "TMS")
            let table = NMRReferenceSet.computed.first { $0.id == "b3lyp-def2svp" }!
            for z in [1, 6, 14] { try expectClose(ref.values[z] ?? 0, table.values[z] ?? -1, tol: 0.006) }
            try expect(NMRReferenceSet.bestMatch(levelOfTheory: n.levelOfTheory).id == "b3lyp-def2svp", "\(n.levelOfTheory ?? "nil")")
            try expect(NMRReferenceSet.bestMatch(levelOfTheory: "B3LYP/pcSseg-1").id == "b3lyp-pcsseg1")
            try expect(NMRReferenceSet.bestMatch(levelOfTheory: "PBE0/def2-TZVP").id == "generic")
            for s in NMRReferenceSet.builtIn { for (_, v) in s.values { try expect(v > 0, "\(s.id) has an unset value") } }
        },
        Check("analysis.nmr.equivalence") {
            let r = try nmrLoad("io/orca/ethanol_nmr_sscc.out")
            let m = r.steps.last!
            let topo = NMREquivalence.groups(m, mode: .topological)
            try expect(hasGroup(topo, [3, 4, 5]) && hasGroup(topo, [6, 7]) && hasGroup(topo, [8]) && hasGroup(topo, [0]), "\(topo)")
            let methyl = NMREquivalence.groups(m, mode: .methyl)
            try expect(hasGroup(methyl, [3, 4, 5]) && hasGroup(methyl, [6]) && hasGroup(methyl, [7]), "\(methyl)")
            try expect(NMREquivalence.groups(m, mode: .none).count == 9)
            // Gaussian ethanol (different atom order: 4,5,6 methyl H; 7,8 CH2 H) and the methanol fixture
            let g = try nmrLoad("io/gaussian/ethanol_nmr_spinspin.log").steps.last!
            try expect(hasGroup(NMREquivalence.groups(g, mode: .topological), [3, 4, 5]))
            let meoh = try nmrLoad("io/orca/methanol_nmr.out").steps.last!
            try expect(hasGroup(NMREquivalence.groups(meoh, mode: .topological), [2, 3, 4]))
        },
        Check("analysis.nmr.shifts.ethanol") {
            let r = try nmrLoad("io/orca/ethanol_nmr_sscc.out")
            let ref = NMRReferenceSet.bestMatch(levelOfTheory: r.nmr?.levelOfTheory)
            try expect(ref.id == "b3lyp-def2svp")
            let t = NMRShiftTable(shieldings: r.nmr!.shieldings, molecule: r.steps.last, reference: ref.values, equivalence: .topological)
            let h = t.signals(element: 1).map { t.signals[$0] }
            try expect(h.map(\.count).sorted() == [1, 2, 3], "\(h.map(\.count))")
            let ch3 = h.first { $0.count == 3 }!.delta!, ch2 = h.first { $0.count == 2 }!.delta!, oh = h.first { $0.count == 1 }!.delta!
            try expect(ch2 > ch3 && ch3 > oh, "CH2 \(ch2) CH3 \(ch3) OH \(oh)")
            try expect(ch2 > 2.5 && ch2 < 5 && ch3 > 0.5 && ch3 < 2.5, "CH2 \(ch2) CH3 \(ch3)")
            let c = t.signals(element: 6).map { t.signals[$0].delta! }.sorted()
            try expect(c.count == 2 && c[0] > 10 && c[0] < 30 && c[1] > 50 && c[1] < 70, "13C \(c)")
            // methanol: CH3 1H between 2.5 and 4.5 ppm, 13C 40–60
            let mr = try nmrLoad("io/orca/methanol_nmr.out")
            let mt = NMRShiftTable(shieldings: mr.nmr!.shieldings, molecule: mr.steps.last, reference: ref.values, equivalence: .topological)
            let me = mt.signals(element: 1).map { mt.signals[$0] }.first { $0.count == 3 }!.delta!
            try expect(me > 2.5 && me < 4.5, "MeOH CH3 \(me)")
            let mc = mt.signals(element: 6).map { mt.signals[$0].delta! }
            try expect(mc.count == 1 && mc[0] > 40 && mc[0] < 60, "MeOH 13C \(mc)")
            // TSV: header + one row per nucleus
            try expect(t.tsv().split(separator: "\n").count == 10)
            // without a reference for an element its δ is nil
            let noRef = NMRShiftTable(shieldings: r.nmr!.shieldings, molecule: r.steps.last, reference: [1: 31.8], equivalence: .none)
            try expect(noRef.entries.first { $0.element == 6 }?.delta == nil && noRef.entries.first { $0.element == 1 }?.delta != nil)
        },
        Check("analysis.nmr.multiplets") {
            let r = try nmrLoad("io/orca/ethanol_nmr_sscc.out")
            let n = r.nmr!
            let ref = NMRReferenceSet.bestMatch(levelOfTheory: n.levelOfTheory)
            let t = NMRShiftTable(shieldings: n.shieldings, molecule: r.steps.last, reference: ref.values, equivalence: .topological)
            let plain = NMRSpectrum.lines(t, element: 1)
            try expect(plain.count == 3)
            let lines = NMRSpectrum.lines(t, element: 1, couplings: n.couplings, protonMHz: 400)
            func sig(_ count: Int) -> Int { t.signals.indices.first { t.signals[$0].element == 1 && t.signals[$0].count == count }! }
            let ch3 = lines.filter { $0.signal == sig(3) }, ch2 = lines.filter { $0.signal == sig(2) }
            try expect(ch3.count == 3, "CH3 lines \(ch3.count)")                // triplet (OH coupling < 0.5 Hz)
            try expect(ch2.count == 4, "CH2 lines \(ch2.count)")                // quartet
            try expectClose(ch3.map(\.intensity).reduce(0, +), 3, tol: 1e-9)
            try expectClose(ch2.map(\.intensity).reduce(0, +), 2, tol: 1e-9)
            let w = ch3.sorted { $0.delta < $1.delta }.map { $0.intensity / 3 }
            try expectClose(w[0], 0.25, tol: 1e-9); try expectClose(w[1], 0.5, tol: 1e-9)
            // splitting = mean 3J(CH3,CH2) in ppm at 400 MHz
            var s = 0.0
            for a in [3, 4, 5] { for b in [6, 7] { s += n.coupling(a, b)! } }
            let spacing = ch3.map(\.delta).max()! - ch3.map(\.delta).min()!
            try expectClose(spacing, 2 * abs(s / 6) / 400, tol: 1e-9)
            // curve: a single isolated line peaks at its intensity
            let one = [NMRLine(delta: 2, intensity: 3, signal: 0)]
            // Shifts that can't be: a shielding that was not a number, or one far outside any scale.
            let odd = one + [NMRLine(delta: .nan, intensity: 1, signal: 0), NMRLine(delta: 1e300, intensity: 1, signal: 0), NMRLine(delta: -.infinity, intensity: 1, signal: 0)]
            try expect(NMRSpectrum.curve(odd, fwhm: 0.01, range: 1...3, count: 500).count == 500, "curve with odd shifts")
            let window = NMRSpectrum.defaultRange(element: 1, lines: one + [NMRLine(delta: .nan, intensity: 1, signal: 0)])
            try expect(window.lowerBound >= -2 && window.upperBound <= 14, "\(window)")
            let pts = NMRSpectrum.curve(one, fwhm: 0.01, range: 1...3, count: 2001)
            try expectClose(pts.map(\.y).max()!, 3, tol: 1e-6)
            // ¹³C–¹³C couplings are not seen at natural abundance (1.1 %): the carbons stay singlets.
            let c = NMRSpectrum.lines(t, element: 6, couplings: n.couplings, protonMHz: 400)
            try expect(c.count == 2, "13C lines \(c.count)")
        },
    ]
}
