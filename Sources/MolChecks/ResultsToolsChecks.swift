import Foundation
import simd
import MolCore
@testable import MolIO
import MolAnalysis
@testable import MolCompute
import SceneKit
@testable import MolRender

// Measured spectra, supporting information, Boltzmann populations, steps of a running optimisation, nucleic-acid
// ribbons and the B-factor / confidence colours.
extension Checks {
    /// A schematic strand DA–DC–2MG (B factors 10, 20, 30.25), and a lone ATP, which stays a ligand.
    static func strandPDB(title: String = "") -> String {
        var out = title.isEmpty ? [] : ["TITLE     " + title]
        var serial = 0
        func add(_ name: String, _ res: String, _ seq: Int, _ x: Double, _ y: Double, _ z: Double, _ b: Double) {
            serial += 1
            out.append("HETATM" + String(format: "%5d", serial) + "  " + name.padding(toLength: 3, withPad: " ", startingAt: 0) + " "
                       + String(repeating: " ", count: 3 - res.count) + res + " A" + String(format: "%4d    %8.3f%8.3f%8.3f%6.2f%6.2f", seq, x, y, z, 1.0, b)
                       + "           " + name.prefix(1))
        }
        for (res, seq, x, purine, b) in [("DA", 1, 0.0, true, 10.0), ("DC", 2, 6, false, 20), ("2MG", 3, 12, true, 30.25), ("ATP", 9, 60, true, 40)] {
            add("P", res, seq, x, 0, 0, b); add("C4'", res, seq, x + 1.5, 1.5, 0, b); add("C3'", res, seq, x + 3, 1.5, 0, b)
            add("O3'", res, seq, x + 4.4, 0, 0, b); add("C1'", res, seq, x + 1.5, 3.5, 0, b)
            if purine { add("N9", res, seq, x + 1.5, 5, 0, b); add("N3", res, seq, x + 1.5, 6, 1.2, b); add("N1", res, seq, x + 1.5, 8, 0, b) }
            else { add("N1", res, seq, x + 1.5, 5, 0, b); add("N3", res, seq, x + 1.5, 7, 0, b) }
        }
        return (out + ["END", ""]).joined(separator: "\n")
    }

    static let resultsTools: [Check] = [
        Check("io.spectrum.columns") {
            var s = try MeasuredSpectrum.parse("Wavenumber (cm-1);%T\n4000,5;98,2\n1700;12\n400;95\n", name: "scan.csv")
            try expect(s.x == [400, 1700, 4000.5] && s.y == [95, 12, 98.2] && s.xUnit == .wavenumber && s.yKind == .percentT && s.title == "scan", "\(s)")
            s = try MeasuredSpectrum.parse("200, 0.1\n250, 0.9\n300, 0.2, 5\nend\n")
            try expect(s.x.count == 3 && s.notes.count == 2, "\(s.notes)")
            let g = s.guessUnits(for: .uvvis)
            try expect(g.xUnit == .nanometre && g.yKind == .absorbance && g.guessed)
            // Decimal commas separated by blanks; quoted fields.
            try expect(try MeasuredSpectrum.parse("4000,5 0,98\n3999,5 0,97\n").x == [3999.5, 4000.5])
            try expect(try MeasuredSpectrum.parse("\"4000,5\",\"0,98\"\n\"3999,5\",\"0,97\"\n").y == [0.97, 0.98])
            // Transmittance without a header is recognised by its baseline near the top.
            let t = try MeasuredSpectrum.parse((0..<50).map { "\(400 + $0 * 60) \($0 == 20 ? 5 : 97)" }.joined(separator: "\n"))
            try expect(t.guessUnits(for: .ir).yKind == .percentT && t.guessUnits(for: .raman).yKind == .intensity)
            for bad in ["", "hello\nworld\n", "1 2\n", "nan inf\nnan inf\n"] {
                do { _ = try MeasuredSpectrum.parse(bad); throw CheckFailure(description: "read \(bad.debugDescription)") } catch is MolIOError {}
            }
        },
        Check("io.spectrum.jcamp") {
            // The same ten points as plain numbers and in the squeezed difference form, with a line check and a repeat.
            let head = "##TITLE=test\n##JCAMP-DX=4.24\n##XUNITS=1/CM\n##YUNITS=ABSORBANCE\n##XFACTOR=1\n##YFACTOR=0.1\n##FIRSTX=100\n##LASTX=190\n##NPOINTS=10\n##XYDATA=(X++(Y..Y))\n"
            let plain = try MeasuredSpectrum.parse(head + "100 1 2 3 4 5\n150 5 5 5 7 9\n##END=\n")
            let packed = try MeasuredSpectrum.parse(head + "100AJJJJ%\n150E%%KK $$ comment\n##END=\n")
            try expect(plain.x == (0..<10).map { 100 + Double($0) * 10 } && plain.xUnit == .wavenumber && plain.yKind == .absorbance, "\(plain)")
            for (a, b) in zip(packed.y, [0.1, 0.2, 0.3, 0.4, 0.5, 0.5, 0.5, 0.5, 0.7, 0.9]) { try expectClose(a, b, tol: 1e-12) }
            // DUP: "%U" is a zero difference written three times.
            let d = try MeasuredSpectrum.decodeXppYY(["100E%U"]).y
            try expect(d == [5, 5, 5, 5], "\(d)")
            let peaks = try MeasuredSpectrum.parse("##TITLE=p\n##XUNITS=NANOMETERS\n##YUNITS=ARBITRARY UNITS\n##PEAK TABLE=(XY..XY)\n250, 10; 300, 5\n##END=\n")
            try expect(peaks.isPeakList && peaks.x == [250, 300] && peaks.xUnit == .nanometre && peaks.yKind == .intensity)
            do { _ = try MeasuredSpectrum.parse("##TITLE=n\n##XUNITS=HZ\n##XYDATA=(X++(Y..Y))\n1 2 3\n2 3 4\n##END=\n"); throw CheckFailure(description: "read an NMR spectrum") } catch is MolIOError {}
        },
        Check("io.spectrum.fuzz") {
            // Damaged text must fail or read, never trap.
            var rng = SystemRandomNumberGenerator()
            let base = Array("##TITLE=x\n##XFACTOR=1\n##FIRSTX=1\n##LASTX=9\n##NPOINTS=4\n##XYDATA=(X++(Y..Y))\n1A%TJ\n2Zs9@?e+5\n##END=\n1;2,5\n".utf8)
            for _ in 0..<3000 {
                var b = base
                for _ in 0..<Int.random(in: 1...6, using: &rng) { b[Int.random(in: 0..<b.count, using: &rng)] = UInt8.random(in: 9...126, using: &rng) }
                _ = try? MeasuredSpectrum.parse(String(decoding: b, as: UTF8.self))
            }
        },
        Check("io.spectrum.fit") {
            func close(_ a: Double?, _ b: Double) throws { try expectClose(a ?? .nan, b, tol: 1e-9 * abs(b)) }
            try close(MeasuredSpectrum.convert(500, from: .nanometre, to: .wavenumber), 20000)
            try close(MeasuredSpectrum.convert(8065.543937, from: .wavenumber, to: .electronVolt), 1)
            try expect(MeasuredSpectrum.convert(0, from: .wavenumber, to: .nanometre) == nil)
            let s = MeasuredSpectrum(x: [10, 1000, 2000], y: [1, 0.1, 100])
            let axes = MeasuredSpectrum.ChartAxes(xUnit: .wavenumber, range: 500...4000, y: .percentT, top: 0.8)
            // %T as measured is unchanged; matched, the strongest band reaches the strongest computed one.
            let asIs = s.fitted(xUnit: .wavenumber, yKind: .percentT, match: false, to: axes)!
            try expect(asIs.map(\.x) == [1000, 2000]); try expectClose(asIs[0].y, 0.1, tol: 1e-9); try expectClose(asIs[1].y, 100, tol: 1e-9)
            try expectClose(s.fitted(xUnit: .wavenumber, yKind: .percentT, to: axes)![0].y, 100 * pow(10, -0.8), tol: 1e-9)
            try expect(s.fitted(xUnit: .electronVolt, yKind: .percentT, to: axes) == nil, "nothing in the range")
            // nm data on a cm⁻¹ axis comes out in ascending order.
            let nm = MeasuredSpectrum(x: [300, 400], y: [1, 2]).fitted(xUnit: .nanometre, yKind: .absorbance, to: .init(xUnit: .wavenumber, range: 0...50000, y: .linear, top: 1))!
            try expect(nm[0].x < nm[1].x && nm[0].y == 1 && nm[1].y == 0.5)
            let long = (0..<50_000).map { (x: Double($0), y: $0 == 31_234 ? 9.0 : 0) }
            let thin = MeasuredSpectrum.thinned(long)
            try expect(thin.count <= 3002 && thin.contains { $0.y == 9 }, "\(thin.count)")
        },
        Check("io.steps.runningOptimisation") {
            var r = OptimizationStepReader()
            let orca = "---------------------------------\nCARTESIAN COORDINATES (ANGSTROEM)\n---------------------------------\n  O      0.000000    0.000000    0.100000\n  H      0.000000    0.750000   -0.500000\n\n----------------------------\nCARTESIAN COORDINATES (A.U.)\n----------------------------\n  NO LB      ZA    FRAG     MASS         X           Y           Z\n   0 O     8.0000    0    15.999    0.000000    0.000000    0.188973\n\nFINAL SINGLE POINT ENERGY       -76.123456789\n"
            for _ in 0..<2 { for l in orca.split(separator: "\n", omittingEmptySubsequences: false) { r.feed(l) } }
            try expect(r.steps == 2 && r.positions == [Vec3(0, 0, 0.1), Vec3(0, 0.75, -0.5)] && r.energies == [-76.123456789, -76.123456789], "\(r)")
            // Gaussian: only the input orientation once it prints one.
            var g = OptimizationStepReader()
            func table(_ title: String, _ z: String) -> String { "                         \(title) orientation:\n ----\n Center     Atomic      Atomic             Coordinates (Angstroms)\n Number     Number       Type             X           Y           Z\n ----\n      1          8           0        0.000000    0.000000    \(z)\n ----\n" }
            for l in (table("Input", "0.500000") + table("Standard", "0.900000") + " SCF Done:  E(RB3LYP) =  -76.4  A.U. after 9 cycles\n").split(separator: "\n") { g.feed(l) }
            try expect(g.steps == 1 && g.positions == [Vec3(0, 0, 0.5)] && g.energies == [-76.4], "\(g)")
            var x = OptimizationStepReader()
            for l in "2\n energy: -5.07 gnorm: 0.1 xtb: 6.7\nO 0.0 0.0 0.1\nH 0.0 0.7 0.5\n2\n energy: -5.08\nO 0.0 0.0 0.2".split(separator: "\n") { x.feedXTB(l) }
            try expect(x.steps == 1 && x.positions.count == 2 && x.energies == [-5.07], "\(x)")
        },
        Check("analysis.supportingInformation") {
            let f = try MolecularFileLoader.load(url: testDataURL("io/orca/water_optfreq.out"))
            let r = f.result!
            var c = ThermoConditions()
            let e = SupportingInformation.Entry(name: "water, \"1\"", result: r, geometry: r.steps.last ?? f.molecule, conditions: c)
            try expect(e.missing.isEmpty && e.formula == "H2O" && e.gibbs != nil && e.frequencyCount == 3 && e.imaginary.isEmpty, "\(e.missing) \(e.notes)")
            if let g = r.thermochemistry?.totalGibbs { try expectClose(e.gibbs!, g, tol: 2e-6) }
            let t = SupportingInformation.text([e], conditions: c)
            try expect(t.contains("Cartesian coordinates (3 atoms)") && t.contains("T = 298.15 K") && t.contains("rigid rotor") && !t.contains("Missing values"), t)
            let csv = SupportingInformation.csv([e], conditions: c)
            try expect(csv.contains("\"water, \"\"1\"\"\",H2O,0,1,") && csv.split(whereSeparator: \.isNewline).count == 2, csv)
            // 1 mol/L is RT ln(24.46) = 1.894 kcal/mol above 1 atm.
            c.molar = true
            let m = SupportingInformation.Entry(name: "w", result: r, geometry: r.steps.last ?? f.molecule, conditions: c)
            try expectClose((m.gibbs! - e.gibbs!) * PhysConst.hartreeToKcalMol, 1.894, tol: 0.002)
            // Without frequencies the gaps are listed.
            var bare = r; bare.normalModes = []
            let b = SupportingInformation.Entry(name: "sp", result: bare, geometry: f.molecule, conditions: c, edited: true)
            try expect(b.gibbs == nil && b.energy != nil && !b.missing.isEmpty && b.notes.contains { $0.contains("edited") })
            try expect(SupportingInformation.text([b], conditions: c).contains("Missing values:"))
        },
        Check("analysis.boltzmann") {
            let p = BoltzmannPopulations.compute(gibbs: [-1, -1 + 1 / PhysConst.hartreeToKcalMol], temperature: 298.15)
            try expectClose(p[1].relative, 1, tol: 1e-9); try expectClose(p[0].population, 0.8439, tol: 1e-3)
            try expectClose(p[0].population + p[1].population, 1, tol: 1e-12)
            try expect(BoltzmannPopulations.compute(gibbs: [], temperature: 300).isEmpty)
        },
        Check("analysis.nucleotides") {
            for title in ["", "ALPHAFOLD MONOMER V2.0 PREDICTION"] {
                let text = strandPDB(title: title)
                let m = try PDBFormat.parse(text).models[0]
                let rec = PDBProteinRecords.parse(text)
                let p = ProteinAnalysis.analyze(m, records: rec)
                try expect(p.nucleotideCount == 3 && p.residueCount == 3 && p.segments == [0..<3] && p.ssString == "NNN", "\(p.residues.map(\.name)) \(p.segments)")
                try expect(p.residues[0].ca == 1 && p.residues[0].o == 4 && p.residues[0].tip == 7 && p.residues[1].tip == 14, "\(p.residues)")
                try expect(p.bFactors == [10, 20, 30.25] && p.predicted == !title.isEmpty, "\(p.bFactors)")
                try expect(p.polymerAtoms[0] && !p.polymerAtoms[m.atoms.count - 1], "ATP stays a ligand")
                var o = RenderOptions(); o.style = .cartoon
                try expect(CartoonLayerBuilder.effectiveColoring(p, options: o) == (title.isEmpty ? .secondaryStructure : .confidence))
                o.cartoonColoring = .bFactor
                let c = CartoonLayerBuilder.residueColors(p, options: o)
                try expect(c.count == 3 && c[0].b > c[0].r && c[2].r > c[2].b, "\(c)")
                try MainActor.assumeIsolated {
                    let r = MoleculeRenderer(molecule: m)
                    r.proteinRecords = rec; r.options = o
                    let layer = r.root.childNode(withName: MoleculeRenderer.layerNames.cartoon, recursively: false)
                    try expect(layer?.childNodes.map(\.name) == ["cartoon:segment:0", "cartoon:bases:0"], "\(layer?.childNodes.map(\.name) ?? [])")
                    try expect(r.options.atomMask.isStandIn(1) && !r.options.atomMask.isHidden(m.atoms.count - 1))
                }
            }
            // Confidence bands, and colours without values fall back to Auto.
            try expect(CartoonLayerBuilder.confidenceBands.first { 95 > $0.above }!.label.hasPrefix("Very high") && CartoonLayerBuilder.confidenceBands.first { 50 > $0.above }!.label.hasPrefix("Very low"))
            var p = ProteinAnalysis.analyze(try PDBFormat.parse(strandPDB()).models[0], records: PDBProteinRecords.parse(strandPDB()))
            p.bFactors = []
            var o = RenderOptions(); o.cartoonColoring = .confidence
            try expect(CartoonLayerBuilder.effectiveColoring(p, options: o) == .secondaryStructure)
        },
        Check("analysis.resultsJSON") {
            let r = try MolecularFileLoader.load(url: testDataURL("io/qchem/water_optfreq.out")).result!
            var c = ThermoConditions(); c.quasiRRHO = true
            let o = ResultsJSON.make(name: "water", file: nil, result: r, geometry: r.steps.last!, conditions: c)
            _ = try JSONSerialization.data(withJSONObject: o)
            let t = o["thermochemistry"] as? [String: Any], e = o["energy"] as? Double, g = t?["gibbs_free_energy"] as? Double
            try expect(o["file"] is NSNull && o["name"] as? String == "water" && t?["quasi_rrho"] as? Bool == true, "\(o.keys.sorted())")
            try expect(e != nil && g != nil && abs(g! - e!) < 0.1 && g! != e!, "E \(e ?? 0), G \(g ?? 0)")
            try expect((o["vibrations"] as? [[String: Any]])?.count == r.normalModes.count && o["excited_states"] == nil)
            var bare = CalculationResult(); bare.steps = r.steps
            let b = ResultsJSON.make(name: "x", file: "/x", result: bare, geometry: r.steps.last!, conditions: c)
            try expect(b["energy"] is NSNull && b["thermochemistry"] == nil && !(b["missing"] as? [String] ?? []).isEmpty)
        },
        Check("io.safety.inputPrograms") {
            func f(_ t: String, _ p: QCProgram) -> [String] { InputPrograms.found(in: t, program: p) }
            try expect(f("%chk=a\n#p opt\n external=\"x.sh\"\n\nt\n\n0 1\n", .gaussian) == ["External"], "External")
            try expect(f("%Subst L302 /tmp/x\n# hf\n\nt\n", .gaussian) == ["%Subst"], "Subst")
            try expect(f("#p b3lyp/6-31g(d) opt\n\nexternal field study\n\n0 1\n", .gaussian).isEmpty, "a title is not a keyword")
            try expect(f("! ExtOpt\n%method\n ProgExt \"x\"\nend\n", .orca) == ["ExtOpt", "ProgExt"], "ORCA")
            try expect(f("! B3LYP def2-SVP Opt\n", .orca).isEmpty, "plain ORCA")
            try expect(f("job.xyz --opt --driver x.sh", .xtb) == ["--driver"] && f("job.xyz --opt tight", .xtb).isEmpty, "xtb")
        },
        Check("io.catalog.wB97X3c") { try expect(CalcCatalog.methods.contains { $0.id == "wB97X-3c" }) },
        Check("compute.neverGoOnline") {
            let d = UserDefaults.standard, saved = d.object(forKey: OnlineAccess.neverKey)
            defer { d.set(saved, forKey: OnlineAccess.neverKey) }
            d.set(true, forKey: OnlineAccess.neverKey)
            do { _ = try runAsync { try await URLSession.shared.portableData(for: URLRequest(url: URL(string: "https://127.0.0.1:9/x")!)).0 }; try expect(false, "went online") }
            catch ComputeError.onlineAccessOff {}
        },
        Check("render.colourSafe") {
            var o = RenderOptions()
            let usual = CartoonLayerBuilder.chainPalette(o)
            o.colourSafe = true
            let safe = CartoonLayerBuilder.chainPalette(o)
            try expect(safe != usual && safe.count >= 6 && Set(safe.map { "\($0)" }).count == safe.count)
        },
    ]
}

private func runAsync<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    try computeRunAsync(timeout: 120, body)
}
