import SwiftUI
import AppKit
import MolCore
import MolAnalysis

/// Averages of the spectra of conformers open in other windows. The choice is shared by every spectrum tab and window;
/// temperature, standard state, frequency scale and quasi-RRHO are those of the Thermo tab.
@MainActor
final class ConformerAveraging: ObservableObject {
    static let shared = ConformerAveraging()
    @Published var isOn = AppEnv.isSet("AVERAGE")
    @Published var basis: ConformerMean.Basis = .auto
    /// Windows (editor uid) taken out by the user.
    @Published var left: Set<Int> = []

    enum Outcome { case off, mean(ConformerMean, [EditorModel]), refused(String) }

    /// Open calculations of the same formula and charge that have this kind of spectrum.
    func candidates(_ editor: EditorModel, _ has: (CalculationResult) -> Bool) -> [EditorModel] {
        let g = editor.calculatedGeometry
        return EditorRegistry.live.filter { e in
            guard let r = e.result, has(r) else { return false }
            let o = e.calculatedGeometry
            return e === editor || (o.formula == g.formula && o.charge == g.charge)
        }
    }

    // The last answer: the rules compare every pair of structures, and views ask on each redraw.
    private var key = "", kept: Result<ConformerMean, any Error>?

    func outcome(_ editor: EditorModel, _ has: (CalculationResult) -> Bool) -> Outcome {
        guard isOn else { return .off }
        let all = candidates(editor, has)
        guard all.count >= 2 else { return .off }
        let members = all.filter { !left.contains($0.uid) }
        let others = EditorRegistry.live.filter { e in e.result != nil && !members.contains { $0 === e } }
        let c = ThermoConditionsStore.load()
        func mark(_ e: EditorModel) -> String {
            let r = e.result
            return "\(e.uid):\(r?.groundStateEnergy ?? 0):\(r?.normalModes.count ?? 0):\(r?.excitedStates.count ?? 0):\(r?.steps.count ?? 0):\(e.tableName)"
        }
        let k = members.map(mark).joined(separator: "|") + "||" + others.map(mark).joined(separator: "|") + "||\(basis.rawValue)|\(c)"
        if k != key || kept == nil {
            func source(_ e: EditorModel) -> ConformerMean.Source? {
                e.result.map { .init(id: e.uid, name: e.tableName, geometry: e.calculatedGeometry, result: $0) }
            }
            key = k
            kept = Result { try ConformerMean.resolve(members.compactMap(source), others: others.compactMap(source), basis: basis, conditions: c) }
        }
        switch kept! {
        case .success(let m): return .mean(m, members)
        case .failure(let e): return .refused((e as? ConformerMean.Refusal)?.description ?? e.localizedDescription)
        }
    }

    /// The mean, then the conformers by population.
    static func legend(_ m: ConformerMean) -> [SpectrumPlotData.Legend] {
        let rows = m.rows.sorted { $0.population > $1.population }
        func short(_ s: String) -> String { s.count > 30 ? s.prefix(14) + "…" + s.suffix(15) : s }
        return [.init(text: "Mean, by \(m.symbol) at \(String(format: "%g", m.temperature)) K", faint: false)]
            + rows.prefix(6).map { .init(text: String(format: "%.1f %%  ", 100 * $0.population) + short($0.name), faint: true) }
            + (rows.count > 6 ? [.init(text: "and \(rows.count - 6) more", faint: true)] : [])
    }

    /// Weighted mean of curves on the same x.
    static func mean(_ curves: [[SpecPoint]], _ weights: [Double]) -> [SpecPoint] {
        guard var out = curves.first, curves.allSatisfy({ $0.count == out.count }) else { return [] }
        for i in out.indices { out[i].y = zip(curves, weights).reduce(0) { $0 + $1.0[i].y * $1.1 } }
        return out
    }
}

/// "Average…" with its panel; hidden unless another conformer is open.
struct ConformerAverageButton: View {
    @ObservedObject var editor: EditorModel
    @ObservedObject private var averaging = ConformerAveraging.shared
    let has: (CalculationResult) -> Bool
    @State private var open = false

    var body: some View {
        let all = averaging.candidates(editor, has)
        Group {
            if all.count >= 2 {
                let outcome = averaging.outcome(editor, has)
                Button(title(outcome)) { open.toggle() }
                    .controlSize(.small)
                    .help("Boltzmann-weighted mean of the open outputs of this molecule, with the single conformers faintly behind it")
                    .popover(isPresented: $open, arrowEdge: .bottom) { panel(all, outcome) }
            }
        }
        // Conformers opened or closed since the tab was drawn.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in if !open { averaging.objectWillChange.send() } }
    }

    private func title(_ o: ConformerAveraging.Outcome) -> String {
        switch o { case .off: "Average…"; case .mean(let m, _): "Mean of \(m.rows.count)"; case .refused: "Not Averaged" }
    }

    private func panel(_ all: [EditorModel], _ outcome: ConformerAveraging.Outcome) -> some View {
        var mean: ConformerMean?, refusal: String?
        switch outcome { case .mean(let m, _): mean = m; case .refused(let s): refusal = s; case .off: break }
        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Average the open conformers", isOn: $averaging.isOn).font(.headline)
            Picker("Weights from", selection: $averaging.basis) { ForEach(ConformerMean.Basis.allCases) { Text($0.title).tag($0) } }
                .fixedSize()
                .help("G needs frequencies: in the same output, or in another open one with the same geometry")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Conformer"); Text("Δ\(mean?.symbol ?? "G") (kcal/mol)").gridColumnAlignment(.trailing); Text("Population").gridColumnAlignment(.trailing)
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(all, id: \.uid) { e in
                    let row = mean?.rows.first { $0.id == e.uid }
                    GridRow {
                        Toggle(isOn: Binding(get: { !averaging.left.contains(e.uid) }, set: { on in if on { averaging.left.remove(e.uid) } else { averaging.left.insert(e.uid) } })) {
                            Text(e.tableName).lineLimit(1).truncationMode(.middle).fontWeight(e === editor ? .semibold : .regular).frame(maxWidth: 220, alignment: .leading)
                        }
                        Text(row.map { String(format: "%.2f", $0.relativeKcal) } ?? "–").monospacedDigit()
                        Text(row.map { String(format: "%.1f %%", 100 * $0.population) } ?? "–").monospacedDigit()
                    }
                    .help(row.map { r in [String(format: "%@ = %.6f Eh", mean?.symbol ?? "", r.energy), r.level, r.energyFrom.map { "energy from \($0)" }].compactMap { $0 }.joined(separator: "\n") } ?? e.tableName)
                }
            }
            .font(.callout)
            if let refusal { Label("Not averaged: \(refusal).", systemImage: "exclamationmark.triangle.fill").foregroundStyle(StatusColour.warning).font(.callout) }
            ForEach(mean?.notes ?? [], id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            Text(ThermoConditionsStore.load().summary + ". Change these in the Thermo tab.").font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(14).frame(width: 420, alignment: .leading)
    }
}

/// Says why a spectrum that should be a mean is of one conformer alone.
struct AverageRefusal: View {
    let outcome: ConformerAveraging.Outcome
    var body: some View {
        if case .refused(let why) = outcome {
            Label("Not averaged: \(why). This is the spectrum of this file alone.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(StatusColour.warning).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
