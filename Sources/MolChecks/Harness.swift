import Foundation

// Minimal test harness. Each team adds a file `<Team>Checks.swift` with
//   extension Checks { static let core: [Check] = [ Check("name") { try expect(...) } ] }
// and registers its array in `allChecks` below (one line per team).

struct Check: Sendable {
    let name: String
    let body: @Sendable () throws -> Void
    init(_ name: String, _ body: @escaping @Sendable () throws -> Void) { self.name = name; self.body = body }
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

// Typed array literal (not `as` cast) so the type checker stays fast as teams add lines.
let registeredChecks: [[Check]] = [
    // TEAM REGISTRATION — add one line each, e.g.  Checks.core,
    Checks.core,
    Checks.io,
    Checks.command + Checks.commandExport,
    Checks.analysis,
    Checks.compute,
    Checks.computeCluster,   // ComputeChecks+Cluster.swift (calculations on a cluster over SSH)
    Checks.buildCore + Checks.buildCalc + Checks.buildPlacement + Checks.buildGroups + Checks.buildModify + Checks.buildModifyMoving + Checks.buildManipulate,   // buildManipulate: BuildChecks+Manipulate.swift (tool cards)
    Checks.buildCatalog,   // BuildChecks+Catalog.swift (methods and basis sets of the Calculation Setup)
    Checks.wavefunction,   // IOChecks+Wavefunction.swift (.wfn/.wfx, printed MO coefficients)
    Checks.buildAtomColors,   // BuildChecks+AtomColor.swift (per-atom colours)
    Checks.depiction,   // CoreChecks+Depiction.swift (2D structure drawing)
    Checks.symmetryElements,   // CoreChecks+Symmetry.swift (symmetry elements for display)
    Checks.alignment,   // CoreChecks+Alignment.swift (layers: Kabsch, RMSD, atom matching)
    Checks.ligand,   // CoreChecks+Ligand.swift (ligand-residue contacts, diagram layout)
    Checks.interactions,   // CoreChecks+Interactions.swift (contacts never perceived as bonds; gauge ring rule)
    Checks.buildClipboard,   // BuildChecks+Clipboard.swift (copy/paste fragments, replace atom with fragment)
    Checks.stereo,   // CoreChecks+Stereo.swift (@/@@, / \, SMILES -> 3D, wedges)
    Checks.identity,   // CoreChecks+Identity.swift (InChI, R/S and E/Z, isotopes)
    Checks.collections,   // CoreChecks+Collections.swift (substructure, collection files, energy diagrams)
    Checks.nmr,            // NMRChecks.swift (shieldings, couplings, shifts, multiplets)
    Checks.spectra,        // SpectraChecks.swift (ECD, VCD, multiplet patterns, conformer averages)
    Checks.buildUserFragments,   // BuildChecks+UserFragments.swift (My Fragments, fragment icon sketch)
    Checks.buildComplex,   // BuildChecks+Complex.swift (metal complexes)
    Checks.buildSolvent,   // BuildChecks+Solvent.swift (solvent boxes)
    Checks.proteinSuperposition, Checks.ramachandran,   // CoreChecks+Protein.swift (alignment by sequence)
    Checks.buildPolymer,   // BuildChecks+Polymer.swift (peptides, DNA, RNA)
    [everyGroupIsRegistered],
]  // each team registers an array (fix by Lead 5, see CONTRACTS change log)
let allChecks: [Check] = registeredChecks.flatMap { $0 }

/// Every array of checks in this folder is used somewhere: one that nobody registers never runs, and nothing says so.
/// Reads the sources, so it only looks where they are.
private let everyGroupIsRegistered = Check("harness.everyGroupIsRegistered") {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "swift" }
    guard files.count > 10 else { print("    SKIP (no sources here)"); return }
    var groups: [String] = [], uses: [Substring: Int] = [:]
    for f in files {
        let text = try String(contentsOf: f, encoding: .utf8)
        for w in text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }) { uses[w, default: 0] += 1 }
        for piece in text.components(separatedBy: "static let ").dropFirst() {
            let name = piece.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if piece.dropFirst(name.count).hasPrefix(": [Check]") { groups.append(String(name)) }
        }
    }
    let forgotten = groups.filter { uses[Substring($0), default: 0] < 2 }
    try expect(groups.count > 100 && forgotten.isEmpty, "\(groups.count) groups, not registered: \(forgotten)")
}

@main
struct CheckRunner {
    static func main() {
        #if os(Windows)
        // `molscope-check --tool <name> ...`: stand-ins for /bin/echo, /bin/sh etc. (see CheckTools.swift).
        if CommandLine.arguments.count > 2, CommandLine.arguments[1] == CheckTool.flag { CheckTool.runHelper(Array(CommandLine.arguments.dropFirst(2))) }
        #endif
        #if !os(Windows)
        // Line-buffer stdout so a crash in CI (stdout is a pipe there) does not swallow the last lines. (The MSVC
        // runtime has no line buffering; the fflush after each check covers Windows.)
        setvbuf(stdout, nil, _IOLBF, 0)
        #endif
        let options = CheckOptions(Array(CommandLine.arguments.dropFirst()))
        if let dir = options.claims { ParallelChecks.work(options, claims: dir) }
        if options.jobs > 1 { exit(ParallelChecks.run(options) ? 0 : 1) }
        var failed = 0, ran = 0
        for c in allChecks where options.selects(c) {
            ran += 1
            let t0 = Date()
            do { try c.body(); print("PASS \(c.name)") } catch { failed += 1; print("FAIL \(c.name): \(error)") }
            if options.times { print(String(format: "    %.2f s", Date().timeIntervalSince(t0))) }
            fflush(stdout)  // when output is piped, a crash would otherwise lose the buffered results
        }
        print("\(ran - failed)/\(ran) checks passed")
        exit(failed == 0 ? 0 : 1)
    }
}
