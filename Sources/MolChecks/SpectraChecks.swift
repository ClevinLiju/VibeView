import Foundation
import MolCore
import MolIO
import MolBuild
@testable import MolAnalysis

// Circular dichroism (ECD, VCD), first-order multiplets and conformer averages.
// Fixtures: TestData/io/gaussian/synthetic_vcd_ecd_nmr_{1,2,3}.log, three rotamers of one enantiomer of but-3-yn-2-ol
// with made-up numbers in the layout of Gaussian 09 (freq=VCD, td, nmr=(giao,spinspin); see README-spectra.md there).
// The ORCA tables are put into checked-in outputs in the layout of ORCA 5 and ORCA 6/7.

private func butynol(_ k: Int) throws -> CalculationResult {
    guard let r = try MolecularFileLoader.load(url: testDataURL("io/gaussian/synthetic_vcd_ecd_nmr_\(k).log")).result else {
        throw CheckFailure(description: "no result in butynol \(k)")
    }
    return r
}

private func bonded(_ m: Molecule) -> Molecule {
    var m = m
    if m.bonds.isEmpty { m.perceiveBonds() }
    return m
}

private func area(_ p: [SpectrumPoint], _ f: (SpectrumPoint) -> Double) -> Double {
    var a = 0.0
    for i in 1..<p.count { a += 0.5 * (f(p[i]) + f(p[i - 1])) * (p[i].x - p[i - 1].x) }
    return a
}

/// δ values and couplings of a made-up spin system: every signal is one element with `count` atoms.
private func spins(_ signals: [(z: Int, delta: Double, count: Int)], _ j: [(Int, Int, Double)]) -> (NMRShiftTable, [NMRCoupling]) {
    var sh: [NMRNucleusShielding] = [], owner: [[Int]] = []
    for s in signals {
        owner.append((0..<s.count).map { sh.count + $0 })
        for _ in 0..<s.count { sh.append(NMRNucleusShielding(atomIndex: sh.count, element: s.z, isotropic: -s.delta)) }
    }
    var t = NMRShiftTable(shieldings: sh, molecule: nil, reference: [1: 0, 6: 0, 9: 0, 15: 0], equivalence: .none)
    t.signals = zip(signals, owner).map { s, a in NMRSignal(element: s.z, atoms: a, sigma: -s.delta, delta: s.delta) }
    var c: [NMRCoupling] = []
    for (a, b, v) in j { for x in owner[a] { for y in owner[b] { c.append(NMRCoupling(a: x, b: y, j: v)) } } }
    return (t, c)
}

extension Checks {
    static let spectra: [Check] = [
        Check("io.cd.gaussian.rotatoryStrengths", check_io_cd_gaussian_rotatoryStrengths),
        Check("io.cd.gaussian.vcd", check_io_cd_gaussian_vcd),
        Check("io.cd.orca", check_io_cd_orca),
        Check("io.cd.orca.vcd", check_io_cd_orca_vcd),
        Check("io.orca.rootExcitation", check_io_orca_rootExcitation),
        Check("analysis.cd.ecdArea", check_analysis_cd_ecdArea),
        Check("analysis.cd.vcd", check_analysis_cd_vcd),
        Check("analysis.nmr.patterns", check_analysis_nmr_patterns),
        Check("analysis.nmr.butynol", check_analysis_nmr_butynol),
        Check("analysis.ensemble.populations", check_analysis_ensemble_populations),
        Check("analysis.ensemble.sameMolecule", check_analysis_ensemble_sameMolecule),
        Check("analysis.ensemble.averages", check_analysis_ensemble_averages),
    ]

    private static func check_io_cd_gaussian_rotatoryStrengths() throws {
        let s = try butynol(2).excitedStates
        try expect(s.count == 8, "\(s.count) states")
        for (k, r) in [-0.09, 0.11, -0.12, 0.55, -7.25, -38.5, 41.25, -53.5].enumerated() {
            try expectClose(s[k].rotatoryLength ?? .nan, r, tol: 1e-9)
        }
        // #P-style tensor blocks stand between the velocity rows: every state still gets its own value.
        try expect(s.allSatisfy { $0.rotatoryVelocity != nil })
        try expectClose(try butynol(1).excitedStates[0].rotatoryVelocity ?? .nan, -0.0640, tol: 1e-9)
        try expectClose(try butynol(1).excitedStates[1].rotatoryVelocity ?? .nan, -0.2210, tol: 1e-9)
        try expectClose(s[5].energyEV, 14.3, tol: 1e-9)
    }

    private static func check_io_cd_gaussian_vcd() throws {
        let m = try butynol(2).normalModes
        try expect(m.count == 27, "\(m.count) modes")
        try expect(m.allSatisfy { $0.rotationalStrength != nil })
        for (k, r) in [(0, -1.25), (1, -2.75), (2, 14.5), (3, -4.3011), (26, -6.4490)] {
            try expectClose(m[k].rotationalStrength ?? .nan, r, tol: 1e-9)
        }
        // A frequency job without VCD has none.
        let plain = try MolecularFileLoader.load(url: testDataURL("io/gaussian/water_optfreq_td.log")).result
        try expect(plain?.normalModes.isEmpty == false && plain?.normalModes.allSatisfy { $0.rotationalStrength == nil } == true)
        try expect(plain?.excitedStates.allSatisfy { $0.rotatoryLength == nil } == true)
    }

    private static func check_io_cd_orca() throws {
        // ORCA 6 and 7: two tables, "0-1A -> 1-1A" labels.
        var text = try readText(testDataURL("io/orca/h2co_tddft.out"))
        func put(_ title: String, _ r: [String]) {
            var lines = text.components(separatedBy: "\n")
            let at = lines.firstIndex { $0.contains(title) }!
            for (n, v) in r.enumerated() {
                let k = lines[at...].firstIndex { $0.contains("->  \(n + 1)-1A") }!
                var f = lines[k].components(separatedBy: "  ")
                let c = f.indices.filter { !f[$0].trimmingCharacters(in: .whitespaces).isEmpty }[6]   // 0-1A, ->, 1-1A, eV, cm⁻¹, nm, R
                f[c] = v
                lines[k] = f.joined(separator: "  ")
            }
            text = lines.joined(separator: "\n")
        }
        put("CD SPECTRUM VIA TRANSITION ELECTRIC", ["-3.33296", "-36.21516", "7.63677"])
        put("CD SPECTRUM VIA TRANSITION VELOCITY", ["-2.15383", "-39.76443", "8.84639"])
        let s = try OrcaOutput.parse(text).result.excitedStates
        try expect(s.map { $0.rotatoryLength ?? .nan } == [-3.33296, -36.21516, 7.63677], "\(s.map { $0.rotatoryLength })")
        try expect(s.map { $0.rotatoryVelocity ?? .nan } == [-2.15383, -39.76443, 8.84639], "\(s.map { $0.rotatoryVelocity })")

        // ORCA 5 and earlier: one table in the length gauge; spin-forbidden rows have no value.
        let head = text.components(separatedBy: "\n")
        let from = head.firstIndex { $0.contains("CD SPECTRUM VIA TRANSITION ELECTRIC") }! - 1
        let to = head.firstIndex { $0.contains("Total run time:") }!
        let old = """
        -------------------------------------------------------------------
                                     CD SPECTRUM
        -------------------------------------------------------------------
        State  Energy     Wavelength     R         MX        MY        MZ
               (cm-1)       (nm)     (1e40*cgs)   (au)      (au)      (au)
        -------------------------------------------------------------------
           1   32419.7    308.5     -3.33296  -0.00000   0.00000   0.00002
           2   66445.8    150.5 spin forbidden
           3   73788.2    135.5      7.63677  -0.00000   0.00000   0.00555

        """
        let five = (head[..<from] + old.components(separatedBy: "\n") + head[to...]).joined(separator: "\n")
        let f = try OrcaOutput.parse(five).result.excitedStates
        try expect(f.count == 3 && f[0].rotatoryLength == -3.33296 && f[1].rotatoryLength == nil && f[2].rotatoryLength == 7.63677,
                   "\(f.map { $0.rotatoryLength })")
        try expect(f.allSatisfy { $0.rotatoryVelocity == nil })
    }

    private static func check_io_cd_orca_vcd() throws {
        let text = try readText(testDataURL("io/orca/water_optfreq.out"))
        let table = """

        -------------------------
        VCD SPECTRUM CALCULATION
        -------------------------

        Calculating the atomic axial tensor (analytic) ... done ( 0.009 sec)

        ---------------------------------
         Mode   Freq    VCD-Intensity
               (1/cm) (1E-44*esu^2*cm^2)
        ---------------------------------
            6  2169.8          3.03
            7  4139.6        -13.31
            8  4390.7         -4.92

        """
        let at = text.range(of: "****ORCA TERMINATED NORMALLY****")!.lowerBound
        let line = text[..<at].lastIndex(of: "\n")!
        let r = try OrcaOutput.parse(String(text[..<line]) + "\n" + table + String(text[line...])).result
        try expect(r.normalModes.count == 3, "\(r.normalModes.count)")
        try expect(r.normalModes.map { $0.rotationalStrength ?? .nan } == [3.03, -13.31, -4.92], "\(r.normalModes.map { $0.rotationalStrength })")
    }

    private static func check_io_orca_rootExcitation() throws {
        // ORCA's final energy of a TD-DFT job is that of root 1: E(SCF) = −114.356023036 Eh.
        let x = try OrcaOutput.parse(try readText(testDataURL("io/orca/h2co_tddft.out"))).result.extras
        try expectClose(x?.excitationInFinalEnergy ?? .nan, 0.147715178, tol: 1e-12)
        try expectClose((x?.finalEnergy ?? .nan) - (x?.excitationInFinalEnergy ?? .nan), -114.356023036, tol: 1e-8)
        let plain = try OrcaOutput.parse(try readText(testDataURL("io/orca/water_optfreq.out"))).result.extras
        try expect(plain?.finalEnergy != nil && plain?.excitationInFinalEnergy == nil)
    }

    private static func check_analysis_cd_ecdArea() throws {
        // R = 22.97e-40 cgs · ∫Δε(E)/E dE for a narrow band, whatever the line shape.
        let s = ExcitedState(energyEV: 5, wavelengthNM: 247.97, oscillatorStrength: 0)
        let sp = SpectrumBuilder.ecd(states: [s], rotatoryStrengths: [40], fwhmEV: 0.05, axis: .energyEV, range: 4.5...5.5, pointCount: 20001)
        try expectClose(22.9647 * area(sp.points) { $0.y / $0.x }, 40, tol: 0.01)
        // The usual working formula with the 1/e half-width: Δε(max) = E·R/(22.97·√π·σ).
        let sigma = 0.05 / (2 * log(2.0).squareRoot())
        try expectClose(sp.points.map(\.y).max()!, 5 * 40 / (22.9647 * Double.pi.squareRoot() * sigma), tol: 0.01)
        // Shifting by −0.3 eV moves the band and keeps ∫Δε/E.
        let moved = SpectrumBuilder.shifted([s], by: -0.3)
        try expectClose(moved[0].energyEV, 4.7, tol: 1e-12); try expectClose(moved[0].wavelengthNM, 1239.841984 / 4.7, tol: 1e-4)
        let sm = SpectrumBuilder.ecd(states: moved, rotatoryStrengths: [40], fwhmEV: 0.05, axis: .energyEV, range: 4.2...5.2, pointCount: 20001)
        try expectClose(22.9647 * area(sm.points) { $0.y / $0.x }, 40, tol: 0.01)
    }

    private static func check_analysis_cd_vcd() throws {
        // Methyloxirane-like band: R = −42e-44 at 976.9 cm⁻¹, Lorentzian of 20 cm⁻¹:
        // Δε(max) = 976.9·(−42e-44)/2.29647e-39 · 2/(π·20) = −5.687e-3 L mol⁻¹ cm⁻¹.
        var m = NormalMode(frequency: 976.9, irIntensity: 1, ramanActivity: nil, symmetry: nil, displacements: [])
        m.rotationalStrength = -42
        let l = SpectrumBuilder.vcd(modes: [m], profile: .lorentzian(fwhm: 20), range: 876.9...1076.9, pointCount: 20001)
        try expectClose(l.points.map(\.y).min()!, -5.687, tol: 0.002)
        try expectClose(l.sticks[0].height, -5.687, tol: 0.002)
        try expect(l.xAxisReversed && l.yLabel == "Δε (10⁻³ L mol⁻¹ cm⁻¹)")
        // R = k·∫Δε/ν dν
        let g = SpectrumBuilder.vcd(modes: [m], profile: .gaussian(fwhm: 6), range: 926.9...1026.9, pointCount: 20001)
        try expectClose(2.29647e-39 * area(g.points) { $0.y * 1e-3 / $0.x } * 1e44, -42, tol: 0.01)
        // The mirror image has the opposite spectrum; scaling moves the band.
        let e = SpectrumBuilder.vcd(modes: [m], profile: .lorentzian(fwhm: 20), range: 876.9...1076.9, pointCount: 20001, enantiomer: true)
        try expect(zip(l.points, e.points).allSatisfy { $0.y == -$1.y } && e.sticks[0].height == -l.sticks[0].height)
        try expectClose(SpectrumBuilder.vcd(modes: [m], scale: 0.97, profile: .lorentzian(fwhm: 20)).sticks[0].x, 947.593, tol: 1e-6)
    }

    private static func check_analysis_nmr_patterns() throws {
        func one(_ s: [(z: Int, delta: Double, count: Int)], _ j: [(Int, Int, Double)], element: Int = 1) -> NMRMultiplet {
            let (t, c) = spins(s, j)
            return NMRSpectrum.multiplets(t, element: element, couplings: c, protonMHz: 400)[0]
        }
        let d = one([(1, 5, 1), (1, 1, 1)], [(0, 1, 7.24)])
        try expect(d.label == "d, J = 7.2 Hz", d.label)
        try expectClose(abs(d.lines[0].delta - d.lines[1].delta), 7.24 / 400, tol: 1e-12)
        // CH between two CH₃ with almost the same J: a septet, 1:6:15:20:15:6:1.
        let sept = one([(1, 4, 1), (1, 1.2, 3), (1, 1.1, 3)], [(0, 1, 6.9), (0, 2, 6.8)])
        try expect(sept.pattern == "sept", sept.pattern)
        let i7 = one([(1, 4, 1), (1, 1.2, 6)], [(0, 1, 6.9)]).lines.map(\.intensity)
        try expect(i7.count == 7)
        for (x, b) in zip(i7, [1, 6, 15, 20, 15, 6, 1]) { try expectClose(x, Double(b) / 64, tol: 1e-12) }
        let dt = one([(1, 4, 1), (1, 6, 1), (1, 2, 2)], [(0, 1, 15.7), (0, 2, 6.9)])
        try expect(dt.label == "dt, J = 15.7, 6.9 Hz", dt.label)
        try expect(dt.lines.count == 6)
        // The sign of J doesn't change a first-order pattern.
        try expect(one([(1, 5, 1), (1, 1, 1)], [(0, 1, -12)]).label == "d, J = 12.0 Hz")
        // ¹³C{¹H}: no H couplings, but ²J(CF) and ¹J(CP) stay; ¹H sees F.
        let cf = one([(6, 80, 1), (1, 5, 1), (9, -100, 1)], [(0, 1, 150), (0, 2, 170)], element: 6)
        try expect(cf.label == "d, J = 170.0 Hz", cf.label)
        try expect(one([(1, 5, 1), (6, 80, 1), (9, -100, 1)], [(0, 1, 150), (0, 2, 48)]).label == "d, J = 48.0 Hz")
        // Two H 0.02 ppm (8 Hz) apart with J = 8 Hz are far from first order; 1 ppm (400 Hz) apart they are fine.
        for (gap, strong) in [(0.02, 1), (1.0, 0)] {
            let (t, c) = spins([(1, 7, 1), (1, 7 + gap, 1)], [(0, 1, 8)])
            let m = NMRSpectrum.multiplets(t, element: 1, couplings: c, protonMHz: 400)
            try expect(NMRSpectrum.stronglyCoupled(m, in: t, element: 1, protonMHz: 400).count == strong)
        }
    }

    private static func check_analysis_nmr_butynol() throws {
        // CH₃–CH(OH)–C≡CH: the methyl is a doublet, J = (4.4 + 4.6 + 12.7)/3 = 7.2333 Hz in conformer 1.
        let r = try butynol(1)
        guard let n = r.nmr, let m = r.steps.last else { throw CheckFailure(description: "no NMR data") }
        let ref = NMRReferenceSet.bestMatch(levelOfTheory: n.levelOfTheory)
        let t = NMRShiftTable(shieldings: n.shieldings, molecule: m, reference: ref.values, equivalence: .topological)
        let ms = NMRSpectrum.multiplets(t, element: 1, couplings: n.couplings, protonMHz: 400, molecule: m)
        guard let me = ms.first(where: { t.signals[$0.signal].count == 3 }) else { throw CheckFailure(description: "no CH3") }
        guard let big = me.splittings.first else { throw CheckFailure(description: "CH3 not split") }
        try expect(t.signals[big.partner].atoms == [6], "\(t.signals[big.partner].atoms)")
        try expectClose(big.j, 7.2333, tol: 1e-3)
        try expect(me.lines.count % 2 == 0)
        try expectClose(ms.flatMap(\.lines).map(\.intensity).reduce(0, +), 6, tol: 1e-9)   // six protons
    }

    private static func check_analysis_ensemble_populations() throws {
        // ΔE = 1 kcal/mol at 298.15 K: 84.4 : 15.6
        let p = ConformerEnsemble.populations(energies: [-1, -1 + 1 / 627.5094740631], temperature: 298.15)
        try expectClose(p[0], 0.84394, tol: 1e-4); try expectClose(p[0] + p[1], 1, tol: 1e-12)
        let e = try (1...3).map { try butynol($0).extras?.finalEnergy ?? .nan }
        let w = ConformerEnsemble.populations(energies: e, temperature: 298.15)
        for (a, b) in zip(w, [0.42296, 0.52090, 0.05614]) { try expectClose(a, b, tol: 1e-4) }
        // Far apart energies neither overflow nor give NaN.
        try expect(ConformerEnsemble.populations(energies: [-500, -100], temperature: 298.15) == [1, 0])
    }

    private static func check_analysis_ensemble_sameMolecule() throws {
        let m = try (1...3).map { bonded(try butynol($0).steps.last!) }
        for a in m { for b in m { try expect(ConformerEnsemble.difference(a, b) == nil, "\(String(describing: ConformerEnsemble.difference(a, b)))") } }
        try expect(ConformerEnsemble.sameAtomOrder(m[0], m[1]))
        var mirror = m[1]
        for i in mirror.atoms.indices { mirror.atoms[i].position.x *= -1 }
        try expect(ConformerEnsemble.difference(m[0], mirror) == .configuration, "enantiomer")
        var ion = m[1]; ion.charge = 1
        try expect(ConformerEnsemble.difference(m[0], ion) == .charge)
        // Another order of the atoms is still the same molecule, but no atom-by-atom average.
        var other = m[1]
        other.atoms.reverse(); other.bonds = []; other.renumberAtomIDs(); other.perceiveBonds()
        try expect(ConformerEnsemble.difference(m[0], other) == nil)
        try expect(!ConformerEnsemble.sameAtomOrder(m[0], other) && ConformerEnsemble.rmsd(m[0], other) == nil)
        // Isomers with one formula: ethanol and dimethyl ether; cis- and trans-1,2-difluoroethene.
        func smiles(_ s: String) throws -> Molecule { try SMILES3D.build(s) }
        try expect(ConformerEnsemble.difference(try smiles("CCO"), try smiles("COC")) == .connectivity)
        try expect(ConformerEnsemble.difference(try smiles("F/C=C/F"), try smiles("F/C=C\\F")) == .configuration)
        try expect(ConformerEnsemble.difference(try smiles("CCO"), try smiles("CCCO")) == .formula)
    }

    private static func check_analysis_ensemble_averages() throws {
        let r = try (1...3).map { try butynol($0) }
        let w = [0.5, 0.3, 0.2]
        let s = r.map { SpectrumBuilder.vcd(modes: $0.normalModes, profile: .lorentzian(fwhm: 10), pointCount: 801) }
        guard let a = ConformerEnsemble.average(s, weights: w) else { throw CheckFailure(description: "no average") }
        for i in stride(from: 0, to: 801, by: 40) {
            try expectClose(a.spectrum.points[i].y, 0.5 * s[0].points[i].y + 0.3 * s[1].points[i].y + 0.2 * s[2].points[i].y, tol: 1e-12)
        }
        try expect(a.spectrum.sticks.count == s.map(\.sticks.count).reduce(0, +) && a.owners.count == a.spectrum.sticks.count)
        // σ(C1) = 190.25, 191, 190.75; J(H7,H10) = 12.7, 12.6, 12.8
        guard let n = ConformerEnsemble.average(r.compactMap(\.nmr), weights: w) else { throw CheckFailure(description: "no NMR average") }
        try expectClose(n.shieldings[0].isotropic, 0.5 * 190.25 + 0.3 * 191 + 0.2 * 190.75, tol: 1e-9)
        try expectClose(n.coupling(6, 9) ?? .nan, 0.5 * 12.7 + 0.3 * 12.6 + 0.2 * 12.8, tol: 1e-4)
        try expect(ConformerEnsemble.average([s[0], SpectrumBuilder.vcd(modes: r[0].normalModes, profile: .lorentzian(fwhm: 10), pointCount: 5)], weights: [0.5, 0.5]) == nil)
    }
}
