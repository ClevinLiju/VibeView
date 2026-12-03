import Foundation
import MolCommand
import MolAnalysis
import CGtk
import MolCore
import MolBuild
import MolRender

/// Developer hook for exercising the calculation / job windows without clicking:
/// `VIBEVIEW_UITEST=<steps>` (comma-separated) runs once the first document window exists, e.g.
///   VIBEVIEW_UITEST=calc            Calculation Setup
///   VIBEVIEW_UITEST=xtb             Run xtb sheet
///   VIBEVIEW_UITEST=lookup:caffeine Find a Molecule, searching for the text after the colon
///   VIBEVIEW_UITEST=run-xtb         submit an xtb job through the queue (needs xtb or a stand-in executable)
///   VIBEVIEW_UITEST=stream-xtb      run xtb from the settings path with a streaming log (XTBJobRunner)
///   VIBEVIEW_UITEST=queue,prefs,about,input,output,log   (prefs:agents opens Preferences on a page)
///   VIBEVIEW_UITEST=iface:graphite  interface style; agents:on|off  Preferences ▸ AI Agents switch
///   VIBEVIEW_UITEST=wfn-xtb         Compute Wavefunction (xtb); wfn-orca[:go] the ORCA dialog (go = submit it)
///   VIBEVIEW_UITEST=wfn-why         the "Orbital surfaces unavailable" dialog
///   VIBEVIEW_UITEST=color           colour the carbons orange and one oxygen blue
///   VIBEVIEW_UITEST=modify:dihedral start Modify Bond / Angle / Dihedral on the first bonded chain (preview:<value> moves it)
///   VIBEVIEW_UITEST=bg:#203040      viewer background; scale:nm shows the scale bar in that unit
///   VIBEVIEW_UITEST=shot:/tmp/a.png save the window as PNG
///   VIBEVIEW_UITEST=tab:summary,wfn:lowdin,wfn:colour   Summary ▸ Wavefunction: charge scheme / labels / colours / copy
///   VIBEVIEW_UITEST=tab:nmr,nmr:13C,nmr:multiplets:on,nmr:select,nmr:labels,nmr:zoom:0:5   NMR tab (see NMRView.uiTest)
/// Steps run 1.5 s apart. Inactive unless the variable is set.
@MainActor
enum UITestHooks {
    private static var started = false
    private static var lastPopover: Ptr?
    private static var testRetained: [AnyObject] = []

    static func scheduleIfRequested() {
        guard !started, let spec = AppEnv.value("UITEST") else { return }
        started = true
        let steps = spec.split(separator: ",").map(String.init)
        MainLoop.after(1.0) { run(steps, 0) }
    }

    private static func run(_ steps: [String], _ i: Int) {
        guard i < steps.count else { return }
        guard let w = MainWindow.focused ?? MainWindow.windows.first else {
            MainLoop.after(0.5) { run(steps, i) }; return
        }
        let step = steps[i]
        let (name, arg) = step.firstIndex(of: ":").map { (String(step[..<$0]), String(step[step.index(after: $0)...])) } ?? (step, "")
        let ed = w.editor
        let q = JobQueue.shared
        switch name {
        case "calc": CalcSetupSheet.present(editor: ed, parent: w.window)
        case "calc-any": w.showCalcSetup()
        case "clear": ed.replaceMolecule(Molecule(title: "Untitled"), actionName: "Clear")
        case "geomtext": GeometryEntrySheet.lastText = arg.replacingOccurrences(of: ";", with: "\n")
        case "geomfile": GeometryEntrySheet.lastText = (try? String(contentsOfFile: arg, encoding: .utf8)) ?? ""
        case "geom-continue": GeometryEntrySheet.testContinue()
        case "calc-source": CalcSetupSheet.testUseSource()
        case "cleanup":
            ed.cleanUpGeometry()
            let d = ed.molecule.atoms.count > 1 ? { let v = ed.molecule.atoms[0].position - ed.molecule.atoms[1].position; return (v * v).sum().squareRoot() }() : 0
            print("UITEST cleanup: \(ed.molecule.atoms.count) atoms, d01 = \(d), undo = \(ed.undoActionName ?? "-")")
        case "xtb": XTBSettingsSheet.present(editor: ed, parent: w.window)
        case "xtb-any": w.showXTBSettings()
        case "lookup":
            NameLookupSheet.present(editor: ed, parent: w.window)
            if !arg.isEmpty { NameLookupSheet.testQuery = arg }
        case "queue": JobQueueWindow.shared.present()
        case "prefs": PreferencesWindow.present(parent: w.window, pageName: arg)
        case "about": AboutDialog.present(parent: w.window)
        case "undotest":   // undotest:edit deletes the last atom; undotest:undo activates win.undo like Ctrl+Z
            if arg == "edit" { ed.replaceMolecule({ var m = ed.molecule; m.atoms.removeLast(); m.bonds.removeAll { $0.a >= m.atoms.count || $0.b >= m.atoms.count }; return m }(), actionName: "Test Edit") }
            else { g_action_group_activate_action(cast(w.window), "undo", nil) }
            FileHandle.standardError.write(Data("UITEST undotest:\(arg) atoms=\(ed.molecule.atoms.count) canUndo=\(ed.canUndo) style=\(ed.renderOptions.style.rawValue) auto=\(ed.styleIsAuto)\n".utf8))
        case "winaction": g_action_group_activate_action(cast(w.window), arg, nil)   // winaction:optimize-xtb …
        case "xtbout":   // xtbout:<folder> sets xtb ▸ Output folder and turns on "Delete .log files"
            UserDefaults.standard.set(arg, forKey: XTBOutputOptions.folderKey)
            UserDefaults.standard.set(true, forKey: XTBOutputOptions.deleteLogsKey)
        case "iface": UserDefaults.standard.set(arg, forKey: InterfaceStyle.key); InterfaceStyle.apply()   // iface:graphite | iface:classic
        case "agents": UserDefaults.standard.set(arg != "off", forKey: AgentSettings.enabledKey); AgentServer.shared.sync()   // agents:on|off
        case "run-xtb":
            var s = CalcSetup(molecule: ed.molecule, program: .xtb)
            s.jobType = .optimize
            do { try q.submit(setup: s, molecule: ed.molecule, name: ed.molecule.title.isEmpty ? "test" : ed.molecule.title, documentURL: nil, autoOpen: arg == "open") }
            catch { FileHandle.standardError.write(Data("UITEST run-xtb: \(error.localizedDescription)\n".utf8)) }
            JobQueueWindow.shared.present()
        case "stream-xtb":
            XTBJobRunner.run(editor: ed, settings: XTBSettingsStore.load())
        case "input": if let j = q.jobs.last { q.showInput(j.id) }
        case "output": if let j = q.jobs.last { q.showOutput(j.id) }
        case "log": if let j = q.jobs.last { LogWindow.show(job: j) }
        case "dump":
            for j in q.jobs { print("UITEST job \(j.name) \(j.program.rawValue) \(j.status.label) energies=\(j.energies.count) dir=\(j.directory.path)") }
        case "color":
            ed.setAtomColor(ed.atomsOfElement(6), SIMD3(1.0, 0.55, 0.10))
            if let o = ed.atomsOfElement(8).min() { ed.setAtomColor([o], SIMD3(0.20, 0.45, 0.95)) }
        case "modify":
            let kind = MeasureMode(rawValue: arg) ?? .dihedral
            ed.beginModify(kind, atoms: firstChain(ed.molecule, length: kind.atomCount))
        case "preview": if let v = Double(arg) { ed.previewModify(v) }
        case "bg":
            var h = arg; if h.hasPrefix("#") { h.removeFirst() }
            if let v = UInt32(h, radix: 16) { ed.renderOptions.backgroundColor = RGBA(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255) }
        case "scale":
            ed.renderOptions.showScaleBar = true
            if let u = ScaleBarUnit.allCases.first(where: { $0.symbol == arg || $0.rawValue == arg }) { ed.renderOptions.scaleBarUnit = u }
        case "shot": saveScreenshot(w.window, to: arg)
        case "shot-top":
            // The newest toplevel (a sheet or dialog) instead of the main window.
            var node = gtk_window_list_toplevels()
            defer { g_list_free(node) }
            var target: Ptr? = nil
            while let n = node {
                // The sheet: a visible window transient for this document window.
                if let d = n.pointee.data, d != w.window, gtk_widget_get_visible(cast(d)) != 0,
                   raw(gtk_window_get_transient_for(cast(d))) == w.window, target == nil { target = d }
                node = n.pointee.next
            }
            if let target { saveScreenshot(target, to: arg) } else { FileHandle.standardError.write(Data("UITEST shot-top: no dialog\n".utf8)) }
        case "export":
            do { try ed.viewport.renderer.exportImage(to: URL(fileURLWithPath: arg), options: .pixels(width: 900, height: 700, dpi: 72)) }
            catch { FileHandle.standardError.write(Data("UITEST export: \(error)\n".utf8)) }
        case "ao": ed.renderOptions.ambientOcclusion = arg == "on"
        case "labels": ed.renderOptions.labelMode = arg == "off" ? .none : .element
        case "ptable":
            // Autohide popovers close at once when the test window has no focus; keep this one open.
            // Popovers don't map reliably in a test session: show the same content in a plain window instead.
            let p = w.showPeriodicTable()
            if let child = gtk_popover_get_child(cast(p)) {
                g_object_ref(raw(child))
                gtk_popover_set_child(cast(p), nil)
                let win = gtk_window_new()!
                gtk_window_set_child(cast(raw(win)), child)
                g_object_unref(raw(child))
                gtk_window_present(cast(raw(win)))
                lastPopover = raw(win)
            }
        case "shot-popover":
            if let p = lastPopover { saveScreenshot(p, to: arg) }
        case "tab": if let t = ResultsTab(rawValue: arg) { ed.resultsTab = t }
        case "nmr": NMRView.current?.uiTest(arg)
        case "orbital": ed.activeOrbitalIndex = Int(arg)
        case "wide": UserDefaults.standard.set(arg == "on", forKey: OrbitalsView.wideKey)
        case "dos": UserDefaults.standard.set(arg == "on", forKey: OrbitalsView.dosKey)   // before tab:orbitals
        case "density":
            if arg == "clear" { ed.clearAllSurfaces() } else if let k = DensitySurface.Kind(rawValue: arg) { ed.showDensitySurface(k) }
        case "densityiso": if let v = Double(arg) { ed.densityIsovalue = v }
        case "opacity": if let v = Double(arg) { ed.surfaceOpacity = v }
        case "diagram":
            // The level diagram alone in a window (the Results panel itself can't be captured by shot).
            if let r = ed.result {
                let d = OrbitalLevelDiagramWidget(diagram: OrbitalLevelDiagram(orbitals: r.orbitals)) { _, _ in }
                d.selected = Int(arg)
                let win = gtk_window_new()!
                gtk_window_set_default_size(cast(raw(win)), 560, 440)
                gtk_window_set_child(cast(raw(win)), cast(d.root))
                gtk_window_present(cast(raw(win)))
                lastPopover = raw(win)
                testRetained.append(d)
            }
        case "surfacepanel":
            // The Densities section alone in a window (the Results panel is too short to show all of it).
            let sec = DensitySurfaceSection(editor: ed)
            let tok = ed.observe([.surfaces, .wavefunction]) { _ in sec.sync() }
            _ = tok
            let win = gtk_window_new()!
            gtk_window_set_title(cast(raw(win)), "VibeView densities")
            gtk_window_set_default_size(cast(raw(win)), 300, 300)
            gtk_window_set_child(cast(raw(win)), cast(sec.root))
            gtk_window_present(cast(raw(win)))
            lastPopover = raw(win)
            testRetained.append(sec)
        case "split": if let v = Int32(arg) { gtk_paned_set_position(cast(w.bottomPaned), v) }   // viewport / results divider
        case "wfn": WavefunctionSection.current?.testAction(arg)   // wfn:mulliken|lowdin|becke|labels|colour|copy
        case "status": ed.statusMessage = arg
        case "identify": ed.identifyStructure(force: true)
        case "byname": ed.openByName(arg)
        case "bell": w.notificationButton.toggle()
        case "wfn-xtb": ed.computeWavefunctionXTB()
        case "wfn-orca": OrcaWavefunctionSheet.autoSubmit = arg == "go"; ed.computeWavefunctionORCA()
        case "hide": if let p = QCProgram(rawValue: arg) { q.hiddenPrograms.insert(p); q.refreshAvailability() }
        case "wfn-why": OrbitalDiagnostics.presentIfNeeded(ed, window: w.window)
        case "layercmd": LayerTestHook.run(ed, arg)   // layercmd:layer+add+/path.xyz (Layers/LayerCommands.swift)
        case "draw2d": DrawingPanel.uiTest(w, arg)   // Drawing/DrawingCommands.swift
        // 0.5.2 protein focus / symmetry: run a console line, click or hover the viewport at x/y (points).
        case "console-run":
            for r in CommandExecutor(context: AppCommandContext(editor: ed), registry: .app()).execute(arg) {
                FileHandle.standardError.write(Data("uitest console: \(r.success ? "ok" : "FAIL") \(r.messages.map(\.text).joined(separator: " | "))\n".utf8))
            }
        case "camera":
            let c = ed.viewport.renderer.camera, v = ed.viewport.renderer.viewSize
            FileHandle.standardError.write(Data("uitest camera: distance \(c.distance) target \(c.target) view \(v.width)x\(v.height) animating \(c.needsFrames)\n".utf8))
        case "symsel":
            FileHandle.standardError.write(Data("uitest symsel: \(ed.symmetrySelection.sorted()) overlay \(ed.viewport.renderer.symmetryOverlay.map { "\($0.shown.count) of \($0.elements.count)" } ?? "none")\n".utf8))
        case "click", "hover":
            let xy = arg.split(separator: "/").compactMap { Double($0) }
            if xy.count == 2 {
                let p = CGPoint(x: xy[0], y: xy[1])
                if name == "click" { ed.viewport.renderer.performClick(at: p) } else { ed.viewport.renderer.performHover(at: p) }
            }
        case "wait": break
        case "quit": exit(0)
        default: FileHandle.standardError.write(Data("UITEST: unknown step \(name)\n".utf8))
        }
        MainLoop.after(1.5) { run(steps, i + 1) }
    }

    /// A bonded chain of `length` atoms (heavy atoms first), for Modify tests.
    private static func firstChain(_ m: Molecule, length: Int) -> [Int] {
        let order = m.atoms.indices.sorted { (m.atoms[$0].atomicNumber == 1 ? 1 : 0, $0) < (m.atoms[$1].atomicNumber == 1 ? 1 : 0, $1) }
        func extend(_ path: [Int]) -> [Int]? {
            if path.count == length { return path }
            for n in m.neighbors(of: path.last!).sorted() where !path.contains(n) { if let p = extend(path + [n]) { return p } }
            return nil
        }
        for s in order { if let p = extend([s]) { return p } }
        return []
    }

    /// Renders the window (including the GL view) into a PNG. The widget paintable can be empty until GTK has
    /// drawn a frame, so it retries a few times.
    static func saveScreenshot(_ window: Ptr, to path: String, attempts: Int = 8) {
        if trySaveScreenshot(window, to: path) {
            FileHandle.standardError.write(Data("UITEST shot \(path): saved\n".utf8)); return
        }
        guard attempts > 1 else { FileHandle.standardError.write(Data("UITEST shot \(path): failed\n".utf8)); return }
        MainLoop.after(0.4) { saveScreenshot(window, to: path, attempts: attempts - 1) }
    }

    private static func dbg(_ m: String) { FileHandle.standardError.write(Data("UITEST shot: \(m)\n".utf8)) }

    private static func trySaveScreenshot(_ window: Ptr, to path: String) -> Bool {
        guard let wdg: UnsafeMutablePointer<GtkWidget> = cast(window) else { return false }
        let w = gtk_widget_get_width(wdg), h = gtk_widget_get_height(wdg)
        guard w > 0, h > 0, let paintable = gtk_widget_paintable_new(wdg), let snap = gtk_snapshot_new() else { dbg("size \(w)x\(h)"); return false }
        defer { g_object_unref(raw(paintable)) }
        gdk_paintable_snapshot(paintable, snap, Double(w), Double(h))
        guard let node = gtk_snapshot_free_to_node(snap) else { dbg("no node"); return false }
        defer { gsk_render_node_unref(node) }
        guard let native = gtk_widget_get_native(wdg), let renderer = gtk_native_get_renderer(native),
              let tex = gsk_renderer_render_texture(renderer, node, nil) else { dbg("no texture"); return false }
        defer { g_object_unref(raw(tex)) }
        return gdk_texture_save_to_png(tex, path) != 0
    }

}
