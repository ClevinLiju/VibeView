import SwiftUI
import AppKit
import MolRender
import MolAnalysis

/// Every action reachable from the command palette (menus mirror these).
@MainActor
enum AppCommandCatalog {
    static func commands(editor e: EditorModel, openWindow: OpenWindowAction) -> [PaletteCommand] {
        let has = !e.molecule.atoms.isEmpty
        func c(_ id: String, _ title: String, _ sym: String, _ cat: String, _ sc: String? = nil, kw: [String] = [],
               enabled: Bool = true, _ run: @escaping @MainActor () -> Void) -> PaletteCommand {
            PaletteCommand(id: "action." + id, title: title, symbol: sym, category: cat, keywords: kw, shortcut: sc, isEnabled: enabled, perform: run)
        }
        var out: [PaletteCommand] = [
            c("open", "Open…", "folder", "File", "⌘O") { NSDocumentController.shared.openDocument(nil) },
            c("new", "New Structure", "doc.badge.plus", "File", "⌘N") { NSDocumentController.shared.newDocument(nil) },
            c("save", "Save", "square.and.arrow.down", "File", "⌘S") { NSApp.sendAction(#selector(NSDocument.save(_:)), to: nil, from: nil) },
            c("pubchem", "Open from PubChem…", "globe", "File", "⇧⌘O", kw: ["download", "smiles", "cid", "name", "search"]) { e.showPubChem = true },
            c("export", "Export Image…", "photo", "File", "⇧⌘E", kw: ["png", "tiff", "picture", "render"]) { e.exportImage() },
            c("supportinginfo", "Supporting Information…", "doc.text", "File", kw: ["si", "paper", "coordinates", "table", "energies", "export"], enabled: e.result != nil) { e.showSupportingInfo = true },
            c("copyimage", "Copy Image", "doc.on.clipboard", "Edit", "⇧⌘C") { e.copyImage() },
            c("undo", "Undo" + (e.undoActionName.map { " " + $0 } ?? ""), "arrow.uturn.backward", "Edit", "⌘Z", enabled: e.canUndo) { e.undo() },
            c("redo", "Redo" + (e.redoActionName.map { " " + $0 } ?? ""), "arrow.uturn.forward", "Edit", "⇧⌘Z", enabled: e.canRedo) { e.redo() },
            c("selectall", "Select All Atoms", "checkmark.circle", "Edit", "⌥⌘A", enabled: has) { e.selectAll() },
            c("invertsel", "Invert Selection", "circle.lefthalf.filled", "Edit", "⇧⌘I", enabled: has) { e.invertSelection() },
            c("delete", "Delete Selected Atoms", "trash", "Edit", "⌘⌫", enabled: !e.selection.isEmpty) { e.deleteSelection() },
            c("addh", "Add Hydrogens", "h.circle", "Structure", "⇧⌘H", kw: ["valence", "protonate"], enabled: has) { e.addHydrogens() },
            c("removeh", "Remove Hydrogens", "h.circle.fill", "Structure", "⌥⇧⌘H", enabled: has) { e.removeHydrogens() },
            c("autoopt", e.autoOptimize ? "Stop Auto-Optimise" : "Auto-Optimise", "wand.and.stars", "Structure", kw: ["relax", "force field", "clean", "live", "minimize", "surff", "uff"], enabled: has || e.autoOptimize) { e.autoOptimize.toggle() },
            c("xtb", "Optimise with xtb", "bolt", "Structure", "⌥⌘K", kw: ["gfn2", "semiempirical", "tight binding", "optimize"], enabled: has) { e.optimizeWithXTB() },
            c("invert", "Invert Through Centre", "arrow.triangle.swap", "Structure", kw: ["center"], enabled: has) { e.invertStructure() },
            c("mirror", "Mirror Through XY Plane", "arrow.left.and.right.righttriangle.left.righttriangle.right", "Structure", enabled: has) { e.mirrorStructure() },
            c("center", "Centre at Origin", "scope", "Structure", kw: ["center"], enabled: has) { e.centerAtOrigin() },
            c("rebond", "Rebuild Bonds", "link", "Structure", kw: ["connectivity", "perceive"], enabled: has) { e.rebuildBonds() },
            c("calc", "New Calculation…", "function", "Calculate", "⌥⌘C", kw: ["gaussian", "orca", "qchem", "q-chem", "xtb", "dft", "input"], enabled: has) { e.showCalcSetup = true },
            c("goat", "Conformer Search (GOAT)…", "square.stack.3d.down.right", "Calculate", kw: ["conformers", "orca", "ensemble", "global optimization", "crest"], enabled: has) { e.showConformerSearch() },
            c("energydiagram", "Energy Diagram…", "chart.bar.xaxis", "Calculate", "⌥⌘E", kw: ["reaction profile", "barrier"]) { openWindow(id: "energy-diagram") },
            c("jobs", "Show Job Queue", "tray.full", "Calculate", "⌥⌘J", kw: ["running", "log"]) { openWindow(id: "job-queue") },
            c("fit", "Fit to Window", "arrow.up.left.and.arrow.down.right", "View", "⌘0", kw: ["zoom", "reset"]) { e.fitView() },
            c("hydrogens", e.renderOptions.showHydrogens ? "Hide Hydrogens" : "Show Hydrogens", "eye", "View", "⌃⌘H") { e.toggleHydrogens() },
            c("charges", "Toggle Colour by Charge", "plusminus", "View", kw: ["mulliken", "partial", "color"]) { e.toggleChargeColors() },
            c("ao", "Toggle Ambient Occlusion", "circle.dotted", "View", kw: ["ssao", "shadow"]) { e.toggleAmbientOcclusion() },
            c("depth", "Toggle Depth Cueing", "aqi.medium", "View", kw: ["fog"]) { e.toggleDepthCue() },
            c("ortho", "Toggle Orthographic Projection", "cube", "View", kw: ["perspective"]) { e.toggleProjection() },
            c("inspector", e.showInspector ? "Hide Inspector" : "Show Inspector", "sidebar.right", "View", "⌥⌘I") { e.showInspector.toggle() },
            c("library", e.showLibrary ? "Hide Library" : "Show Library", "sidebar.left", "View", "⌥⌘L") { e.showLibrary.toggle() },
            c("results", e.showResults ? "Hide Results" : "Show Results", "chart.xyaxis.line", "View", "⌥⌘R", enabled: e.result != nil) { e.showResults.toggle() },
            c("sequence", e.showSequence ? "Hide Sequence" : "Show Sequence", "textformat.abc", "View", kw: ["protein", "dna", "rna", "fasta", "residue", "motif", "chain"], enabled: has) { e.showSequence.toggle() },
            c("liganddiagram", "Ligand Diagram…", "circle.hexagongrid", "View", kw: ["interactions", "protein", "binding site", "hydrogen bond", "contacts", "2d"], enabled: has) { LigandDiagramWindow.show(e) },
            c("shortcuts", "Keyboard Shortcuts", "keyboard", "App", "⌘/", kw: ["keys", "help", "hotkeys"]) { openWindow(id: "shortcuts") },
            c("copy.xyz", "Copy Structure (XYZ)", "doc.on.doc", "Edit", kw: ["clipboard", "coordinates"], enabled: !e.molecule.atoms.isEmpty) { e.copyStructure() },
            c("copy.smiles", "Copy SMILES", "doc.on.doc", "Edit", kw: ["clipboard"], enabled: !e.molecule.atoms.isEmpty) { e.copySMILES() },
            c("paste.structure", "Paste Structure", "doc.on.clipboard", "Edit", "⌥⌘V", kw: ["clipboard", "coordinates", "smiles"]) { e.pasteStructure() },
            c("paste.replace", "Paste Over Selected Atom", "arrow.triangle.swap", "Edit", "⇧⌘V", kw: ["clipboard", "fragment", "substituent", "replace", "hydrogen", "group"], enabled: e.selection.count == 1) { e.pasteReplacing() },
            c("settings", "Settings…", "gearshape", "App", "⌘,", kw: ["preferences", "paths"]) { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) },
        ]
        for t in EditorTool.allCases {
            out.append(c("tool." + t.rawValue, t.title + " Tool", t.symbol, "Tools", "⌘\(t.shortcutDigit)") { e.tool = t })
        }
        for s in RenderStyle.allCases {
            out.append(c("style." + s.rawValue, "Style: " + s.title, s.symbol, "View", kw: ["render", "display"]) { e.setStyle(s) })
        }
        for s in e.chargeSchemes {
            out.append(c("charges." + s, "Charges: " + s, "plusminus", "View", kw: ["partial", "population", "colour", "color", "atomic"]) { e.showCharges(s) })
        }
        for k in MolecularSurfaceKind.allCases {
            out.append(c("surface." + k.rawValue, "Surface: " + k.title, "drop.halffull", "View",
                         kw: ["molecular surface", "connolly", "sas", "ses", "vdw", "accessible", "excluded"], enabled: has) { e.showSurface(k) })
        }
        if e.molSurface != nil { out.append(c("surface.off", "Hide Surface", "drop", "View") { e.hideSurface() }) }
        if let wf = e.wavefunction {
            out.append(c("density.total", "Show Electron Density", "aqi.medium", "Results", kw: ["rho", "total density"]) { e.showDensity(.total) })
            out.append(c("density.esp", "Show ESP on the Density", "bolt.circle", "Results", kw: ["electrostatic potential", "mep", "esp map"]) { e.showDensity(.esp) })
            out.append(c("wfn.analyse", "Wavefunction Analysis", "function", "Results",
                         kw: ["mulliken", "lowdin", "löwdin", "becke", "mayer", "wiberg", "bond order", "population", "dipole"]) {
                e.analyseWavefunction(); e.resultsTab = .summary; e.showResults = true
            })
            if WavefunctionSurfaces.hasSpin(wf) {
                out.append(c("density.spin", "Show Spin Density", "arrow.up.arrow.down", "Results", kw: ["alpha", "beta", "unpaired", "radical"]) { e.showDensity(.spin) })
            }
            if e.densityView != nil { out.append(c("density.off", "Hide Density", "aqi.low", "Results") { e.showDensity(nil) }) }
        }
        if let n = e.result?.nmr, !n.shieldings.isEmpty {
            out.append(c("nmr.show", "Show NMR Spectrum", "waveform", "Results", kw: ["shift", "shielding", "spectrum", "coupling"]) {
                e.resultsTab = .nmr; e.showResults = true
            })
        }
        out.append(c("name.identify", "Identify Structure on PubChem", "magnifyingglass", "Tools",
                     kw: ["name", "iupac", "cas", "inchikey", "what is this"], enabled: has) { e.identifyStructure(force: true); e.showInspector = true })
        out.append(c("traj.load", "Load MD Trajectory…", "film", "File", kw: ["xtc", "trr", "dcd", "mdcrd", "dynamics", "gromacs", "namd", "amber"], enabled: has) { e.chooseTrajectoryFile() })
        if e.md != nil {
            out.append(c("traj.play", e.mdPlaying ? "Pause Trajectory" : "Play Trajectory", e.mdPlaying ? "pause" : "play", "Results") { e.mdPlaying.toggle() })
            out.append(c("traj.close", "Close Trajectory", "film.stack", "Results") { e.closeTrajectory() })
        }
        for l in LabelMode.menuCases {
            out.append(c("labels." + l.rawValue, "Labels: " + l.title, "textformat", "View") { e.setLabels(l) })
        }
        for v in StandardView.allCases {
            out.append(c("view." + v.rawValue, "Look Along " + v.rawValue.replacingOccurrences(of: "along", with: "").capitalized, "camera.viewfinder", "View", kw: ["orient", "camera"]) { e.standardView(v) })
        }
        return out + PaletteCatalog.elementAndFragmentCommands(editor: e)
    }
}
