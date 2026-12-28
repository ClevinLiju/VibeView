import SwiftUI
import MolAnalysis
import MolRender

/// What the cartoon's colours mean when they show values: the B factor scale or the confidence bands. Says so when the
/// structure has no values and Auto is used instead.
struct CartoonColourKey: View {
    @ObservedObject var editor: EditorModel

    var body: some View {
        let o = editor.renderOptions
        if let p = editor.renderer.protein {
            switch CartoonLayerBuilder.effectiveColoring(p, options: o) {
            case .confidence:
                VStack(alignment: .leading, spacing: 3) {
                    Text("Model confidence (pLDDT)").font(.caption)
                    ForEach(CartoonLayerBuilder.confidenceBands, id: \.label) { b in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(b.color.color).frame(width: 12, height: 12)
                            Text(b.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            case .bFactor:
                if let r = CartoonLayerBuilder.bFactorRange(p) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("B factor (Å²)").font(.caption)
                        LinearGradient(colors: stride(from: 0.0, through: 1, by: 0.125).map { CartoonLayerBuilder.bFactorColor($0, safe: o.colourSafe).color },
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(height: 10).clipShape(RoundedRectangle(cornerRadius: 3))
                        HStack { Text(String(format: "%.0f", r.lowerBound)); Spacer(); Text(String(format: "%.0f", r.upperBound)) }
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(format: "B factor from %.0f to %.0f square ångström", r.lowerBound, r.upperBound))
                }
            default:
                if o.cartoonColoring == .bFactor || o.cartoonColoring == .confidence {
                    Text("This structure has no B factors; Auto colours are shown.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
