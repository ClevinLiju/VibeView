import Foundation

// Minimal test harness. Each team adds a file `<Team>Checks.swift` with
//   extension Checks { static let core: [Check] = [ Check("name") { try expect(...) } ] }
// and registers its array in `allChecks` below (one line per team).

struct Check {
    let name: String
    let body: () throws -> Void
    init(_ name: String, _ body: @escaping () throws -> Void) { self.name = name; self.body = body }
}

struct CheckFailure: Error, CustomStringConvertible { let description: String }

func expect(_ cond: @autoclosure () throws -> Bool, _ msg: @autoclosure () throws -> String = "", file: StaticString = #fileID, line: UInt = #line) throws {
    if try !cond() { throw CheckFailure(description: "\(file):\(line) \(try msg())") }
}

func expectClose(_ a: Double, _ b: Double, tol: Double = 1e-6, file: StaticString = #fileID, line: UInt = #line) throws {
    try expect(abs(a - b) <= tol, "\(a) != \(b) (tol \(tol))", file: file, line: line)
}

func testDataURL(_ name: String) -> URL {
    Bundle.module.url(forResource: "TestData", withExtension: nil)!.appendingPathComponent(name)
}

enum Checks {}

let allChecks: [Check] = ([
    // TEAM REGISTRATION — add one line each, e.g.  Checks.core,
    Checks.core + Checks.depiction + Checks.smiles3D + Checks.symmetryDisplay + Checks.stereo + Checks.energyDiagram + Checks.substructure,
    Checks.io,
    Checks.command + Checks.commandExport,
    Checks.analysis,
    Checks.render,
    Checks.compute,
    Checks.buildCore + Checks.buildCalc + Checks.buildPlacement + Checks.buildGroups + Checks.buildCatalog + Checks.buildModify + Checks.buildModifyMoving + Checks.buildAtomColors + Checks.buildManipulate + Checks.buildUserFragments,
    Checks.wavefunction,   // IOChecks+Wavefunction.swift (.wfn/.wfx, printed MO coefficients)
    Checks.nmr,            // NMRChecks.swift (shieldings, couplings, shifts, multiplets)
    Checks.spectra,        // SpectraChecks.swift (ECD, VCD, multiplet patterns, conformer averages)
    Checks.port,           // PortChecks.swift (sequences, assemblies, ligand diagrams, conformer means, NMR curve)
    Checks.ligand,         // CoreChecks+Ligand.swift (ligand-residue contacts, diagram layout)
    Checks.buildClipboard,   // BuildChecks+Clipboard.swift (copy/paste fragments, replace atom with fragment)
    Checks.resultsTools,   // ResultsToolsChecks.swift (measured spectra, supporting information, nucleic acids, live steps)
] as [[Check]]).flatMap { $0 }  // each team registers an array (fix by Lead 5, see CONTRACTS change log)

@main
struct CheckRunner {
    static func main() {
        // Line-buffer stdout so a crash in CI (stdout is a pipe there) does not swallow the last lines.
        setvbuf(stdout, nil, _IOLBF, 0)
        let filter = CommandLine.arguments.dropFirst().first
        var failed = 0, ran = 0
        // Network checks ("live.*") run only when asked for by name.
        let pool = allChecks + (filter?.hasPrefix("live") == true ? Checks.liveLookup : [])
        for c in pool where filter == nil || c.name.contains(filter!) {
            ran += 1
            do { try c.body(); print("PASS \(c.name)") } catch { failed += 1; print("FAIL \(c.name): \(error)") }
        }
        print("\(ran - failed)/\(ran) checks passed")
        exit(failed == 0 ? 0 : 1)
    }
}
