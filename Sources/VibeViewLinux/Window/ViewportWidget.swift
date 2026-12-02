import Foundation
import CGtk
import CGtkShim
import CGL
import MolCore
import MolRender

/// GtkGLArea hosting the OpenGL `MoleculeRenderer`, with mouse/touchpad/keyboard controllers.
@MainActor
final class ViewportWidget {
    let area: Ptr
    let renderer: MoleculeRenderer
    private weak var editor: EditorModel?
    private var ticking = false
    private var lastTick: Double = 0
    private var modifiers: PointerModifiers = []
    private var pressCount: Int32 = 1
    private var glFailed = false
    var onContextMenu: ((CGPoint, PickTarget) -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    init(editor: EditorModel) {
        self.editor = editor
        renderer = editor.viewport.renderer
        area = raw(vv_gl_area_new())!
        W(area).hexpand().vexpand().focusable(true).size(360, 260)
        gtk_widget_set_can_focus(cast(area), 1)

        renderer.onNeedsDisplay = { [weak self] in self?.queueRender() }
        renderer.onNeedsFrames = { [weak self] in self?.startTicking() }
        renderer.makeContextCurrent = { [weak self] in
            guard let self else { return false }
            gtk_gl_area_make_current(cast(self.area))
            return gtk_gl_area_get_error(cast(self.area)) == nil
        }

        Signal.void(area, "realize") { [weak self] in
            guard let self else { return }
            gtk_gl_area_make_current(cast(self.area))
            if let e = gtk_gl_area_get_error(cast(self.area)) {
                self.glFailed = true
                let msg = e.pointee.message.map { String(cString: $0) } ?? "unknown error"
                FileHandle.standardError.write(Data("VibeView: OpenGL context failed: \(msg)\n".utf8))
            }
        }
        Signal.void(area, "unrealize") { [weak self] in
            guard let self else { return }
            gtk_gl_area_make_current(cast(self.area))
            if gtk_gl_area_get_error(cast(self.area)) == nil { self.renderer.releaseGL() }
        }
        Signal.pointerBool(area, "render") { [weak self] _ in
            guard let self else { return true }
            self.render()
            return true
        }
        Signal.intInt(area, "resize") { [weak self] w, h in
            guard let self else { return }
            let s = Double(W(self.area).scaleFactor)
            self.renderer.scaleFactor = s
            self.renderer.viewSize = CGSize(width: Double(w) / s, height: Double(h) / s)
        }
        installControllers()
        Beep.widget = area
    }

    func queueRender() { gtk_gl_area_queue_render(cast(area)) }

    private func render() {
        guard !glFailed else { return }
        let s = Double(W(area).scaleFactor)
        let w = Int(W(area).width), h = Int(W(area).height)
        renderer.scaleFactor = s
        renderer.viewSize = CGSize(width: w, height: h)
        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &fbo)
        do {
            try renderer.draw(framebuffer: GLuint(fbo), width: Int(Double(w) * s), height: Int(Double(h) * s))
        } catch {
            glFailed = true
            FileHandle.standardError.write(Data("VibeView: rendering failed: \(error)\n".utf8))
            editor?.statusMessage = "OpenGL error: \(error)"
        }
    }

    private func startTicking() {
        guard !ticking else { return }
        ticking = true
        lastTick = 0
        MainLoop.tick(area) { [weak self] t in
            guard let self else { return false }
            let dt = self.lastTick == 0 ? 1.0 / 60 : t - self.lastTick
            self.lastTick = t
            self.renderer.tick(dt: dt)
            self.queueRender()
            if !self.renderer.needsFrames { self.ticking = false; return false }
            return true
        }
    }

    // MARK: Input

    static func modifiers(_ state: UInt32) -> PointerModifiers {
        var m: PointerModifiers = []
        if state & UInt32(GDK_SHIFT_MASK.rawValue) != 0 { m.insert(.shift) }
        if state & UInt32(GDK_CONTROL_MASK.rawValue) != 0 { m.insert(.command) }
        if state & UInt32(GDK_ALT_MASK.rawValue) != 0 { m.insert(.option) }
        if state & UInt32(GDK_SUPER_MASK.rawValue) != 0 { m.insert(.control) }
        return m
    }

    private func currentModifiers(_ controller: Ptr) -> PointerModifiers {
        Self.modifiers(gtk_event_controller_get_current_event_state(cast(controller)).rawValue)
    }

    private func installControllers() {
        // Left button: click / drag (tool dependent)
        let drag = raw(gtk_gesture_drag_new())!
        gtk_gesture_single_set_button(cast(drag), 0)
        var startX = 0.0, startY = 0.0
        Signal.xy(drag, "drag-begin") { [weak self] x, y in
            guard let self else { return }
            gtk_widget_grab_focus(cast(self.area))
            startX = x; startY = y
            let button = Int(gtk_gesture_single_get_current_button(cast(drag)))
            if button == 3 { return }   // right button: context menu on release (see click gesture)
            self.renderer.pointerDown(at: CGPoint(x: x, y: y), button: button, modifiers: self.currentModifiers(drag))
        }
        Signal.xy(drag, "drag-update") { [weak self] dx, dy in
            guard let self else { return }
            let button = Int(gtk_gesture_single_get_current_button(cast(drag)))
            if button == 3 && hypot(dx, dy) > 4 && self.rightDragging == false {
                self.rightDragging = true
                self.renderer.pointerDown(at: CGPoint(x: startX, y: startY), button: 3, modifiers: [])
            }
            if button == 3 && !self.rightDragging { return }
            self.renderer.pointerDragged(to: CGPoint(x: startX + dx, y: startY + dy), modifiers: self.currentModifiers(drag))
        }
        Signal.xy(drag, "drag-end") { [weak self] dx, dy in
            guard let self else { return }
            let button = Int(gtk_gesture_single_get_current_button(cast(drag)))
            let p = CGPoint(x: startX + dx, y: startY + dy)
            if button == 3 {
                if self.rightDragging { self.renderer.pointerUp(at: p, modifiers: [], clickCount: 1) }
                else { self.contextMenu(at: p) }
                self.rightDragging = false
                return
            }
            self.renderer.pointerUp(at: p, modifiers: self.currentModifiers(drag), clickCount: Int(self.pressCount))
        }
        W(area).addController(drag)

        // Click counting (double click = fragment selection)
        let click = raw(gtk_gesture_click_new())!
        gtk_gesture_single_set_button(cast(click), 1)
        gtk_event_controller_set_propagation_phase(cast(click), GTK_PHASE_CAPTURE)
        Signal.press(click, "pressed") { [weak self] n, _, _ in self?.pressCount = n }
        W(area).addController(click)

        // Hover
        let motion = raw(gtk_event_controller_motion_new())!
        Signal.xy(motion, "motion") { [weak self] x, y in self?.renderer.pointerMoved(to: CGPoint(x: x, y: y)) }
        Signal.void(motion, "leave") { [weak self] in self?.renderer.pointerExited() }
        W(area).addController(motion)

        // Wheel / touchpad
        let scroll = raw(gtk_event_controller_scroll_new(GTK_EVENT_CONTROLLER_SCROLL_BOTH_AXES))!
        Signal.xyBool(scroll, "scroll") { [weak self] dx, dy in
            guard let self else { return false }
            let unit = gtk_event_controller_scroll_get_unit(cast(scroll))
            let precise = unit == GDK_SCROLL_UNIT_SURFACE
            self.renderer.scroll(dx: dx, dy: dy, precise: precise, modifiers: self.currentModifiers(scroll))
            return true
        }
        W(area).addController(scroll)

        // Pinch zoom and rotate (touchpad / touchscreen)
        let zoom = raw(gtk_gesture_zoom_new())!
        var lastScale = 1.0
        Signal.xy(zoom, "begin") { _, _ in lastScale = 1 }
        Signal.double(zoom, "scale-changed") { [weak self] s in
            guard let self, s > 0 else { return }
            self.renderer.magnify(by: s / lastScale)
            lastScale = s
        }
        W(area).addController(zoom)
        let rot = raw(gtk_gesture_rotate_new())!
        var lastAngle = 0.0
        Signal.xy(rot, "begin") { _, _ in lastAngle = 0 }
        Signal.xy(rot, "angle-changed") { [weak self] angle, _ in
            self?.renderer.rotateGesture(radians: angle - lastAngle)
            lastAngle = angle
        }
        W(area).addController(rot)

        // Keys: Delete/Backspace remove the selection; F, 1/3/7, O for the view
        let key = raw(gtk_event_controller_key_new())!
        Signal.key(key, "key-pressed") { [weak self] kv, _, state in
            guard let self, let ed = self.editor else { return false }
            let mods = Self.modifiers(state)
            if kv == UInt32(GDK_KEY_Delete) || kv == UInt32(GDK_KEY_BackSpace) || kv == UInt32(GDK_KEY_KP_Delete) {
                guard !ed.selection.isEmpty, ed.frameIndex == nil else { Beep.play(); return true }
                ed.deleteSelection()
                return true
            }
            if kv == UInt32(GDK_KEY_Escape), ed.modify != nil { ed.cancelModify(); return true }
            if kv == UInt32(GDK_KEY_Escape) { ed.selection = []; ed.selectedBond = nil; ed.measurePicks = []; ed.bondPick = nil; return true }
            guard mods.subtracting(.command).isEmpty, let scalar = UnicodeScalar(gdk_keyval_to_unicode(kv)), scalar.value > 0 else { return false }
            if mods.contains(.command) && "137".contains(Character(scalar)) == false { return false }
            return self.renderer.key(String(Character(scalar)), modifiers: mods)
        }
        W(area).addController(key)

        // Drop files to open them
        let drop = raw(gtk_drop_target_new(gdk_file_list_get_type(), GDK_ACTION_COPY))!
        Signal.drop(drop, "drop") { [weak self] value, _, _ in
            guard let self, let value else { return false }
            let gv = value.assumingMemoryBound(to: GValue.self)
            guard let boxed = g_value_get_boxed(gv) else { return false }
            var urls: [URL] = []
            var l = gdk_file_list_get_files(OpaquePointer(boxed))
            let head = l
            while let node = l {
                if let f = node.pointee.data, let path = g_file_get_path(OpaquePointer(f)) {
                    urls.append(URL(fileURLWithPath: String(cString: path)))
                    g_free(path)
                }
                l = node.pointee.next
            }
            g_slist_free(head)
            self.onFilesDropped?(urls)
            return !urls.isEmpty
        }
        W(area).addController(drop)
    }
    private var rightDragging = false

    private func contextMenu(at p: CGPoint) {
        guard let ed = editor else { return }
        let hit = renderer.pick(at: p)
        if case .atom(let i) = hit, !ed.selection.contains(i) { ed.selection = [i] }
        onContextMenu?(p, hit)
    }
}
