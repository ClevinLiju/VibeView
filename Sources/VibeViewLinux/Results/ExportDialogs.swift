import Foundation
import CGtk
import MolCore
import MolIO
import MolAnalysis
import MolRender
import MolCommand

/// File ▸ Export dialogs (GTK): image, structure, animation and result table. Each shows an options sheet, then a
/// save dialog; the work is done by the EditorModel export core (Core/ExportActions.swift).
/// Linux port of the dialog part of VibeViewApp/Interaction/ExportActions.swift.
@MainActor enum ExportDialogs {

    // MARK: Helpers

    /// A two-column form (right-aligned labels).
    private final class Form {
        let grid = Gtk.grid(rowSpacing: 8, columnSpacing: 10)
        private var row: Int32 = 0
        func add(_ label: String, _ widget: Ptr) {
            let l = Gtk.label(label, xalign: 1)
            W(l).valign(GTK_ALIGN_CENTER)
            Gtk.attach(grid, l, 0, row)
            W(widget).halign(GTK_ALIGN_START)
            Gtk.attach(grid, widget, 1, row)
            row += 1
        }
        func addWide(_ widget: Ptr) { Gtk.attach(grid, widget, 1, row); row += 1 }
    }

    private static func numberEntry(_ v: String, placeholder: String? = nil, chars: Int32 = 6) -> Ptr {
        let e = Gtk.entry(v, placeholder: placeholder)
        gtk_editable_set_width_chars(cast(e), chars)
        return e
    }

    private static func fail(_ w: MainWindow, _ error: Error) {
        Dialogs.error(window: w.window, "Export failed", error)
    }

    private static func row(_ items: [Ptr]) -> Ptr { Gtk.hbox(6, items) }

    private static let lookTitles = ["Current", "Studio", "White Paper", "Dark Stage", "Illustration"]
    private static let lookNames: [String?] = [nil, "studio", "whitepaper", "darkstage", "illustration"]

    /// Runs `work` after the UI had a chance to show the busy message.
    private static func busy(_ w: MainWindow, _ message: String, _ work: @escaping () -> Void) {
        let ed = w.editor
        ed.busyMessage = message
        MainLoop.after(0.05) {
            work()
            ed.busyMessage = nil
        }
    }

    // MARK: Image

    static func image(window w: MainWindow) {
        let ed = w.editor
        let sheet = SheetWindow(parent: w.window, title: "Export Image", width: 420, height: 380)
        let form = Form()
        let view = ed.renderer.viewSize
        let vw = max(Int(view.width), 64), vh = max(Int(view.height), 64)
        let width = numberEntry("\(vw * 2)"), height = numberEntry("\(vh * 2)")
        form.add("Size:", row([width, Gtk.label("×"), height, Gtk.label("px")]))
        let hint = ResL.caption("Leave one side empty to follow the view's aspect ratio (\(vw)×\(vh) on screen).")
        gtk_label_set_wrap(cast(hint), 1)
        gtk_label_set_max_width_chars(cast(hint), 40)
        form.addWide(hint)
        let dpi = numberEntry("300")
        form.add("Resolution:", row([dpi, Gtk.label("dpi")]))
        let formats: [(String, ImageExportRequest.Format, String)] = [("PNG", .png, "png"), ("JPEG", .jpeg, "jpg"), ("TIFF", .tiff, "tiff")]
        var transparent: Ptr!
        var quality: Ptr!
        let fmt = Gtk.dropdown(formats.map(\.0)) { i in
            let jpeg = formats[i].1 == .jpeg
            W(transparent).sensitive(!jpeg)
            if jpeg { Gtk.setCheck(transparent, false) }
            W(quality).sensitive(jpeg)
        }
        form.add("Format:", fmt)
        quality = Gtk.scale(0.95, 0.3, 1, step: 0.01) { _ in }
        W(quality).size(160, -1).hexpand(false).sensitive(false)
        gtk_scale_set_draw_value(cast(quality), 1)
        gtk_scale_set_digits(cast(quality), 2)
        form.add("JPEG quality:", quality)
        transparent = Gtk.check("Transparent background") { _ in }
        form.addWide(transparent)
        let fit = Gtk.check("Zoom to fit before exporting") { _ in }
        form.addWide(fit)
        let ss = Gtk.dropdown(["1× (fast)", "2×", "3×", "4×"], selected: 1) { _ in }
        form.add("Supersampling:", ss)
        let look = Gtk.dropdown(lookTitles) { _ in }
        form.add("Look:", look)
        let presets = Gtk.hbox(6)
        Gtk.append(presets, Gtk.button("Screen 2×") { Gtk.setText(width, "\(vw * 2)"); Gtk.setText(height, "\(vh * 2)"); Gtk.setText(dpi, "144") })
        Gtk.append(presets, Gtk.button("4K") { Gtk.setText(width, "3840"); Gtk.setText(height, "2160"); Gtk.setText(dpi, "300") })
        Gtk.append(presets, Gtk.button("Publication") {
            Gtk.setText(width, "4200"); Gtk.setText(height, "3000"); Gtk.setText(dpi, "600"); Gtk.setDropdown(look, 2)
        })
        form.add("Presets:", presets)
        Gtk.append(sheet.content, form.grid)

        sheet.addButton("Cancel") { sheet.close() }
        let go = sheet.addButton("Export…", suggested: true) {
            var req = ImageExportRequest()
            let f = formats[max(0, min(formats.count - 1, Gtk.dropdownSelected(fmt)))]
            req.format = f.1
            req.width = Int(Gtk.text(width).trimmingCharacters(in: .whitespaces)).map { max(16, min(16384, $0)) }
            req.height = Int(Gtk.text(height).trimmingCharacters(in: .whitespaces)).map { max(16, min(16384, $0)) }
            if req.width == nil && req.height == nil { req.scale = 2 }
            req.dpi = resParseNumber(Gtk.text(dpi)).flatMap { $0 > 0 ? $0 : nil } ?? 300
            req.transparent = Gtk.isChecked(transparent) && f.1 != .jpeg
            req.fit = Gtk.isChecked(fit)
            req.supersample = Gtk.dropdownSelected(ss) + 1
            req.quality = gtk_range_get_value(cast(quality))
            req.look = lookNames[max(0, Gtk.dropdownSelected(look))]
            sheet.close()
            Dialogs.save(window: w.window, title: "Export Image", folder: ed.fileURL?.deletingLastPathComponent(),
                         name: ed.exportBaseName + "." + f.2) { url in
                guard var url else { return }
                if ImageExportRequest.format(forExtension: url.pathExtension) != f.1 { url.appendPathExtension(f.2) }
                busy(w, "Rendering image…") {
                    do {
                        try ed.exportImage(req, to: url)
                        ed.statusMessage = "Exported \(url.lastPathComponent)"
                    } catch { fail(w, error) }
                }
            }
        }
        sheet.setDefault(go)
        sheet.present()
    }

    // MARK: Structure

    static func structure(window w: MainWindow) {
        let ed = w.editor
        let formats = MolecularFileLoader.writableFormats
        let sheet = SheetWindow(parent: w.window, title: "Export Structure", width: 420, height: 220)
        let form = Form()
        let fmt = Gtk.dropdown(formats.map { "\($0.displayName) (.\($0.fileExtensions.first ?? ""))" }) { _ in }
        form.add("Format:", fmt)
        let nFrames = ed.exportFrames.count
        let all = Gtk.check("All \(nFrames) frames (XYZ, PDB and SDF hold several)") { _ in }
        W(all).sensitive(nFrames > 1)
        form.addWide(all)
        let sel = Gtk.check("Selected atoms only (\(ed.selection.count))") { _ in }
        W(sel).sensitive(!ed.selection.isEmpty)
        form.addWide(sel)
        Gtk.append(sheet.content, form.grid)
        sheet.addButton("Cancel") { sheet.close() }
        let go = sheet.addButton("Export…", suggested: true) {
            let f = formats[max(0, min(formats.count - 1, Gtk.dropdownSelected(fmt)))]
            let ext = f.fileExtensions.first ?? "xyz"
            let allFrames = Gtk.isChecked(all), selectedOnly = Gtk.isChecked(sel)
            sheet.close()
            Dialogs.save(window: w.window, title: "Export Structure", folder: ed.fileURL?.deletingLastPathComponent(),
                         name: ed.exportBaseName + "." + ext) { url in
                guard var url else { return }
                if MoleculeFileFormat.format(forExtension: url.pathExtension) == nil { url.appendPathExtension(ext) }
                do {
                    ed.statusMessage = "Exported \(url.lastPathComponent): " + (try ed.writeStructure(to: url, allFrames: allFrames, selectedOnly: selectedOnly))
                } catch { fail(w, error) }
            }
        }
        sheet.setDefault(go)
        sheet.present()
    }

    // MARK: Animation

    static func animation(window w: MainWindow) {
        let ed = w.editor
        let r = ed.renderer
        var sources: [(String, AnimationExportRequest.Source)] = []
        if let steps = ed.result?.steps, steps.count > 1 { sources.append(("Trajectory (\(steps.count) frames)", .trajectory)) }
        for (i, m) in (ed.result?.normalModes ?? []).enumerated() where m.displacements.count == r.molecule.atoms.count {
            let f = m.frequency < 0 ? String(format: "%.1fi", -m.frequency) : String(format: "%.1f", m.frequency)
            sources.append(("Mode \(i + 1): \(f) cm⁻¹" + (m.symmetry.map { " " + $0 } ?? ""), .vibration(i + 1)))
        }
        sources.append(("Turntable (360° spin)", .spin))
        var initial = 0
        if let a = ed.activeModeIndex, let k = sources.firstIndex(where: { $0.1 == .vibration(a + 1) }) { initial = k }

        let sheet = SheetWindow(parent: w.window, title: "Export Animation", width: 460, height: 440)
        let form = Form()
        var amp: Ptr!, axis: Ptr!, step: Ptr!, dur: Ptr!
        let src = Gtk.dropdown(sources.map(\.0), selected: initial) { i in
            let s = sources[i].1
            W(amp).sensitive({ if case .vibration = s { return true }; return false }())
            W(axis).sensitive(s == .spin)
            W(step).sensitive(s == .trajectory)
            W(dur).sensitive(s != .trajectory)
        }
        form.add("Animate:", src)
        let formats: [(String, AnimationExportRequest.Format)] = [("GIF", .gif), ("MP4 (H.264)", .mp4), ("MOV (H.264)", .mov)]
        var transparent: Ptr!
        let fmt = Gtk.dropdown(formats.map(\.0)) { i in
            let gif = formats[i].1 == .gif
            W(transparent).sensitive(gif)
            if !gif { Gtk.setCheck(transparent, false) }
        }
        form.add("Format:", fmt)
        let size = r.viewSize
        let width = numberEntry("800")
        let height = numberEntry(size.width > 10 && size.height > 10 ? "\(Int((800 * size.height / size.width).rounded()))" : "600")
        form.add("Size:", row([width, Gtk.label("×"), height, Gtk.label("px")]))
        let fps = numberEntry("24", chars: 4)
        dur = numberEntry("", placeholder: "auto", chars: 5)
        let loops = numberEntry("1", chars: 4)
        form.add("Frames/s:", row([fps, Gtk.label("Loop (s):"), dur, Gtk.label("Loops:"), loops]))
        amp = numberEntry("0.5")
        form.add("Amplitude (Å):", amp)
        step = numberEntry("1", chars: 4)
        form.add("Every Nth frame:", step)
        axis = Gtk.dropdown(["Vertical (y)", "Horizontal (x)"]) { _ in }
        form.add("Spin axis:", axis)
        let quality = Gtk.scale(0.8, 0.1, 1, step: 0.05) { _ in }
        W(quality).size(160, -1).hexpand(false)
        gtk_scale_set_draw_value(cast(quality), 1)
        gtk_scale_set_digits(cast(quality), 2)
        form.add("Quality:", quality)
        let look = Gtk.dropdown(lookTitles) { _ in }
        form.add("Look:", look)
        transparent = Gtk.check("Transparent background (GIF)") { _ in }
        form.addWide(transparent)
        let once = Gtk.check("Play once (GIF; default loops forever)") { _ in }
        form.addWide(once)
        let note = ResL.caption(AnimationExporter.ffmpegURL() == nil ? "ffmpeg was not found: install it to export animations." : "Encoded with ffmpeg.")
        form.addWide(note)
        Gtk.append(sheet.content, form.grid)
        // Initial sensitivity.
        let s0 = sources[initial].1
        W(amp).sensitive({ if case .vibration = s0 { return true }; return false }())
        W(axis).sensitive(s0 == .spin)
        W(step).sensitive(s0 == .trajectory)
        W(dur).sensitive(s0 != .trajectory)

        sheet.addButton("Cancel") { sheet.close() }
        let go = sheet.addButton("Export…", suggested: true) {
            var req = AnimationExportRequest()
            req.format = formats[max(0, Gtk.dropdownSelected(fmt))].1
            req.source = sources[max(0, Gtk.dropdownSelected(src))].1
            req.width = Int(Gtk.text(width).trimmingCharacters(in: .whitespaces)).map { max(16, min(4096, $0)) }
            req.height = Int(Gtk.text(height).trimmingCharacters(in: .whitespaces)).map { max(16, min(4096, $0)) }
            req.fps = resParseNumber(Gtk.text(fps)).map { max(1, min(60, $0)) } ?? 24
            req.duration = resParseNumber(Gtk.text(dur)).flatMap { $0 > 0 ? $0 : nil }
            req.loops = Int(Gtk.text(loops).trimmingCharacters(in: .whitespaces)).map { max(1, min(100, $0)) } ?? 1
            req.amplitude = resParseNumber(Gtk.text(amp)).flatMap { $0 > 0 ? $0 : nil } ?? 0.5
            req.step = Int(Gtk.text(step).trimmingCharacters(in: .whitespaces)).map { max(1, $0) } ?? 1
            req.axis = Gtk.dropdownSelected(axis) == 1 ? .x : .y
            req.quality = gtk_range_get_value(cast(quality))
            req.look = lookNames[max(0, Gtk.dropdownSelected(look))]
            req.transparent = req.format == .gif && Gtk.isChecked(transparent)
            req.gifLoopCount = Gtk.isChecked(once) ? 1 : 0
            sheet.close()
            Dialogs.save(window: w.window, title: "Export Animation", folder: ed.fileURL?.deletingLastPathComponent(),
                         name: ed.exportBaseName + "." + req.format.rawValue) { url in
                guard var url else { return }
                if url.pathExtension.lowercased() != req.format.rawValue {
                    url = url.deletingPathExtension().appendingPathExtension(req.format.rawValue)
                }
                busy(w, "Rendering animation…") {
                    do { ed.statusMessage = "Exported \(url.lastPathComponent): " + (try ed.runAnimationExport(req, to: url)) }
                    catch { fail(w, error) }
                }
            }
        }
        sheet.setDefault(go)
        sheet.present()
    }

    // MARK: Table

    static func table(window w: MainWindow) {
        let ed = w.editor
        let tables = ResultTables.available(ed.result)
        guard !tables.isEmpty else { fail(w, EditorModel.ExportFailure.message("this document has no result tables")); return }
        let sheet = SheetWindow(parent: w.window, title: "Export Table", width: 380, height: 160)
        let form = Form()
        let dd = Gtk.dropdown(tables.map(\.title)) { _ in }
        form.add("Table:", dd)
        Gtk.append(sheet.content, form.grid)
        sheet.addButton("Cancel") { sheet.close() }
        let go = sheet.addButton("Export…", suggested: true) {
            let t = tables[max(0, min(tables.count - 1, Gtk.dropdownSelected(dd)))]
            sheet.close()
            Dialogs.save(window: w.window, title: "Export Table", folder: ed.fileURL?.deletingLastPathComponent(),
                         name: ed.exportBaseName + "-" + t.rawValue + ".csv") { url in
                guard var url else { return }
                if url.pathExtension.isEmpty { url.appendPathExtension("csv") }
                do { try ed.writeTable(t, to: url); ed.statusMessage = "Exported \(url.lastPathComponent)" }
                catch { fail(w, error) }
            }
        }
        sheet.setDefault(go)
        sheet.present()
    }
}
