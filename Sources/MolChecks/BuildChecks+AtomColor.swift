import Foundation
import MolCore
import MolBuild

extension Checks {
    static let buildAtomColors: [Check] = [
        Check("build.atomColor.followsEditsAndCodable") {
            // A custom colour lives on the atom: it survives deleting other atoms (renumbering) and a JSON
            // round trip; data saved before the field existed still decodes (nil = element colour).
            var m = Molecule()
            for (i, z) in [6, 6, 8, 6, 1].enumerated() { _ = m.addAtom(atomicNumber: z, position: Vec3(Double(i) * 1.5, 0, 0)) }
            m.atoms[3].customColor = SIMD3(0.1, 0.8, 0.3)
            Editing.deleteAtoms(&m, [0, 4])
            try expect(m.atoms[2].customColor == SIMD3(0.1, 0.8, 0.3) && m.atoms[2].atomicNumber == 6, "colour moved with the atom")
            try expect(m.atoms.filter { $0.customColor != nil }.count == 1)
            let back = try JSONDecoder().decode(Molecule.self, from: JSONEncoder().encode(m))
            try expect(back == m)
            let old = #"{"id":0,"atomicNumber":8,"position":[0,0,0],"charge":0}"#
            let a = try JSONDecoder().decode(Atom.self, from: Data(old.utf8))
            try expect(a.customColor == nil && a.atomicNumber == 8)
        },
    ]
}
