import Foundation
import CGtk
import CGtkShim

/// GAction helpers: plain, toggle (boolean state) and radio (string state) actions on a GActionMap (window or app).
@MainActor
final class ActionSet {
    let map: Ptr
    private var actions: [String: Ptr] = [:]
    private var toggles: [String: () -> Bool] = [:]
    private var radios: [String: () -> String] = [:]
    private var enablers: [String: () -> Bool] = [:]

    init(map: Ptr) { self.map = map }

    @discardableResult
    func add(_ name: String, enabled: (() -> Bool)? = nil, _ f: @escaping () -> Void) -> Ptr {
        let a = raw(g_simple_action_new(name, nil))!
        Signal.pointer(a, "activate") { _ in f() }
        g_action_map_add_action(cast(map), cast(a))
        g_object_unref(a)
        actions[name] = a
        if let enabled { enablers[name] = enabled }
        return a
    }

    @discardableResult
    func toggle(_ name: String, get: @escaping () -> Bool, enabled: (() -> Bool)? = nil, set: @escaping (Bool) -> Void) -> Ptr {
        let a = raw(g_simple_action_new_stateful(name, nil, g_variant_new_boolean(get() ? 1 : 0)))!
        Signal.pointer(a, "activate") { [weak self] _ in
            let v = !get()
            set(v)
            self?.refresh()
        }
        g_action_map_add_action(cast(map), cast(a))
        g_object_unref(a)
        actions[name] = a
        toggles[name] = get
        if let enabled { enablers[name] = enabled }
        return a
    }

    /// Radio group: menu items use "win.<name>::<value>".
    @discardableResult
    func radio(_ name: String, get: @escaping () -> String, enabled: (() -> Bool)? = nil, set: @escaping (String) -> Void) -> Ptr {
        let t = g_variant_type_new("s")
        defer { g_variant_type_free(t) }
        let a = raw(g_simple_action_new_stateful(name, t, g_variant_new_string(get())))!
        Signal.pointer(a, "activate") { [weak self] param in
            guard let param else { return }
            let s = String(cString: g_variant_get_string(OpaquePointer(param), nil))
            set(s)
            self?.refresh()
        }
        g_action_map_add_action(cast(map), cast(a))
        g_object_unref(a)
        actions[name] = a
        radios[name] = get
        if let enabled { enablers[name] = enabled }
        return a
    }

    /// Re-read toggle/radio states and enabled flags.
    func refresh() {
        for (n, get) in toggles {
            guard let a = actions[n] else { continue }
            g_simple_action_set_state(cast(a), g_variant_new_boolean(get() ? 1 : 0))
        }
        for (n, get) in radios {
            guard let a = actions[n] else { continue }
            g_simple_action_set_state(cast(a), g_variant_new_string(get()))
        }
        for (n, en) in enablers {
            guard let a = actions[n] else { continue }
            g_simple_action_set_enabled(cast(a), en() ? 1 : 0)
        }
    }
}

/// GMenu builder.
@MainActor
struct Menu {
    let menu: OpaquePointer
    init() { menu = g_menu_new() }

    @discardableResult
    func item(_ label: String, _ action: String) -> Menu { g_menu_append(menu, label, action); return self }

    @discardableResult
    func submenu(_ label: String, _ build: (Menu) -> Void) -> Menu {
        let m = Menu()
        build(m)
        g_menu_append_submenu(menu, label, UnsafeMutablePointer<GMenuModel>(m.menu))
        g_object_unref(UnsafeMutableRawPointer(m.menu))
        return self
    }

    @discardableResult
    func section(_ label: String? = nil, _ build: (Menu) -> Void) -> Menu {
        let m = Menu()
        build(m)
        g_menu_append_section(menu, label, UnsafeMutablePointer<GMenuModel>(m.menu))
        g_object_unref(UnsafeMutableRawPointer(m.menu))
        return self
    }

    var model: UnsafeMutablePointer<GMenuModel> { UnsafeMutablePointer<GMenuModel>(menu) }
}
