import SwiftUI
import AppKit
import MolCore
import MolIO
import MolAnalysis

// Summary ▸ Wavefunction: electron counts, frontier orbitals, atomic charges (Mulliken, Löwdin, Becke; spin
// populations for open shells), Mayer / Wiberg bond orders and the dipole computed from the density matrix. Runs
// once per wavefunction in the background (status bar progress) and is kept per window.

extension EditorModel {
    /// Starts the analysis of the current wavefunction unless it is done or running.
    func analyseWavefunction() {
        guard let wf = wavefunction, wavefunctionAnalysis == nil, !wavefunctionAnalysisRunning else { return }
        wavefunctionAnalysisRunning = true
        let prog = beginActivity("Analysing the wavefunction…", key: "wfnanalysis")
        prog.begin(5)
        let charge = molecule.charge
        Task.detached(priority: .userInitiated) {
            let a = WavefunctionAnalysis.compute(wf, options: .init(molecularCharge: charge),
                                                 progress: { _ in prog.step() }, isCancelled: { prog.isCancelled })
            await MainActor.run {
                self.endActivity(prog)
                self.wavefunctionAnalysisRunning = false
                guard self.wavefunction == wf else { return }
                self.wavefunctionAnalysis = a
            }
        }
    }

    /// Molecule atom index for each wavefunction nucleus (nil where none corresponds): by index when the elements
    /// agree, else the nearest atom of the same element.
    func wavefunctionAtomMap(_ a: WavefunctionAnalysis) -> [Int?] {
        let m = displayedMolecule
        if m.atoms.count == a.atomCount, zip(m.atoms, a.atomicNumbers).allSatisfy({ $0.atomicNumber == $1 }) {
            return Array(0..<a.atomCount)
        }
        guard let wf = wavefunction else { return Array(repeating: nil, count: a.atomCount) }
        let pos = WavefunctionSurfaces.atomPositions(wf)
        var used = Set<Int>()
        return (0..<a.atomCount).map { k in
            guard k < pos.count else { return nil }
            let best = m.atoms.indices.filter { m.atoms[$0].atomicNumber == a.atomicNumbers[k] && !used.contains($0) }
                .min { VecMath.distance(m.atoms[$0].position, pos[k]) < VecMath.distance(m.atoms[$1].position, pos[k]) }
            guard let b = best, VecMath.distance(m.atoms[b].position, pos[k]) < 0.3 else { return nil }
            used.insert(b)
            return b
        }
    }

    /// Adds the computed charges to the result's charge schemes ("Mulliken (wavefunction)", "Löwdin (wavefunction)",
    /// "Becke") so they can colour and label the atoms, and shows `scheme`.
    func useWavefunctionCharges(_ scheme: WavefunctionAnalysis.ChargeScheme) {
        guard let a = wavefunctionAnalysis else { return }
        let map = wavefunctionAtomMap(a)
        let n = displayedMolecule.atoms.count
        guard map.compactMap({ $0 }).count == n else { statusMessage = "The wavefunction's atoms don't match the structure."; return }
        var r = result ?? CalculationResult()
        var x = r.extrasOrEmpty
        var charges = x.charges ?? [:]
        for (s, q) in a.charges {
            var v = [Double](repeating: 0, count: n)
            for (k, i) in map.enumerated() { if let i, k < q.count { v[i] = q[k] } }
            charges[Self.wavefunctionSchemeName(s)] = v
        }
        x.charges = charges
        r.extrasOrEmpty = x
        result = r
        showCharges(Self.wavefunctionSchemeName(scheme))
    }

    static func wavefunctionSchemeName(_ s: WavefunctionAnalysis.ChargeScheme) -> String {
        s == .becke ? "Becke" : "\(s.title) (wavefunction)"
    }
}

struct WavefunctionSection: View {
    @ObservedObject var editor: EditorModel
    @State private var wiberg = false
    @State private var showAllBonds = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Wavefunction").font(.headline)
                Spacer()
                if editor.wavefunctionAnalysisRunning { ProgressView().controlSize(.mini) }
            }
            if let a = editor.wavefunctionAnalysis {
                content(a)
            } else if editor.wavefunctionAnalysisRunning {
                Text("Computing populations, bond orders and the dipole…").font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Analyse Wavefunction") { editor.analyseWavefunction() }
                    .help("Atomic charges, spin populations, bond orders and the dipole from the orbitals")
            }
        }
        .onAppear { editor.analyseWavefunction() }
    }

    @ViewBuilder private func content(_ a: WavefunctionAnalysis) -> some View {
        let map = editor.wavefunctionAtomMap(a)
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            row("Basis", "\(a.basisFunctionCount) functions · \(a.shellCount) shells · \(a.primitiveCount) primitives · \(a.pureFunctions ? "spherical" : "Cartesian")")
            row("Electrons", "\(a.electronCount) (\(a.alphaElectrons) α, \(a.betaElectrons) β)" + (a.isUnrestricted ? " · unrestricted" : ""))
            row("Tr(PS)", String(format: "%.4f", a.electronsFromDensity))
            if let n = a.integratedElectrons { row("∫ρ", String(format: "%.4f (numerical)", n)) }
            if let s2 = a.spinContamination { row("⟨S²⟩", String(format: "%.4f", s2)) }
            ForEach(Array(a.frontier.enumerated()), id: \.offset) { _, f in
                if let h = f.homo, let l = f.lumo {
                    row("HOMO–LUMO \(f.label)", String(format: "%.3f / %.3f eV · gap %.3f eV", h * 27.211386, l * 27.211386, (l - h) * 27.211386))
                }
            }
            let d = a.dipoleDebye
            row("Dipole", String(format: "%.3f D  (%.3f, %.3f, %.3f)", (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot(), d.x, d.y, d.z))
            if a.maxNormalizationError > 1e-3 {
                row("Note", String(format: "basis normalisation off by up to %.1e", a.maxNormalizationError))
            }
        }
        .font(.callout)
        chargeTable(a, map)
        bondTable(a, map)
    }

    // MARK: Charges

    private var schemes: [WavefunctionAnalysis.ChargeScheme] {
        WavefunctionAnalysis.ChargeScheme.allCases.filter { editor.wavefunctionAnalysis?.charges[$0] != nil }
    }

    @ViewBuilder private func chargeTable(_ a: WavefunctionAnalysis, _ map: [Int?]) -> some View {
        let open = !a.spinPopulations.isEmpty
        HStack {
            Text("Atomic charges").font(.subheadline.weight(.semibold))
            Spacer()
            Menu("Colour Atoms By") {
                ForEach(schemes, id: \.self) { s in Button(s.title) { editor.useWavefunctionCharges(s) } }
            }
            .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
            .help("Colour (and label) the atoms by these charges; they're added to Inspector ▸ Charges")
            Button("Copy") { copyCharges(a, map) }.buttonStyle(.borderless).controlSize(.small)
        }
        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 2) {
            GridRow {
                Text("Atom").gridColumnAlignment(.leading)
                ForEach(schemes, id: \.self) { Text($0.title) }
                if open { ForEach(schemes, id: \.self) { Text("spin \($0.title)") } }
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(0..<a.atomCount, id: \.self) { k in
                GridRow {
                    Text(atomName(a, k, map)).gridColumnAlignment(.leading)
                    ForEach(schemes, id: \.self) { s in Text(fmt(a.charges[s], k)) }
                    if open { ForEach(schemes, id: \.self) { s in Text(fmt(a.spinPopulations[s], k)).foregroundStyle(.secondary) } }
                }
                .font(.caption.monospacedDigit())
                .contentShape(Rectangle())
                .onTapGesture { if let i = map[k] { editor.selection = [i] } }
            }
        }
        .textSelection(.enabled)
    }

    // MARK: Bond orders

    @ViewBuilder private func bondTable(_ a: WavefunctionAnalysis, _ map: [Int?]) -> some View {
        let all = a.bondedPairs(threshold: 0.1).map { (a: $0.0, b: $0.1, o: a.bondOrder($0.0, $0.1, wiberg: wiberg)) }
            .sorted { $0.o > $1.o }
        let pairs = showAllBonds ? all : Array(all.prefix(40))
        HStack {
            Text("Bond orders").font(.subheadline.weight(.semibold))
            Picker("", selection: $wiberg) { Text("Mayer").tag(false); Text("Wiberg").tag(true) }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                .help("Mayer bond order (Mulliken-like partition) or Wiberg bond index in the Löwdin basis")
            Spacer()
            Button("Copy") { copyBonds(a, map) }.buttonStyle(.borderless).controlSize(.small)
        }
        if all.isEmpty {
            Text("No bond order above 0.1.").font(.caption).foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, p in
                    GridRow {
                        Text("\(atomName(a, p.a, map))–\(atomName(a, p.b, map))")
                        Text(String(format: "%.3f", p.o)).monospacedDigit()
                    }
                    .font(.caption)
                    .contentShape(Rectangle())
                    .onTapGesture { editor.selection = Set([map[p.a], map[p.b]].compactMap { $0 }) }
                }
            }
            if all.count > 40 {
                Button(showAllBonds ? "Show fewer" : "Show all \(all.count)") { showAllBonds.toggle() }
                    .buttonStyle(.borderless).controlSize(.small)
            }
        }
    }

    // MARK: Helpers

    private func atomName(_ a: WavefunctionAnalysis, _ k: Int, _ map: [Int?]) -> String {
        "\(Elements.symbol(a.atomicNumbers[k]))\((map[k] ?? k) + 1)"
    }
    private func fmt(_ q: [Double]?, _ k: Int) -> String {
        guard let q, k < q.count else { return "–" }
        return String(format: "%+.4f", q[k])
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(v).textSelection(.enabled).monospacedDigit()
        }
    }

    private func copyCharges(_ a: WavefunctionAnalysis, _ map: [Int?]) {
        var head = ["Atom"] + schemes.map(\.title)
        if !a.spinPopulations.isEmpty { head += schemes.map { "Spin \($0.title)" } }
        var out = head.joined(separator: "\t") + "\n"
        for k in 0..<a.atomCount {
            var cols = [atomName(a, k, map)] + schemes.map { fmt(a.charges[$0], k) }
            if !a.spinPopulations.isEmpty { cols += schemes.map { fmt(a.spinPopulations[$0], k) } }
            out += cols.joined(separator: "\t") + "\n"
        }
        copy(out)
    }

    private func copyBonds(_ a: WavefunctionAnalysis, _ map: [Int?]) {
        var out = "Bond\tMayer\tWiberg\n"
        for (i, j) in a.bondedPairs(threshold: 0.1) {
            out += "\(atomName(a, i, map))-\(atomName(a, j, map))\t" + String(format: "%.4f\t%.4f\n", a.bondOrder(i, j), a.bondOrder(i, j, wiberg: true))
        }
        copy(out)
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        editor.statusMessage = "Copied"
    }
}
