import Foundation
import MolCore
import MolIO
import MolAnalysis

// Collections and energy diagrams (macOS 0.6.0): substructure search (MolCore/Substructure.swift), the collection
// reader (MolIO/MoleculeCollection.swift) and the energy diagram layout / SVG / PDF (MolAnalysis/EnergyDiagram.swift).

fileprivate func sub(_ query: String, _ target: String) throws -> Bool {
    guard let q = SubstructureQuery(smiles: query) else { throw CheckFailure(description: "query \(query) did not parse") }
    return q.matches(try Molecule(smiles: target))
}

fileprivate func collectionFile(_ name: String) throws -> URL {
    let u = testDataURL("io/collections/\(name)")
    guard FileManager.default.fileExists(atPath: u.path) else {
        throw CheckFailure(description: "missing test file \(name)")
    }
    return u
}

extension Checks {
    static let collections: [Check] = [
        Check("substructure: benzene ring in aspirin, not in cyclohexane") {
            try expect(try sub("c1ccccc1", "CC(=O)Oc1ccccc1C(=O)O"), "aspirin")
            try expect(!(try sub("c1ccccc1", "C1CCCCC1")), "cyclohexane")
        },
        Check("substructure: aromatic query matches a Kekulé ring") {
            try expect(try sub("c1ccccc1O", "OC1=CC=CC=C1"), "phenol written Kekulé")
        },
        Check("substructure: bond orders and elements must match") {
            try expect(try sub("C=O", "CC(=O)C"), "ketone")
            try expect(!(try sub("C=O", "CCO")), "ethanol has no C=O")
            try expect(!(try sub("CN", "CCO")), "no nitrogen")
        },
        Check("substructure: * matches any atom, [#N] and ~ (SMARTS-like)") {
            try expect(try sub("*C(=O)O", "CC(=O)O"), "wildcard")
            try expect(try sub("[#7]C=O", "CC(=O)N"), "[#7]")
            try expect(try sub("C~O", "CC=O") && (try sub("C~O", "CCO")), "~ any bond")
            try expect(!(try sub("C~N", "CCO")), "~ still needs the elements")
        },
        Check("substructure: query larger than target, empty query") {
            try expect(!(try sub("CCCCCC", "CCC")), "larger")
            try expect(SubstructureQuery(smiles: "C1CC((") == nil, "bad query is nil")
        },
        Check("collection: SMILES file skips comments and a header, keeps broken lines") {
            let c = try MoleculeCollection.read(url: try collectionFile("drugs.smi"))
            try expect(c.kind == .smiles && c.entries.count == 10, "\(c.entries.count) entries")
            try expect(c.entries[0].name == "aspirin" && c.entries[0].formula == "C9H8O4", c.entries[0].formula)
            try expect(c.entries[8].molecule == nil && c.entries[8].problem != nil, "broken line kept as an entry")
            try expect(!(c.entries[4].stereo?.tetrahedral.isEmpty ?? true), "L-alanine keeps its @@")
        },
        Check("collection: SDF with a broken record and a NAME item") {
            let c = try MoleculeCollection.read(url: try collectionFile("mixed.sdf"))
            try expect(c.entries.count == 4 && c.entries.map(\.name) == ["ethanol", "benzene", "broken record", "acetic acid"],
                       c.entries.map(\.name).joined(separator: ", "))
            try expect(c.entries[2].molecule == nil && c.columns == ["ID", "MW", "NAME"], "\(c.columns)")
            try expect(c.entries[0].properties.first?.value == "E-001", "properties")
        },
        Check("collection: CSV picks the SMILES and name columns, quoted fields") {
            let c = try MoleculeCollection.read(url: try collectionFile("drugs.csv"))
            try expect(c.smilesColumn == "smiles" && c.entries.count == 5 && c.entries[0].name == "aspirin", "\(c.entries.first?.name ?? "")")
            try expect(c.columns == ["id", "logP", "activity"], "\(c.columns)")
            try expect(c.entries[0].properties.last?.value == "active, weak" && c.entries[4].properties.last?.value == "said \"maybe\"",
                       c.entries[4].properties.map(\.value).joined(separator: "|"))
        },
        Check("collection: CSV without a SMILES header finds the column by content; semicolons") {
            let c = try MoleculeCollection.parse("Compound;Structure;pIC50\nA;c1ccccc1O;5.1\nB;CCN;4.2\n", kind: .csv)
            try expect(c.smilesColumn == "Structure" && c.entries.map(\.name) == ["A", "B"] && c.entries[1].formula == "C2H7N",
                       "\(c.smilesColumn ?? "nil") \(c.entries.map(\.formula))")
        },
        Check("collection: no SMILES column is an error") {
            do { _ = try MoleculeCollection.parse("a,b\n1,2\n", kind: .csv); throw CheckFailure(description: "no error") }
            catch is MoleculeCollection.ReadError {}
        },
        Check("energy diagram: relative energies, units and formatting") {
            var d = EnergyDiagram(levels: [EnergyLevel(label: "R", energy: -100), EnergyLevel(label: "TS", energy: -99.95, isTransitionState: true),
                                           EnergyLevel(label: "P", energy: -100.02)])
            try expect(abs(d.relative[1] - 31.375) < 1e-3 && d.formatted(d.relative[1]) == "+31.4" && d.formatted(d.relative[2]) == "−12.6",
                       "\(d.relative)")
            d.unit = .kJ; try expect(abs(d.relative[1] - 131.275) < 1e-3, "kJ")
            d.unit = .eV; try expect(abs(d.relative[1] - 1.3606) < 1e-3, "eV")
            d.unit = .hartree; d.decimals = 4; try expect(d.formatted(d.relative[1]) == "+0.0500", d.formatted(d.relative[1]))
            d.referenceIndex = 2; try expect(abs(d.relative[2]) < 1e-12, "reference")
            try expect(d.formatted(-0.00001) == "0.0000", "negative zero")
        },
        Check("energy diagram: nice ticks and tick labels") {
            try expect(EnergyDiagram.niceTicks(-3, 37) == [-10, 0, 10, 20, 30], "\(EnergyDiagram.niceTicks(-3, 37))")
            let t = EnergyDiagram.niceTicks(-0.004, 0.051)
            try expect(EnergyDiagram.tickLabels(t) == ["−0.02", "0.00", "0.02", "0.04"], "\(EnergyDiagram.tickLabels(t))")
        },
        Check("energy diagram: layout, SVG and PDF") {
            var d = EnergyDiagram(levels: [EnergyLevel(label: "A", energy: 0), EnergyLevel(label: "TS‡", energy: 0.03, isTransitionState: true),
                                           EnergyLevel(label: "B", energy: -0.01)])
            d.title = "Test (profile)"
            let prims = d.layout(width: 760, height: 460)
            let lines = prims.filter { if case .line = $0 { return true }; return false }
            try expect(lines.contains { if case let .line(_, _, w, _, acc, _) = $0 { return acc && w > 3 }; return false }, "TS level in accent")
            let svg = d.svg()
            try expect(svg.contains("stroke-dasharray") && svg.contains(">TS‡</text>") && svg.contains("ΔG (kcal/mol)"), "svg")
            let pdf = String(decoding: d.pdf(), as: UTF8.self)
            try expect(pdf.hasPrefix("%PDF-1.4") && pdf.contains("/Symbol") && pdf.contains("(Test \\(profile\\)) Tj"), "pdf text")
            // xref offsets point at the objects
            let bytes = Array(pdf.utf8)
            guard let r = pdf.range(of: "xref\n0 9\n0000000000 65535 f \n") else { throw CheckFailure(description: "xref") }
            let first = Int(pdf[r.upperBound...].prefix(10))!
            try expect(String(decoding: bytes[first..<(first + 7)], as: UTF8.self) == "1 0 obj", "offset")
        },
    ]
}
