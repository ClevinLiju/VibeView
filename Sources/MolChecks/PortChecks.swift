import Foundation
import simd
import MolCore
import MolIO
import MolBuild
@testable import MolAnalysis

// Sequences, assemblies and ligand diagrams from file records; the rules of conformer averages; NMR curve points and
// integrals; measured circular dichroism; potentials of wavefunctions without their cores.

/// Twelve residues of poly-glycine along x: 5 and 6 missing, 8 a selenomethionine; a ligand and two waters. The assembly is a
/// dimer whose axis goes through the second water.
private func dimerPDB(seqres: Bool = true) -> String {
    var head = """
    HEADER    TEST                                    01-JAN-00   9TST
    COMPND    MOL_ID: 1;
    COMPND   2 MOLECULE: TEST CHAIN;
    COMPND   3 CHAIN: A;
    REMARK 350 BIOMOLECULE: 1
    REMARK 350 AUTHOR DETERMINED BIOLOGICAL UNIT: DIMERIC
    REMARK 350 APPLY THE FOLLOWING TO CHAINS: A
    REMARK 350   BIOMT1   1  1.000000  0.000000  0.000000        0.00000
    REMARK 350   BIOMT2   1  0.000000  1.000000  0.000000        0.00000
    REMARK 350   BIOMT3   1  0.000000  0.000000  1.000000        0.00000
    REMARK 350   BIOMT1   2 -1.000000  0.000000  0.000000      100.00000
    REMARK 350   BIOMT2   2  0.000000 -1.000000  0.000000        0.00000
    REMARK 350   BIOMT3   2  0.000000  0.000000  1.000000        0.00000
    HETNAM     LIG TEST LIGAND
    HELIX    1   1 GLY A    1  GLY A    4  1                                   4

    """
    if seqres { head += "SEQRES   1 A   13  GLY GLY GLY GLY ALA SER GLY MSE GLY GLY GLY GLY LYS\n" }
    var lines: [String] = [], n = 0
    func atom(_ name: String, _ res: String, _ seq: Int, _ p: Vec3, _ el: String, het: Bool = false) {
        n += 1
        lines.append((het ? "HETATM" : "ATOM  ") + String(format: "%5d ", n) + " \(name)".padding(toLength: 5, withPad: " ", startingAt: 0) + "\(res) A"
                     + String(format: "%4d    %8.3f%8.3f%8.3f  1.00  0.00          ", seq, p.x, p.y, p.z) + " \(el)")
    }
    for r in 1...12 where r != 5 && r != 6 {
        let x = Double(r - 1) * 3.6, res = r == 8 ? "MSE" : "GLY"
        atom("N", res, r, Vec3(x, 0, 0), "N", het: r == 8); atom("CA", res, r, Vec3(x + 1.2, 0.8, 0), "C", het: r == 8)
        atom("C", res, r, Vec3(x + 2.4, 0, 0), "C", het: r == 8); atom("O", res, r, Vec3(x + 2.1, -0.9, 0.8), "O", het: r == 8)
    }
    atom("C1", "LIG", 301, Vec3(20, 0, 30), "C", het: true); atom("O1", "LIG", 301, Vec3(21.4, 0, 30), "O", het: true)
    atom("O", "HOH", 401, Vec3(60, 10, 0), "O", het: true); atom("O", "HOH", 402, Vec3(50, 0, 0), "O", het: true)
    return head + lines.joined(separator: "\n") + "\nEND\n"
}

private func open(_ text: String) throws -> (Molecule, PDBProteinRecords) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("vibeview-check-\(UUID().uuidString).pdb")
    try text.write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    guard let m = try MolecularFileLoader.load(url: url).molecule as Molecule?, !m.atoms.isEmpty else { throw CheckFailure(description: "no atoms") }
    return (m, PDBProteinRecords.parseAny(text))
}

private func butynol(_ k: Int) throws -> ConformerMean.Source {
    guard let r = try MolecularFileLoader.load(url: testDataURL("io/gaussian/synthetic_vcd_ecd_nmr_\(k).log")).result, var g = r.steps.last else {
        throw CheckFailure(description: "no result in butynol \(k)")
    }
    if g.bonds.isEmpty { g.perceiveBonds() }
    return .init(id: k, name: "rotamer \(k)", geometry: g, result: r)
}

private func refusal(_ body: () throws -> ConformerMean) -> String {
    do { _ = try body(); return "" } catch { return "\(error)" }
}

extension Checks {
    // Functions of their own: an array of long closures is too much for Xcode 26.3's type checker.
    static let port: [Check] = [
        Check("protein.sequence.stated", proteinSequenceStated),
        Check("protein.sequence.unstated", proteinSequenceUnstated),
        Check("protein.sequence.find", proteinSequenceFind),
        Check("protein.sequence.withoutRecords", proteinSequenceWithoutRecords),
        Check("protein.sequence.hemoglobin", proteinSequenceHemoglobin),
        Check("protein.assembly.records", proteinAssemblyRecords),
        Check("protein.ligandDiagram", proteinLigandDiagram),
        Check("protein.ligandDiagram.haem", proteinLigandDiagramHaem),
        Check("analysis.ensemble.mean", analysisEnsembleMean),
        Check("analysis.ensemble.refusals", analysisEnsembleRefusals),
        Check("analysis.nmr.curvePoints", analysisNmrCurvePoints),
        Check("analysis.nmr.integrals", analysisNmrIntegrals),
        Check("io.measured.dichroism", ioMeasuredDichroism),
        Check("analysis.esp.missingCores", analysisEspMissingCores),
    ]

    private static func proteinSequenceStated() throws {
        let (m, rec) = try open(dimerPDB())
        let s = StructureSequence(m, records: rec)
        try expect(s.chains.count == 1 && s.entryID == "9TST", "\(s.chains.map(\.id))")
        let c = s.chains[0]
        try expect(String(c.cells.map(\.letter)) == "GGGGASGMGGGGK" && c.full && c.name == "TEST CHAIN" && c.kind == .protein, String(c.cells.map(\.letter)))
        try expect(c.cells.map(\.seq) == (1...13).map { $0 } && c.missing == 3 && c.count == 13)
        try expect(c.cells.map { $0.group >= 0 } == [true, true, true, true, false, false, true, true, true, true, true, true, false])
        try expect(c.cells.indices.filter { c.cells[$0].modified } == [7])
        try expect(s.secondaryStructure(c.cells[1])?.kind == .helix && s.secondaryStructure(c.cells[4]) == nil && s.secondaryStructure(c.cells[8])?.kind != .helix)
        try expect(s.ligands.map { s.residues.label($0.group) } == ["LIG 301 A"] && s.ligands[0].compound == "TEST LIGAND" && s.waterCount == 2)
        try expect(s.fasta(source: "9TST") == ">9TST|Chain A|TEST CHAIN\nGGGGASGMGGGGK\n")
        // Selected residues are written as the runs they form.
        let some = s.fasta(source: "x", selected: Set([1, 2, 7].map { c.cells[$0].group }))
        try expect(some == ">x|Chain A|TEST CHAIN|residues 2-3\nGG\n>x|Chain A|TEST CHAIN|residues 8-8\nM\n", some)
    }

    private static func proteinSequenceUnstated() throws {
        // Without SEQRES a dot stands for every number skipped, and is never part of a match.
        let (m, rec) = try open(dimerPDB(seqres: false))
        let s = StructureSequence(m, records: rec)
        try expect(String(s.chains[0].cells.map(\.letter)) == "GGGG··GMGGGG" && !s.chains[0].full && s.chains[0].count == 10, String(s.chains[0].cells.map(\.letter)))
        try expect(s.find(motif: "GXG")?.map(\.start) == [0, 1, 6, 8, 9])
        try expect(s.fasta(source: "x").contains("GGGG--GMGGGG"))
    }

    private static func proteinSequenceFind() throws {
        let (m, rec) = try open(dimerPDB())
        let s = StructureSequence(m, records: rec)
        try expect(s.find(motif: "G-X-G")?.count == 5 && s.find(motif: "[MS]G")?.map(\.start) == [5, 7] && s.find(motif: "GG")?.count == 6)
        try expect(s.find(motif: "GG!") == nil && s.find(motif: "[") == nil && s.find(motif: "[]") == nil && s.find(motif: "") == nil && s.find(motif: "WWW") == [])
        try expect(s.find(number: "8") == [.init(chain: 0, start: 7, length: 1)] && s.find(number: "a:8")?.count == 1 && s.find(number: "B:8") == [])
        try expect(s.find(number: "GXG") == nil, "a motif is no number")
    }

    private static func proteinSequenceWithoutRecords() throws {
        // No file: residues, ligands and waters from the bonds.
        let m = try open(dimerPDB()).0, s = StructureSequence(m, records: nil)
        try expect(!s.chains.isEmpty && !s.residues.fromFile && s.ligands.count == 1 && s.waterCount == 2, "\(s.chains.count) chains, \(s.ligands.count) ligands")
        try expect(s.residues.atoms.allSatisfy { !$0.isEmpty })
        try expect(StructureSequence(Molecule(), records: nil).chains.isEmpty)
    }

    private static func proteinSequenceHemoglobin() throws {
        let (m, rec) = try open(String(contentsOf: testDataURL("io/pdb_4hhb_ab.pdb"), encoding: .utf8))
        let s = StructureSequence(m, records: rec)
        try expect(s.chains.map(\.id).prefix(2) == ["A", "B"] && s.chains[0].count == 141 && s.chains[1].count == 146, "\(s.chains.map { ($0.id, $0.count) })")
        try expect(String(s.chains[0].cells.prefix(10).map(\.letter)) == "VLSPADKTNV")
        try expect(s.ligands.contains { s.residues.name[$0.group] == "HEM" })
    }

    private static func proteinAssemblyRecords() throws {
        let (m, rec) = try open(dimerPDB())
        guard let a = rec.assemblies.first, let both = rec.assembled("1") else { throw CheckFailure(description: "no assembly") }
        let built = AssemblyBuilder.build(a, from: m, chains: ProteinAnalysis.chains(of: m, records: rec.models[0]))
        // The water on the axis is kept once, and the records are those of the atoms, in their order.
        let atoms = both.models[0]
        try expect(built.molecule.atoms.count == 2 * m.atoms.count - 1 && atoms.count == built.molecule.atoms.count && built.shared == 1, "\(atoms.count)")
        for (r, x) in zip(atoms, built.molecule.atoms) { try expect(simd_length(r.position - x.position) < 1e-9) }
        let s = StructureSequence(built.molecule, records: both)
        try expect(s.chains.map(\.id) == ["A", "A-2"] && s.chains[1].cells.map(\.letter) == s.chains[0].cells.map(\.letter) && s.chains[1].name == "TEST CHAIN")
        try expect(s.secondaryStructure(s.chains[1].cells[1])?.kind == .helix && s.waterCount == 3)
        try expect(rec.assembled("9") == nil)
    }

    private static func proteinLigandDiagram() throws {
        let (m, rec) = try open(String(contentsOf: testDataURL("io/pdb/3htb_jz4_site.pdb"), encoding: .utf8))
        let s = StructureSequence(m, records: rec), list = LigandDiagram.choices(s, in: m)
        guard let k = LigandDiagram.resolve("jz4", s.residues, among: list.map(\.group)) else { throw CheckFailure(description: "no JZ4") }
        try expect(list.first?.group == k, "the ligand comes before crystallisation additives")
        let d = try LigandDiagram(m, sequence: s, group: k)
        try expect(!d.contacts.isEmpty && d.contacts.contains { $0.contact.kind == .hydrogenBond }, "\(d.contacts.map(\.contact.kind))")
        try expect(d.contacts.allSatisfy { d.nodes.indices.contains($0.node) } && Set(d.drawnContacts.map(\.node)).count == d.nodes.count)
        // The phenol's oxygen is drawn as OH although the file has no hydrogens.
        try expect(d.drawing.labels.contains { $0.symbol == "O" && $0.hydrogens == 1 }, "\(d.drawing.labels)")
        try expect(d.csv.split(separator: "\n").count == d.contacts.count + 1)
        try expect(LigandDiagram.resolve("XYZ", s.residues, among: list.map(\.group)) == nil && LigandDiagram.resolve(" ", s.residues, among: [k]) == nil)
    }

    private static func proteinLigandDiagramHaem() throws {
        let (m, rec) = try open(String(contentsOf: testDataURL("io/pdb/4hhb_haem_a_site.pdb"), encoding: .utf8))
        let s = StructureSequence(m, records: rec)
        guard let k = LigandDiagram.resolve("HEM", s.residues, among: s.ligands.map(\.group)) else { throw CheckFailure(description: "no haem") }
        let d = try LigandDiagram(m, sequence: s, group: k), kinds = d.contacts.map(\.contact.kind)
        try expect(kinds.filter { $0 == .metal }.count == 1 && kinds.filter { $0 == .saltBridge }.count == 3, "\(kinds)")
        try expect(!d.drawing.labels.contains { $0.symbol == "N" && $0.hydrogens > 0 }, "a nitrogen on the iron got a hydrogen")
        try expect(d.drawing.labels.allSatisfy { $0.charge == 0 }, "\(d.drawing.labels.filter { $0.charge != 0 })")
    }

    private static func analysisEnsembleMean() throws {
        let r = try (1...3).map(butynol), c = ThermoConditions()
        let e = try ConformerMean.resolve(r, others: [], basis: .electronic, conditions: c)
        try expect(e.symbol == "E" && e.rows.map(\.id) == [1, 2, 3])
        for (a, b) in zip(e.weights, [0.42296, 0.52090, 0.05614]) { try expectClose(a, b, tol: 2e-3) }
        let g = try ConformerMean.resolve(r, others: [], basis: .auto, conditions: c)
        try expect(g.symbol == "G", "frequencies are there")
        try expectClose(g.weights.reduce(0, +), 1, tol: 1e-12)
        // A single point without frequencies takes its G from the open file with the same geometry, or all fall back on E.
        var bare = r[1]
        bare.id = 9; bare.name = "single point"; bare.result.normalModes = []; bare.result.extras?.thermochemistry = nil
        let lent = try ConformerMean.resolve([r[0], bare], others: [r[1]], basis: .gibbs, conditions: c)
        try expect(lent.rows[1].energyFrom == "rotamer 2" && lent.symbol == "G", "\(lent.rows)")
        try expect(try ConformerMean.resolve([r[0], bare], others: [], basis: .auto, conditions: c).symbol == "E")
        try expect(refusal { try ConformerMean.resolve([r[0], bare], others: [], basis: .gibbs, conditions: c) }.contains("need frequencies"))
    }

    private static func analysisEnsembleRefusals() throws {
        let r = try (1...2).map(butynol), c = ThermoConditions()
        try expect(refusal { try ConformerMean.resolve([r[0]], others: [], basis: .auto, conditions: c) }.contains("at least two"))
        var ion = r[1]; ion.geometry.charge = 1
        try expect(refusal { try ConformerMean.resolve([r[0], ion], others: [], basis: .auto, conditions: c) }.contains("charges"))
        var mirror = r[1]
        for i in mirror.geometry.atoms.indices { mirror.geometry.atoms[i].position.x *= -1 }
        try expect(refusal { try ConformerMean.resolve([r[0], mirror], others: [], basis: .auto, conditions: c) }.contains("stereoisomers"))
        var other = r[1]; other.result.extras?.info?.basisSet = "def2-TZVP"
        let why = refusal { try ConformerMean.resolve([r[0], other], others: [], basis: .electronic, conditions: c) }
        try expect(why.contains("levels of theory"), why)
        var twin = r[0]; twin.id = 7; twin.name = "twin"
        let notes = try ConformerMean.resolve([r[0], twin], others: [], basis: .electronic, conditions: c).notes
        try expect(notes.contains { $0.contains("same conformer") }, "\(notes)")
    }

    private static func analysisNmrCurvePoints() throws {
        // Lines far narrower than the spacing of the points keep their height, wherever they are.
        let lines = [NMRLine(delta: 7.2634, intensity: 1, signal: 0), NMRLine(delta: 1.10007, intensity: 3, signal: 1), NMRLine(delta: 1.12, intensity: 1, signal: 2)]
        let range = -1.0...13.0, w = 0.0008
        let x = NMRSpectrum.positions([lines], fwhm: w, range: range), y = NMRSpectrum.curve(lines, fwhm: w, at: x)
        try expect(x == x.sorted(), "positions out of order")
        try expect(x.first == -1 && x.count < 1800, "\(x.count) points")
        for l in lines {
            let top = zip(x, y).filter { abs($0.0 - l.delta) < w }.map(\.1).max() ?? 0
            try expect(top > 0.98 * l.intensity && top < 1.02 * l.intensity, "\(l.delta): \(top)")
        }
        // A broad line needs no more than the even points.
        try expect(NMRSpectrum.positions([lines], fwhm: 0.5, range: range).count == 1600)
    }

    private static func analysisNmrIntegrals() throws {
        let w = 0.005
        let lines = [NMRLine(delta: 7.0, intensity: 0.5, signal: 0), NMRLine(delta: 7.02, intensity: 0.5, signal: 0), NMRLine(delta: 1.2, intensity: 3, signal: 1)]
        let g = NMRSpectrum.integrals(lines, fwhm: w, pad: 0.5)
        try expect(g.map(\.count) == [3, 1], "\(g.map(\.count))")
        for (a, share) in zip(g, [0.75, 0.25]) {
            try expect(a.steps.first!.x > a.steps.last!.x && zip(a.steps, a.steps.dropFirst()).allSatisfy { $0.y <= $1.y }, "rises from high to low δ")
            try expectClose(a.steps.last!.y - a.steps.first!.y, share, tol: 0.01)
        }
        try expect(NMRSpectrum.integrals([], fwhm: w, pad: 1).isEmpty)
    }

    private static func ioMeasuredDichroism() throws {
        var s = try MeasuredSpectrum.parse("Wavelength (nm),CD (mdeg)\n200,-12\n210,30\n220,3\n")
        try expect(s.yKind == .mdeg && s.xUnit == .nanometre && s.guessUnits(for: .ecd).yKind == .mdeg, "\(String(describing: s.yKind))")
        let axes = MeasuredSpectrum.ChartAxes(xUnit: .nanometre, range: 190...230, y: .deltaEpsilon(1), top: 6)
        // Signs stay: the strongest band is scaled to the computed one, also when it points down.
        let p = s.fitted(xUnit: .nanometre, yKind: .mdeg, to: axes) ?? []
        try expect(p.count == 3, "\(p)")
        try expectClose(p[1].y, 6, tol: 1e-9); try expectClose(p[0].y, -2.4, tol: 1e-9)
        s = try MeasuredSpectrum.parse("nm,[θ] (deg cm2 dmol-1)\n200,-3298.2\n210,6596.4\n")
        try expect(s.yKind == .molarEllipticity, "\(String(describing: s.yKind))")
        try expectClose(MeasuredSpectrum.YKind.molarEllipticity.linear(-3298.2), -1, tol: 1e-12)
        try expect(try MeasuredSpectrum.parse("cm-1,ΔA\n1000,-0.0001\n1100,0.0002\n").yKind == .deltaA)
        // "A" in a CD file is ΔA; a CD kind means nothing under an absorption spectrum.
        s = try MeasuredSpectrum.parse("nm,Absorbance\n200,-0.1\n210,0.2\n")
        try expect(s.guessUnits(for: .vcd).yKind == .deltaA && s.guessUnits(for: .uvvis).yKind == .absorbance)
    }

    private static func analysisEspMissingCores() throws {
        // Effective core potentials and valence-only methods: the nuclei act with their charge less the core.
        func load(_ p: String) throws -> Wavefunction {
            guard let w = try MolecularFileLoader.load(url: testDataURL(p)).wavefunction else { throw CheckFailure(description: "no wavefunction in \(p)") }
            return w
        }
        var ecp = try load("io/wfn/w1.fchk")
        try expect(WavefunctionAnalysis.missingCores(ecp, molecularCharge: nil) == [0, 0, 0], "all-electron")
        ecp.atomicNumbers[0] = 37   // Rb with 28 core electrons replaced, on water's 10 electrons: a cation
        try expect(WavefunctionAnalysis.missingCores(ecp, molecularCharge: nil) == [28, 0, 0], "ECP")
        try expectClose(ElectrostaticPotential(wavefunction: ecp).evaluate(atBohr: [Vec3(0, 0, 200)])[0] * 200, 1, tol: 0.02)
        let xtb = try load("analysis/h2co_xtb.molden")
        try expect(WavefunctionAnalysis.missingCores(xtb, molecularCharge: 0).reduce(0, +) == 4)
        try expect(abs(ElectrostaticPotential(wavefunction: xtb).evaluate(atBohr: [Vec3(0, 0, 200)])[0] * 200) < 0.02, "far from a neutral molecule the potential vanishes")
    }
}
