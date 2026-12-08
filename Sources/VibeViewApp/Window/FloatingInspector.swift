import SwiftUI
import AppKit

/// The right sidebar drawn as a floating card that mirrors the library sidebar: on macOS 26 the system shows the
/// `NavigationSplitView` sidebar as a rounded glass card inset from the window edge, while `.inspector` stays a
/// full-height column fixed to the edge. This card uses the same inset, corner radius and backdrop, so the two
/// sides match. On earlier systems it is a rounded card with the same wash (Classic) or the Graphite card fill.
struct FloatingInspector: View {
    @ObservedObject var editor: EditorModel
    @AppStorage("vibeview.panel.inspectorWidth") private var width: Double = 260
    @AppStorage(InterfaceStyle.key) private var style = InterfaceStyle.classic.rawValue

    static let widthRange: ClosedRange<Double> = 230...360
    /// Gap to the window edges and corner radius, concentric with the macOS 26 window corner like the system sidebar.
    static let inset: CGFloat = 8
    static let radius: CGFloat = 18

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        InspectorView(editor: editor)
            .frame(width: CGFloat(min(max(width, Self.widthRange.lowerBound), Self.widthRange.upperBound)))
            .frame(maxHeight: .infinity)
            .clipShape(shape)
            .modifier(CardChrome(shape: shape, graphite: style == InterfaceStyle.graphite.rawValue))
            .overlay(alignment: .leading) {
                EdgeResizeHandle { d in
                    width = min(max(width - d, Self.widthRange.lowerBound), Self.widthRange.upperBound)
                }
                .offset(x: -Self.inset / 2 - 2)
            }
            // No gap on the leading side: the 3D view and the status bar run up to the card, as they do on the
            // library sidebar's side.
            .padding([.top, .bottom, .trailing], Self.inset)
    }

    /// Width the card takes from the window's trailing edge (card + outer gap), for the content beside it.
    static func occupiedWidth(_ stored: Double) -> CGFloat {
        CGFloat(min(max(stored, widthRange.lowerBound), widthRange.upperBound)) + inset
    }
}

/// Glass rim and shadow behind the card. The Classic wash inside is opaque, as in the library sidebar, so the
/// glass shows only at the edge; Graphite has no wash and shows the glass itself (or the flat card before macOS 26).
private struct CardChrome: ViewModifier {
    let shape: RoundedRectangle
    let graphite: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            // On a background layer: applied to the content itself, glass makes every label vibrant (dimmed).
            content.background { Color.clear.glassEffect(.regular, in: shape) }
        } else if graphite {
            content
                .background(InterfaceStyle.cardFill, in: shape)
                .overlay(shape.strokeBorder(InterfaceStyle.cardEdge))
                .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
        } else {
            content
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
        }
    }
}

/// An invisible strip along a panel edge that resizes it by dragging (no divider line: the gap is the divider).
private struct EdgeResizeHandle: View {
    /// Drag distance since the last call (points, +right).
    let onDrag: (CGFloat) -> Void
    @State private var last: CGFloat = 0

    var body: some View {
        Color.clear
            .frame(width: 10)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { h in if h { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in onDrag(v.translation.width - last); last = v.translation.width }
                .onEnded { _ in last = 0 })
    }
}
