import Foundation
import CGtk

/// Notification centre (port of the Windows 0.5.1 one): status messages and job results are recorded here.
/// A bell button in each window's header bar shows the unread count and opens a list (newest first) whose entries
/// can be re-run (their action), dismissed one by one or cleared.
@MainActor final class AppNotifications {
    static let shared = AppNotifications()

    enum Kind { case info, ok, warn, error
        var icon: String {
            switch self {
            case .info: "dialog-information-symbolic"; case .ok: "emblem-ok-symbolic"
            case .warn: "dialog-warning-symbolic"; case .error: "dialog-error-symbolic"
            }
        }
        var css: String { switch self { case .info: "info"; case .ok: "ok"; case .warn: "warn"; case .error: "error" } }
    }

    struct Entry {
        let id: Int
        let kind: Kind
        let message: String
        let action: (label: String, run: () -> Void)?
        let time: Date
        var read = false
    }

    private(set) var entries: [Entry] = []   // newest first
    private var nextID = 1
    private var listeners: [Int: () -> Void] = [:]
    private var nextListener = 1
    private static let maxEntries = 100

    func record(_ message: String, kind: Kind = .info, action: (label: String, run: () -> Void)? = nil) {
        let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return }
        // The same message again within a few seconds (e.g. a repeated status) is not a new entry.
        if let f = entries.first, f.message == m, Date().timeIntervalSince(f.time) < 3 { return }
        entries.insert(Entry(id: nextID, kind: kind, message: m, action: action, time: Date()), at: 0)
        nextID += 1
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        changed()
    }

    var unread: Int { entries.reduce(0) { $0 + ($1.read ? 0 : 1) } }
    var hasUnreadError: Bool { entries.contains { !$0.read && $0.kind == .error } }
    func markAllRead() {
        guard entries.contains(where: { !$0.read }) else { return }
        for i in entries.indices { entries[i].read = true }
        changed()
    }
    func dismiss(_ id: Int) { entries.removeAll { $0.id == id }; changed() }
    func clear() { entries = []; changed() }

    @discardableResult func observe(_ f: @escaping () -> Void) -> Int {
        let k = nextListener; nextListener += 1
        listeners[k] = f
        return k
    }
    func removeObserver(_ k: Int) { listeners[k] = nil }
    private func changed() { for f in listeners.values { f() } }

    static func timeLabel(_ t: Date) -> String {
        let s = Int(Date().timeIntervalSince(t).rounded())
        if s < 10 { return "just now" }
        if s < 60 { return "\(s) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return f.string(from: t)
    }
}

/// The header-bar bell with its unread badge and drop-down list.
@MainActor final class NotificationButton {
    let root: Ptr
    private let button: Ptr
    private let badge: Ptr
    private var popover: Ptr?
    private var list: Ptr?
    private var clearButton: Ptr?
    private var observer: Int?

    init() {
        button = Gtk.button("", icon: "preferences-system-notifications-symbolic") {}
        badge = Gtk.label("", css: "vv-notif-badge")
        W(badge).halign(GTK_ALIGN_END).valign(GTK_ALIGN_START)
        gtk_widget_set_can_target(cast(badge), 0)
        root = Gtk.overlay(button, [badge])
        Signal.void(button, "clicked") { [weak self] in self?.toggle() }
        observer = AppNotifications.shared.observe { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        let n = AppNotifications.shared.unread
        Gtk.setLabel(badge, n > 99 ? "99+" : "\(n)")
        W(badge).visible(n > 0).css("error", AppNotifications.shared.hasUnreadError)
        W(button).tooltip(n > 0 ? "Notifications (\(n) unread)" : "Notifications")
        if popover != nil {
            rebuildList()
            if n > 0 { MainLoop.idle { AppNotifications.shared.markAllRead() } }
        }
    }

    func toggle() {
        if let p = popover { Gtk.popdown(p); return }
        let box = Gtk.vbox(6)
        W(box).margin(10).size(340, -1)
        let title = Gtk.label("Notifications", css: "vv-heading")
        W(title).hexpand()
        let clear = Gtk.button("Clear All", flat: true) { AppNotifications.shared.clear() }
        clearButton = clear
        Gtk.append(box, Gtk.hbox(6, [title, clear]))
        let l = Gtk.vbox(2)
        list = l
        let sc = Gtk.scrolled(l, hpolicy: GTK_POLICY_NEVER)
        gtk_scrolled_window_set_max_content_height(cast(sc), 420)
        gtk_scrolled_window_set_propagate_natural_height(cast(sc), 1)
        Gtk.append(box, sc)
        rebuildList()
        let p = Gtk.transientPopover(box, parent: button)
        Signal.void(p, "closed") { [weak self] in self?.popover = nil; self?.list = nil }
        popover = p
        AppNotifications.shared.markAllRead()
    }

    private func rebuildList() {
        guard let l = list else { return }
        Gtk.clear(l)
        let entries = AppNotifications.shared.entries
        if let c = clearButton { W(c).sensitive(!entries.isEmpty) }
        if entries.isEmpty {
            let e = Gtk.label("No notifications", xalign: 0.5, css: "vv-caption")
            W(e).margin(16)
            Gtk.append(l, e)
            return
        }
        for e in entries {
            let row = Gtk.hbox(8)
            W(row).css("vv-notif-row").css(e.kind.css).css("unread", !e.read)
            let icon = raw(gtk_image_new_from_icon_name(e.kind.icon))!
            W(icon).valign(GTK_ALIGN_START).css("vv-notif-icon")
            Gtk.append(row, icon)
            let body = Gtk.vbox(2)
            W(body).hexpand()
            let msg = Gtk.label(e.message, xalign: 0, wrap: true)
            gtk_label_set_selectable(cast(msg), 1)
            Gtk.append(body, msg)
            let meta = Gtk.hbox(8)
            let time = Gtk.label(AppNotifications.timeLabel(e.time), xalign: 0, css: "vv-caption")
            W(time).tooltip(DateFormatter.localizedString(from: e.time, dateStyle: .medium, timeStyle: .medium))
            Gtk.append(meta, time)
            if let a = e.action {
                let b = Gtk.button(a.label, flat: true) { [weak self] in
                    if let p = self?.popover { Gtk.popdown(p) }
                    a.run()
                }
                W(b).css("vv-caption").css("link")
                Gtk.append(meta, b)
            }
            Gtk.append(body, meta)
            Gtk.append(row, body)
            let x = Gtk.button("", icon: "window-close-symbolic", flat: true) { AppNotifications.shared.dismiss(e.id) }
            W(x).tooltip("Dismiss").valign(GTK_ALIGN_START)
            Gtk.append(row, x)
            Gtk.append(l, row)
        }
    }

    deinit {
        let o = observer
        MainActor.assumeIsolated { if let o { AppNotifications.shared.removeObserver(o) } }
    }
}
