import SwiftUI
import AppKit
import simd
import MolCore

/// Observable hover state for SwiftUI. `MoleculeRenderer.hoverTooltipModel` keeps it current.
@MainActor public final class HoverTooltipModel: ObservableObject {
    @Published public private(set) var tooltip: HoverTooltip = .empty
    /// Pointer location in view coordinates (AppKit, origin bottom-left).
    @Published public private(set) var location: CGPoint = .zero
    @Published public private(set) var visible = false
    /// Delay before a tooltip appears on a new target (s). Moving between targets while visible is instant.
    public var showDelay: TimeInterval = 0.06
    private var pending: DispatchWorkItem?
    public init() {}

    func update(_ t: HoverTooltip, at p: CGPoint?) {
        pending?.cancel(); pending = nil
        guard !t.isEmpty, let p else { visible = false; tooltip = .empty; return }
        // Location only changes with the target, so the bubble doesn't jitter under the pointer.
        if visible || showDelay <= 0 { tooltip = t; location = p; visible = true; return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.tooltip = t; self?.location = p; self?.visible = true }
        }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + showDelay, execute: w)
    }
}

/// Styled hover tooltip bubble. Use `HoverTooltipOverlay(renderer:)` over `MoleculeSceneView`, or this
/// view directly with a `HoverTooltip`.
public struct HoverTooltipView: View {
    public var tooltip: HoverTooltip
    public init(tooltip: HoverTooltip) { self.tooltip = tooltip }
    public var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(Color(nsColor: tooltip.accent.nsColor)).frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 0.5))
                Text(tooltip.title).font(.system(size: 12, weight: .semibold, design: .rounded))
                Text(tooltip.subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !tooltip.rows.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 1) {
                    ForEach(Array(tooltip.rows.enumerated()), id: \.offset) { _, r in
                        GridRow {
                            Text(r.label).font(.system(size: 10.5)).foregroundStyle(.secondary)
                            Text(r.value).font(.system(size: 10.5, design: .monospaced))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
        .fixedSize()
    }
}

/// Drop-in overlay: `ZStack { MoleculeSceneView(renderer: r); HoverTooltipOverlay(renderer: r) }`.
/// Hit-testing is disabled, so it never steals mouse events from the 3D view.
public struct HoverTooltipOverlay: View {
    @ObservedObject var model: HoverTooltipModel
    public init(renderer: MoleculeRenderer) { model = renderer.hoverTooltipModel }
    public init(model: HoverTooltipModel) { self.model = model }
    public var body: some View {
        GeometryReader { geo in
            if model.visible {
                let p = model.location
                // AppKit (bottom-left) -> SwiftUI (top-left); offset right/below the pointer, flip near edges.
                let x = p.x + 14 > geo.size.width - 180 ? p.x - 14 : p.x + 14
                let y = geo.size.height - p.y + 16
                HoverTooltipView(tooltip: model.tooltip)
                    .alignmentGuide(.leading) { d in x + 14 > geo.size.width - 180 ? d.width - x + 0 : -x }
                    .alignmentGuide(.top) { d in y + d.height > geo.size.height ? -(y - 32 - d.height) : -y }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.08), value: model.visible)
    }
}
