import Foundation
import MolCore
import MolIO
@testable import MolCommand

private final class MockContext: CommandContext {
    var molecule: Molecule
    var selection: Set<Int> = []
    var currentDirectory: URL = URL(fileURLWithPath: NSTemporaryDirectory())
    var calls: [String] = []
    var undoStack: [Molecule] = []
    var redoStack: [Molecule] = []
    init(_ m: Molecule) { molecule = m }
    func open(urls: [URL]) throws { calls.append("open:" + urls.map { $0.lastPathComponent }.joined(separator: ",")) }
    func setMolecule(_ m: Molecule, actionName: String) { undoStack.append(molecule); redoStack = []; molecule = m; calls.append("set:\(actionName)") }
    func setHydrogensVisible(_ v: Bool) { calls.append("hyd:\(v)") }
    func setHidden(_ atoms: Set<Int>, hidden: Bool) { calls.append("hidden:\(hidden):\(atoms.sorted())") }
    func setStyle(_ s: DisplayStyleName) { calls.append("style:\(s.rawValue)") }
    func setColor(_ c: CommandColor, atoms: Set<Int>) { calls.append("color:\(Int(c.r * 255)),\(Int(c.g * 255)),\(Int(c.b * 255)):\(atoms.sorted())") }
    func setLabels(_ k: LabelKind?) { calls.append("labels:\(k?.rawValue ?? "off")") }
    func addMeasurement(atoms: [Int]) { calls.append("measure:\(atoms)") }
    func rotate(axis: Axis, degrees: Double) { calls.append("turn:\(axis.rawValue):\(degrees)") }
    func showOrbital(_ w: OrbitalSelector) throws { calls.append("orb:\(w)") }
    func setOrbitalLook(_ m: String) throws { calls.append("look:\(m)") }
    func setLocalizedOrbitals(_ on: Bool, method: String?) throws { calls.append("loc:\(on):\(method ?? "-")") }
    func followPathOrbitals(_ mode: String) throws -> String { calls.append("path:\(mode)"); return "ok" }
    func setOrbitalIso(_ v: OrbitalIsoSetting) throws { calls.append("iso:\(v)") }
    func keepOrbital(_ w: OrbitalSelector?) throws -> String { calls.append("keep:\(w.map { "\($0)" } ?? "shown")"); return "MO 5" }
    func showVibration(_ m: Int?) throws { calls.append("vib:\(m.map(String.init) ?? "off")") }
    func exportImage(to url: URL, width: Int?, height: Int?) throws { calls.append("img:\(url.lastPathComponent):\(width ?? 0)x\(height ?? 0)") }
    func undo() -> Bool { guard let m = undoStack.popLast() else { return false }; redoStack.append(molecule); molecule = m; return true }
    func redo() -> Bool { guard let m = redoStack.popLast() else { return false }; undoStack.append(molecule); molecule = m; return true }
}

private func water() -> Molecule {
    Molecule(atoms: [
        Atom(id: 0, atomicNumber: 8, position: Vec3(0, 0, 0)),
        Atom(id: 1, atomicNumber: 1, position: Vec3(0.9572, 0, 0)),
        Atom(id: 2, atomicNumber: 1, position: Vec3(-0.239987, 0.926627, 0)),
    ], bonds: [Bond(0, 1), Bond(0, 2)])
}

/// Water plus a far-away helium atom (two fragments).
private func waterHe() -> Molecule {
    var m = water()
    m.atoms.append(Atom(id: 3, atomicNumber: 2, position: Vec3(10, 0, 0)))
    return m
}

private func ethanol() -> Molecule {
    // C1 C2 O3 H4 (hydroxyl) H5 H6 on C1 ... a rough hand-built geometry
    Molecule(atoms: [
        Atom(id: 0, atomicNumber: 6, position: Vec3(0, 0, 0)),
        Atom(id: 1, atomicNumber: 6, position: Vec3(1.52, 0, 0)),
        Atom(id: 2, atomicNumber: 8, position: Vec3(2.0, 1.35, 0)),
        Atom(id: 3, atomicNumber: 1, position: Vec3(2.95, 1.35, 0)),
        Atom(id: 4, atomicNumber: 1, position: Vec3(-0.4, 1.0, 0)),
    ], bonds: [Bond(0, 1), Bond(1, 2), Bond(2, 3), Bond(0, 4)])
}

private func ex(_ ctx: MockContext, _ line: String) -> [CommandResult] { CommandExecutor(context: ctx).execute(line) }
private func spec(_ s: String, _ m: Molecule, sel: Set<Int> = []) throws -> Set<Int> {
    try AtomSpec.parse(s).evaluate(in: m, selection: sel)
}

extension Checks {
    static let command: [Check] = [
        Check("command.tokenizer.basic") {
            let c = try CommandTokenizer.parse("Open  a.xyz   b.xyz")
            try expect(c.count == 1 && c[0].name == "open" && c[0].arguments == ["a.xyz", "b.xyz"], "\(c)")
        },
        Check("command.tokenizer.quotes") {
            let c = try CommandTokenizer.parse(#"open "my file.xyz" 'x y' plain"#)
            try expect(c[0].arguments == ["my file.xyz", "x y", "plain"], "\(c[0].arguments)")
        },
        Check("command.tokenizer.quotedNetworkPath") {
            #if os(Windows)
            let far = "\\\\server\\my share\\x.xyz"
            try expect(try CommandTokenizer.words("open \"\(far)\"") == ["open", far], "as Windows writes it")
            try expect(try CommandTokenizer.words("open '\(far.replacingOccurrences(of: "\\", with: "\\\\"))'") == ["open", far], "escaped")
            try expect(try CommandTokenizer.words("open \"\\\\data\\\\x.xyz\"") == ["open", "\\data\\x.xyz"], "an escaped local path")
            try expect(try CommandTokenizer.words("label 1 \"\\\\\"") == ["label", "1", "\\"], "one backslash")
            #endif
        },
        Check("command.tokenizer.escapes") {
            let c = try CommandTokenizer.parse(#"echo "a\"b" "t\\x" a\ b"#)
            try expect(c[0].arguments == ["a\"b", "t\\x", "a b"], "\(c[0].arguments)")
        },
        Check("command.tokenizer.comments") {
            let c = try CommandTokenizer.parse("select C # pick carbons\n# whole line\npwd")
            try expect(c.count == 2 && c[0].arguments == ["C"] && c[1].name == "pwd", "\(c)")
            try expect(c[0].raw == "select C", c[0].raw)
            let q = try CommandTokenizer.parse(#"open "a#b""#)
            try expect(q[0].arguments == ["a#b"], "\(q)")
        },
        Check("command.tokenizer.hexColor") {
            let c = try CommandTokenizer.parse("color all #ff8800 ; pwd")
            try expect(c.count == 2 && c[0].arguments == ["all", "#ff8800"], "\(c)")
        },
        Check("command.tokenizer.separators") {
            let c = try CommandTokenizer.parse("pwd; ls ;;\n\n info")
            try expect(c.map(\.name) == ["pwd", "ls", "info"], "\(c.map(\.name))")
        },
        Check("command.tokenizer.unterminated") {
            do { _ = try CommandTokenizer.parse("open ok \"bad"); try expect(false, "should throw") }
            catch let e as TokenizerError { try expect(e.column == 9, "column \(e.column)") }
        },
        Check("command.paths.resolve") {
            #if os(Windows)
            // Same cases with drive-letter paths; expectations are built with URL APIs so separators match.
            let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL
            let cwd = root.appendingPathComponent("a/b", isDirectory: true)
            func p(_ rel: String) -> String { root.appendingPathComponent(rel).standardizedFileURL.path }
            try expect(CommandPaths.resolve("c.xyz", cwd: cwd).path == p("a/b/c.xyz"), CommandPaths.resolve("c.xyz", cwd: cwd).path)
            try expect(CommandPaths.resolve("../c.xyz", cwd: cwd).path == p("a/c.xyz"), CommandPaths.resolve("../c.xyz", cwd: cwd).path)
            let abs = URL(fileURLWithPath: "C:\\etc\\x").standardizedFileURL.path
            try expect(CommandPaths.resolve("C:\\etc\\x", cwd: cwd).path == abs, CommandPaths.resolve("C:\\etc\\x", cwd: cwd).path)
            try expect(CommandPaths.resolve("C:/etc/x", cwd: cwd).path == abs, CommandPaths.resolve("C:/etc/x", cwd: cwd).path)
            let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).standardizedFileURL
            try expect(CommandPaths.resolve("~/foo", cwd: cwd).path == home.appendingPathComponent("foo").standardizedFileURL.path,
                       CommandPaths.resolve("~/foo", cwd: cwd).path)
            try expect(CommandPaths.resolve("~", cwd: cwd).path == home.path, CommandPaths.resolve("~", cwd: cwd).path)
            try expect(CommandPaths.resolve("./x/../y", cwd: cwd).path == p("a/b/y"), CommandPaths.resolve("./x/../y", cwd: cwd).path)
            try expect(CommandPaths.resolve(".\\x\\..\\y", cwd: cwd).path == p("a/b/y"), CommandPaths.resolve(".\\x\\..\\y", cwd: cwd).path)
            // The root of a drive ("C:\" was looked for in the working directory) and network paths (they lost one slash and
            // became local ones); ".." leads neither out of the drive nor to another share or computer.
            let share = URL(fileURLWithPath: "\\\\localhost\\none$\\a\\b", isDirectory: true)
            for (s, from, want) in [("C:\\", cwd, "C:/"), ("C:/", cwd, "C:/"), ("C:", cwd, "C:/"), ("C:\\a\\..\\..\\..", cwd, "C:/"), ("C:\\..\\a", cwd, "C:/a"),
                                    ("\\\\localhost\\none$\\x.xyz", cwd, "//localhost/none$/x.xyz"), ("//localhost/none$/a/../x.xyz", cwd, "//localhost/none$/x.xyz"),
                                    ("\\\\localhost\\none$", cwd, "//localhost/none$/"), ("\\\\.\\pipe\\x", cwd, "//./pipe/x"), ("x.xyz", share, "//localhost/none$/a/b/x.xyz"),
                                    ("..\\..\\..\\..\\other\\share\\x.xyz", share, "//localhost/none$/other/share/x.xyz")] {
                let got = CommandPaths.resolve(s, cwd: from).path
                try expect(got == want, "\(s): \(got)")
            }
            // Commands at the root of a drive, and Tab in any case of the letters.
            let drive = String((ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows").prefix(2)), ctx = MockContext(water())
            ctx.currentDirectory = cwd
            let ls = ex(ctx, "ls \(drive)\\")
            try expect(ls[0].success && ls[0].messages.contains { $0.text.lowercased() == "windows/" }, "ls \(drive)\\: \(ls[0].messages.count) names")
            try expect(ex(ctx, "cd \(drive)\\")[0].success && ctx.currentDirectory.path.lowercased() == drive.lowercased() + "/", ctx.currentDirectory.path)
            let tab = CommandCompleter.candidates(for: "cd \(drive)\\wind", cwd: cwd)
            try expect(tab.contains { $0.lowercased() == drive.lowercased() + "\\windows/" }, "\(tab)")
            #else
            let cwd = URL(fileURLWithPath: "/tmp/a/b")
            try expect(CommandPaths.resolve("c.xyz", cwd: cwd).path == "/tmp/a/b/c.xyz")
            try expect(CommandPaths.resolve("../c.xyz", cwd: cwd).path == "/tmp/a/c.xyz")
            try expect(CommandPaths.resolve("/etc/x", cwd: cwd).path == "/etc/x")
            try expect(CommandPaths.resolve("~/foo", cwd: cwd).path == NSHomeDirectory() + "/foo")
            try expect(CommandPaths.resolve("~", cwd: cwd).path == URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path)
            try expect(CommandPaths.resolve("./x/../y", cwd: cwd).path == "/tmp/a/b/y")
            #endif
        },
        Check("command.paths.glob") {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("molcmd-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            for n in ["b.xyz", "a.xyz", "c.pdb", "a1.xyz", ".hidden.xyz"] { try "x".write(to: dir.appendingPathComponent(n), atomically: true, encoding: .utf8) }
            try expect(CommandPaths.expand("*.xyz", cwd: dir).map(\.lastPathComponent) == ["a.xyz", "b.xyz"] || CommandPaths.expand("*.xyz", cwd: dir).map(\.lastPathComponent) == ["a.xyz", "a1.xyz", "b.xyz"] , "star")
            try expect(CommandPaths.expand("*.xyz", cwd: dir).count == 3)
            try expect(CommandPaths.expand("?.xyz", cwd: dir).map(\.lastPathComponent) == ["a.xyz", "b.xyz"])
            try expect(CommandPaths.expand("[ab].xyz", cwd: dir).count == 2)
            try expect(CommandPaths.expand("*.nothing", cwd: dir).isEmpty)
            try expect(CommandPaths.expand("plain.txt", cwd: dir).count == 1)
            let ctx = MockContext(water()); ctx.currentDirectory = dir
            let r = ex(ctx, "open ?.xyz c.pdb")
            try expect(r[0].success && ctx.calls == ["open:a.xyz,b.xyz,c.pdb"], "\(r) \(ctx.calls)")
            let r2 = ex(ctx, "open *.zzz")
            try expect(!r2[0].success)
        },
        Check("command.completion.spacesInNames") {
            // Names with spaces were completed without quotes or escapes: the command then failed on "Program".
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vv-tab-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("My Files/more"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            for n in ["a b.xyz", "it's.mol", "users' data.xyz"] { try Data("x".utf8).write(to: dir.appendingPathComponent("My Files/" + n)) }
            for (typed, full, opened) in [("open My", "open My\\ Files/", nil), ("open My\\ Files/a", "open My\\ Files/a\\ b.xyz", "a b.xyz"),
                                          ("open \"My Files/a", "open \"My Files/a b.xyz\"", "a b.xyz"), ("open 'My F", "open 'My Files/", nil),
                                          ("open My\\ Files/it", "open My\\ Files/it\\'s.mol", "it's.mol"), ("open 'My Files/it", "open \"My Files/it's.mol\"", "it's.mol"),
                                          ("open 'My Files/us", "open \"My Files/users' data.xyz\"", "users' data.xyz"), ("open \"My Files/us", "open \"My Files/users' data.xyz\"", "users' data.xyz"),
                                          ("open My\\ Files/us", "open My\\ Files/users\\'\\ data.xyz", "users' data.xyz"),
                                          ("pwd; open x.xyz My\\ Files/a", "pwd; open x.xyz My\\ Files/a\\ b.xyz", nil), ("cd My\\ Files/m", "cd My\\ Files/more/", nil)] as [(String, String, String?)] {
                let c = CommandCompleter.candidates(for: typed, cwd: dir)
                let line = String(typed.prefix(CommandCompleter.wordStart(in: typed))) + (c.first ?? "?")
                try expect(c.count == 1 && line == full, "\(typed): \(c)")
                guard let opened else { continue }
                let ctx = MockContext(water()); ctx.currentDirectory = dir
                try expect(ex(ctx, line)[0].success && ctx.calls == ["open:" + opened], "\(line): \(ctx.calls)")
            }
            try expect(CommandCompleter.candidates(for: "sty", cwd: dir) == ["style"] && CommandCompleter.wordStart(in: "select C; sty") == 10, "command names")
            try expect(CommandCompleter.candidates(for: "style ", cwd: dir).contains("cartoon") && CommandCompleter.wordStart(in: "style ") == 6, "a new word")
            try expect(CommandCompleter.wordStart(in: "open \"C:\\dir\\\" b") == 15 && CommandCompleter.wordStart(in: "") == 0, "a quoted folder before it")
        },
        Check("command.spec.basic") {
            let m = water()
            try expect(try spec("all", m) == [0, 1, 2])
            try expect(try spec("none", m).isEmpty)
            try expect(try spec("H", m) == [1, 2])
            try expect(try spec("h", m) == [1, 2])
            try expect(try spec("O,H", m) == [0, 1, 2])
            try expect(try spec("1", m) == [0])
            try expect(try spec("2-3", m) == [1, 2])
            try expect(try spec("1,3", m) == [0, 2])
        },
        Check("command.spec.combinators") {
            let m = ethanol()
            try expect(try spec("C | O", m) == [0, 1, 2])
            try expect(try spec("C or O", m) == [0, 1, 2])
            try expect(try spec("C&1-1", m) == [0])
            try expect(try spec("1-3 and not C", m) == [2])
            try expect(try spec("~H", m) == [0, 1, 2])
            try expect(try spec("(C | H) & ~4", m) == [0, 1, 4])
        },
        Check("command.spec.selectionFragmentWithin") {
            let m = waterHe()
            try expect(try spec("sel", m, sel: [2]) == [2])
            try expect(try spec("selection", m) == [])
            try expect(try spec("fragment 1", m) == [0, 1, 2])
            try expect(try spec("fragment 2", m) == [3])
            try expect(try spec("within 1.0 of O", m) == [0, 1, 2])
            try expect(try spec("within 1.0 of 2", m) == [0, 1])  // O-H 0.957 Å in, H-H 1.51 Å out
            try expect(try spec("within 0.5 of 2", m) == [1])
            try expect(try spec("within 1.0 of He", m) == [3])
            try expect(try spec("within 12 of He", m) == [0, 1, 2, 3])
            try expect(try spec("within 1.0 of sel", m, sel: [1]) == [0, 1])
        },
        Check("command.spec.errors") {
            for bad in ["", "0", "5-3", "Xx", "within", "within 2 of", "( C", "C |", "fragment", "fragment 0"] {
                do { _ = try AtomSpec.parse(bad); try expect(false, "'\(bad)' should fail") } catch is CommandError {}
            }
            // A huge range is refused at once instead of being written out (it used to take minutes and gigabytes).
            let t0 = Date()
            do { _ = try AtomSpec.parse("1-99999999"); try expect(false, "huge range") } catch is CommandError {}
            try expect(Date().timeIntervalSince(t0) < 1, "huge range is slow")
            // Thousands of nested or chained operators are refused (they overflowed the stack).
            for deep in [String(repeating: "( ", count: 50_000) + "C", String(repeating: "not ", count: 50_000) + "C",
                         String(repeating: "within 1 of ", count: 20_000) + "C", "C" + String(repeating: " or C", count: 50_000)] {
                do { _ = try AtomSpec.parse(deep); try expect(false, "deep specification") } catch is CommandError {}
            }
            _ = try AtomSpec.parse("C" + String(repeating: " or C", count: 300)).evaluateChecked(in: water(), selection: [])
            do { _ = try AtomSpec.parse("9").evaluateChecked(in: water(), selection: []); try expect(false, "range") } catch is CommandError {}
            do { _ = try AtomSpec.parse("fragment 3").evaluateChecked(in: water(), selection: []); try expect(false, "frag") } catch is CommandError {}
        },
        Check("command.exec.select") {
            let ctx = MockContext(water())
            let r = ex(ctx, "select O,1-2")
            try expect(r.count == 1 && r[0].success && ctx.selection == [0, 1], "\(r)")
            try expect(r[0].value == .atoms([0, 1]))
            _ = ex(ctx, "select H & ~sel")
            try expect(ctx.selection == [2], "\(ctx.selection)")
        },
        Check("command.exec.measureDistance") {
            let ctx = MockContext(water())
            let r = ex(ctx, "measure distance 1 2")
            guard case .number(let v, let u)? = r[0].value else { throw CheckFailure(description: "no value \(r)") }
            try expectClose(v, 0.9572, tol: 1e-9); try expect(u == "Å")
            try expect(ctx.calls == ["measure:[0, 1]"], "\(ctx.calls)")
        },
        Check("command.exec.measureAngle") {
            let ctx = MockContext(water())
            let r = ex(ctx, "measure angle 2 1 3")
            guard case .number(let v, let u)? = r[0].value else { throw CheckFailure(description: "no value") }
            try expectClose(v, 104.52, tol: 0.02); try expect(u == "°")
        },
        Check("command.exec.measureDihedralAndErrors") {
            let ctx = MockContext(ethanol())
            let r = ex(ctx, "measure dihedral 5 1 2 3")
            guard case .number(_, "°")? = r[0].value else { throw CheckFailure(description: "\(r)") }
            try expect(!ex(ctx, "measure distance 1")[0].success)
            try expect(!ex(ctx, "measure angle 1 2 3 4")[0].success)
            try expect(!ex(ctx, "measure distance 1 1")[0].success)
            try expect(!ex(ctx, "measure volume 1 2")[0].success)
        },
        Check("command.exec.invalidAtom") {
            let ctx = MockContext(water())
            let r = ex(ctx, "measure distance 1 9")
            try expect(!r[0].success && r[0].text.contains("atom 9"), r[0].text)
            let r2 = ex(ctx, "select 7")
            try expect(!r2[0].success && ctx.selection.isEmpty)
            try expect(!ex(ctx, "bond 0 2")[0].success)
        },
        Check("command.exec.bondUnbondElement") {
            let ctx = MockContext(ethanol())
            let r = ex(ctx, "bond 1 3 double")
            try expect(r[0].success && ctx.molecule.areBonded(0, 2) && ctx.molecule.bond(between: 0, and: 2)?.order == .double, "\(r)")
            try expect(ctx.calls.last == "set:Bond")
            _ = ex(ctx, "bond 1 3 1.5")
            try expect(ctx.molecule.bond(between: 0, and: 2)?.order == .aromatic)
            try expect(ex(ctx, "unbond 1 3")[0].success && !ctx.molecule.areBonded(0, 2))
            try expect(!ex(ctx, "unbond 1 3")[0].success)
            try expect(ex(ctx, "element 5 F")[0].success && ctx.molecule.atoms[4].atomicNumber == 9)
            try expect(!ex(ctx, "element 5 Qq")[0].success)
            try expect(!ex(ctx, "bond 1 2 quadruple")[0].success)
        },
        Check("command.exec.undoRedo") {
            let ctx = MockContext(ethanol())
            let orig = ctx.molecule
            _ = ex(ctx, "element 1 N")
            try expect(ctx.molecule != orig)
            try expect(ex(ctx, "undo")[0].success && ctx.molecule == orig)
            _ = ex(ctx, "redo")
            try expect(ctx.molecule.atoms[0].atomicNumber == 7)
            let r = ex(ctx, "redo")
            try expect(r[0].success && r[0].messages.first?.level == .warning)
        },
        Check("command.exec.unknownCommand") {
            let ctx = MockContext(water())
            let r = ex(ctx, "selct all")
            try expect(!r[0].success && r[0].text.contains("select"), r[0].text)
            let r2 = ex(ctx, "frobnicate")
            try expect(!r2[0].success && r2[0].messages[0].level == .error)
        },
        Check("command.exec.prefixAbbrev") {
            let ctx = MockContext(water())
            try expect(ex(ctx, "meas dist 1 2")[0].success)
            try expect(ex(ctx, "SELECT ALL")[0].success && ctx.selection.count == 3)
            let r = ex(ctx, "s all")   // select/show/style/save/... ambiguous
            try expect(!r[0].success && r[0].text.contains("ambiguous"), r[0].text)
        },
        Check("command.exec.multiCommand") {
            let ctx = MockContext(water())
            let r = ex(ctx, "style stick; select H; color sel red\nlabel on charges # done")
            try expect(r.count == 4 && r.allSatisfy(\.success), "\(r)")
            try expect(ctx.calls == ["style:stick", "color:230,25,25:[1, 2]", "labels:charges"], "\(ctx.calls)")
            let r2 = ex(ctx, "style ball; bogus; style wire")
            try expect(r2.count == 2 && !r2[1].success, "\(r2.count)")
            try expect(!ctx.calls.contains("style:wire"))
        },
        Check("command.exec.syntaxError") {
            let r = ex(MockContext(water()), "open \"x")
            try expect(r.count == 1 && !r[0].success && r[0].text.contains("column"), r[0].text)
        },
        Check("command.exec.viewShowHideMisc") {
            let ctx = MockContext(water())
            _ = ex(ctx, "hide H; show hydrogens; hide 1-2; turn y 90; export image out.png 800 600; orbital homo-1; vibration 3; vibration off")
            try expect(ctx.calls == ["hyd:false", "hyd:true", "hidden:true:[0, 1]", "turn:y:90.0", "img:out.png:800x600", "orb:homo(-1)", "vib:3", "vib:off"], "\(ctx.calls)")
            try expect(!ex(ctx, "turn q 5")[0].success)
            try expect(!ex(ctx, "style cube")[0].success)
            try expect(!ex(ctx, "color all notacolor")[0].success)
            try expect(!ex(ctx, "export image a.png 800")[0].success)
        },
        Check("command.exec.defaultsUnsupported") {
            let ctx = MockContext(water())
            let r = ex(ctx, "addh")
            try expect(!r[0].success && r[0].text.contains("not supported"), r[0].text)
            try expect(!ex(ctx, "xtb opt")[0].success)
            try expect(!ex(ctx, "xtb freq")[0].success)
        },
        Check("command.exec.info") {
            let r = ex(MockContext(water()), "info")
            try expect(r[0].success && r[0].text.contains("H2O") && r[0].text.contains("atoms: 3"), r[0].text)
        },
        Check("command.exec.cdPwdLs") {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("molcmd-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try "x".write(to: dir.appendingPathComponent("f.xyz"), atomically: true, encoding: .utf8)
            let ctx = MockContext(water())
            try expect(ex(ctx, "cd \"\(dir.path)\"")[0].success)
            try expect(ex(ctx, "pwd")[0].text == ctx.currentDirectory.path)
            let ls = ex(ctx, "ls")[0]
            try expect(ls.messages.map(\.text) == ["f.xyz", "sub/"], "\(ls.messages)")
            try expect(ex(ctx, "cd sub")[0].success && ctx.currentDirectory.lastPathComponent == "sub")
            try expect(ex(ctx, "cd ..")[0].success && ctx.currentDirectory.lastPathComponent == dir.lastPathComponent)
            try expect(!ex(ctx, "cd nonexistent")[0].success)
            try expect(!ex(ctx, "cd f.xyz")[0].success)
        },
        Check("command.exec.help") {
            let ctx = MockContext(water())
            let all = ex(ctx, "help")[0]
            for n in ["open", "select", "measure", "bond", "undo", "xtb", "export"] { try expect(all.text.contains(n), "help lacks \(n)") }
            let one = ex(ctx, "help measure")[0]
            try expect(one.success && one.text.contains("usage: measure [distance|angle|dihedral]"), one.text)
            try expect(!ex(ctx, "help zzzzzz")[0].success)
        },
        Check("command.color.parse") {
            try expect(CommandColor.parse("#ff0000") == CommandColor(r: 1, g: 0, b: 0))
            try expect(CommandColor.parse("#f00") == CommandColor(r: 1, g: 0, b: 0))
            try expect(CommandColor.parse("Red") != nil && CommandColor.parse("#12") == nil && CommandColor.parse("nope") == nil)
            try expect(CommandColor.parse("ＦＦＦ") == nil && CommandColor.parse("#１２３") == nil, "full-width digits")
        },
        Check("command.symmetry.tolerance") {
            let ctx = MockContext(water())
            for line in ["symmetry tol=", "symmetry tolerance=", "symmetry tol=x", "symmetry tol=-1"] {
                let r = ex(ctx, line)
                try expect(r.count == 1 && !r[0].success, "\(line): \(r.map(\.text))")
            }
        },
        Check("command.orbital.parse") {
            try expect(OrbitalSelector.parse("homo") == .homo(0))
            try expect(OrbitalSelector.parse("off") == .off && OrbitalSelector.parse("Hide") == .off)
            try expect(OrbitalSelector.parse("HOMO-2") == .homo(-2))
            try expect(OrbitalSelector.parse("lumo+1") == .lumo(1))
            try expect(OrbitalSelector.parse("12") == .index(12))
            try expect(OrbitalSelector.parse("homo2") == nil)
        },
        Check("command.orbital.lookIsoKeep") {
            try expect(OrbitalIsoSetting.parse("80%") == .enclosed(0.8) && OrbitalIsoSetting.parse("90 %") == .enclosed(0.9))
            try expect(OrbitalIsoSetting.parse("0,03") == .value(0.03) && OrbitalIsoSetting.parse("0.05") == .value(0.05))
            try expect(OrbitalIsoSetting.parse("5%") == nil && OrbitalIsoSetting.parse("2") == nil && OrbitalIsoSetting.parse("x") == nil)
            let ctx = MockContext(water())
            let r = ex(ctx, "orbital look glass; orbital iso 80 %; orbital iso 0.04; orbital keep; orbital keep homo-1; mo keep off")
            try expect(r.allSatisfy(\.success), "\(r.map(\.text))")
            try expect(ctx.calls == ["look:glass", "iso:enclosed(0.8)", "iso:value(0.04)", "keep:shown", "keep:homo(-1)", "keep:off"], "\(ctx.calls)")
            try expect(r[3].text == "kept MO 5" && r[5].text == "kept orbitals removed", r[5].text)
            try expect(!ex(ctx, "orbital look cube")[0].success && !ex(ctx, "orbital iso")[0].success && !ex(ctx, "orbital keep q")[0].success)
            let cwd = URL(fileURLWithPath: NSTemporaryDirectory())
            try expect(CommandCompleter.candidates(for: "orbital look g", cwd: cwd) == ["glass"])
            try expect(CommandCompleter.candidates(for: "orbital k", cwd: cwd) == ["keep"])
            try expect(CommandCompleter.candidates(for: "orbital localised o", cwd: cwd) == ["off", "on"])
            ctx.calls = []
            try expect(ex(ctx, "orbital localised pm; orbital localised; orbital ibo; orbital canonical; orbital localised x").map(\.success) == [true, true, true, true, false])
            try expect(ctx.calls == ["loc:true:pm", "loc:true:-", "loc:true:ibo", "loc:false:-"], "\(ctx.calls)")
            ctx.calls = []
            try expect(ex(ctx, "orbital path; orbital path off; orbital path orca; orbital path g16; orbital path x").map(\.success) == [true, true, true, true, false])
            try expect(ctx.calls == ["path:on", "path:off", "path:orca", "path:gaussian"], "\(ctx.calls)")
        },
        Check("command.history.basics") {
            var h = CommandHistory(maxCount: 3)
            h.add("a"); h.add("a"); h.add("  "); h.add("b"); h.add("c"); h.add("d")
            try expect(h.entries == ["b", "c", "d"], "\(h.entries)")
            try expect(h.previous() == "d" && h.previous() == "c" && h.previous() == "b" && h.previous() == "b")
            try expect(h.next() == "c" && h.next() == "d" && h.next() == nil)
        },
        Check("command.history.roundTrip") {
            let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("molcmd-hist-\(UUID().uuidString).txt")
            defer { try? FileManager.default.removeItem(at: url) }
            var h = CommandHistory()
            h.add("select H"); h.add("measure distance 1 2"); h.add("open \"a b.xyz\"")
            try h.save(to: url)
            var g = CommandHistory()
            try g.load(from: url)
            try expect(g.entries == h.entries, "\(g.entries)")
        },
        Check("command.completion.commands") {
            let cwd = URL(fileURLWithPath: NSTemporaryDirectory())
            let c = CommandCompleter.candidates(for: "se", cwd: cwd)
            try expect(c == ["select"], "\(c)")
            let all = CommandCompleter.candidates(for: "", cwd: cwd)
            try expect(all.contains("open") && all.contains("undo"))
            try expect(CommandCompleter.candidates(for: "pwd; und", cwd: cwd) == ["undo"])
        },
        Check("command.completion.keywords") {
            let cwd = URL(fileURLWithPath: NSTemporaryDirectory())
            try expect(CommandCompleter.candidates(for: "style s", cwd: cwd) == ["spacefill", "stick"])
            try expect(CommandCompleter.candidates(for: "measure ", cwd: cwd) == ["angle", "dihedral", "distance"])
            try expect(CommandCompleter.candidates(for: "view ", cwd: cwd) == ["x", "y", "z"])
            try expect(CommandCompleter.candidates(for: "label on c", cwd: cwd) == ["charges"])
            try expect(CommandCompleter.candidates(for: "orbital h", cwd: cwd).contains("homo-1"))
            let el = CommandCompleter.candidates(for: "element 3 C", cwd: cwd)
            try expect(el.contains("C") && el.contains("Cl") && el.contains("Ca"), "\(el)")
            let sel = CommandCompleter.candidates(for: "select ", cwd: cwd, molecule: water())
            try expect(sel.contains("O") && sel.contains("H") && !sel.contains("Cl") && sel.contains("within"), "\(sel)")
        },
        Check("command.completion.paths") {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("molcmd-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("data"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            try "x".write(to: dir.appendingPathComponent("dna.xyz"), atomically: true, encoding: .utf8)
            try "x".write(to: dir.appendingPathComponent("data/w.pdb"), atomically: true, encoding: .utf8)
            try expect(CommandCompleter.candidates(for: "open d", cwd: dir) == ["data/", "dna.xyz"], "\(CommandCompleter.candidates(for: "open d", cwd: dir))")
            try expect(CommandCompleter.candidates(for: "cd d", cwd: dir) == ["data/"])
            try expect(CommandCompleter.candidates(for: "open data/", cwd: dir) == ["data/w.pdb"])
            try expect(CommandCompleter.candidates(for: "ls ", cwd: dir).count == 2)
            try expect(CommandCompleter.candidates(for: "export image ", cwd: dir).count == 2)
        },
        Check("command.exec.measureBareAtomNumbers") {
            // `measure 1 2` (the form AGENTS.md and the MCP tool text use): 2, 3 or 4 atoms mean distance, angle, dihedral.
            let ctx = MockContext(water())
            guard case .number(let d, "Å")? = ex(ctx, "measure 1 2")[0].value else { throw CheckFailure(description: "no distance") }
            try expectClose(d, 0.9572, tol: 1e-9)
            guard case .number(let a, "°")? = ex(ctx, "measure 2 1 3")[0].value else { throw CheckFailure(description: "no angle") }
            try expectClose(a, 104.52, tol: 0.02)
            try expect(ctx.calls == ["measure:[0, 1]", "measure:[1, 0, 2]"], "\(ctx.calls)")
            // Ethanol's H5, C1, C2 and O3 all lie in z = 0 with H5 and O3 on the same side: dihedral 0°.
            guard case .number(let t, "°")? = ex(MockContext(ethanol()), "measure 5 1 2 3")[0].value else { throw CheckFailure(description: "no dihedral") }
            try expectClose(abs(t), 0, tol: 1e-6)
            try expect(!ex(ctx, "measure 1")[0].success && !ex(MockContext(ethanol()), "measure 1 2 3 4 5")[0].success)
        },
        Check("command.exec.labelsAlias") {
            // The MCP tool text says `labels atoms|charges|off`.
            let ctx = MockContext(water())
            try expect(ex(ctx, "labels charges")[0].success && ex(ctx, "labels off")[0].success)
            try expect(ctx.calls == ["labels:charges", "labels:off"], "\(ctx.calls)")
        },
        Check("command.agentPolicy.viewAndBuild") {
            // What agents can't run in View & Build mode. The engine passes its registry (with autoopt); app-only
            // commands missing from the standard one are stand-ins here so their names and aliases resolve the same way.
            var r = CommandRegistry.standard
            for (name, aliases) in [("autoopt", ["autooptimise", "autooptimize"]), ("draw", ["depict"]), ("convert", []), ("layer", ["layers"])]
            where !r.commands.contains(where: { $0.name == name }) {
                r.register(CommandDefinition(name: name, aliases: aliases, usage: name, summary: "") { _ in .empty })
            }
            let refused = ["save x.xyz", "write x.xyz", "export image a.png", "xtb opt", "close", "convert a.log xyz",
                           "ls", "dir ~", "autoopt", "autoopt on", "autoopt surff", "autooptimise on", "autoo on",
                           "draw fig.svg", "depict fig.PNG", "draw a.svg/.", "draw a.svg/x/..", "draw v.mol/. CCO", "draw numbers fig.svg", "draw mono fig.pdf", "select all; save x.xyz", "orbital path", "mo path on", "orbital path orca", "name", "identify", "select all; nam", "cube save a.cube", "CUBE Write a.cube homo", "cub save a", "clip x; cube save a.cube", "cube subtract a b; cube write c.cube total", "open *.xyz", "load C:/x/[a-z]*"]
            for line in refused { try expect(AgentCommandPolicy.viewAndBuildRefusal(line, registry: r) != nil, "allowed: \(line)") }
            let allowed = ["autoopt off", "draw", "draw flat", "draw 'CCO'", "draw numbers", "layer add a.xyz", "cd ~", "open a.xyz",
                           "select all; measure distance 1 2", "smiles 'CCO' new", "orbital path off", "orbital keep homo", "orbital look glass",
                           "cube subtract a.cube b.cube", "cube list", "dipole show", "esp extrema", "clip x"]
            for line in allowed { try expect(AgentCommandPolicy.viewAndBuildRefusal(line, registry: r) == nil, "refused: \(line)") }
        },
        Check("command.agentPolicy.networkPath") {
            // Opening a path on another computer signs in there: agents are asked about it however it is written.
            let other = ["open \\\\server\\share\\x.xyz", "open //server/share/x.xyz", "open\u{85}\\\\server\\share\\x.xyz", "open \u{301}\\\\server\\share\\x.xyz",
                         "open \u{200D}\\\\server\\x", "select all; open \"\\\\\\\\server\\\\my share\\\\x.xyz\"", "open \"\\\\server\\my share\\x.xyz\"", "cd //server/share",
                         "open \\\\?\\UNC\\server\\share\\x.xyz", "open \\\\.\\pipe\\x", "cube subtract \\\\server\\x\\a.cube b.cube", "cube add a.cube //server/x/b.cube", "open \\\\wsl$\\u\\..\\..\\server\\share\\x.xyz", "export image fig=//server/x.png"]
            for line in other { try expect(AgentCommandPolicy.networkPath(line) != nil, "not seen: \(line)") }
            let here = ["open C:\\\\data\\\\x.xyz", "open a//b.xyz", "open \\\\wsl$\\Ubuntu\\home\\x.xyz", "open \\\\?\\C:\\x.xyz", "smiles 'F/C=C\\\\F'", "measure 1 2", "open 'unfinished"]
            for line in here { try expect(AgentCommandPolicy.networkPath(line) == nil, "taken for another computer: \(line)") }
        },
        Check("command.agentPolicy.files") {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vv-agent-\(UUID().uuidString)", isDirectory: true)
            let own = tmp.appendingPathComponent("App", isDirectory: true)
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            func why(_ p: String) -> String? { AgentFilePolicy.refusal(tmp.appendingPathComponent(p), ownFolders: [own]) }
            for p in ["a.bat", "a.PS1", "a.bat.", "a.lnk ", "a.xyz:b.exe", "App/x.xyz", "app/new/x.xyz", "App/../App/x.xyz",
                      "Start Menu/Programs/Startup/x.xyz", "AppData/Roaming/VibeView/x.xyz"] { try expect(why(p) != nil, "allowed: \(p)") }
            for p in ["a.xyz", "new/a.png", "App2/x.xyz", "a.bat.xyz", "x.gjf"] { try expect(why(p) == nil, "refused: \(p): \(why(p) ?? "")") }
            #if os(Windows)
            // The same folder as a network path to this PC: \\localhost\C$\… is C:\…
            let path = AgentFilePolicy.realPath(own), share = "\\\\localhost\\" + path.prefix(1) + "$" + path.dropFirst(2)
            try expect(AgentFilePolicy.refusal(URL(fileURLWithPath: share + "/x.xyz"), ownFolders: [own]) != nil, "allowed: \(share)")
            try expect(AgentFilePolicy.refusal(URL(fileURLWithPath: share + "2/x.xyz"), ownFolders: [own]) == nil, "refused: \(share)2")
            #endif
        },
    ]
}
