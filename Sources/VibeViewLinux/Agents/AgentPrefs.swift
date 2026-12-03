import Foundation
import CGtk
import AgentKit

/// Preferences ▸ AI Agents (Linux port of VibeViewApp/Agents/AgentPrefs.swift): let MCP clients (Claude Code,
/// Gemini CLI, Codex CLI, LM Studio, Cursor…) drive VibeView through `vibeview-mcp`.
@MainActor
enum AgentsPreferences {
    static func page(window: @escaping () -> Ptr?) -> Ptr {
        let d = UserDefaults.standard
        let mcp = AgentSettings.mcpExecutablePath
        let box = Gtk.vbox(10)
        W(box).margin(18)

        let status = Gtk.label("", selectable: true)
        func refresh() {
            let s = AgentServer.shared
            let text: String
            if s.isRunning { text = "Listening" + (d.bool(forKey: AgentSettings.enabledKey) ? "" : " (VIBEVIEW_AGENTS=1)") }
            else if let e = s.lastError { text = "Not running: \(e)" }
            else { text = "Off" }
            Gtk.setMarkup(status, "<span foreground='\(s.isRunning ? "#2ec27e" : (s.lastError != nil ? "#e01b24" : "#8a8a8a"))'>\u{25CF}</span> \(esc(text))")
        }
        let toggle = Gtk.check("Allow AI agents to control VibeView (MCP)", active: d.bool(forKey: AgentSettings.enabledKey)) { on in
            d.set(on, forKey: AgentSettings.enabledKey)
            AgentServer.shared.sync()
            refresh()
        }
        W(toggle).css("vv-heading")
        Gtk.append(box, toggle)
        Gtk.append(box, Gtk.label("""
            Agents can then open files, build structures from SMILES, run any command-line command (including saving \
            files and starting calculations) and take screenshots. What they run shows up in each window's command \
            line as \u{201C}agent \u{203A} \u{2026}\u{201D}. Off by default.
            """, wrap: true, css: "vv-caption"))

        let f = FormGrid()
        f.add("Status", status)
        let sock = Gtk.label(AgentSettings.socketPath, wrap: true, selectable: true); W(sock).css("monospace")
        f.add("Socket", sock)
        let path = Gtk.label(mcp, wrap: true, selectable: true); W(path).css("monospace")
        f.add("MCP server", path)
        if !FileManager.default.isExecutableFile(atPath: mcp) {
            f.add(nil, Gtk.markup("<span foreground='#e66100'>vibeview-mcp was not found there. Install it with scripts/linux-install.sh, build it with \u{201C}swift build --product vibeview-mcp\u{201D}, or set VIBEVIEW_MCP_PATH.</span>", wrap: true))
        }
        Gtk.append(box, f.widget)

        func copy(_ s: String) { if let w = window() { Clipboard.setText(w, s) } }
        let claude = Gtk.button("Copy Claude Code Command") { copy("claude mcp add vibeview -- \"\(mcp)\"") }
        let json = Gtk.button("Copy JSON Config") {
            copy("""
            {
              "mcpServers": {
                "vibeview": { "command": "\(mcp)" }
              }
            }
            """)
        }
        W(json).tooltip("For Gemini CLI (~/.gemini/settings.json), LM Studio (mcp.json), Cursor and other clients that read an mcpServers block")
        let codex = Gtk.button("Copy Codex Config") { copy("[mcp_servers.vibeview]\ncommand = \"\(mcp)\"\n") }
        W(codex).tooltip("For ~/.codex/config.toml")
        Gtk.append(box, Gtk.hbox(8, [claude, json, codex]))

        Gtk.append(box, Gtk.label("""
            How it works: your MCP client starts vibeview-mcp, which forwards tool calls to this app over the socket \
            above. If VibeView isn't running, vibeview-mcp starts it (the VibeView binary next to it, or vibeview on PATH) \
            and waits up to 10 s for the socket; this setting must be on.
            """, wrap: true, css: "vv-caption"))
        Gtk.append(box, Gtk.label("""
            Security: the socket only exists while this setting is on. It is a Unix-domain socket with mode 0600 in a \
            folder only you can open, and the app also checks the connecting process's user id, so only programs running \
            as your user on this computer can connect; nothing listens on the network. Only turn this on for agents you \
            trust to save files and start calculations.
            """, wrap: true, css: "vv-caption"))
        Gtk.append(box, Gtk.label("""
            Environment: VIBEVIEW_MCP_PATH overrides the server path shown here (custom installs), VIBEVIEW_SOCKET the \
            socket path (set the same value for vibeview-mcp; at most \(AgentSocketPath.maxLength) bytes), \
            VIBEVIEW_AGENTS=1 turns the socket on for one run. See AGENTS.md.
            """, wrap: true, css: "vv-caption"))
        refresh()
        let s = Gtk.scrolled(box, hpolicy: GTK_POLICY_NEVER)
        W(s).vexpand().hexpand()
        Signal.void(s, "map") { refresh() }   // current status whenever the page is shown
        return s
    }
}
