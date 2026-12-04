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
            if let a = editor.activities.last {
                ActivityView(activity: a) { editor.cancelActivity(a) }
            } else if let busy = editor.busyMessage {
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

    /// Progress of the newest long computation: bar, title, percentage and elapsed time, with a cancel button.
    struct ActivityView: View {
        let activity: Activity
        let cancel: () -> Void
        var body: some View {
            TimelineView(.periodic(from: .now, by: 0.1)) { ctx in
                let f = activity.progress.fraction
                let elapsed = ctx.date.timeIntervalSince(activity.started)
                HStack(spacing: 6) {
                    if let f { ProgressView(value: f).progressViewStyle(.linear).frame(width: 120) }
                    else { ProgressView().controlSize(.mini) }
                    Text(activity.title).lineLimit(1)
                    if let f { Text("\(Int((f * 100).rounded()))%").monospacedDigit() }
                    if elapsed > 3 { Text(String(format: "%.0f s", elapsed)).monospacedDigit() }
                    Button(action: cancel) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).help("Cancel")
                }
            }
        }
    }

    /// "C9H8O4 · 21 atoms · 180.16 g/mol", plus charge and multiplicity when they aren't the defaults.
    static func summary(_ m: Molecule) -> String {
        var parts = [hillFormula(m), "\(m.atoms.count) atoms", String(format: "%.2f g/mol", m.molecularWeight)]
        if m.charge != 0 { parts.append("charge \(m.charge > 0 ? "+" : "")\(m.charge)") }
        if m.multiplicity != 1 { parts.append("mult. \(m.multiplicity)") }
        return parts.joined(separator: " · ")
    }
}
