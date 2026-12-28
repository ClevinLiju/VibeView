import SwiftUI
import AppKit

/// Settings ▸ Agents: let MCP clients (Claude, Gemini CLI, Codex, LM Studio…) drive VibeView.
struct AgentPrefs: View {
    @AppStorage(AgentSettings.enabledKey) private var enabled = false
    @AppStorage(AgentSettings.permissionKey) private var permission = "safe"
    @AppStorage(AgentSettings.endKey) private var ends = FullControlEnd.never.rawValue
    @State private var status = ""

    private var explanation: String {
        switch AgentPermission(rawValue: permission) ?? .safe {
        case .safe: "Agents can open files, build structures (SMILES, layers, 2D), change the display, measure, focus and take screenshots, but can't save or export files, start calculations (auto-optimise included), list folders or close windows."
        case .ask: "As View & build. For anything more (saving, exporting, calculations, online lookups, listing folders, closing windows), VibeView shows the command and asks you."
        case .full: "Agents can do everything the command line can, including saving and exporting files, starting calculations and closing windows."
            + (AgentSettings.fullEndText.map { $0 == "never" ? "" : " Ends \($0); then agents can View & build." } ?? "")
        }
    }

    private var mcpPath: String { AgentSettings.mcpExecutablePath }

    var body: some View {
        Form {
            Toggle("Allow AI agents to control VibeView (MCP)", isOn: $enabled)
                .onChange(of: enabled) { _, _ in AgentServer.shared.sync(); refresh() }
            Picker("Agents can", selection: Binding(get: { AgentPermission(rawValue: permission) ?? .safe }, set: { AgentSettings.choose($0) })) {
                Text("View & build").tag(AgentPermission.safe)
                Text("Ask me").tag(AgentPermission.ask)
                Text("Full control").tag(AgentPermission.full)
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
            if permission == "full" {
                Picker("Full control ends", selection: Binding(get: { FullControlEnd(rawValue: ends) ?? .never }, set: { AgentSettings.fullEnd = $0 })) {
                    ForEach(FullControlEnd.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!enabled)
            }
            Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("What agents run shows up in each window's command line and is kept in a log on this Mac. Only programs running as your user on this Mac can connect.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Show Log") { reveal(AgentLog.url, missing: "No agent has asked for anything yet.") }
            }
            LabeledContent("Status", value: status)
            LabeledContent("MCP server") {
                Text(mcpPath).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
            }
            HStack {
                Button("Copy Claude Code Command") { copy("claude mcp add vibeview -- \"\(mcpPath)\"") }
                Button("Copy JSON Config") {
                    copy("""
                    {
                      "mcpServers": {
                        "vibeview": { "command": "\(mcpPath)" }
                      }
                    }
                    """)
                }
                .help("For Claude Desktop (claude_desktop_config.json), Gemini CLI (settings.json), LM Studio (mcp.json), Cursor…")
                Button("Show Python Client") { reveal(AgentSettings.pythonClient, missing: "vibeview.py is missing from this copy of VibeView.") }
                    .help("vibeview.py: drives VibeView from Python scripts and the terminal. Copy it next to your script.")
            }
            Text("Codex CLI: add [mcp_servers.vibeview] with command = \"\(mcpPath)\" to ~/.codex/config.toml. See AGENTS.md for details.")
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        let s = AgentServer.shared
        status = s.isRunning ? "Listening" : (s.lastError.map { "Not running: \($0)" } ?? "Off")
    }

    private func reveal(_ url: URL, missing: String) {
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { status = missing }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
