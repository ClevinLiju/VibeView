import Foundation
import CGtk
import CGtkShim

/// Alerts, file choosers and the clipboard (GTK 4.10+ async dialogs).
@MainActor enum Dialogs {
    static func alert(window: Ptr?, _ message: String, detail: String? = nil, buttons: [String] = ["OK"], cancel: Int = -1,
                      defaultButton: Int = -1, _ done: ((Int) -> Void)? = nil) {
        let box = Unmanaged.passRetained(Box<(Int) -> Void>(done ?? { _ in }) as AnyObject).toOpaque()
        let cb: vv_alert_cb = { idx, data in
            let b = Unmanaged<AnyObject>.fromOpaque(data!).takeRetainedValue() as! Box<(Int) -> Void>
            b.f(Int(idx))
        }
        withCStrings(buttons) { btns in
            vv_alert(cast(window), message, detail, btns, Int32(cancel), Int32(defaultButton), cb, box)
        }
    }

    static func error(window: Ptr?, _ message: String, _ error: Error) {
        alert(window: window, message, detail: (error as? LocalizedError)?.errorDescription ?? "\(error)")
    }

    private static func fileBox(_ done: @escaping (URL?) -> Void) -> (vv_file_cb, Ptr) {
        let box = Unmanaged.passRetained(Box<(URL?) -> Void>(done) as AnyObject).toOpaque()
        let cb: vv_file_cb = { path, data in
            let b = Unmanaged<AnyObject>.fromOpaque(data!).takeRetainedValue() as! Box<(URL?) -> Void>
            b.f(path.map { URL(fileURLWithPath: String(cString: $0)) })
        }
        return (cb, box)
    }

    static func open(window: Ptr?, title: String, folder: URL? = nil, patterns: [String] = [], filterName: String? = nil,
                     _ done: @escaping (URL?) -> Void) {
        let (cb, box) = fileBox(done)
        if patterns.isEmpty {
            vv_open_file(cast(window), title, folder?.path, nil, nil, cb, box)
        } else {
            withCStrings(patterns) { vv_open_file(cast(window), title, folder?.path, $0, filterName, cb, box) }
        }
    }

    static func save(window: Ptr?, title: String, folder: URL? = nil, name: String, _ done: @escaping (URL?) -> Void) {
        let (cb, box) = fileBox(done)
        vv_save_file(cast(window), title, folder?.path, name, cb, box)
    }

    static func folder(window: Ptr?, title: String, folder: URL? = nil, _ done: @escaping (URL?) -> Void) {
        let (cb, box) = fileBox(done)
        vv_select_folder(cast(window), title, folder?.path, cb, box)
    }
}

@MainActor enum Clipboard {
    static func setText(_ widget: Ptr, _ s: String) { vv_clipboard_set_text(cast(widget), s) }
    static func setPNG(_ widget: Ptr, file: URL) { vv_clipboard_set_png(cast(widget), file.path) }
}

@MainActor enum Desktop {
    static func showInFileManager(_ url: URL) { vv_show_in_file_manager(url.path) }
    static func open(_ url: URL, window: Ptr?) { vv_open_uri(cast(window), url.isFileURL ? url.path : url.absoluteString) }
}

/// A modal dialog window with a content area and a button row.
@MainActor final class SheetWindow {
    let window: Ptr
    let content: Ptr
    let buttons: Ptr
    var onClose: (() -> Void)?

    init(parent: Ptr?, title: String, width: Int32, height: Int32, modal: Bool = true) {
        window = raw(gtk_window_new())!
        gtk_window_set_title(cast(window), title)
        gtk_window_set_default_size(cast(window), width, height)
        if let parent { gtk_window_set_transient_for(cast(window), cast(parent)) }
        gtk_window_set_modal(cast(window), modal ? 1 : 0)
        gtk_window_set_destroy_with_parent(cast(window), 1)
        content = Gtk.vbox(10)
        W(content).margin(16).vexpand().hexpand()
        buttons = Gtk.hbox(8)
        W(buttons).margins(top: 0, bottom: 14, start: 16, end: 16).halign(GTK_ALIGN_END)
        let outer = Gtk.vbox(0, [content, buttons])
        gtk_window_set_child(cast(window), cast(outer))
        Signal.bool(window, "close-request") { [weak self] in self?.onClose?(); return false }
        // Escape closes
        let key = raw(gtk_event_controller_key_new())!
        Signal.key(key, "key-pressed") { [weak self] kv, _, _ in
            if kv == UInt32(GDK_KEY_Escape) { self?.close(); return true }
            return false
        }
        gtk_widget_add_controller(cast(window), cast(key))
    }

    @discardableResult
    func addButton(_ title: String, suggested: Bool = false, destructive: Bool = false, _ action: @escaping () -> Void) -> Ptr {
        let b = Gtk.button(title, action)
        if suggested { W(b).css("suggested-action") }
        if destructive { W(b).css("destructive-action") }
        Gtk.append(buttons, b)
        return b
    }

    func setDefault(_ button: Ptr) { gtk_window_set_default_widget(cast(window), cast(button)) }
    func present() { gtk_window_present(cast(window)) }
    func close() { gtk_window_close(cast(window)) }
}
