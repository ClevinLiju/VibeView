import SwiftUI
import AppKit
import MolCore

/// The 2D editor surface: draws the sketch at a fixed scale and turns clicks and drags into SketchModel actions.
struct SketchCanvas: View {
    @ObservedObject var sketch: SketchModel
    var style: DrawingStyle
    /// Points per bond length.
    var scale: CGFloat = 32
    var subscriptDigits = false
    @FocusState private var focused: Bool
    @FocusState private var labelFocused: Bool
    @State private var labelText = ""
    @State private var dragStart: CGPoint?
    @State private var dragNow: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, sz in
                let d = StructureDrawing(sketch.depiction, options: .init(subscriptDigits: subscriptDigits))
                // hover highlight under the drawing
                if case .atom(let i) = sketch.hover, sketch.points.indices.contains(i) {
                    let c = toView(sketch.points[i], sz)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)), with: .color(.accentColor.opacity(0.25)))
                } else if case .bond(let k) = sketch.hover, sketch.molecule.bonds.indices.contains(k) {
                    let b = sketch.molecule.bonds[k]
                    var p = Path(); p.move(to: toView(sketch.points[b.a], sz)); p.addLine(to: toView(sketch.points[b.b], sz))
                    ctx.stroke(p, with: .color(.accentColor.opacity(0.3)), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                }
                StructureCanvas.render(d, style: style, in: &ctx, size: sz, fixed: (scale, .zero))
                // drag previews
                if !sketch.chainPreview.isEmpty {
                    var p = Path()
                    p.move(to: toView(sketch.chainPreview[0], sz))
                    for q in sketch.chainPreview.dropFirst() { p.addLine(to: toView(q, sz)) }
                    ctx.stroke(p, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                } else if let a = dragStart, let b = dragNow, hypot(b.x - a.x, b.y - a.y) > 4 {
                    var p = Path(); p.move(to: a); p.addLine(to: b)
                    ctx.stroke(p, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if dragStart == nil { dragStart = v.startLocation; finishLabel(save: true); focused = true }
                        dragNow = v.location
                        if case .chain = sketch.tool { sketch.previewChain(from: toModel(v.startLocation, size), to: toModel(v.location, size)) }
                    }
                    .onEnded { v in
                        let a = toModel(v.startLocation, size), b = toModel(v.location, size)
                        if hypot(v.location.x - v.startLocation.x, v.location.y - v.startLocation.y) < 5 { sketch.click(at: a) }
                        else { sketch.drag(from: a, to: b) }
                        dragStart = nil; dragNow = nil
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): let h = sketch.hitTest(toModel(p, size)); if h != sketch.hover { sketch.hover = h }
                case .ended: sketch.hover = .none
                }
            }
            .focusable().focusEffectDisabled().focused($focused)
            // T or ⇧L: label the atom under the pointer, or pick the Label tool.
            .onKeyPress(characters: CharacterSet(charactersIn: "tTL"), phases: .down) { k in
                guard k.modifiers.isSubset(of: [.shift, .capsLock]) else { return .ignored }
                if case .atom(let i) = sketch.hover { sketch.editingLabel = i } else { sketch.tool = .label }
                return .handled
            }
            .overlay(alignment: .topLeading) {
                if let i = sketch.editingLabel, sketch.points.indices.contains(i) {
                    let p = toView(sketch.points[i], size)
                    TextField("R1", text: $labelText)
                        .textFieldStyle(.roundedBorder).frame(width: 76).multilineTextAlignment(.center)
                        .focused($labelFocused)
                        .onSubmit { finishLabel(save: true); focused = true }
                        .onExitCommand { finishLabel(save: false); focused = true }
                        .onChange(of: labelFocused) { was, now in if was && !now { finishLabel(save: true) } }
                        .position(x: min(max(p.x, 40), size.width - 40), y: min(max(p.y, 14), size.height - 14))
                        .accessibilityLabel("Atom label")
                }
            }
            .onChange(of: sketch.editingLabel) { _, i in
                guard let i, sketch.molecule.atoms.indices.contains(i) else { return }
                labelText = sketch.molecule.atoms[i].pseudoLabel ?? ""
                DispatchQueue.main.async { labelFocused = true }
            }
            .onAppear { focused = true }
        }
    }

    /// Enter or clicking away sets the label, Escape leaves it.
    private func finishLabel(save: Bool) {
        guard let i = sketch.editingLabel else { return }
        if save { sketch.setLabel(i, labelText) } else { sketch.editingLabel = nil }
    }

    private func toView(_ v: Vec2, _ size: CGSize) -> CGPoint {
        CGPoint(x: size.width / 2 + CGFloat(v.x) * scale, y: size.height / 2 - CGFloat(v.y) * scale)
    }

    private func toModel(_ p: CGPoint, _ size: CGSize) -> Vec2 {
        Vec2(Double((p.x - size.width / 2) / scale), Double((size.height / 2 - p.y) / scale))
    }
}

/// Tool palette for the editor (clean, monochrome symbols).
struct SketchToolbar: View {
    @ObservedObject var sketch: SketchModel

    private static let elements: [(String, Int)] = [("C", 6), ("N", 7), ("O", 8), ("S", 16), ("F", 9), ("Cl", 17), ("Br", 35), ("P", 15)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                tool(.draw, "pencil.tip", "Draw: click to add atoms and bonds, drag between atoms to bond them, click a bond to change its order")
                tool(.chain, "point.topleft.down.to.point.bottomright.curvepath", "Chain: drag to draw a zig-zag carbon chain")
                tool(.bond(.double), "equal", "Double bond: click a bond, or grow from an atom")
                tool(.bond(.triple), "line.3.horizontal", "Triple bond")
                Divider().frame(height: 18)
                tool(.ring(6, aromatic: true), "hexagon.fill", "Benzene ring: click space, an atom (spiro) or a bond (fused)")
                tool(.ring(6, aromatic: false), "hexagon", "Cyclohexane ring")
                tool(.ring(5, aromatic: false), "pentagon", "Cyclopentane ring")
                Divider().frame(height: 18)
                tool(.charge(1), "plus.circle", "Add a positive charge to an atom")
                tool(.charge(-1), "minus.circle", "Add a negative charge to an atom")
                tool(.label, "character.cursor.ibeam", "Label (T): click an atom and type any text, such as R1, Ar or X; an empty label removes it")
                tool(.erase, "eraser", "Erase: click an atom or bond")
            }
            HStack(spacing: 4) {
                ForEach(Self.elements, id: \.1) { (sym, z) in
                    let selected = sketch.tool == .element(z)
                    Button { sketch.tool = .element(z); sketch.drawElement = 6 } label: {
                        Text(sym).font(.system(size: 12, weight: .semibold, design: .rounded)).frame(width: 24, height: 22)
                            .foregroundStyle(Color(nsColor: .labelColor))
                            .background(selected ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("\(sym): click an atom to change it, or click space to place one")
                }
                Spacer()
                Button { sketch.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!sketch.canUndo).help("Undo")
                Button { sketch.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!sketch.canRedo).help("Redo")
                Button { sketch.clean() } label: { Image(systemName: "wand.and.stars") }.disabled(sketch.isEmpty).help("Clean up the layout")
                Button { sketch.clear() } label: { Image(systemName: "trash") }.disabled(sketch.isEmpty).help("Clear the sketch")
            }
            .buttonStyle(.borderless)
        }
    }

    private func tool(_ t: SketchModel.Tool, _ symbol: String, _ help: String) -> some View {
        let selected = sketch.tool == t
        return Button { sketch.tool = t } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .regular)).frame(width: 26, height: 24)
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .background(selected ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
