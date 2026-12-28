import Foundation
import AppKit
import MolCore
import MolIO
import MolBuild
import MolCommand
import MolRender
import MolAnalysis

// Console commands for SMILES, 2D drawings and layers. They are app commands (they need the window's editor), so
// they live here rather than in MolCommand's standard set. Agents reach the same commands through MCP.

extension CommandRegistry {
    mutating func registerFeatureCommands() {
        register(CommandDefinition(name: "smiles", aliases: [], usage: "smiles ['SMILES' [replace|new|layer]]",
                                   summary: "Print the structure's SMILES, or build a 3D structure from one (quote SMILES with \\ or spaces).") { inv in
            try onEditor(inv) { e in
                guard let smi = inv.arguments.first else {
                    guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure") }
                    let s = SMILES.write(e.molecule)
                    return CommandOutput(s, value: .text(s))
                }
                let target = inv.arguments.dropFirst().first?.lowercased() ?? "replace"
                let m: Molecule
                do { m = try SMILES3D.build(smi) } catch { throw CommandError("not a valid SMILES: \(error)") }
                switch target {
                case "replace": e.replaceMolecule(m, actionName: "Structure from SMILES"); e.fitView()
                case "new": DrawingExport.openInNewWindow(m)
                case "layer": e.addLayer(m, name: smi)
                default: throw CommandError("where to put it: replace, new or layer (got '\(target)')")
                }
                return CommandOutput("built \(m.formula) (\(m.atoms.count) atoms, UFF geometry; run xtb for a real one)")
            }
        })

        register(CommandDefinition(name: "draw", aliases: ["depict"], usage: "draw [flat|edit|tilt | 'SMILES' | file.svg|png|pdf|cdxml|mol ['SMILES'] [numbers] [mono]]",
                                   summary: "Show the 2D drawing panel, or save a 2D skeletal drawing of the structure (or of a SMILES).") { inv in
            try onEditor(inv) { e in
                var args = inv.arguments
                let numbers = args.contains("numbers"); args.removeAll { $0 == "numbers" }
                let mono = args.contains("mono"); args.removeAll { $0 == "mono" }
                guard let file = args.first else { e.showDrawing = true; return CommandOutput("2D panel shown") }
                // draw flat | draw tilt | draw 'SMILES': drive the panel.
                if file.lowercased() == "edit" {
                    e.showDrawing = true
                    e.drawingModel.mode = .edit
                    if !e.molecule.atoms.isEmpty { e.drawingModel.sketch.load(Depictor.depict(e.molecule)) }
                    return CommandOutput("2D editor open\(e.molecule.atoms.isEmpty ? "" : " with the structure")")
                }
                if ["flat", "tilt"].contains(file.lowercased()) {
                    e.showDrawing = true
                    e.drawingModel.mode = file.lowercased() == "tilt" ? .tilt : .flat
                    e.drawingModel.refreshTilt(theme: e.renderOptions.theme)
                    return CommandOutput("2D panel: \(file.lowercased())")
                }
                if !file.contains("."), (try? SMILES.parse(file)) != nil {
                    e.showDrawing = true
                    e.drawingModel.text = file
                    e.drawingModel.preview()
                    return CommandOutput("drawing \(file) (Build 3D to use it)")
                }
                let url = inv.url(file)
                try inv.context.checkWrite(url)
                let d: Depiction
                if args.count > 1 {
                    do { d = try Depictor.depict(smiles: args[1]) } catch { throw CommandError("not a valid SMILES: \(error)") }
                } else {
                    guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure to draw") }
                    d = Depictor.depict(e.molecule)
                }
                var style = DrawingStyle()
                style.colorByElement = !mono
                do { try DrawingExport.write(StructureDrawing(d, options: .init(atomNumbers: numbers)), depiction: d, style: style, to: url) }
                catch { throw CommandError("could not save the drawing: \(error.localizedDescription)") }
                return CommandOutput("saved \(url.path)", value: .text(url.path))
            }
        })

        register(CommandDefinition(name: "layer", aliases: ["layers"],
                                   usage: "layer [list | add <files...> | snapshot | align [heavy|all] | opacity <n|all|0> <0-1> | show|hide <n> | tint <n> <colour|element> | remove <n|all>]",
                                   summary: "Overlay structures as layers, align them on the structure and report RMSD. Layer 0 is the structure itself.") { inv in
            try onEditor(inv) { e in try layerCommand(e, inv) }
        })

        register(CommandDefinition(name: "focus", aliases: [], usage: "focus <atom> | focus off",
                                   summary: "Zoom to the residue containing an atom, show the residues around it and its polar contacts.") { inv in
            try onEditor(inv) { e in
                guard let a = inv.arguments.first else { throw CommandError("usage: focus <atom> | focus off") }
                if a.lowercased() == "off" { e.viewport.clearFocus(); e.fitView(); return CommandOutput("focus cleared") }
                let i = try inv.atomIndex(a)
                e.viewport.focus(atom: i)
                guard let label = e.focusLabel else { throw CommandError("nothing to focus at atom \(a)") }
                return CommandOutput(label)
            }
        })

        register(CommandDefinition(name: "symmetry", aliases: ["pointgroup"], usage: "symmetry [show [n...] | hide]",
                                   summary: "Point group and its symmetry elements; show draws them all, or adds elements n…; hide clears.") { inv in
            try onEditor(inv) { e in
                guard !e.molecule.atoms.isEmpty else { throw CommandError("no structure") }
                let r = Symmetry.detect(e.molecule, tolerance: UserDefaults.standard.object(forKey: "vibeview.symmetry.tolerance") as? Double ?? 0.1)
                let list = r.elements.enumerated().filter { if case .identity = $0.element { return false }; return true }
                switch inv.arguments.first?.lowercased() {
                case "show":
                    e.showInspector = true
                    if inv.arguments.count > 1 {
                        for w in inv.arguments.dropFirst() {
                            guard let n = Int(w), n >= 1, n <= list.count else { throw CommandError("element 1–\(list.count)") }
                            e.symmetrySelection.insert(list[n - 1].offset)
                        }
                    } else { e.symmetrySelection = Set(list.map(\.offset)) }
                case "hide": e.symmetrySelection = []
                case nil: break
                default: throw CommandError("usage: symmetry [show [n...] | hide]")
                }
                let lines = ["\(r.schoenflies) (order \(r.order))"] + list.enumerated().map { "\($0.offset + 1)  \($0.element.element.title(principal: r.principalAxis))" }
                return CommandOutput(lines.joined(separator: "\n"), value: .text(r.schoenflies))
            }
        })

        register(CommandDefinition(name: "convert", aliases: [], usage: "convert <file> <format|out.ext>",
                                   summary: "Write a structure file in another format (xyz, pdb, mol, mol2, sdf, cml, cif, vasp, com, inp, qcin) next to it, or to the file named.") { inv in
            let args = inv.arguments
            guard args.count == 2 else { throw CommandError("usage: convert <file> <format|out.ext>  e.g. convert opt.log xyz") }
            let src = inv.url(args[0])
            guard FileManager.default.fileExists(atPath: src.path) else { throw CommandError("no such file: \(src.path)") }
            let target = args[1]
            let format: MoleculeFileFormat, dest: URL?
            if let f = FileConversion.format(named: target) {
                format = f; dest = nil
            } else {
                let u = inv.url(target)
                guard let f = FileConversion.format(named: u.pathExtension) else {
                    throw CommandError("can't write “\(target)”: use xyz, pdb, mol, mol2, sdf, cml, cif, vasp, com, inp or qcin")
                }
                format = f; dest = u
            }
            try inv.context.checkWrite(dest ?? src.deletingPathExtension().appendingPathExtension(format.fileExtensions.first ?? "txt"))
            do {
                let out = try FileConversion.convert(src, to: format, destination: dest)
                Task { @MainActor in FolderStore.shared.refresh() }
                return CommandOutput("wrote \(out.url.lastPathComponent): \(out.frameCount) frame\(out.frameCount == 1 ? "" : "s"), \(out.atomCount) atoms",
                                     value: .text(out.url.path))
            } catch { throw CommandError("could not convert \(src.lastPathComponent): \((error as? LocalizedError)?.errorDescription ?? "\(error)")") }
        })

        register(CommandDefinition(name: "coords", aliases: ["coordinates", "xyz"], usage: "coords [xyz|zmatrix|table]",
                                   summary: "Show the Coordinates tab (XYZ text by default).") { inv in
            try onEditor(inv) { e in
                let arg = inv.arguments.first?.lowercased() ?? "xyz"
                let mode: CoordinatesMode
                switch arg {
                case "xyz": mode = .xyz
                case "zmatrix", "z-matrix", "zmat": mode = .zmatrix
                case "table": mode = .table
                default: throw CommandError("use xyz, zmatrix or table")
                }
                guard !e.molecule.atoms.isEmpty else { throw CommandError("no atoms") }
                e.showCoordinates(mode)
                return CommandOutput("Coordinates: \(mode.title)")
            }
        })

        register(CommandDefinition(name: "rmsd", aliases: [], usage: "rmsd [heavy|all] [file]",
                                   summary: "Align every layer (or one file) on the structure and print the RMSD.") { inv in
            try onEditor(inv) { e in
                var args = inv.arguments
                if let m = args.first.flatMap({ AlignmentAtoms(rawValue: $0.lowercased()) }) { e.layerAlignAtoms = m; args.removeFirst() }
                if let f = args.first {
                    let loaded: LoadedFile
                    do { loaded = try IOBridge.read(url: inv.url(f)) } catch { throw CommandError("could not read \(f): \(error.localizedDescription)") }
                    do {
                        let r = try MoleculeAlignment.align(loaded.molecule, onto: e.displayedMolecule, atoms: e.layerAlignAtoms)
                        let s = String(format: "RMSD %.4f Å over %d %@ (atoms matched by %@)", r.rmsd, r.matchedAtoms,
                                       e.layerAlignAtoms == .heavy ? "heavy atoms" : "atoms", r.method == .order ? "file order" : "bonds")
                        return CommandOutput(s, value: .number(r.rmsd, unit: "Å"))
                    } catch { throw CommandError("\(error)") }
                }
                guard !e.layers.isEmpty else { throw CommandError("no layers; give a file (rmsd other.xyz) or add layers first") }
                e.alignAllLayers()
                return CommandOutput(layerTable(e))
            }
        })

        register(CommandDefinition(name: "charges", aliases: [], usage: "charges [<scheme>|list|off]",
                                   summary: "Colour atoms by partial charge from the output (Mulliken, Löwdin, Hirshfeld, CM5, NBO, APT, ChelpG, MK, xtb), list the schemes, or go back to element colours.") { inv in
            try onEditor(inv) { e in
                let schemes = e.chargeSchemes
                guard !schemes.isEmpty else { throw CommandError("this structure has no atomic charges (open a calculation output)") }
                switch inv.arguments.first?.lowercased() {
                case nil, "list"?:
                    var lines = ["schemes: " + schemes.map { $0 == e.activeChargeScheme ? "[\($0)]" : $0 }.joined(separator: " ")]
                    let m = e.displayedMolecule, q = e.activeCharges
                    for (i, a) in m.atoms.enumerated() where i < q.count {
                        lines.append(String(format: "%4d ", i + 1) + Elements.symbol(a.atomicNumber).padding(toLength: 3, withPad: " ", startingAt: 0) + String(format: "%+.4f", q[i]))
                    }
                    return CommandOutput(lines.joined(separator: "\n"), value: .text(e.activeChargeScheme ?? ""))
                case "off"?:
                    e.renderOptions.colorScheme = .element
                    return CommandOutput("element colours")
                case let x?:
                    let want = ChargeScheme.canonical(x)
                    guard let s = schemes.first(where: { $0.lowercased() == want.lowercased() }) else {
                        throw CommandError("no \(x) charges here; this output has: \(schemes.joined(separator: ", "))")
                    }
                    e.showCharges(s)
                    let q = e.activeCharges
                    return CommandOutput(String(format: "%@ charges, %+.3f … %+.3f", s, q.min() ?? 0, q.max() ?? 0))
                }
            }
        })

        register(CommandDefinition(name: "cell", aliases: ["unitcell"], usage: "cell [show|hide|wrap]",
                                   summary: "Print the periodic cell (lengths, angles, volume, density), show or hide it, or wrap atoms into it.") { inv in
            try onEditor(inv) { e in
                guard let c = e.molecule.cell else { throw CommandError("this structure has no periodic cell (open a CIF, POSCAR or extended XYZ)") }
                switch inv.arguments.first?.lowercased() {
                case "show"?, "on"?: e.renderOptions.showUnitCell = true; return CommandOutput("cell shown")
                case "hide"?, "off"?: e.renderOptions.showUnitCell = false; return CommandOutput("cell hidden")
                case "wrap"?: e.wrapIntoCell(); return CommandOutput("atoms wrapped into the cell")
                case nil:
                    var s = c.summary + String(format: "\nvolume %.3f Å³", c.volume)
                    if let d = e.molecule.cellDensity { s += String(format: " · density %.3f g/cm³", d) }
                    return CommandOutput(s, value: .number(c.volume, unit: "Å³"))
                case let x?: throw CommandError("cell: unknown option '\(x)' (show, hide or wrap)")
                }
            }
        })

        register(CommandDefinition(name: "supercell", aliases: [], usage: "supercell <n> | <na> <nb> <nc>",
                                   summary: "Repeat the periodic cell, e.g. supercell 2 or supercell 3 3 1.") { inv in
            try onEditor(inv) { e in
                guard e.hasCell else { throw CommandError("this structure has no periodic cell") }
                let n = inv.arguments.compactMap { Int($0) }
                guard n.count == inv.arguments.count, n.count == 1 || n.count == 3, n.allSatisfy({ (1...20).contains($0) }) else {
                    throw CommandError("usage: supercell 2  or  supercell 2 2 1 (1 to 20 along each axis)")
                }
                let (a, b, c) = n.count == 1 ? (n[0], n[0], n[0]) : (n[0], n[1], n[2])
                guard e.molecule.atoms.count * a * b * c <= 200_000 else { throw CommandError("that would be more than 200,000 atoms") }
                e.makeSupercell(a, b, c)
                return CommandOutput("supercell \(a)×\(b)×\(c): \(e.molecule.atoms.count) atoms")
            }
        })

        register(CommandDefinition(name: "traj", aliases: ["md", "trajectory"],
                                   usage: "traj [load <file> | <frame> | first | last | play | stop | speed <fps>|max | vsync on|off | whole on|off | align on|off | use | off]",
                                   summary: "MD trajectories (XTC, TRR, DCD, AMBER mdcrd, multi-frame GRO) on the structure: load one, go to a frame, play, keep molecules whole, remove drift, or make the frame the structure.") { inv in
            try onEditor(inv) { e in
                let args = inv.arguments
                let a0 = args.first?.lowercased()
                if a0 == "load" || a0 == "open" {
                    guard args.count > 1 else { throw CommandError("usage: traj load file.xtc") }
                    let url = inv.url(args[1])
                    guard MDTrajectoryFormat.isTrajectory(url) else { throw CommandError("not a trajectory (xtc, trr, dcd, mdcrd)") }
                    guard FileManager.default.fileExists(atPath: url.path) else { throw CommandError("no such file: \(args[1])") }
                    if let n = MDTrajectoryLoader.atomCount(url: url), n != e.molecule.atoms.count {
                        throw CommandError("the trajectory has \(n) atoms but the structure has \(e.molecule.atoms.count)")
                    }
                    e.loadTrajectory(url)
                    return CommandOutput("reading \(url.lastPathComponent)…")
                }
                if a0 == "speed" || a0 == "fps" {
                    let d = UserDefaults.standard
                    if args.count > 1, ["max", "maximum"].contains(args[1].lowercased()) {
                        d.set(true, forKey: ResultDefaults.mdMaxSpeedKey)
                        return CommandOutput("playing at maximum speed")
                    }
                    guard args.count > 1, let v = Double(args[1]), v >= 1, v <= ResultDefaults.mdMaxRate else {
                        throw CommandError("speed: frames per second from 1 to \(Int(ResultDefaults.mdMaxRate)), or max")
                    }
                    d.set(v.rounded(), forKey: ResultDefaults.mdSpeedKey)
                    d.set(false, forKey: ResultDefaults.mdMaxSpeedKey)
                    return CommandOutput("playing at \(Int(v.rounded())) frames/s")
                }
                if a0 == "vsync" {
                    let on = args.count < 2 || ["on", "yes", "true"].contains(args[1].lowercased())
                    UserDefaults.standard.set(on, forKey: ResultDefaults.mdVSyncKey)
                    return CommandOutput("V-Sync \(on ? "on" : "off")")
                }
                guard let t = e.md else { throw CommandError("no trajectory: traj load file.xtc (or open a trajectory file)") }
                switch a0 {
                case nil, "info":
                    var s = "\(t.frameCount) frames of \(t.atomCount) atoms"
                    if t.stride > 1 { s += " (every \(t.stride)th frame of the file)" }
                    if let a = t.times.first, let b = t.times.last, t.times.count == t.frameCount { s += String(format: ", %.1f–%.1f ps", a, b) }
                    if t.boxes.contains(where: { $0 != nil }) { s += ", periodic box" }
                    return CommandOutput(s + "\nshowing " + e.mdFrameLabel, value: .number(Double(t.frameCount), unit: "frames"))
                case "first"?: e.mdFrame = 0
                case "last"?: e.mdFrame = t.frameCount - 1
                case "play"?: e.mdPlaying = true; return CommandOutput("playing")
                case "stop"?, "pause"?: e.mdPlaying = false
                case "whole"?: e.mdWhole = args.count < 2 || ["on", "yes", "true"].contains(args[1].lowercased())
                case "align"?, "fit"?: e.mdAlign = args.count < 2 || ["on", "yes", "true"].contains(args[1].lowercased())
                case "use"?: e.useMDFrame(); return CommandOutput("frame is now the structure")
                case "off"?, "close"?: e.closeTrajectory(); return CommandOutput("trajectory closed")
                case let x?:
                    guard let n = Int(x), (1...t.frameCount).contains(n) else { throw CommandError("frame from 1 to \(t.frameCount)") }
                    e.mdFrame = n - 1
                }
                return CommandOutput(e.mdFrameLabel)
            }
        })

        register(CommandDefinition(name: "autoopt", aliases: ["autooptimise", "autooptimize"], usage: "autoopt [on|off] [uff|surff]",
                                   summary: "Relax the structure continuously while you edit (up to \(EditorModel.cleanUpAtomLimit) atoms): SURFF with ORCA 7 (options in Settings ▸ Auto-Optimise), otherwise UFF; uff or surff picks one. Atoms moved with the Shift tool stay put; undo takes back the whole relaxation.") { inv in
            try onEditor(inv) { e in
                var args = inv.arguments.map { $0.lowercased() }
                if let ff = args.first(where: { $0 == "uff" || $0 == "surff" }) {
                    AutoOptimizeEngine.saved = ff == "surff" ? .surff : .uff
                    args.removeAll { $0 == ff }
                    if args.isEmpty { args = ["on"] }
                }
                let a = args.first
                let on = a == nil ? !e.autoOptimize : (a == "on" || a == "1" || a == "true")
                if a != nil, !["on", "off", "1", "0", "true", "false"].contains(a!) { throw CommandError("usage: autoopt [on|off] [uff|surff]") }
                if on, e.molecule.atoms.count > EditorModel.cleanUpAtomLimit { throw CommandError("auto-optimise runs for up to \(EditorModel.cleanUpAtomLimit) atoms") }
                e.autoOptimize = on
                return CommandOutput(on ? "auto-optimise on (\(AutoOptimizeEngine.saved == .surff ? "SURFF" : "UFF"))" : "auto-optimise off")
            }
        })

        register(CommandDefinition(name: "density", aliases: [], usage: "density total|esp|spin|elf|nci|off [<isovalue>]",
                                   summary: "Draw the electron density, the density coloured by the electrostatic potential, the spin density (α − β), the electron localisation function (elf, isovalue 0–1) or non-covalent interactions (nci, isovalue = reduced gradient s, default 0.5) from the wavefunction (.fchk, Molden, .wfn or printed orbitals).") { inv in
            try onEditor(inv) { e in
                let args = inv.arguments.map { $0.lowercased() }
                guard let what = args.first else { throw CommandError("usage: density total|esp|spin|elf|nci|off [isovalue]") }
                if what == "off" || what == "hide" { e.showDensity(nil); return CommandOutput("density hidden") }
                guard let wf = e.wavefunction else { throw CommandError("needs the wavefunction: open the .fchk or Molden file") }
                let v: DensityView
                switch what {
                case "total", "electron", "rho": v = .total
                case "esp", "potential", "mep": v = .esp
                case "elf": v = .elf
                case "nci", "rdg": v = .nci
                case "spin":
                    guard WavefunctionSurfaces.hasSpin(wf) else { throw CommandError("closed shell: the spin density is zero") }
                    v = .spin
                default: throw CommandError("density: say total, esp, spin, elf, nci or off")
                }
                e.showDensity(v)
                if args.count > 1 {
                    guard let iso = Double(args[1]), iso > 0, iso < (v == .nci ? 2 : 1) else { throw CommandError("isovalue: a number between 0 and \(v == .nci ? 2 : 1)") }
                    e.densityIsovalue = iso
                }
                return CommandOutput(String(format: "%@ at %.4g", v.title, e.densityIsovalue))
            }
        })

        register(CommandDefinition(name: "wfn", aliases: ["population"], usage: "wfn [charges mulliken|lowdin|becke]",
                                   summary: "Analyse the wavefunction: charges (Mulliken, Löwdin, Becke), bond orders and dipole; `wfn charges <scheme>` colours the atoms by them.") { inv in
            try onEditor(inv) { e in
                guard e.wavefunction != nil else { throw CommandError("needs the wavefunction: open the .fchk, Molden or .wfn file") }
                let args = inv.arguments.map { $0.lowercased() }
                guard let a = e.wavefunctionAnalysis else {
                    e.analyseWavefunction()
                    e.resultsTab = .summary; e.showResults = true
                    return CommandOutput("analysing the wavefunction; run `wfn` again for the numbers")
                }
                if args.first == "charges" {
                    let s: WavefunctionAnalysis.ChargeScheme = switch args.dropFirst().first {
                    case "lowdin"?, "löwdin"?, "loewdin"?: .lowdin
                    case "becke"?: .becke
                    default: .mulliken
                    }
                    e.useWavefunctionCharges(s)
                    return CommandOutput("atoms coloured by \(EditorModel.wavefunctionSchemeName(s)) charges")
                }
                let d = a.dipoleDebye
                var lines = [String(format: "electrons %d (Tr PS %.4f), dipole %.3f D", a.electronCount, a.electronsFromDensity,
                                    (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot())]
                for k in 0..<a.atomCount {
                    let q = WavefunctionAnalysis.ChargeScheme.allCases.compactMap { s in a.charges[s].map { String(format: "%@ %+.4f", s.title, $0[k]) } }
                    lines.append("\(Elements.symbol(a.atomicNumbers[k]))\(k + 1): " + q.joined(separator: "  "))
                }
                for (i, j) in a.bondedPairs(threshold: 0.5) {
                    lines.append(String(format: "bond %@%d-%@%d Mayer %.3f", Elements.symbol(a.atomicNumbers[i]), i + 1, Elements.symbol(a.atomicNumbers[j]), j + 1, a.bondOrder(i, j)))
                }
                return CommandOutput(lines.joined(separator: "\n"))
            }
        })

        register(CommandDefinition(name: "nmr", aliases: [], usage: "nmr [H|C|N|F|P|Si] [labels|off]",
                                   summary: "Chemical shifts from the computed shieldings (reference chosen for the level of theory); `nmr labels` writes δ on the atoms.") { inv in
            try onEditor(inv) { e in
                guard let n = e.result?.nmr, !n.shieldings.isEmpty else { throw CommandError("no NMR shieldings in this result") }
                let args = inv.arguments.map { $0.lowercased() }
                let ref = NMRReferenceSet.bestMatch(levelOfTheory: n.levelOfTheory)
                let m = e.result?.steps.last ?? e.molecule
                let t = NMRShiftTable(shieldings: n.shieldings, molecule: m, reference: ref.values, equivalence: .topological)
                if args.contains("off") { e.setLabels(.none); return CommandOutput("NMR labels off") }
                if args.contains("labels") {
                    var map: [Int: String] = [:]
                    for x in t.entries { if let d = t.signals[x.signal].delta { map[x.atomIndex] = String(format: "%.2f", d) } }
                    e.labelOverrides = map
                    e.renderOptions.labelMode = .custom
                }
                let want = args.first.flatMap { a in (1...118).first { Elements.symbol($0).lowercased() == a } }
                e.resultsTab = .nmr; e.showResults = true
                var lines = ["reference: \(ref.title)" + (n.levelOfTheory.map { ", shieldings at \($0)" } ?? "")]
                for s in t.signals where want == nil || s.element == want {
                    let atoms = s.atoms.map { "\($0 + 1)" }.joined(separator: ",")
                    lines.append("\(NMRIsotope.forElement(s.element).label) " + (s.delta.map { String(format: "δ %.2f", $0) } ?? "δ –")
                                 + String(format: " (σ %.2f) ×%d  atoms %@", s.sigma, s.count, atoms))
                }
                return CommandOutput(lines.joined(separator: "\n"))
            }
        })

        register(CommandDefinition(name: "name", aliases: ["identify"], usage: "name",
                                   summary: "Look the structure up on PubChem: name, IUPAC name, CAS number, InChIKey (only the structure is sent).") { inv in
            try onEditor(inv) { e in
                if let id = e.currentIdentity, !e.identifying {
                    if let p = id.pubchem {
                        return CommandOutput([p.title, p.iupacName.map { "IUPAC: \($0)" }, p.casNumber.map { "CAS: \($0)" },
                                              p.inchiKey.map { "InChIKey: \($0)" }, "PubChem CID \(p.cid)"].compactMap { $0 }.joined(separator: "\n"))
                    }
                    return CommandOutput(id.message ?? "not identified")
                }
                e.identifyStructure(force: true)
                return CommandOutput("asking PubChem; run `name` again for the answer")
            }
        })

        register(CommandDefinition(name: "excited", aliases: ["state"], usage: "excited <n> [difference|hole|electron|nto|nto-electron|off] [<isovalue>]",
                                   summary: "Draw excited state n: the difference density (default), hole and electron densities, or the main natural transition orbitals. Needs the output and its .fchk or Molden file.") { inv in
            try onEditor(inv) { e in
                let args = inv.arguments.map { $0.lowercased() }
                if args.first == "off" || args.first == "hide" { e.showDensity(nil); return CommandOutput("hidden") }
                let states = e.result?.excitedStates ?? []
                guard !states.isEmpty else { throw CommandError("no excited states in this result") }
                guard let n = args.first.flatMap(Int.init), (1...states.count).contains(n) else { throw CommandError("give a state from 1 to \(states.count)") }
                var pic = ExcitedPicture.difference
                if args.count > 1 {
                    switch args[1] {
                    case "difference", "diff", "delta": pic = .difference
                    case "hole", "electron", "hole-electron", "holeelectron", "both": pic = .holeElectron
                    case "nto", "hole-nto", "nto-hole": pic = .holeNTO
                    case "nto-electron", "electron-nto", "particle": pic = .electronNTO
                    case "off": e.showDensity(nil); return CommandOutput("hidden")
                    default: throw CommandError("excited: unknown picture '\(args[1])'")
                    }
                }
                switch e.excitationAnalysis(n - 1) {
                case .failure(let p): throw CommandError(p.message)
                case .success(let a):
                    e.showDensity(.excited(state: n - 1, kind: pic))
                    if args.count > 2, let iso = Double(args[2]), iso > 0, iso < 1 { e.densityIsovalue = iso }
                    let s = states[n - 1]
                    let pairs = a.pairs.prefix(3).map { String(format: "%.0f%%", $0.weight * 100) }.joined(separator: ", ")
                    return CommandOutput(String(format: "S%d %.3f eV (%.1f nm, f=%.4f): %@; NTO pair weights %@", n, s.energyEV, s.wavelengthNM, s.oscillatorStrength,
                                                pic.title.lowercased(), pairs))
                }
            }
        })

        register(CommandDefinition(name: "surface", aliases: ["molsurface"],
                                   usage: "surface [ses|sas|vdw|off] [element|chain|hydrophobicity|charge|uniform] [solid|transparent|mesh] [selection]",
                                   summary: "Show a molecular surface: solvent excluded (ses, default), solvent accessible (sas) or van der Waals (vdw), coloured by element, chain, hydrophobicity, electrostatics from the atomic charges, or one colour.") { inv in
            try onEditor(inv) { e in
                let args = inv.arguments.map { $0.lowercased() }
                if args.first == "off" || args.first == "hide" { e.hideSurface(); return CommandOutput("surface off") }
                guard !e.displayedMolecule.atoms.isEmpty else { throw CommandError("no atoms") }
                var s = e.molSurface ?? ResultDefaults.surface
                for a in args {
                    switch a {
                    case "ses", "molecular", "connolly": s.kind = .ses
                    case "sas", "accessible": s.kind = .sas
                    case "vdw", "vanderwaals": s.kind = .vdw
                    case "element", "elements": s.colouring = .element
                    case "chain", "chains", "molecule": s.colouring = .chain
                    case "hydrophobicity", "hydropathy", "hydrophobic": s.colouring = .hydrophobicity
                    case "charge", "charges", "esp", "electrostatics", "potential":
                        guard !e.activeCharges.isEmpty else { throw CommandError("no atomic charges here (open an output that reports them)") }
                        s.colouring = .charge
                    case "uniform", "plain", "white": s.colouring = .uniform
                    case "solid": s.mode = .solid
                    case "transparent", "glass": s.mode = .transparent
                    case "mesh", "wire", "wireframe": s.mode = .wireframe
                    case "dots", "points": s.mode = .points
                    case "selection", "selected":
                        guard !e.selection.isEmpty else { throw CommandError("nothing selected") }
                        s.atoms = e.selection.sorted()
                    case "all": s.atoms = nil
                    case "on", "show": break
                    default:
                        if let p = Double(a.replacingOccurrences(of: "probe=", with: "")), a.hasPrefix("probe="), (0...5).contains(p) { s.probe = p; continue }
                        throw CommandError("surface: unknown option '\(a)'")
                    }
                }
                e.molSurface = s
                return CommandOutput("\(s.kind.title) surface, coloured by \(s.colouring.title.lowercased())")
            }
        })
    }
}

/// Run on the main actor with the console's editor.
private func onEditor(_ inv: CommandInvocation, _ body: @MainActor (EditorModel) throws -> CommandOutput) throws -> CommandOutput {
    try MainActor.assumeIsolated {
        guard let ctx = inv.context as? AppCommandContext, let e = ctx.editorRef else { throw CommandError("this command needs a document window") }
        return try body(e)
    }
}

@MainActor private func layerTable(_ e: EditorModel) -> String {
    var lines = [String(format: "0  structure%@  opacity %.2f", e.molecule.title.isEmpty ? "" : " (\(e.molecule.title))", e.referenceOpacity)]
    for (k, l) in e.layers.enumerated() {
        var s = String(format: "%d  %@  opacity %.2f%@", k + 1, l.name, l.opacity, l.visible ? "" : "  hidden")
        if let f = l.fit { s += "  RMSD " + EditorModel.fitSummary(f) } else if let p = l.problem { s += "  (\(p))" }
        lines.append(s)
    }
    return lines.joined(separator: "\n")
}

@MainActor private func layerCommand(_ e: EditorModel, _ inv: CommandInvocation) throws -> CommandOutput {
    let args = inv.arguments
    let sub = args.first?.lowercased() ?? "list"
    func index(_ s: String) throws -> Int {
        guard let n = Int(s), n >= 1, n <= e.layers.count else { throw CommandError("no layer \(s) (1–\(e.layers.count))") }
        return n - 1
    }
    func targets(_ s: String) throws -> [Int] { s == "all" ? Array(e.layers.indices) : [try index(s)] }
    switch sub {
    case "list", "ls":
        e.showLayers = true
        return CommandOutput(layerTable(e))
    case "add":
        guard args.count > 1 else { throw CommandError("usage: layer add <files...>") }
        var urls: [URL] = []
        for a in args.dropFirst() {
            let m = CommandPaths.expand(a, cwd: inv.context.currentDirectory)
            if m.isEmpty { throw CommandError("no files match '\(a)'") }
            urls += m
        }
        let before = e.layers.count
        do { try e.addLayers(from: urls) } catch { throw CommandError(error.localizedDescription) }
        return CommandOutput("added \(e.layers.count - before) layer(s)")
    case "snapshot":
        e.addSnapshotLayer()
        return CommandOutput("added \(e.layers.last?.name ?? "snapshot")")
    case "align":
        if args.count > 1 {
            guard let m = AlignmentAtoms(rawValue: args[1].lowercased()) else { throw CommandError("align on heavy or all") }
            e.layerAlignAtoms = m
        }
        guard !e.layers.isEmpty else { throw CommandError("no layers to align") }
        e.alignAllLayers()
        return CommandOutput(layerTable(e))
    case "opacity":
        guard args.count == 3, let v = Double(args[2]), (0...1).contains(v) else { throw CommandError("usage: layer opacity <n|all|0> <0-1>") }
        if args[1] == "0" { e.referenceOpacity = max(0.05, v) } else { for i in try targets(args[1]) { e.layers[i].opacity = max(0.05, v) } }
        return .empty
    case "show", "hide":
        guard args.count == 2 else { throw CommandError("usage: layer \(sub) <n|all>") }
        for i in try targets(args[1]) { e.layers[i].visible = sub == "show" }
        return .empty
    case "tint":
        guard args.count == 3 else { throw CommandError("usage: layer tint <n|all> <colour|element>") }
        let tint: RGBA?
        if args[2].lowercased() == "element" { tint = nil }
        else if let c = CommandColor.parse(args[2]) { tint = RGBA(c.r, c.g, c.b) }
        else { throw CommandError("unknown colour '\(args[2])'") }
        for i in try targets(args[1]) { e.layers[i].tint = tint }
        return .empty
    case "remove", "rm":
        guard args.count == 2 else { throw CommandError("usage: layer remove <n|all>") }
        if args[1] == "all" { e.clearLayers() } else { e.removeLayer(e.layers[try index(args[1])].id) }
        return CommandOutput("\(e.layers.count) layer(s) left")
    default:
        throw CommandError("unknown layer command '\(sub)'. Try: list, add, snapshot, align, opacity, show, hide, tint, remove")
    }
}
