import Foundation
import MolCore
import MolIO
import MolSIMD

// Coordinates tab ▸ XYZ (MolIO `XYZText`): generate, parse as you type, apply onto the structure.

fileprivate func xtWater() -> Molecule {
    var m = Molecule(atoms: [
        Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0.1173)),
        Atom(id: 1, atomicNumber: 1, position: Vec3(0, 0.7572, -0.4692)),
        Atom(id: 2, atomicNumber: 1, position: Vec3(0, -0.7572, -0.4692)),
    ], title: "water")
    m.perceiveBonds()
    return m
}

fileprivate func xtError(_ text: String) -> XYZTextError? {
    do { _ = try XYZText.parse(text); return nil } catch let e as XYZTextError { return e } catch { return nil }
}

extension Checks {
    static let ioXYZText: [Check] = [
        Check("io.xyztext.makeRoundTrips") {
            let w = xtWater()
            let text = XYZText.make(w)
            try expect(text.split(separator: "\n").first == "3", "count line: \(text)")
            let p = try XYZText.parse(text)
            try expect(p.atoms.map(\.atomicNumber) == [8, 1, 1], "elements")
            for (a, b) in zip(p.atoms, w.atoms) { try expect(simd_distance(a.position, b.position) < 1e-6, "positions") }
            try expect(p.title == "water", "title '\(p.title)'")
        },
        Check("io.xyztext.parsesBareLines") {
            let p = try XYZText.parse("O 0 0 0.1173\r\nH\t0 0.7572 -0.4692\r\nH 0 -0.7572 -0.4692\r\n\r\n")
            try expect(p.atoms.count == 3 && p.title.isEmpty, "\(p.atoms.count) atoms, title '\(p.title)'")
            try expectClose(p.atoms[1].position.y, 0.7572)
        },
        Check("io.xyztext.toleratesWrongCount") {
            let p = try XYZText.parse("5\nwater\nO 0 0 0.1173\nH 0 0.7572 -0.4692\nH 0 -0.7572 -0.4692\n")
            try expect(p.atoms.count == 3, "\(p.atoms.count) atoms")
        },
        Check("io.xyztext.reportsLine") {
            let bad = try xtError("3\nwater\nO 0 0 0\nH 0 abc 0\nH 0 1 0").orThrow("bad number throws")
            try expect(bad.line == 4 && bad.message.contains("abc"), "\(bad)")
            try expect(bad.localizedDescription.hasPrefix("Line 4: "), bad.localizedDescription)
            let el = try xtError("O 0 0 0\nH 0 1 0\nQq 0 0 0").orThrow("unknown element throws")
            try expect(el.line == 3 && el.message.contains("Qq"), "\(el)")
            let short = try xtError("O 0 0").orThrow("short line throws")
            try expect(short.line == 1, "\(short)")
            let empty = try xtError("").orThrow("empty throws")
            try expect(empty.line == 1 && empty.message == "no atoms", "\(empty)")
        },
        Check("io.xyztext.applyKeepsExactPositions") {
            var w = xtWater()
            w.atoms[0].label = "O1"
            w.atoms[0].customColor = SIMD3(1, 0, 0)
            let bonds = w.bonds.count
            let edited = "3\nwater\nO 0 0 0.1173\nH 0 1.0 -0.5\nH 0 -0.7572 -0.4692\n"
            let (m, mode) = XYZText.apply(try XYZText.parse(edited), onto: w)
            try expect(mode == .positions, "\(mode)")
            try expect(m.atoms[1].position == Vec3(0, 1.0, -0.5), "exact position, got \(m.atoms[1].position)")
            try expect(m.bonds.count == bonds && m.atoms[0].label == "O1" && m.atoms[0].customColor == SIMD3(1, 0, 0), "kept")
        },
        Check("io.xyztext.applyRebuildsOnNewAtoms") {
            var w = xtWater()
            w.charge = 1
            let edited = XYZText.make(w) + "H 0 0 1.1\n"
            let (m, mode) = XYZText.apply(try XYZText.parse(edited), onto: w)
            try expect(mode == .replace && m.atoms.count == 4, "\(mode) \(m.atoms.count)")
            try expect(m.title == "water" && m.charge == 1, "kept title/charge")
            try expect(!m.bonds.isEmpty, "bonds perceived")
        },
        Check("io.xyztext.countLineWithoutTitle") {
            // A count line straight followed by atoms (no title): the first atom must not be taken as the title.
            let p = try XYZText.parse("3\nO 0 0 0.1173\nH 0 0.7572 -0.4692\nH 0 -0.7572 -0.4692\n")
            try expect(p.atoms.map(\.atomicNumber) == [8, 1, 1] && p.title.isEmpty, "\(p.atoms.count) atoms, title '\(p.title)'")
        },
        Check("io.xyztext.applyRebuildKeepsCell") {
            var w = xtWater()
            w.cell = UnitCell(a: Vec3(10, 0, 0), b: Vec3(0, 10, 0), c: Vec3(0, 0, 10))
            let (m, mode) = XYZText.apply(try XYZText.parse(XYZText.make(w) + "H 0 0 1.1\n"), onto: w)
            try expect(mode == .replace && m.cell == w.cell, "cell kept on rebuild")
        },
        Check("io.xyztext.gaussianPastes") {
            // Gaussian input with a freeze flag: "C  -1  x y z" / "C 0 x y z".
            let frz = try XYZText.parse("C  -1  0.5 1.0 2.0\nO   0  1.7 1.0 2.0")
            try expect(frz.atoms[0].position == Vec3(0.5, 1.0, 2.0) && frz.atoms[1].atomicNumber == 8, "freeze flag: \(frz.atoms.map(\.position))")
            // A row of Gaussian's Standard orientation table: centre, atomic number, type, x y z.
            let std = try XYZText.parse("  1   6   0   0.000000   0.000000   0.117300\n  2   1   0   0.000000   0.757200  -0.469200")
            try expect(std.atoms.map(\.atomicNumber) == [6, 1] && std.atoms[1].position == Vec3(0, 0.7572, -0.4692), "standard orientation: \(std.atoms.map(\.position))")
        },
    ]
}

fileprivate extension Optional {
    func orThrow(_ what: String) throws -> Wrapped {
        guard let v = self else { throw CheckFailure(description: "missing \(what)") }
        return v
    }
}
