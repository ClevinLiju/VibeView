import SwiftUI
import MolCore

/// Always-present overview of a result.
struct SummaryView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    var body: some View {
        if editor.wavefunction != nil {
            // The wavefunction analysis beside the overview when the panel is wide, below it otherwise.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView { overview.padding(12) }.frame(minWidth: 420, maxWidth: 560)
                    Divider()
                    ScrollView { WavefunctionSection(editor: editor).padding(12).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(minWidth: 380)
                }
                ScrollView {
                    overview.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    Divider().padding(.horizontal, 12)
                    WavefunctionSection(editor: editor).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            ScrollView { overview.padding(12).frame(maxWidth: .infinity, alignment: .leading) }
        }
    }

    private var overview: some View {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                let setup = CalculationInfoRows(result: result).rows
                if !setup.isEmpty {
                    ForEach(Array(setup.enumerated()), id: \.offset) { _, r in row(r.0, r.1) }
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                row(result.program == "orca" ? "Keywords" : "Route", result.routeSection.isEmpty ? "–" : result.routeSection)
                row("Termination") {
                    TerminationBadge(normal: result.normalTermination)
                }
                if let e = result.energies.last {
                    row("Final energy", String(format: "%.8f Ha", e))
                    row("", String(format: "%.2f kcal/mol", e * SpectrumMath.hartreeToKcal))
                }
                if let d = result.dipole {
                    row("Dipole", String(format: "%.3f D", (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot()))
                }
                row("Steps", "\(max(result.steps.count, result.energies.count))")
                row("Normal modes", "\(result.normalModes.count)")
                row("Orbitals", "\(result.orbitals.count)")
                row("Excited states", "\(result.excitedStates.count)")
            }
    }

    private func row(_ k: String, _ v: String) -> some View {
        row(k) { Text(v).textSelection(.enabled).monospacedDigit() }
    }

    private func row<V: View>(_ k: String, @ViewBuilder _ v: () -> V) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            v()
        }
    }
}

struct TerminationBadge: View {
    let normal: Bool
    var body: some View {
        Label(normal ? "Normal termination" : "Not terminated normally",
              systemImage: normal ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(normal ? StatusColour.good : StatusColour.warning)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background((normal ? StatusColour.good : StatusColour.warning).opacity(0.12), in: Capsule())
    }
}
