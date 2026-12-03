import SwiftUI
import MolCore

struct StatusBar: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        let m = editor.displayedMolecule
        HStack(spacing: 14) {
            Label(editor.tool.title, systemImage: editor.tool.symbol).labelStyle(.titleAndIcon)
            // The molecule's facts live in the inspector; only with the inspector closed are they summarised here.
            if !m.atoms.isEmpty && !editor.showInspector {
                Text(StatusBar.summary(m)).lineLimit(1)
            }
            if !editor.selection.isEmpty { Text("\(editor.selection.count) selected").foregroundStyle(Color.accentColor) }
            Spacer()
            if let busy = editor.busyMessage {
                ProgressView().controlSize(.mini)
                Text(busy).lineLimit(1)
            } else {
                Text(editor.statusMessage).lineLimit(1)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    /// "C9H8O4 · 21 atoms · 180.16 g/mol", plus charge and multiplicity when they aren't the defaults.
    static func summary(_ m: Molecule) -> String {
        var parts = [hillFormula(m), "\(m.atoms.count) atoms", String(format: "%.2f g/mol", m.molecularWeight)]
        if m.charge != 0 { parts.append("charge \(m.charge > 0 ? "+" : "")\(m.charge)") }
        if m.multiplicity != 1 { parts.append("mult. \(m.multiplicity)") }
        return parts.joined(separator: " · ")
    }
}
