import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolAnalysis

/// File ▸ Export ▸ Supporting Information…: the open calculations' coordinates, energies and settings as one text for a
/// paper's SI, or as a table.
struct SupportingInfoSheet: View {
    @ObservedObject var editor: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var conditions = ThermoConditionsStore.load()
    @State private var chosen: Set<Int> = []
    @State private var showTable = false
    @State private var message = ""

    private var editors: [EditorModel] { EditorRegistry.live.filter { $0.result != nil && !$0.calculatedGeometry.atoms.isEmpty }.sorted { $0.uid < $1.uid } }

    private var entries: [SupportingInformation.Entry] {
        editors.filter { chosen.contains($0.uid) }.map { e in
            SupportingInformation.Entry(name: e.tableName, result: e.result!, geometry: e.calculatedGeometry, conditions: conditions,
                                        programName: CalculationInfoRows(result: e.result!).programLabel)
        }
    }

    var body: some View {
        let list = entries
        let text = showTable ? SupportingInformation.csv(list, conditions: conditions) : SupportingInformation.text(list, conditions: conditions)
        VStack(alignment: .leading, spacing: 12) {
            Text("Supporting Information").font(.headline)
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Open calculations").font(.callout.weight(.medium))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(editors, id: \.uid) { e in
                                Toggle(e.tableName, isOn: Binding(get: { chosen.contains(e.uid) }, set: { if $0 { chosen.insert(e.uid) } else { chosen.remove(e.uid) } }))
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: 260, height: 110)
                }
                ThermoConditionsControls(conditions: $conditions)
            }
            Picker("", selection: $showTable) { Text("Text").tag(false); Text("Table (CSV)").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
            ScrollView([.vertical, .horizontal]) {
                Text(text.replacingOccurrences(of: "\u{FEFF}", with: "")).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(8)
            }
            .defaultScrollAnchor(.topLeading)
            .frame(height: 300)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text.replacingOccurrences(of: "\u{FEFF}", with: ""), forType: .string)
                    message = "Copied"
                }.disabled(list.isEmpty)
                Button("Save…") { save(text) }.keyboardShortcut(.defaultAction).disabled(list.isEmpty)
            }
        }
        .padding(18).frame(width: 720)
        .onAppear { chosen = Set(editors.map(\.uid)) }
        .onChange(of: conditions) { _, c in ThermoConditionsStore.save(c) }
    }

    private func save(_ text: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [showTable ? .commaSeparatedText : .plainText]
        panel.nameFieldStringValue = showTable ? "supporting_information.csv" : "supporting_information.txt"
        if let d = editor.fileURL?.deletingLastPathComponent() { panel.directoryURL = d }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(text.utf8).write(to: url, options: .atomic); message = "Saved \(url.lastPathComponent)" }
        catch { message = "Could not save: \(error.localizedDescription)" }
    }
}
