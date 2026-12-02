import SwiftUI
import AppKit

/// Settings ▸ Agents: let MCP clients (Claude, Gemini CLI, Codex, LM Studio…) drive VibeView.
struct AgentPrefs: View {
    @AppStorage(AgentSettings.enabledKey) private var enabled = false
    @State private var status = ""

    private var mcpPath: String { AgentSettings.mcpExecutablePath }

    var body: some View {
        Form {
            Toggle("Allow AI agents to control VibeView (MCP)", isOn: $enabled)
                .onChange(of: enabled) { _, _ in AgentServer.shared.sync(); refresh() }
            Text("Agents can then open files, build structures from SMILES, run any command-line command (including saving files and starting calculations), and take screenshots. What they run shows up in each window's command line. Only programs running as your user on this Mac can connect.")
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
