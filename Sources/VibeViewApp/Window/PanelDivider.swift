import SwiftUI
import AppKit

/// A thin divider you can drag to resize the panel next to it. Used instead of HSplitView/VSplitView inside the
/// main window: those AppKit split views overflow the window when it is built with the macOS 26 SDK (the content is
/// extended under the floating sidebars), while plain SwiftUI layout sizes correctly on every macOS version.
struct PanelDivider: View {
    enum Axis { case vertical, horizontal }   // vertical line between columns / horizontal line between rows
    let axis: Axis
    /// Called with the drag distance since the last call (points; +right / +down).
    let onDrag: (CGFloat) -> Void
    @State private var last: CGFloat = 0
    @State private var hovering = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color(nsColor: .separatorColor))
                .frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil)
        }
        .frame(width: axis == .vertical ? 7 : nil, height: axis == .horizontal ? 7 : nil)
        .contentShape(Rectangle())
        .onHover { h in
            hovering = h
            if h { (axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { v in
                let t = axis == .vertical ? v.translation.width : v.translation.height
                onDrag(t - last); last = t
            }
            .onEnded { _ in last = 0 })
    }
}

/// Two views side by side with a draggable divider; one side has a remembered width, the other fills the rest.
struct SplitRow<Leading: View, Trailing: View>: View {
    enum Fixed { case leading, trailing }
    let fixed: Fixed
    let range: ClosedRange<Double>
    @AppStorage private var width: Double
    let leading: Leading
    let trailing: Trailing

    init(fixed: Fixed, key: String, width: Double, range: ClosedRange<Double>,
         @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.fixed = fixed; self.range = range
        _width = AppStorage(wrappedValue: width, key)
        self.leading = leading(); self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 0) {
            if fixed == .leading { leading.frame(width: width, alignment: .leading).clipped() } else { leading.frame(maxWidth: .infinity).clipped() }
            PanelDivider(axis: .vertical) { d in
                width = min(max(width + (fixed == .leading ? d : -d), range.lowerBound), range.upperBound)
            }
            if fixed == .trailing { trailing.frame(width: width, alignment: .leading).clipped() } else { trailing.frame(maxWidth: .infinity).clipped() }
        }
    }
}
