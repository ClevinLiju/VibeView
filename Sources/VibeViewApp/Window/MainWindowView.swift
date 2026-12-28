import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolRender
import MolIO

struct MainWindowView: View {
    @Binding var document: MoleculeDocument
    let fileURL: URL?
    @StateObject private var editor: EditorModel
    @State private var columns: NavigationSplitViewVisibility = .all
    @AppStorage("vibeview.panel.inspectorWidth") private var inspectorWidth: Double = 260
    @State private var dropTargeted = false
    // Sizes of the side and bottom panels (remembered).
    @AppStorage("vibeview.panel.drawingWidth") private var drawingWidth: Double = 380
    @AppStorage("vibeview.panel.resultsHeight") private var resultsHeight: Double = 300
    @AppStorage("vibeview.panel.sequenceHeight") private var sequenceHeight: Double = 170
    @AppStorage("vibeview.panel.consoleHeight") private var consoleHeight: Double = 180
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(InterfaceStyle.key) private var interfaceStyle = InterfaceStyle.classic.rawValue
    private var interface: InterfaceStyle { InterfaceStyle(rawValue: interfaceStyle) ?? .classic }

    init(document: Binding<MoleculeDocument>, fileURL: URL?) {
        _document = document
        self.fileURL = fileURL
        let d = document.wrappedValue
        _editor = StateObject(wrappedValue: EditorModel(molecule: d.molecule, result: d.result, wavefunction: d.wavefunction, trajectory: d.trajectory))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar(editor: editor)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            // macOS 26: the detail column runs under the floating glass sidebar and reports it as a leading safe-area
            // inset. Lay everything out beside the sidebar instead (inset is 0 on earlier systems).
            GeometryReader { geo in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    MoleculeViewport(editor: editor)
                        .frame(minWidth: 360, minHeight: 260)
                        .overlay { if dropTargeted { DropHighlight() } }
                        .onDrop(of: DropRouter.dropTypes, isTargeted: $dropTargeted, perform: handleDrop)
                    if editor.showDrawing {
                        PanelDivider(axis: .vertical) { d in drawingWidth = min(max(drawingWidth - d, 300), 760) }
                        DrawingPanel(editor: editor).frame(width: drawingWidth)
                    }
                }
                if editor.showSequence {
                    PanelDivider(axis: .horizontal) { d in sequenceHeight = min(max(sequenceHeight - d, 90), 520) }
                    SequencePanel(editor: editor).frame(height: sequenceHeight)
                }
                // Without a result the panel holds only the Coordinates tab, shown on request (View ▸ Show Coordinates).
                if editor.showResults && (editor.result != nil || editor.md != nil || (editor.resultsTab == .zmatrix && !editor.molecule.atoms.isEmpty)) {
                    PanelDivider(axis: .horizontal) { d in resultsHeight = min(max(resultsHeight - d, 180), 640) }
                    ResultsPanel(editor: editor).frame(height: resultsHeight)
                }
                if editor.showConsole {
                    PanelDivider(axis: .horizontal) { d in consoleHeight = min(max(consoleHeight - d, 90), 480) }
                    ConsoleView(console: editor.console).frame(height: consoleHeight)
                }
                StatusBar(editor: editor)
            }
            // Take whatever width the window gives the detail column and clip anything wider. Panels with wide
            // toolbars must never push the layout past the window (with the macOS 26 SDK that shoved the whole split
            // view, sidebars included, off screen).
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .clipped()
            .padding(.leading, geo.safeAreaInsets.leading)
            .padding(.trailing, geo.safeAreaInsets.trailing)
            .ignoresSafeArea(.container, edges: .horizontal)
            }
            // The content stops at the card's leading edge, so the status bar runs right up to it, as it does to the
            // library sidebar on the other side.
            .padding(.trailing, editor.showInspector ? FloatingInspector.occupiedWidth(inspectorWidth) : 0)
            // The inspector floats as a card mirroring the library sidebar (FloatingInspector). It starts below the
            // window toolbar: in the title bar its tab picker sits under the toolbar band and blocks window dragging.
            // The gap around it shows the window, as around the library sidebar, so the status bar reads as running
            // on under the card on both sides.
            .overlay(alignment: .trailing) {
                if editor.showInspector {
                    FloatingInspector(editor: editor)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: editor.showInspector)
        }
        .toolbar {
            // Command search in the title bar (calculations live in the Calculate menu).
            ToolbarItemGroup(placement: .primaryAction) {
                Button { editor.showCommandPalette.toggle() } label: { Label("Search", systemImage: "magnifyingglass") }
                    .help("Search every command, element and fragment (⌘K)")
            }
        }
        .preferredColorScheme(interface.colorScheme)
        .tint(interface.tint)
        .focusedSceneObject(editor)
        .sheet(isPresented: $editor.showCalcSetup) { CalcSetupSheet(editor: editor) }
        .onReceive(NotificationCenter.default.publisher(for: .vibeviewShowJobQueue)) { _ in openWindow(id: "job-queue") }
        .onReceive(NotificationCenter.default.publisher(for: .vibeviewShowEnergyDiagram)) { _ in openWindow(id: "energy-diagram") }
        .sheet(isPresented: $editor.showPubChem) { NameLookupSheet(editor: editor) }
        .sheet(isPresented: $editor.showSupportingInfo) { SupportingInfoSheet(editor: editor) }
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
        .onAppear {
            editor.fileURL = fileURL
            if DropRouter.openWindow == nil { DropRouter.openWindow = openWindow }
            WindowRestore.watch(editor)
            if let u = fileURL {
                if MDTrajectoryFormat.isTrajectory(u) { editor.openTrajectoryDocument(u) } else { editor.loadCompanions(for: u) }
            }
            // Capture only the binding: `document.molecule` here would capture the whole view, editor included, and the
            // editor would then hold itself through this closure (never freed after its window closes).
            let doc = $document
            editor.onCommit = { m in doc.wrappedValue.molecule = m }
            syncTheme()
        }
        .onChange(of: fileURL) { _, u in editor.fileURL = u }

        .onChange(of: colorScheme) { _, _ in syncTheme() }
        .onChange(of: interfaceStyle) { _, _ in syncTheme() }
        .onChange(of: columns) { _, c in editor.showLibrary = c != .detailOnly }
        .onChange(of: editor.showLibrary) { _, s in columns = s ? .all : .detailOnly }
    }

    private func syncTheme() {
        let want: RenderThemeChoice = (interface == .graphite || colorScheme == .dark) ? .dark : .light
        want.apply(to: editor)
        // Every style uses the theme's background (dark theme in dark mode and in Graphite). Windows that still carry
        // Graphite's old near-black background go back to the theme.
        if editor.renderOptions.backgroundColor == InterfaceStyle.graphiteBackground {
            editor.renderOptions.backgroundColor = nil
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        // ⌥-drop (or dropping while the layers panel is open) overlays the files as layers instead of opening them.
        let asLayers = NSEvent.modifierFlags.contains(.option) || (editor.showLayers && !editor.molecule.atoms.isEmpty)
        return DropRouter.handle(providers, editor: editor, asLayers: asLayers)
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
        BackgroundOpening.install()   // normally done at launch; opens can arrive first
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, error in
            debugLog("opened doc=\(doc.map { String(describing: type(of: $0)) } ?? "nil") error=\(error.map { "\($0)" } ?? "none")")
            if let error, (error as? CocoaError)?.code != .userCancelled {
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
