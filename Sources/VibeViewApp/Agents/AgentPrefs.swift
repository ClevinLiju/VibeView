import SwiftUI
import AppKit

/// Settings ▸ Agents: let MCP clients (Claude, Gemini CLI, Codex, LM Studio…) drive VibeView.
struct AgentPrefs: View {
    @AppStorage(AgentSettings.enabledKey) private var enabled = false
    @AppStorage(AgentSettings.permissionKey) private var permission = "safe"
    @State private var status = ""

    private var mcpPath: String { AgentSettings.mcpExecutablePath }

    var body: some View {
        Form {
            Toggle("Allow AI agents to control VibeView (MCP)", isOn: $enabled)
                .onChange(of: enabled) { _, _ in AgentServer.shared.sync(); refresh() }
            Picker("Agents can", selection: $permission) {
                Text("View & build").tag("safe")
                Text("Full control").tag("full")
            }
            .pickerStyle(.segmented)
            .disabled(!enabled)
            Text(permission == "full"
                 ? "Agents can do everything the command line can, including saving and exporting files, starting calculations and closing windows."
                 : "Agents can open files, build structures (SMILES, layers, 2D), change the display, measure, focus and take screenshots, but can't save or export files, start calculations (auto-optimise included), list folders or close windows.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("What agents run shows up in each window's command line. Only programs running as your user on this Mac can connect.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
