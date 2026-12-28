import SwiftUI
import AppKit
import MolCore
import MolAnalysis

/// The thermochemistry conditions last used, shared by the Thermo tab and the supporting information.
enum ThermoConditionsStore {
    static let key = "vibeview.thermo.conditions"
    static func load() -> ThermoConditions {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ThermoConditions.self, from: $0) } ?? ThermoConditions()
    }
    static func save(_ c: ThermoConditions) {
        if let d = try? JSONEncoder().encode(c) { UserDefaults.standard.set(d, forKey: key) }
    }
}

struct ThermoConditionsControls: View {
    @Binding var conditions: ThermoConditions
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Temperature").foregroundStyle(.secondary)
                field($conditions.temperature, "K", 1...10_000)
            }
            GridRow {
                Text("Standard state").foregroundStyle(.secondary)
                HStack {
                    Picker("", selection: $conditions.molar) { Text("Gas").tag(false); Text("1 mol/L").tag(true) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("An ideal gas at the pressure given, or a 1 mol/L solution (24.5 atm at 298 K)")
                    if !conditions.molar { field($conditions.pressure, "atm", 1e-6...1e6) }
                }
            }
            GridRow {
                Text("Frequency scale").foregroundStyle(.secondary)
                field($conditions.frequencyScale, "", 0.5...1.5)
            }
            GridRow {
                Text("Entropy").foregroundStyle(.secondary)
                Toggle("Quasi-RRHO (Grimme)", isOn: $conditions.quasiRRHO)
                    .help("Low frequencies turn smoothly into free rotors below about 100 cm⁻¹, so floppy modes don't blow up the entropy")
            }
        }
        .font(.callout)
    }

    private func field(_ v: Binding<Double>, _ unit: String, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 4) {
            TextField("", value: Binding(get: { v.wrappedValue }, set: { if $0.isFinite { v.wrappedValue = min(max($0, range.lowerBound), range.upperBound) } }),
                      format: .number.precision(.significantDigits(1...7)))
                .textFieldStyle(.roundedBorder).labelsHidden().multilineTextAlignment(.trailing).monospacedDigit().frame(width: 80)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary).fixedSize() }
        }
    }
}

extension EditorModel {
    /// The geometry the loaded calculation's energy and frequencies belong to, with the file's charge and multiplicity.
    var calculatedGeometry: Molecule {
        var m = result?.steps.last ?? molecule
        let i = result?.extras?.info
        m.charge = i?.charge ?? molecule.charge
        m.multiplicity = i?.multiplicity ?? molecule.multiplicity
        return m
    }
    /// A name for tables: the file's, or the structure's title.
    var tableName: String { fileURL?.deletingPathExtension().lastPathComponent ?? (molecule.title.isEmpty ? "Untitled" : molecule.title) }
}

/// Results ▸ Thermo: ZPE, H, S and G at any conditions, and Boltzmann populations of the conformers open in other windows.
struct ThermochemistryView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult
    @State private var conditions = ThermoConditionsStore.load()

    private struct Conformer: Identifiable { var id: UInt64; var name: String; var level: String?; var g: Double; var relative = 0.0; var population = 0.0 }

    var body: some View {
        let t = conditions.evaluate(result, geometry: editor.calculatedGeometry)
        ScrollView {
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    ThermoConditionsControls(conditions: $conditions)
                    if let t { values(t) }
                    else { Text("The file has no energy to add the corrections to.").foregroundStyle(.secondary) }
                }
                .frame(maxWidth: 380, alignment: .leading)
                populations
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: conditions) { _, c in ThermoConditionsStore.save(c) }
    }

    private func values(_ t: ThermoResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                row("E (electronic)", String(format: "%.6f Eh", t.electronicEnergy))
                row("E + ZPE", String(format: "%.6f Eh", t.sumZPE))
                row("H", String(format: "%.6f Eh", t.sumH))
                row("G", String(format: "%.6f Eh", t.sumG))
                row("ZPE", String(format: "%.2f kcal/mol", t.zeroPointEnergy * PhysConst.hartreeToKcalMol))
                row("T·S", String(format: "%.2f kcal/mol", t.temperature * t.entropy / 1000))
                row("S", String(format: "%.2f cal/(mol·K)", t.entropy))
            }
            Text("Symmetry number \(t.symmetryNumber); \(t.frequenciesUsed) of \(result.normalModes.count) frequencies used" + (t.frequenciesUsed < result.normalModes.count ? " (imaginary ones are left out)." : "."))
                .font(.caption).foregroundStyle(.secondary)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(editor.tableName)\n\(conditions.summary)\n" + [("E", t.electronicEnergy), ("E+ZPE", t.sumZPE), ("H", t.sumH), ("G", t.sumG)]
                    .map { "\($0.0)\t" + String(format: "%.6f", $0.1) }.joined(separator: "\n"), forType: .string)
            }
            .controlSize(.small)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow { Text(k).foregroundStyle(.secondary); Text(v).monospacedDigit().textSelection(.enabled) }.font(.callout)
    }

    /// Open windows with the same formula and charge.
    private var conformers: [Conformer] {
        let g0 = editor.calculatedGeometry
        var out: [Conformer] = EditorRegistry.live.compactMap { e in
            guard let r = e.result else { return nil }
            let g = e.calculatedGeometry
            guard g.formula == g0.formula, g.charge == g0.charge, let t = conditions.evaluate(r, geometry: g) else { return nil }
            return Conformer(id: UInt64(e.uid), name: e.tableName, level: r.extras?.info?.levelOfTheory, g: t.sumG)
        }
        for (k, p) in BoltzmannPopulations.compute(gibbs: out.map(\.g), temperature: conditions.temperature).enumerated() {
            out[k].relative = p.relative; out[k].population = p.population
        }
        return out.sorted { $0.g < $1.g }
    }

    private var populations: some View {
        let list = conformers
        return VStack(alignment: .leading, spacing: 6) {
            Text("Conformer populations").font(.headline)
            if list.count < 2 {
                Text("Open the frequency calculations of other conformers (same formula and charge) to see their relative free energies and Boltzmann populations here.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                    GridRow {
                        Text("Conformer"); Text("ΔG (kcal/mol)").gridColumnAlignment(.trailing); Text("Population").gridColumnAlignment(.trailing)
                    }.font(.caption).foregroundStyle(.secondary)
                    ForEach(list) { c in
                        GridRow {
                            Text(c.name).lineLimit(1).truncationMode(.middle).fontWeight(c.id == UInt64(editor.uid) ? .semibold : .regular)
                            Text(String(format: "%.2f", c.relative)).monospacedDigit()
                            Text(String(format: "%.1f %%", c.population * 100)).monospacedDigit()
                        }.font(.callout)
                    }
                }
                if Set(list.map { $0.level ?? "" }).count > 1 {
                    Label("These were computed at different levels of theory: their energies can't be compared.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(StatusColour.warning).fixedSize(horizontal: false, vertical: true)
                }
                Text("At \(String(format: "%g", conditions.temperature)) K, each window counted once; mirror images and symmetry-related copies aren't added.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: 260, maxWidth: 460, alignment: .leading)
    }
}
