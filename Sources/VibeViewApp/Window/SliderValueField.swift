import SwiftUI

/// The number beside a slider, editable: type a value and press Return (or click away) to set it exactly.
/// Shows `value × scale` (scale 100 for percentages) with `format`, clamps what is typed to `range` (in `value`
/// units) and accepts a trailing unit or %, and a decimal comma.
struct SliderValueField: View {
    @Binding var value: Double
    var format: String = "%.3f"
    var range: ClosedRange<Double>? = nil
    var scale: Double = 1
    var suffix: String = ""
    var width: CGFloat = 56
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .font(.caption.monospacedDigit())
            .multilineTextAlignment(.trailing)
            .frame(width: width)
            .focused($focused)
            .onSubmit(commit)
            .onChange(of: focused) { _, f in if !f { commit() } }
            .onChange(of: value) { _, _ in if !focused { sync() } }
            .onAppear(perform: sync)
            .help("Type a value and press Return")
    }

    private func sync() {
        let s = String(format: format, value * scale)
        text = suffix.isEmpty ? s : "\(s) \(suffix)"
    }

    private func commit() {
        if let v = Self.parse(text, scale: scale) {
            value = range.map { min(max(v, $0.lowerBound), $0.upperBound) } ?? v
        }
        sync()
    }

    /// The number in `text` (leading sign, digits, one decimal point or comma, optional exponent) divided by `scale`.
    static func parse(_ text: String, scale: Double = 1) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let r = t.range(of: #"^[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?"#, options: .regularExpression),
              let v = Double(t[r]), v.isFinite else { return nil }
        return v / scale
    }
}
