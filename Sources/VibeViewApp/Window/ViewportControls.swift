import SwiftUI
import MolRender

/// Floating controls over the 3D view: a pill of display options (style, hydrogens, labels, illustrative look,
/// more) and a slim rail of view actions (fit, image, reset, pick). Thin monochrome symbols, quiet until hovered.
struct ViewportPill: View {
    @ObservedObject var editor: EditorModel
    /// Narrow view: the style menu shows just its symbol.
    var compact = false
    @State private var showDisplay = false

    var body: some View {
        HStack(spacing: 2) {
            Menu {
                Button { editor.setAutoStyle() } label: {
                    Label("Auto (cartoon for proteins)", systemImage: editor.styleIsAuto ? "checkmark" : "wand.and.stars")
                }
                Divider()
                ForEach(RenderStyle.allCases, id: \.self) { s in
                    Button { editor.setStyle(s) } label: {
                        Label(s.title, systemImage: !editor.styleIsAuto && editor.renderOptions.style == s ? "checkmark" : s.symbol)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    if compact {
                        Image(systemName: editor.styleIsAuto ? "wand.and.stars" : editor.renderOptions.style.symbol).font(.system(size: 12))
                    } else {
                        Text(editor.styleIsAuto ? "Style: Auto" : "Style: \(editor.renderOptions.style.shortTitle)").font(.system(size: 12, weight: .medium))
                    }
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8).frame(height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Display style")
            PillToggle(isOn: editor.renderOptions.showHydrogens, help: "Show hydrogens (⌃⌘H)") {
                Text("H").font(.system(size: 12, weight: .semibold, design: .rounded))
            } action: { editor.toggleHydrogens() }
            PillToggle(isOn: editor.renderOptions.labelMode != .none, help: "Atom labels") {
                Image(systemName: "text.bubble")
            } action: { editor.setLabels(editor.renderOptions.labelMode == .none ? .elementIndex : .none) }
            PillToggle(isOn: editor.isIllustrative, help: "Illustrative look: flat colours with outlines") {
                Image(systemName: "pencil.and.outline")
            } action: { editor.toggleIllustrative() }
            PillToggle(isOn: showDisplay, help: "All display settings") {
                Image(systemName: "ellipsis")
            } action: { showDisplay.toggle() }
            .popover(isPresented: $showDisplay, arrowEdge: .bottom) { DisplayPopover(editor: editor) }
            Divider().frame(height: 16).padding(.horizontal, 3)
            // Panels: 2D drawing, layers, inspector.
            PillToggle(isOn: editor.showDrawing, help: "2D drawing, SMILES and the 2D editor (⌥⌘D)") {
                Image(systemName: "hexagon")
            } action: { editor.showDrawing.toggle() }
            PillToggle(isOn: editor.showLayers, help: "Layers: overlay, align and compare structures (⇧⌘L)") {
                Image(systemName: "square.3.layers.3d")
            } action: { editor.showLayers.toggle() }
            PillToggle(isOn: editor.showInspector, help: "Inspector: molecule, selection and symmetry (⌥⌘I)") {
                Image(systemName: "sidebar.right")
            } action: { editor.showInspector.toggle() }
        }
        .padding(3)
        .foregroundStyle(.primary)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    }
}

private struct PillToggle<L: View>: View {
    let isOn: Bool
    let help: String
    @ViewBuilder let label: () -> L
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            label().font(.system(size: 12)).frame(width: 26, height: 26)
                .foregroundStyle(isOn ? Color.primary : Color.secondary)
                .background(isOn ? Color.primary.opacity(0.14) : (hovering ? Color.primary.opacity(0.07) : .clear), in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Vertical rail of view actions.
struct ViewportRail: View {
    @ObservedObject var editor: EditorModel

    var body: some View {
        VStack(spacing: 2) {
            RailButton(symbol: "scope", help: "Fit the structure in the view (⌘0)") { editor.viewport.clearFocus(); editor.fitView() }
            RailButton(symbol: "photo", help: "Copy an image of the view (⌥⇧⌘C); right-click for Save Image…") { editor.copyImage() }
                .contextMenu { Button("Save Image…") { editor.exportImage() } }
            RailButton(symbol: "arrow.counterclockwise", help: "Reset the view (front, fitted)") {
                editor.viewport.clearFocus(); editor.standardView(.front); editor.fitView()
            }
            RailButton(symbol: editor.tool == .select ? "lasso" : "cursorarrow", active: editor.tool == .select,
                       help: "Pick atoms with a lasso (toggle)") { editor.tool = editor.tool == .select ? .rotate : .select }
        }
        .padding(3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    }
}

private struct RailButton: View {
    let symbol: String
    var active = false
    let help: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .regular)).frame(width: 28, height: 28)
                .foregroundStyle(active || hovering ? Color.primary : Color.secondary)
                .background(active ? Color.primary.opacity(0.14) : (hovering ? Color.primary.opacity(0.07) : .clear), in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

extension RenderStyle {
    var shortTitle: String {
        switch self { case .ballAndStick: "Ball & Stick"; case .tube: "Sticks"; case .wireframe: "Wire"; case .spaceFilling: "Spacefill"; case .cartoon: "Cartoon" }
    }
}

extension EditorModel {
    /// Flat material with dark outlines (the cel-shaded figure look).
    var isIllustrative: Bool { renderOptions.outline && renderOptions.material == .flat }

    func toggleIllustrative() {
        var o = renderOptions
        if isIllustrative {
            o.outline = false; o.material = .glossy; o.outlineColor = nil
        } else {
            o.outline = true; o.material = .flat; o.outlineColor = RGBA(0, 0, 0); o.outlineWidth = 1.6
            o.ambientOcclusion = false
        }
        renderOptions = o
    }
}

/// Editing pill (top left of the view): tools, the element/fragment to sketch with, Compute and the command palette.
/// Replaces the window toolbar.
struct EditPill: View {
    @ObservedObject var editor: EditorModel
    /// Narrow view: Compute shows just its symbol.
    var compact = false
    @State private var showElements = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(EditorTool.allCases.filter { $0 != .measure }) { t in
                PillToggle(isOn: editor.tool == t, help: "\(t.title) (⌘\(t.shortcutDigit))") {
                    Image(systemName: t.symbol)
                } action: { editor.tool = t }
            }
            Divider().frame(height: 16).padding(.horizontal, 3)
            Button { showElements.toggle() } label: {
                HStack(spacing: 3) {
                    Text(elementLabel).font(.system(size: 12, weight: .semibold, design: .rounded))
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8).frame(height: 26)
                .background(editor.tool == .build ? Color.primary.opacity(0.10) : .clear, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Element or fragment to sketch with")
            .popover(isPresented: $showElements, arrowEdge: .bottom) { PeriodicTablePopover(editor: editor, isPresented: $showElements) }
            Divider().frame(height: 16).padding(.horizontal, 3)
            Menu {
                Button("Add Hydrogens") { editor.addHydrogens() }
                Divider()
                Button("Optimize with xtb") { editor.optimizeWithXTB() }
                    .disabled(editor.molecule.atoms.isEmpty || editor.busyMessage != nil)
                Button("xtb Settings…") { editor.showXTBSettings = true }
                    .disabled(editor.molecule.atoms.isEmpty)
                Button("Calculation Setup…") { editor.showCalcSetup = true }
                Divider()
                Button("Job Queue") { NotificationCenter.default.post(name: .vibeviewShowJobQueue, object: nil) }
            } label: {
                HStack(spacing: 4) {
                    if compact { Image(systemName: "function").font(.system(size: 12)) }
                    else { Text("Compute").font(.system(size: 12, weight: .medium)) }
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8).frame(height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Add hydrogens, optimise with xtb, set up Gaussian/ORCA/Q-Chem/xtb calculations, job queue")
            PillToggle(isOn: editor.showCommandPalette, help: "Search every command, element and fragment (⌘K)") {
                Image(systemName: "command")
            } action: { editor.showCommandPalette.toggle() }
        }
        .padding(3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    }

    private var elementLabel: String {
        switch editor.payload {
        case .element(let z): return ElementInfo.symbol(z)
        case .fragment(let id): return FragmentNames.short(id)
        case .group(let id): return BuildOps.groupLabel(id)
        }
    }
}
