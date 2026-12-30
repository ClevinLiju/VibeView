import Foundation
import MolCore
import MolIO

private func need(_ inv: CommandInvocation, _ n: Int, _ usage: String) throws {
    if inv.arguments.count < n { throw CommandError("usage: \(usage)") }
}
private func fmt(_ v: Double, _ digits: Int = 4) -> String { String(format: "%.\(digits)f", v) }
private func parseAxis(_ s: String) throws -> Axis {
    guard let a = Axis(rawValue: s.lowercased()) else { throw CommandError("axis must be x, y or z (got '\(s)')") }
    return a
}
private func parseFormat(_ s: String) throws -> MoleculeFileFormat {
    let l = s.lowercased()
    if let f = MoleculeFileFormat.allCases.first(where: { $0.rawValue.lowercased() == l }) { return f }
    if let f = MoleculeFileFormat.writeFormat(forExtension: l) { return f }   // .cif writes a crystal CIF
    throw CommandError("unknown file format '\(s)'")
}
private func parseBondOrder(_ s: String) throws -> BondOrder {
    switch s.lowercased() {
    case "single", "1": return .single
    case "double", "2": return .double
    case "triple", "3": return .triple
    case "aromatic", "1.5": return .aromatic
    default: throw CommandError("bond order must be single, double, triple, aromatic, 1, 2, 3 or 1.5 (got '\(s)')")
    }
}

extension CommandRegistry {
    /// The built-in command set. Atom numbers in all commands are 1-based.
    public static let standard: CommandRegistry = {
        var r = CommandRegistry()
        func add(_ name: String, _ aliases: [String] = [], _ usage: String, _ summary: String,
                 _ h: @escaping @Sendable (CommandInvocation) throws -> CommandOutput) {
            r.register(CommandDefinition(name: name, aliases: aliases, usage: usage, summary: summary, handler: h))
        }

        add("open", ["load"], "open <path...>", "Open files (globs like *.xyz allowed).") { inv in
            try need(inv, 1, "open <path...>")
            var urls: [URL] = []
            for a in inv.arguments {
                let m = CommandPaths.expand(a, cwd: inv.context.currentDirectory)
                if CommandPaths.hasWildcard(a) && m.isEmpty { throw CommandError("no files match '\(a)'") }
                urls += m
            }
            for u in urls where !FileManager.default.fileExists(atPath: u.path) { throw CommandError("file not found: \(u.path)") }
            try inv.context.open(urls: urls)
            return CommandOutput("opened \(urls.count) file(s)")
        }
        add("save", ["write"], "save <path> [format]", "Save the molecule; format is guessed from the extension.") { inv in
            try need(inv, 1, "save <path> [format]")
            let fmtName = inv.arguments.count > 1 ? try parseFormat(inv.arguments[1]) : nil
            let url = inv.url(inv.arguments[0])
            if let f = fmtName ?? MoleculeFileFormat.detect(url: url), !f.canWrite { throw CommandError("\(f.displayName) files cannot be written") }
            try inv.context.save(to: url, format: fmtName)
            return CommandOutput("saved \(url.path)")
        }
        add("cd", [], "cd [path]", "Change the working directory (no argument: home).") { inv in
            let u = inv.arguments.isEmpty ? URL(fileURLWithPath: CommandPaths.homeDirectory) : inv.url(inv.arguments[0])
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else {
                throw CommandError("not a directory: \(u.path)")
            }
            inv.context.currentDirectory = u
            return CommandOutput(u.path, value: .text(u.path))
        }
        add("pwd", [], "pwd", "Print the working directory.") { inv in
            CommandOutput(inv.context.currentDirectory.path, value: .text(inv.context.currentDirectory.path))
        }
        add("ls", ["dir"], "ls [path]", "List a directory (or glob).") { inv in
            let cwd = inv.context.currentDirectory
            let target = inv.arguments.first ?? "."
            var names: [String] = []
            if CommandPaths.hasWildcard(target) {
                names = CommandPaths.expand(target, cwd: cwd).map { $0.lastPathComponent }
            } else {
                let u = CommandPaths.resolve(target, cwd: cwd)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { throw CommandError("no such path: \(u.path)") }
                if isDir.boolValue {
                    names = ((try? FileManager.default.contentsOfDirectory(atPath: u.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
                    names = names.map { n in
                        var d: ObjCBool = false
                        FileManager.default.fileExists(atPath: u.appendingPathComponent(n).path, isDirectory: &d)
                        return d.boolValue ? n + "/" : n
                    }
                } else { names = [u.lastPathComponent] }
            }
            return CommandOutput(names.map { CommandMessage(.info, $0) }, value: .text(names.joined(separator: "\n")))
        }
        add("close", [], "close", "Close the current molecule.") { inv in inv.context.close(); return CommandOutput("closed") }

        add("select", ["sel"], "select <spec>", "Set the selection. Spec: all, none, C,O, 1-5,8, fragment N, within R of SPEC, sel; combine with | & ~ (or/and/not). Atom numbers are 1-based.") { inv in
            if inv.arguments.isEmpty {
                let n = inv.context.selection.count
                return CommandOutput("\(n) atom(s) selected", value: .atoms(inv.context.selection))
            }
            let s = try inv.atoms(inv.arguments)
            inv.context.selection = s
            return CommandOutput("\(s.count) atom(s) selected", value: .atoms(s))
        }
        for (name, hidden) in [("hide", true), ("show", false)] {
            add(name, [], "\(name) hydrogens | <spec>", "\(hidden ? "Hide" : "Show") hydrogens or the given atoms (no argument: all atoms).") { inv in
                if inv.arguments.count == 1, ["h", "hydrogens", "hydrogen"].contains(inv.arguments[0].lowercased()) {
                    inv.context.setHydrogensVisible(!hidden)
                    return CommandOutput("hydrogens \(hidden ? "hidden" : "shown")")
                }
                let s = inv.arguments.isEmpty ? Set(0..<inv.context.molecule.atoms.count) : try inv.atoms(inv.arguments)
                inv.context.setHidden(s, hidden: hidden)
                return CommandOutput("\(hidden ? "hid" : "showed") \(s.count) atom(s)", value: .atoms(s))
            }
        }
        add("style", [], "style ball|stick|spacefill|wire|cartoon", "Set the display style (cartoon: protein ribbons).") { inv in
            try need(inv, 1, "style ball|stick|spacefill|wire|cartoon")
            guard let s = DisplayStyleName(rawValue: inv.arguments[0].lowercased()) else {
                throw CommandError("unknown style '\(inv.arguments[0])'; choose " + DisplayStyleName.allCases.map(\.rawValue).joined(separator: ", "))
            }
            inv.context.setStyle(s)
            return CommandOutput("style \(s.rawValue)")
        }
        add("color", ["colour"], "color <spec|sel> <colour>", "Colour atoms; the colour is a name or #rrggbb.") { inv in
            try need(inv, 2, "color <spec|sel> <colour>")
            guard let c = CommandColor.parse(inv.arguments.last!) else { throw CommandError("unknown colour '\(inv.arguments.last!)'") }
            let s = try inv.atoms(Array(inv.arguments.dropLast()))
            inv.context.setColor(c, atoms: s)
            return CommandOutput("coloured \(s.count) atom(s)", value: .atoms(s))
        }
        add("label", ["labels"], "label on|off [atoms|charges]", "Show or hide atom labels.") { inv in
            try need(inv, 1, "label on|off [atoms|charges]")
            let a = inv.arguments.map { $0.lowercased() }
            if a[0] == "off" || a[0] == "none" { inv.context.setLabels(nil); return CommandOutput("labels off") }
            var kind = LabelKind.atoms
            let k = a[0] == "on" ? a.dropFirst().first : a[0]
            if let k = k {
                guard let kk = LabelKind(rawValue: k) else { throw CommandError("label kind must be atoms or charges (got '\(k)')") }
                kind = kk
            } else if a[0] != "on" { throw CommandError("usage: label on|off [atoms|charges]") }
            inv.context.setLabels(kind)
            return CommandOutput("labels \(kind.rawValue)")
        }
        add("measure", [], "measure [distance|angle|dihedral] i j [k [l]]",
            "Measure geometry (1-based atoms): 2 atoms give the distance, 3 the angle, 4 the dihedral. Returns Å or degrees.") { inv in
            try need(inv, 1, "measure [distance|angle|dihedral] i j [k [l]]")
            let word = inv.arguments[0].lowercased()
            let kind: String, rest: [String]
            if Int(word) != nil {
                // Bare atom numbers: how many there are says what to measure.
                rest = inv.arguments
                guard (2...4).contains(rest.count) else { throw CommandError("measure needs 2, 3 or 4 atoms (distance, angle, dihedral), got \(rest.count)") }
                kind = ["distance", "angle", "dihedral"][rest.count - 2]
            } else {
                let counts = ["distance": 2, "angle": 3, "dihedral": 4, "torsion": 4]
                // full name or a unique prefix ("dist", "ang", "dih")
                let hits = counts.keys.filter { $0.hasPrefix(word) && $0 != "torsion" || $0 == word }
                guard hits.count == 1, let kindName = hits.first, let count = counts[kindName] else {
                    throw CommandError("measure kind must be distance, angle or dihedral (got '\(word)')")
                }
                kind = kindName == "torsion" ? "dihedral" : kindName
                rest = Array(inv.arguments.dropFirst())
                guard rest.count == count else { throw CommandError("measure \(kind) needs \(count) atoms, got \(rest.count)") }
            }
            let n = rest.count
            let ix = try rest.map { try inv.atomIndex($0) }
            guard Set(ix).count == n else { throw CommandError("measure \(kind) needs \(n) different atoms") }
            let m = inv.context.molecule
            let v: Double, unit: String
            switch n {
            case 2: v = m.distance(ix[0], ix[1]); unit = "Å"
            case 3: v = m.angle(ix[0], ix[1], ix[2]); unit = "°"
            default: v = m.dihedral(ix[0], ix[1], ix[2], ix[3]); unit = "°"
            }
            inv.context.addMeasurement(atoms: ix)
            return CommandOutput("\(kind) \(rest.joined(separator: "-")) = \(fmt(v, n == 2 ? 4 : 2)) \(unit)", value: .number(v, unit: unit))
        }
        add("turn", ["rotate"], "turn x|y|z <degrees>", "Rotate the view about a screen axis.") { inv in
            try need(inv, 2, "turn x|y|z <degrees>")
            let a = try parseAxis(inv.arguments[0])
            guard let d = Double(inv.arguments[1]) else { throw CommandError("'\(inv.arguments[1])' is not a number of degrees") }
            inv.context.rotate(axis: a, degrees: d)
            return CommandOutput("turned \(a.rawValue) by \(d)°")
        }
        add("view", [], "view [x|y|z]", "Fit the molecule in view, or look along an axis.") { inv in
            if let a = inv.arguments.first {
                let ax = try parseAxis(a); inv.context.viewAlong(ax); return CommandOutput("looking along \(ax.rawValue)")
            }
            inv.context.fitView(); return CommandOutput("view fitted")
        }
        add("bond", ["b"], "bond i j [single|double|triple|aromatic|1|2|3|1.5]", "Create a bond or change its order (1-based atoms).") { inv in
            try need(inv, 2, "bond i j [order]")
            let i = try inv.atomIndex(inv.arguments[0]), j = try inv.atomIndex(inv.arguments[1])
            guard i != j else { throw CommandError("cannot bond an atom to itself") }
            let order = inv.arguments.count > 2 ? try parseBondOrder(inv.arguments[2]) : .single
            var m = inv.context.molecule
            if m.areBonded(i, j) { m.setBondOrder(i, j, order) } else { _ = m.addBond(i, j, order: order) }
            inv.context.setMolecule(m, actionName: "Bond")
            return CommandOutput("bond \(i + 1)-\(j + 1) \(order)")
        }
        add("unbond", [], "unbond i j", "Remove a bond (1-based atoms).") { inv in
            try need(inv, 2, "unbond i j")
            let i = try inv.atomIndex(inv.arguments[0]), j = try inv.atomIndex(inv.arguments[1])
            var m = inv.context.molecule
            guard m.removeBond(i, j) else { throw CommandError("atoms \(i + 1) and \(j + 1) are not bonded") }
            inv.context.setMolecule(m, actionName: "Remove Bond")
            return CommandOutput("removed bond \(i + 1)-\(j + 1)")
        }
        add("element", [], "element i Sym", "Change the element of atom i (1-based).") { inv in
            try need(inv, 2, "element i Sym")
            let i = try inv.atomIndex(inv.arguments[0])
            guard let z = Elements.atomicNumber(symbol: inv.arguments[1]), z > 0 else { throw CommandError("unknown element '\(inv.arguments[1])'") }
            var m = inv.context.molecule
            m.atoms[i].atomicNumber = z
            inv.context.setMolecule(m, actionName: "Change Element")
            return CommandOutput("atom \(i + 1) is now \(Elements.symbol(z))")
        }
        add("addh", ["addhydrogens"], "addh", "Add hydrogens.") { inv in try inv.context.addHydrogens(); return CommandOutput("hydrogens added") }
        add("clean", [], "clean", "Clean up the geometry.") { inv in try inv.context.cleanGeometry(); return CommandOutput("geometry cleaned") }
        add("info", [], "info", "Formula, atom count, weight, charge, multiplicity.") { inv in
            let m = inv.context.molecule
            let lines = ["formula: \(m.formula)", "atoms: \(m.atoms.count)", "bonds: \(m.bonds.count)",
                         "molecular weight: \(fmt(m.molecularWeight, 3))", "charge: \(m.charge)", "multiplicity: \(m.multiplicity)"]
            return CommandOutput(lines.map { CommandMessage(.info, $0) }, value: .text(m.formula))
        }
        add("xtb", [], "xtb opt [options...]", "Run an xtb geometry optimisation.") { inv in
            guard inv.arguments.first?.lowercased() == "opt" else { throw CommandError("usage: xtb opt [options...]") }
            try inv.context.runXTBOptimization(options: Array(inv.arguments.dropFirst()))
            return CommandOutput("xtb optimisation started")
        }
        let orbitalUsage = "orbital homo|lumo|homo-N|lumo+N|N|off | orbital keep [homo|N…|off] | orbital look solid|transparent|glass|wireframe|points | orbital iso <value>|<n>% | orbital localised [on|off|ibo|pm] | orbital path [xtb|orca|gaussian|off]"
        add("orbital", ["mo"], orbitalUsage,
            "Show a molecular orbital ('orbital off' removes it). 'orbital keep' keeps the shown orbital (or the one named) on the view in its own colour so others can be drawn beside it; 'orbital keep off' removes them. 'orbital look' sets how lobes are drawn (glass: see-through with dark rims). 'orbital iso' sets the isovalue, or with % the share of the orbital's electron inside the lobes. 'orbital path' follows the localised orbitals along the frames of an IRC, scan or optimisation (a single point at each frame with xtb, the default, or with ORCA or Gaussian through the Job Queue) and keeps the ones that react. 'orbital localised' switches the occupied orbitals to localised ones (bonds, lone pairs, cores): intrinsic bond orbitals (ibo, the default) or Pipek–Mezey (pm).") { inv in
            try need(inv, 1, orbitalUsage)
            let head = inv.arguments[0].lowercased()
            let rest = Array(inv.arguments.dropFirst())
            if ["localised", "localized", "local", "canonical", "ibo"].contains(head) {
                let a = rest.first?.lowercased()
                let on = head != "canonical" && a != "off"
                var method: String? = head == "ibo" ? "ibo" : nil
                if let a, a != "on", a != "off" {
                    switch a {
                    case "ibo", "intrinsic": method = "ibo"
                    case "pm", "pipek", "pipek-mezey", "pipekmezey": method = "pm"
                    default: throw CommandError("usage: orbital localised [on|off|ibo|pm]")
                    }
                }
                try inv.context.setLocalizedOrbitals(on, method: method)
                return CommandOutput(on ? "localised orbitals on\(method.map { $0 == "ibo" ? " (IBO)" : " (Pipek–Mezey)" } ?? "")" : "canonical orbitals")
            }
            if head == "look" || head == "mode" || head == "style" {
                guard let m = rest.first?.lowercased(), OrbitalLookMode.names.contains(m) else {
                    throw CommandError("usage: orbital look \(OrbitalLookMode.names.joined(separator: "|"))")
                }
                try inv.context.setOrbitalLook(m)
                return CommandOutput("orbitals drawn \(m)")
            }
            if head == "iso" || head == "isovalue" {
                guard !rest.isEmpty, let v = OrbitalIsoSetting.parse(rest.joined()) else {
                    throw CommandError("usage: orbital iso <value 0.0005–0.5> | <30–98>%")
                }
                try inv.context.setOrbitalIso(v)
                switch v {
                case .value(let x): return CommandOutput(String(format: "orbital isovalue ±%g a.u.", x))
                case .enclosed(let f): return CommandOutput(String(format: "orbital lobes enclose %.0f %% of the density", f * 100))
                }
            }
            if head == "path" {
                let a = rest.first?.lowercased() ?? "on"
                guard ["on", "off", "reacting", "xtb", "orca", "gaussian", "g16"].contains(a) else {
                    throw CommandError("usage: orbital path [xtb|orca|gaussian|off]")
                }
                return CommandOutput(try inv.context.followPathOrbitals(a == "g16" ? "gaussian" : (a == "reacting" ? "on" : a)))
            }
            if head == "keep" || head == "add" {
                if rest.isEmpty { return CommandOutput("kept \(try inv.context.keepOrbital(nil))") }
                guard let o = OrbitalSelector.parse(rest.joined()) else { throw CommandError("bad orbital '\(rest.joined(separator: " "))'") }
                let name = try inv.context.keepOrbital(o)
                return CommandOutput(o == .off ? "kept orbitals removed" : "kept \(name)")
            }
            guard let o = OrbitalSelector.parse(inv.arguments.joined()) else { throw CommandError("bad orbital '\(inv.arguments.joined(separator: " "))'") }
            try inv.context.showOrbital(o)
            return CommandOutput(o == .off ? "orbital hidden" : "showing orbital \(inv.arguments.joined())")
        }
        add("vibration", ["vib"], "vibration N|off", "Animate vibrational mode N (1-based) or stop.") { inv in
            try need(inv, 1, "vibration N|off")
            let a = inv.arguments[0].lowercased()
            if a == "off" || a == "0" { try inv.context.showVibration(nil); return CommandOutput("vibration off") }
            guard let n = Int(a), n >= 1 else { throw CommandError("mode must be a number from 1 or 'off'") }
            try inv.context.showVibration(n)
            return CommandOutput("showing mode \(n)")
        }
        add("export", [], ExportCommand.usage,
            "Export a picture of the view, an animation (GIF/MP4), a structure file or a results table (CSV). With no image size the picture is the view at 2× its on-screen size.") { inv in
            let cmd = try ExportCommand.parse(inv.arguments)
            switch cmd {
            case let .image(path, req):
                let url = inv.url(path)
                try inv.context.exportImage(req, to: url)
                if req.raytrace { return CommandOutput("ray tracing \(url.path) in the background (progress in the status bar)") }
                return CommandOutput("exported \(url.path)")
            case let .animation(path, req):
                let url = inv.url(path)
                let info = try inv.context.exportAnimation(req, to: url)
                return CommandOutput("exported \(url.path)" + (info.isEmpty ? "" : " (\(info))"))
            case let .csv(path, table):
                let url = inv.url(path)
                try inv.context.exportTable(table, to: url)
                return CommandOutput("exported \(table.rawValue) to \(url.path)")
            case let .structure(path, all, selected):
                let url = inv.url(path)
                if let f = MoleculeFileFormat.detect(url: url), !f.canWrite { throw CommandError("\(f.displayName) files cannot be written") }
                let info = try inv.context.exportStructure(to: url, allFrames: all, selectedOnly: selected)
                return CommandOutput("exported \(url.path)" + (info.isEmpty ? "" : " (\(info))"))
            }
        }
        add("undo", [], "undo", "Undo the last edit.") { inv in
            inv.context.undo() ? CommandOutput("undone") : CommandOutput([CommandMessage(.warning, "nothing to undo")])
        }
        add("redo", [], "redo", "Redo the last undone edit.") { inv in
            inv.context.redo() ? CommandOutput("redone") : CommandOutput([CommandMessage(.warning, "nothing to redo")])
        }
        add("help", ["?"], "help [command]", "List commands or show usage for one.") { inv in
            if let w = inv.arguments.first {
                guard let c = inv.registry.lookup(w) else { throw CommandError(inv.registry.unknownMessage(w)) }
                let al = c.aliases.isEmpty ? "" : " (aliases: \(c.aliases.joined(separator: ", ")))"
                return CommandOutput(["usage: \(c.usage)", c.summary + al].map { CommandMessage(.info, $0) }, value: .text(c.usage))
            }
            let lines = inv.registry.commands.sorted { $0.name < $1.name }.map { "\($0.name.padding(toLength: 10, withPad: " ", startingAt: 0)) \($0.summary)" }
            return CommandOutput(lines.map { CommandMessage(.info, $0) }, value: .text(lines.joined(separator: "\n")))
        }
        r.register(symmetryCommand)   // SymmetryCommand.swift
        r.register(smilesCommand)     // SMILESCommand.swift
        r.register(drawCommand)
        r.register(convertCommand)    // ConvertCommand.swift
        r.register(chargesCommand)    // ChargesCommand.swift
        r.register(cellCommand)       // CrystalCommand.swift
        r.register(supercellCommand)
        r.register(disorderCommand)   // DisorderCommand.swift
        r.register(ellipsoidsCommand)
        r.register(assemblyCommand)   // AssemblyCommand.swift
        r.register(densityCommand)    // DensityCommand.swift
        r.register(excitedCommand)
        r.register(nmrCommand)        // NMRCommand.swift
        r.register(surfaceCommand)    // SurfaceCommand.swift
        r.register(wavefunctionCommand)   // WavefunctionCommand.swift
        r.register(nameCommand)
        r.register(inchiCommand)      // IdentityCommands.swift
        r.register(stereoCommand)
        r.register(isotopeCommand)
        r.register(autooptCommand)    // AutoOptCommand.swift
        r.register(dipoleCommand)     // AnalysisCommands.swift
        r.register(espCommand)
        r.register(cubeCommand)
        r.register(clipCommand)
        buildCommands.forEach { r.register($0) }   // BuildCommands.swift
        return r
    }()
}
