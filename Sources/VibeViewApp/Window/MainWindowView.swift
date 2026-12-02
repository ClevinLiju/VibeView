import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolRender

struct MainWindowView: View {
    @Binding var document: MoleculeDocument
    let fileURL: URL?
    @StateObject private var editor: EditorModel
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var dropTargeted = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(InterfaceStyle.key) private var interfaceStyle = InterfaceStyle.classic.rawValue
    private var interface: InterfaceStyle { InterfaceStyle(rawValue: interfaceStyle) ?? .classic }

    init(document: Binding<MoleculeDocument>, fileURL: URL?) {
        _document = document
        self.fileURL = fileURL
        let d = document.wrappedValue
        _editor = StateObject(wrappedValue: EditorModel(molecule: d.molecule, result: d.result, wavefunction: d.wavefunction))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar(editor: editor)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            VStack(spacing: 0) {
                VSplitView {
                    HSplitView {
                        MoleculeViewport(editor: editor)
                            .frame(minWidth: 360, minHeight: 260)
                            .overlay { if dropTargeted { DropHighlight() } }
                            .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
                        if editor.showDrawing {
                            DrawingPanel(editor: editor).frame(minWidth: 300, idealWidth: 380)
                        }
                    }
                    // Without a result the panel holds only the Z-Matrix tab, shown on request (View ▸ Show Z-Matrix).
                    if editor.showResults && (editor.result != nil || (editor.resultsTab == .zmatrix && !editor.molecule.atoms.isEmpty)) {
                        ResultsPanel(editor: editor).frame(minHeight: 220, idealHeight: 300)
                    }
                    if editor.showConsole {
                        ConsoleView(console: editor.console).frame(minHeight: 110, idealHeight: 180)
                    }
                }
                StatusBar(editor: editor)
            }
        }
        .inspector(isPresented: $editor.showInspector) {
            InspectorView(editor: editor).inspectorColumnWidth(min: 230, ideal: 260, max: 360)
        }
        .preferredColorScheme(interface.colorScheme)
        .tint(interface.tint)
        .focusedSceneObject(editor)
        .sheet(isPresented: $editor.showCalcSetup) { CalcSetupSheet(editor: editor) }
        .onReceive(NotificationCenter.default.publisher(for: .vibeviewShowJobQueue)) { _ in openWindow(id: "job-queue") }
        .sheet(isPresented: $editor.showPubChem) { NameLookupSheet(editor: editor) }
        .sheet(isPresented: $editor.showFromZMatrix) { FromZMatrixSheet(editor: editor) }
        .sheet(isPresented: $editor.showXTBSettings) { XTBSettingsSheet(editor: editor, isPresented: $editor.showXTBSettings) }
        .overlay(alignment: .top) {
            if editor.showCommandPalette {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { editor.showCommandPalette = false }
                    CommandPaletteView(commands: AppCommandCatalog.commands(editor: editor, openWindow: openWindow),
                                       isPresented: $editor.showCommandPalette)
                        .padding(.top, 70)
                }
            }
        }
        .navigationTitle(fileURL?.deletingPathExtension().lastPathComponent ?? (editor.molecule.title.isEmpty ? "Untitled" : editor.molecule.title))
        .navigationSubtitle(subtitle)
        .onAppear {
            editor.fileURL = fileURL
            if let u = fileURL { editor.loadCompanions(for: u) }
            editor.onCommit = { m in document.molecule = m }
            syncTheme()
        }
        .onChange(of: fileURL) { _, u in editor.fileURL = u }
        .onChange(of: editor.showDrawing) { _, _ in
            // The 3D view changes width; refit once the split view has settled.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { editor.fitView() }
        }
        .onChange(of: colorScheme) { _, _ in syncTheme() }
        .onChange(of: interfaceStyle) { _, _ in syncTheme() }
        .onChange(of: columns) { _, c in editor.showLibrary = c != .detailOnly }
        .onChange(of: editor.showLibrary) { _, s in columns = s ? .all : .detailOnly }
    }

    private var subtitle: String {
        let m = editor.molecule
        guard !m.atoms.isEmpty else { return "" }
        return "\(m.formula) · \(m.atoms.count) atoms"
    }

    private func syncTheme() {
        let want: RenderThemeChoice = (interface == .graphite || colorScheme == .dark) ? .dark : .light
        want.apply(to: editor)
        // Graphite's near-black 3D background, unless the window has a background of its own.
        let g = InterfaceStyle.graphiteBackground
        if interface == .graphite, editor.renderOptions.backgroundColor == nil {
            editor.renderOptions.backgroundColor = g
        } else if interface == .classic, editor.renderOptions.backgroundColor == g {
            editor.renderOptions.backgroundColor = nil
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        // ⌥-drop (or dropping while the layers panel is open) overlays the files as layers instead of opening them.
        let asLayers = NSEvent.modifierFlags.contains(.option) || (editor.showLayers && !editor.molecule.atoms.isEmpty)
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    if asLayers {
                        do { try editor.addLayers(from: [url]) } catch { editor.statusMessage = error.localizedDescription }
                    } else {
                        DocumentOpener.open(url)
                    }
                }
            }
        }
        return accepted
    }
}

private struct DropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .padding(8)
            .allowsHitTesting(false)
    }
}

/// Opens files as documents, reporting failures in an alert instead of failing silently.
@MainActor
enum DocumentOpener {
    static func open(_ url: URL) {
        debugLog("open \(url.path)")
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, error in
            debugLog("opened doc=\(doc.map { String(describing: type(of: $0)) } ?? "nil") error=\(error.map { "\($0)" } ?? "none")")
            if let error {
                let alert = NSAlert(error: error)
                alert.messageText = "“\(url.lastPathComponent)” could not be opened."
                alert.runModal()
            }
        }
    }
}

enum RenderThemeChoice {
    case light, dark
    @MainActor func apply(to editor: EditorModel) {
        var o = editor.renderOptions
        let t: RenderTheme = self == .dark ? .dark : .light
        guard o.theme != t, o.theme == .light || o.theme == .dark else { return }
        o.theme = t
        editor.renderOptions = o
    }
}

enum FragmentNames {
    static func short(_ id: String) -> String {
        let n = BuildOps.fragmentName(id)
        return n.count <= 8 ? n : String(n.prefix(7)) + "…"
    }
}

func debugLog(_ s: String) {
    if AppEnv.isSet("DEBUG_IO") { FileHandle.standardError.write(Data((s + "\n").utf8)) }
}
