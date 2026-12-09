import Foundation
import MolCore
@testable import MolIO

// deMon writes its results for Molden in Gaussian 94 output format, under a ".mol" name: the banner wins over the
// extension, and the old frequency layout ("Atom Atomic … Number" header, atoms that don't move left out) reads.
extension Checks {
    static let demonFixture = """
    This file represent a conversion of a deMon output in
    the G98 output format, suitable for the MOLDEN program.

     Entering Gaussian System

     Gaussian 94   deMon 2002

                       Input orientation:
     -------------------------------------------------------------------
     Center     Atomic              Coordinates (Angstroms)
     Number     Number             X           Y           Z
     -------------------------------------------------------------------
        1          8           0.000000    0.000000    0.117000
        2          1           0.000000    0.757000   -0.468000
        3          1           0.000000   -0.757000   -0.468000
     -------------------------------------------------------------------

     Harmonic frequencies (cm**-1) and normal coordinates:
                          1                       2                       3

     Frequencies --  1595.0000              3657.0000              3756.0000
     Red. masses --     1.0800                 1.0400                 1.0800
     Frc consts  --     0.0000                 0.0000                 0.0000
     IR Inten    --    70.0000                 2.0000                45.0000
     Raman Activ --     0.0000                -0.0000                 0.0000

     -----------------------------------------------------------------------------
     Atom Atomic  X      Y      Z        X      Y      Z        X      Y      Z
          Number
     -----------------------------------------------------------------------------
        1  8     0.00   0.00   0.07     0.00   0.00   0.05     0.00   0.07   0.00
        3  1     0.00   0.43  -0.56     0.00  -0.58  -0.40     0.00   0.55  -0.43

    """

    static let ioDemon: [Check] = [
        Check("io.gaussian.demonMolFile") {
            try expect(MoleculeFileFormat.detect(contents: demonFixture, fileName: "deMon.mol") == .gaussianOutput)
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("vv-demon-\(UUID().uuidString).mol")
            try demonFixture.write(to: u, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: u) }
            try expect(MoleculeFileFormat.detect(url: u) == .gaussianOutput, "banner beats the .mol extension")
            let f = try MolecularFileLoader.load(url: u)
            let modes = f.result?.normalModes ?? []
            try expect(f.molecules.last?.atoms.count == 3 && modes.count == 3, "\(f.molecules.last?.atoms.count ?? -1) atoms, \(modes.count) modes")
            try expect(abs(modes[0].frequency - 1595) < 1e-9 && modes[0].displacements.count == 3)
            // Atom 2 isn't listed: it doesn't move in these modes.
            try expect(modes[0].displacements[1] == Vec3(0, 0, 0) && abs(modes[0].displacements[2].y - 0.43) < 1e-9, "\(modes[0].displacements)")
            try expect(f.result?.extras?.program == "demon" && f.result?.extras?.programVersion == "2002", "program \(f.result?.extras?.program ?? "nil")")
            // A real MDL molfile is still an MDL molfile.
            try expect(MoleculeFileFormat.detect(contents: try readText(testDataURL("io/mol_ethanol.mol")), fileName: "x.mol") == .mol)
        },
    ]
}
