import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolIO
import MolAnalysis

/// NMR tab: chemical shifts δ = σ_ref − σ from computed shieldings. Nucleus picker, reference (computed tables per
/// level, generic values, a typed σ_ref or the mean σ of a reference calculation opened from a file), equivalent-
/// nuclei averaging, Lorentzian lines, first-order multiplets from J couplings, the spectrum (ppm decreasing to the
/// right; click a peak to select its nuclei) and the signal table. The science is in MolAnalysis/NMRShifts.swift.
struct NMRView: View {
    @ObservedObject var editor: EditorModel
    let result: CalculationResult

    @AppStorage("vibeview.nmr.fwhm") private var fwhm = 2.0
    @AppStorage("vibeview.nmr.fwhmInHz") private var fwhmInHz = true
    @AppStorage("vibeview.nmr.protonMHz") private var protonMHz = 400.0
    @AppStorage("vibeview.nmr.equivalence") private var equivalenceRaw = NMREquivalence.topological.rawValue
    @AppStorage("vibeview.nmr.multiplets") private var multiplets = true
    @State private var element = 0
    @State private var referenceID = ""
    /// σ_ref typed by the user, per element; overrides the chosen set.
    @State private var typed: [Int: Double] = [:]
    @State private var typedText = ""
    @State private var selectedSignal: Int?
    @AppStorage("vibeview.nmr.names") private var showsNames = true
    @AppStorage("vibeview.nmr.integrals") private var showsIntegrals = true
    /// Visible part of the spectrum (ppm); nil = the whole range.
    @State private var window: ClosedRange<Double>?
    @ObservedObject private var averaging = ConformerAveraging.shared
    /// Reference sets opened from files during this session (shared by every window).
    @MainActor static var loadedReferences: [NMRReferenceSet] = []
    @State private var loadedCount = 0

    /// The file's own shieldings, or the mean over the open conformers: they interconvert faster than the NMR time scale, so
    /// every nucleus has one mean shift and one mean J per partner.
    private var nmr: NMRData { average.mean ?? result.nmr ?? NMRData() }
    private var average: (mean: NMRData?, outcome: ConformerAveraging.Outcome) {
        let o = averaging.outcome(editor, Self.has)
        guard case .mean(let m, let editors) = o else { return (nil, o) }
        guard let own = editor.result?.nmr, let geometry = result.steps.last else { return (nil, .refused("this file has no geometry")) }
        for e in editors where e !== editor {
            guard let g = e.result?.steps.last, ConformerEnsemble.sameAtomOrder(geometry, g), e.result?.nmr?.shieldings.count == own.shieldings.count else {
                return (nil, .refused("\(e.tableName) has its atoms in another order, and shifts are averaged nucleus by nucleus"))
            }
        }
        guard let mean = ConformerEnsemble.average(editors.compactMap { $0.result?.nmr }, weights: m.weights) else {
            return (nil, .refused("the files have different nuclei"))
        }
        return (mean, o)
    }
    private static func has(_ r: CalculationResult) -> Bool { !(r.nmr?.shieldings.isEmpty ?? true) }
    private var elements: [Int] { nmr.elements }
    private var z: Int { elements.contains(element) ? element : (elements.contains(1) ? 1 : elements.first ?? 1) }
    private var isotope: NMRIsotope { NMRIsotope.forElement(z) }
    private var equivalence: NMREquivalence { NMREquivalence(rawValue: equivalenceRaw) ?? .topological }
    private var referenceSets: [NMRReferenceSet] { _ = loadedCount; return NMRReferenceSet.builtIn + Self.loadedReferences }
    private var reference: NMRReferenceSet {
        referenceSets.first { $0.id == referenceID } ?? NMRReferenceSet.bestMatch(levelOfTheory: nmr.levelOfTheory)
    }
    private var referenceValues: [Int: Double] { reference.values.merging(typed) { _, t in t } }
    /// The geometry the shieldings belong to: the last step when its atoms match.
    private var molecule: Molecule? {
        let m = result.steps.last ?? editor.molecule
        return nmr.shieldings.allSatisfy({ $0.atomIndex < m.atoms.count && m.atoms[$0.atomIndex].atomicNumber == $0.element }) ? m : nil
    }
    private var atomsMatch: Bool {
        let m = editor.displayedMolecule
        return nmr.shieldings.allSatisfy { $0.atomIndex < m.atoms.count && m.atoms[$0.atomIndex].atomicNumber == $0.element }
    }
    private var nucleusMHz: Double { isotope.frequencyMHz(protonMHz: protonMHz) }
    private var fwhmPPM: Double { fwhmInHz ? fwhm / max(nucleusMHz, 1) : fwhm }
    private var table: NMRShiftTable { shifts(nmr) }
    private func shifts(_ n: NMRData) -> NMRShiftTable {
        NMRShiftTable(shieldings: n.shieldings, molecule: molecule, reference: referenceValues, equivalence: equivalence)
    }
    private func patterns(_ t: NMRShiftTable, _ n: NMRData, element: Int) -> [NMRMultiplet] {
        NMRSpectrum.multiplets(t, element: element, couplings: multiplets ? n.couplings : [], protonMHz: protonMHz, molecule: molecule)
    }

    var body: some View {
        let average = average, data = average.mean ?? result.nmr ?? NMRData()
        let t = shifts(data)
        let m = patterns(t, data, element: z)
        let plot = plotData(t, m, average.outcome)
        VStack(alignment: .leading, spacing: 8) {
            controls
            note(t, m, data, plot)
            AverageRefusal(outcome: average.outcome)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    spectrum(t, plot).frame(minWidth: 320)
                    signalTable(t, m).frame(width: 380)
                }
                VStack(spacing: 8) {
                    spectrum(t, plot).frame(minHeight: 140)
                    signalTable(t, m).frame(minHeight: 120)
                }
            }
        }
        .padding(10)
        .onAppear {
            if !elements.contains(element) { element = z }
            if referenceID.isEmpty { referenceID = NMRReferenceSet.bestMatch(levelOfTheory: nmr.levelOfTheory).id }
            typedText = typed[z].map { String(format: "%.3f", $0) } ?? ""
        }
        .onChange(of: element) { _, e in typedText = typed[e].map { String(format: "%.3f", $0) } ?? ""; selectedSignal = nil; window = nil }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if elements.count > 1 {
                    Picker("Nucleus", selection: $element) {
                        ForEach(elements, id: \.self) { Text(NMRIsotope.forElement($0).label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                } else {
                    Text(isotope.label + " NMR").font(.headline)
                }
                Picker("Reference", selection: $referenceID) {
                    ForEach(referenceSets) { Text($0.title).tag($0.id) }
                }
                .fixedSize().help(reference.note)
                Button("From File…") { loadReference() }
                    .help("Open the output of the reference compound (e.g. TMS) computed at the same level: its mean shielding per element becomes σ_ref")
                HStack(spacing: 3) {
                    Text("σ_ref").foregroundStyle(.secondary)
                    TextField(referenceValues[z].map { String(format: "%.3f", $0) } ?? "–", text: $typedText)
                        .frame(width: 70).textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let v = Double(typedText.replacingOccurrences(of: ",", with: "."))
                            typed[z] = v
                            if v == nil { typedText = "" }
                        }
                        .help("Type your own reference shielding for \(isotope.label) (ppm); clear it to use the chosen set")
                }
                Spacer(minLength: 0)
                ConformerAverageButton(editor: editor, has: Self.has)
            }
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    Text("Width").foregroundStyle(.secondary).fixedSize()
                    TextField("", value: $fwhm, format: .number.precision(.fractionLength(0...3))).frame(width: 52).textFieldStyle(.roundedBorder)
                    Picker("", selection: Binding(get: { fwhmInHz }, set: { inHz in
                        let ppm = fwhmPPM
                        fwhmInHz = inHz
                        fwhm = inHz ? (ppm * max(nucleusMHz, 1) * 1000).rounded() / 1000 : (ppm * 1000).rounded() / 1000
                    })) { Text("Hz").tag(true); Text("ppm").tag(false) }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                .help("Lorentzian full width at half maximum")
                Picker("Equivalent nuclei", selection: $equivalenceRaw) {
                    ForEach(NMREquivalence.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                .fixedSize()
                .help("Average the shieldings of nuclei that exchange or are equivalent by symmetry: rotating methyl groups, or all constitutionally equivalent atoms")
                if !nmr.couplings.isEmpty {
                    Toggle("Multiplets", isOn: $multiplets)
                        .help("Split signals by the computed J couplings to ¹H, ¹⁹F and ³¹P, first order: right when the shifts are much further apart than J. Roofing and other second-order effects aren't shown. ¹³C and other nuclei are drawn decoupled from ¹H")
                    if multiplets {
                        Toggle("Names", isOn: $showsNames).help("Write the pattern and its couplings over the peaks")
                    }
                    HStack(spacing: 3) {
                        TextField("", value: $protonMHz, format: .number.precision(.fractionLength(0))).frame(width: 50).textFieldStyle(.roundedBorder)
                        Text("MHz").foregroundStyle(.secondary).fixedSize()
                    }
                    .help("Spectrometer ¹H frequency, which sets how wide the multiplets are in ppm")
                }
                if z == 1 {
                    Toggle("Integrals", isOn: $showsIntegrals).fixedSize().help("Integral steps and the number of protons under each group of peaks")
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
        }
        .controlSize(.small)
    }

    private func note(_ t: NMRShiftTable, _ m: [NMRMultiplet], _ data: NMRData, _ plot: SpectrumPlotData) -> some View {
        let strong = multiplets && !data.couplings.isEmpty ? NMRSpectrum.stronglyCoupled(m, in: t, element: z, protonMHz: protonMHz) : []
        func name(_ k: Int) -> String { t.signals[k].atoms.map { "\(Elements.symbol(t.signals[k].element))\($0 + 1)" }.joined(separator: ",") }
        return HStack {
            Group {
                if let v = referenceValues[z] {
                    Text("δ = σ_ref − σ, σ_ref(\(isotope.label)\(isotope.referenceCompound.isEmpty ? "" : ", " + isotope.referenceCompound)) = \(String(format: "%.3f", v)) ppm\(typed[z] != nil ? " (typed)" : "")")
                } else {
                    Text("No reference for \(isotope.label): type σ_ref or open a reference calculation.").foregroundStyle(.orange)
                }
            }
            if let lot = nmr.levelOfTheory { Text("· shieldings at \(lot)") }
            if !strong.isEmpty {
                Text("· first order only (\(strong.count) pair\(strong.count == 1 ? "" : "s") with Δν < 10 J)").foregroundStyle(StatusColour.warning)
                    .help(strong.map { "\(name($0.a)) and \(name($0.b)): Δν/J = \(String(format: "%.1f", $0.ratio))" }.joined(separator: "\n"))
            }
            Spacer()
            Button(labelsOn ? "Hide Labels" : "Show δ as Labels") { toggleLabels() }
                .disabled(!atomsMatch)
                .help("Label every nucleus with its chemical shift in the 3D view")
            SpectrumPlotTools(editor: editor, data: plot, window: $window, kind: "nmr_\(isotope.label)")
            Button("Copy") { copyTable() }.help("Copy the shift table (tab-separated)")
            Button("Save Table…") { exportCSV() }.help("Save the shift table (CSV)")
        }
        .font(.caption).foregroundStyle(.secondary).controlSize(.small).buttonStyle(.borderless)
    }

    // MARK: Spectrum

    private func plotData(_ t: NMRShiftTable, _ m: [NMRMultiplet], _ outcome: ConformerAveraging.Outcome) -> SpectrumPlotData {
        let lines = m.flatMap(\.lines)
        var singles: [(name: String, lines: [NMRLine])] = []
        var d = SpectrumPlotData(xName: "δ (ppm)", yName: "Intensity", full: NMRSpectrum.defaultRange(element: z, lines: lines), reversed: true)
        if average.mean != nil, case .mean(let mean, let editors) = outcome {
            singles = editors.compactMap { e in
                e.result?.nmr.map { n in (e.tableName, patterns(shifts(n), n, element: z).flatMap(\.lines)) }
            }
            d.legend = ConformerAveraging.legend(mean)
        }
        let width = max(fwhmPPM, 1e-4)
        let x = NMRSpectrum.positions([lines] + singles.map(\.lines), fwhm: width, range: d.full)
        let sum = NMRSpectrum.curve(lines, fwhm: width, at: x), top = max(sum.max() ?? 1, 1e-9)
        func points(_ y: [Double]) -> [SpecPoint] { zip(x, y).map { SpecPoint(x: $0, y: $1 / top) } }
        d.curve = lines.isEmpty ? [] : points(sum)
        d.behind = singles.map { .init(name: $0.name, points: points(NMRSpectrum.curve($0.lines, fwhm: width, at: x))) }
        d.sticks = t.signals.indices.compactMap { k in
            guard t.signals[k].element == z, let delta = t.signals[k].delta else { return nil }
            return PlotStick(x: delta, height: Double(t.signals[k].count), index: k, label: atomNames(t.signals[k]))
        }
        d.sticksBelow = true; d.showsYAxis = false
        d.format = { String(format: "%.2f ppm", $0) }
        if multiplets, showsNames, m.contains(where: { !$0.splittings.isEmpty }) {
            d.labels = m.compactMap { p in t.signals[p.signal].delta.map { .init(x: $0, text: p.label) } }.sorted { $0.x > $1.x }
        }
        if z == 1, showsIntegrals {
            let shown = SpectrumPlot.visible(window, in: d.full)
            d.integrals = NMRSpectrum.integrals(lines, fwhm: width, pad: max(12 * width, (shown.upperBound - shown.lowerBound) * 0.008))
                .map { .init(points: $0.steps.map { SpecPoint(x: $0.x, y: $0.y) }, text: "\($0.count)H") }
        }
        return d
    }

    private func atomNames(_ s: NMRSignal) -> String { s.atoms.map { "\(Elements.symbol(s.element))\($0 + 1)" }.joined(separator: ", ") }

    @ViewBuilder private func spectrum(_ t: NMRShiftTable, _ data: SpectrumPlotData) -> some View {
        if data.curve.isEmpty {
            Text(referenceValues[z] == nil ? "Choose a reference to see the spectrum." : "No \(isotope.label) nuclei.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SpectrumPlot(data: data, window: $window, selected: selectedSignal) { pick($0.index, t) }
        }
    }

    // MARK: Table

    private func signalTable(_ t: NMRShiftTable, _ m: [NMRMultiplet]) -> some View {
        let rows = t.signals.indices.filter { t.signals[$0].element == z }
            .sorted { (t.signals[$0].delta ?? -.infinity) > (t.signals[$1].delta ?? -.infinity) }
        return List(selection: Binding(get: { selectedSignal }, set: { if let k = $0 { pick(k, t) } else { selectedSignal = nil } })) {
            HStack {
                Text("δ (ppm)").frame(width: 62, alignment: .trailing)
                Text("σ").frame(width: 62, alignment: .trailing)
                Text("n").frame(width: 22, alignment: .trailing)
                Text("Atoms").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text("Pattern, J (Hz)").frame(width: 112, alignment: .leading)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(rows, id: \.self) { k in
                let s = t.signals[k]
                HStack {
                    Text(s.delta.map { String(format: "%.2f", $0) } ?? "–").frame(width: 62, alignment: .trailing)
                    Text(String(format: "%.2f", s.sigma)).frame(width: 62, alignment: .trailing).foregroundStyle(.secondary)
                    Text("\(s.count)").frame(width: 22, alignment: .trailing)
                    Text(atomNames(s)).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                    let label = pattern(k, m)
                    Text(label.replacingOccurrences(of: ", J = ", with: "  ").replacingOccurrences(of: " Hz", with: "")).lineLimit(1).frame(width: 112, alignment: .leading).help(label)
                }
                .font(.caption.monospacedDigit())
                .tag(k)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }

    // MARK: Actions

    /// "dt, J = 15.7, 6.9 Hz"; empty without couplings.
    private func pattern(_ signal: Int, _ m: [NMRMultiplet]) -> String {
        guard multiplets, m.contains(where: { !$0.splittings.isEmpty }) else { return "" }
        return m.first { $0.signal == signal }?.label ?? ""
    }

    private func pick(_ k: Int, _ t: NMRShiftTable) {
        selectedSignal = k
        // A signal picked in the table comes into view.
        if let w = window, let d = t.signals[k].delta, !w.contains(d) {
            let half = (w.upperBound - w.lowerBound) / 2
            window = (d - half)...(d + half)
        }
        guard atomsMatch else { return }
        editor.selection = Set(t.signals[k].atoms)
    }

    private var labelsOn: Bool { editor.labelOverrides != nil && editor.renderOptions.labelMode == .custom }

    private func toggleLabels() {
        if labelsOn { editor.setLabels(.none); return }
        var map: [Int: String] = [:]
        // The signal's δ (equivalent nuclei averaged), matching the table.
        let t = table
        for e in t.entries { if let d = t.signals[e.signal].delta { map[e.atomIndex] = String(format: "%.2f", d) } }
        editor.labelOverrides = map
        editor.renderOptions.labelMode = .custom
    }

    private func tsv(_ sep: String) -> String {
        let data = nmr, t = shifts(data)
        let names = Dictionary(data.elements.flatMap { patterns(t, data, element: $0) }.map { ($0.signal, $0.label) }, uniquingKeysWith: { a, _ in a })
        let coupled = multiplets && !data.couplings.isEmpty
        var out = ["Atom", "Element", "Sigma (ppm)", "Delta (ppm)", "Signal", "Equivalent atoms", "Pattern (first order)"].joined(separator: sep) + "\n"
        for e in t.entries {
            let s = t.signals[e.signal]
            out += ["\(e.atomIndex + 1)", Elements.symbol(e.element), String(format: "%.3f", e.sigma),
                    e.delta.map { String(format: "%.3f", $0) } ?? "", s.delta.map { String(format: "%.3f", $0) } ?? "",
                    s.atoms.map { "\($0 + 1)" }.joined(separator: " "), coupled ? "\"\(names[e.signal] ?? "")\"" : ""].joined(separator: sep) + "\n"
        }
        return out
    }

    private func copyTable() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tsv("\t"), forType: .string)
        editor.statusMessage = "Copied the NMR shift table"
    }

    private func exportCSV() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.commaSeparatedText]
        p.nameFieldStringValue = (editor.fileURL?.deletingPathExtension().lastPathComponent ?? "nmr") + "-nmr.csv"
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try tsv(",").write(to: url, atomically: true, encoding: .utf8); editor.statusMessage = "Saved \(url.lastPathComponent)" }
        catch { editor.statusMessage = "Couldn't save: \(error.localizedDescription)" }
    }

    private func loadReference() {
        let p = NSOpenPanel()
        p.message = "Choose the NMR output of the reference compound (e.g. TMS), computed at the same level of theory"
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            let f = try IOBridge.read(url: url)
            guard let n = f.result?.nmr, !n.shieldings.isEmpty else {
                editor.statusMessage = "\(url.lastPathComponent) has no NMR shieldings"; return
            }
            let set = NMRReferenceSet.fromCalculation(n, title: url.deletingPathExtension().lastPathComponent)
            Self.loadedReferences.removeAll { $0.id == set.id }
            Self.loadedReferences.append(set)
            loadedCount += 1
            referenceID = set.id
            typed = [:]; typedText = ""
        } catch {
            editor.statusMessage = "Couldn't read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }
}
