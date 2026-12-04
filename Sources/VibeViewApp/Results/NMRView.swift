import SwiftUI
import Charts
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
    /// Visible width of the spectrum (ppm); nil = the whole range.
    @State private var zoomPPM: Double?
    @State private var scrollX: Double = 0
    /// Reference sets opened from files during this session (shared by every window).
    @MainActor static var loadedReferences: [NMRReferenceSet] = []
    @State private var loadedCount = 0

    private var nmr: NMRData { result.nmr ?? NMRData() }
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
    private var table: NMRShiftTable {
        NMRShiftTable(shieldings: nmr.shieldings, molecule: molecule, reference: referenceValues, equivalence: equivalence)
    }

    var body: some View {
        let t = table
        let lines = NMRSpectrum.lines(t, element: z, couplings: multiplets ? nmr.couplings : [], protonMHz: protonMHz)
        VStack(alignment: .leading, spacing: 8) {
            controls
            note
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    spectrum(t, lines).frame(minWidth: 320)
                    signalTable(t).frame(width: 300)
                }
                VStack(spacing: 8) {
                    spectrum(t, lines).frame(minHeight: 140)
                    signalTable(t).frame(minHeight: 120)
                }
            }
        }
        .padding(10)
        .onAppear {
            if !elements.contains(element) { element = z }
            if referenceID.isEmpty { referenceID = NMRReferenceSet.bestMatch(levelOfTheory: nmr.levelOfTheory).id }
            typedText = typed[z].map { String(format: "%.3f", $0) } ?? ""
        }
        .onChange(of: element) { _, e in typedText = typed[e].map { String(format: "%.3f", $0) } ?? ""; selectedSignal = nil }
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
            }
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    Text("Width").foregroundStyle(.secondary)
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
                        .help("Split signals by the computed J couplings (first order; rare nuclei such as ¹³C aren't split)")
                    HStack(spacing: 3) {
                        TextField("", value: $protonMHz, format: .number.precision(.fractionLength(0))).frame(width: 50).textFieldStyle(.roundedBorder)
                        Text("MHz").foregroundStyle(.secondary)
                    }
                    .help("Spectrometer ¹H frequency, which sets how wide the multiplets are in ppm")
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
        }
        .controlSize(.small)
    }

    private var note: some View {
        HStack {
            Group {
                if let v = referenceValues[z] {
                    Text("δ = σ_ref − σ, σ_ref(\(isotope.label)\(isotope.referenceCompound.isEmpty ? "" : ", " + isotope.referenceCompound)) = \(String(format: "%.3f", v)) ppm\(typed[z] != nil ? " (typed)" : "")")
                } else {
                    Text("No reference for \(isotope.label): type σ_ref or open a reference calculation.").foregroundStyle(.orange)
                }
            }
            if let lot = nmr.levelOfTheory { Text("· shieldings at \(lot)") }
            Spacer()
            Button(labelsOn ? "Hide Labels" : "Show δ as Labels") { toggleLabels() }
                .disabled(!atomsMatch)
                .help("Label every nucleus with its chemical shift in the 3D view")
            Menu(zoomPPM.map { String(format: "Zoom %g ppm", $0) } ?? "Zoom: all") {
                Button("Whole range") { zoomPPM = nil }
                ForEach([5.0, 2.0, 1.0, 0.5, 0.2, 0.1], id: \.self) { w in Button(String(format: "%g ppm", w)) { zoom(w) } }
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Show a narrower part of the spectrum to see the multiplets; scroll sideways to move. Clicking a peak centres it.")
            Button("Copy") { copyTable() }.help("Copy the shift table (tab-separated)")
            Button("Export CSV…") { exportCSV() }
        }
        .font(.caption).foregroundStyle(.secondary).controlSize(.small).buttonStyle(.borderless)
    }

    // MARK: Spectrum

    @ViewBuilder private func spectrum(_ t: NMRShiftTable, _ lines: [NMRLine]) -> some View {
        if lines.isEmpty {
            Text(referenceValues[z] == nil ? "Choose a reference to see the spectrum." : "No \(isotope.label) nuclei.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let range = NMRSpectrum.defaultRange(element: z, lines: lines)
            let curve = NMRSpectrum.curve(lines, fwhm: max(fwhmPPM, 1e-4), range: range, count: 1600)
            let top = max(curve.map(\.y).max() ?? 1, 1e-9)
            Chart {
                ForEach(Array(curve.enumerated()), id: \.offset) { _, p in
                    LineMark(x: .value("δ", -p.x), y: .value("I", p.y / top))
                        .foregroundStyle(Color.accentColor).lineStyle(StrokeStyle(lineWidth: 1.2))
                }
                ForEach(Array(t.signals.enumerated()).filter { $0.element.element == z && $0.element.delta != nil }, id: \.offset) { k, s in
                    RuleMark(x: .value("δ", -s.delta!), yStart: .value("I", 0), yEnd: .value("I", -0.06))
                        .foregroundStyle(selectedSignal == k ? Color.orange : Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: selectedSignal == k ? 2 : 1))
                }
            }
            // δ decreases to the right: −δ is plotted and the ticks are relabelled.
            .chartXScale(domain: (-range.upperBound)...(-range.lowerBound))
            .chartScrollableAxes(zoomPPM == nil ? [] : .horizontal)
            .chartXVisibleDomain(length: min(zoomPPM ?? (range.upperBound - range.lowerBound), range.upperBound - range.lowerBound))
            .chartScrollPosition(x: $scrollX)
            .chartXAxis {
                AxisMarks { v in
                    AxisGridLine(); AxisTick()
                    AxisValueLabel { if let x = v.as(Double.self) { Text(String(format: "%g", x == 0 ? 0 : -x)) } }
                }
            }
            .chartYAxis(.hidden)
            .chartXAxisLabel("δ (ppm)")
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { loc in
                            guard let plot = proxy.plotFrame, let negX: Double = proxy.value(atX: loc.x - geo[plot].origin.x) else { return }
                            let x = -negX
                            let cands = t.signals.indices.filter { t.signals[$0].element == z && t.signals[$0].delta != nil }
                            guard let k = cands.min(by: { abs(t.signals[$0].delta! - x) < abs(t.signals[$1].delta! - x) }) else { return }
                            pick(k, t)
                        }
                }
            }
        }
    }

    // MARK: Table

    private func signalTable(_ t: NMRShiftTable) -> some View {
        let rows = t.signals.indices.filter { t.signals[$0].element == z }
            .sorted { (t.signals[$0].delta ?? -.infinity) > (t.signals[$1].delta ?? -.infinity) }
        return List(selection: Binding(get: { selectedSignal }, set: { if let k = $0 { pick(k, t) } else { selectedSignal = nil } })) {
            HStack {
                Text("δ (ppm)").frame(width: 62, alignment: .trailing)
                Text("σ").frame(width: 62, alignment: .trailing)
                Text("n").frame(width: 22, alignment: .trailing)
                Text("Atoms")
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(rows, id: \.self) { k in
                let s = t.signals[k]
                HStack {
                    Text(s.delta.map { String(format: "%.2f", $0) } ?? "–").frame(width: 62, alignment: .trailing)
                    Text(String(format: "%.2f", s.sigma)).frame(width: 62, alignment: .trailing).foregroundStyle(.secondary)
                    Text("\(s.count)").frame(width: 22, alignment: .trailing)
                    Text(s.atoms.map { "\(Elements.symbol(s.element))\($0 + 1)" }.joined(separator: ", ")).lineLimit(1).truncationMode(.tail)
                }
                .font(.caption.monospacedDigit())
                .tag(k)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
    }

    // MARK: Actions

    /// Zooms to `w` ppm around the selected signal (or the first one).
    private func zoom(_ w: Double) {
        zoomPPM = w
        let t = table
        let k = selectedSignal ?? t.signals.indices.first { t.signals[$0].element == z && t.signals[$0].delta != nil }
        if let k, let d = t.signals[k].delta { scrollX = -d - w / 2 }
    }

    private func pick(_ k: Int, _ t: NMRShiftTable) {
        selectedSignal = k
        if let w = zoomPPM, let d = t.signals[k].delta { scrollX = -d - w / 2 }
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
        let t = table
        var out = ["Atom", "Element", "Sigma (ppm)", "Delta (ppm)", "Signal", "Equivalent atoms"].joined(separator: sep) + "\n"
        for e in t.entries {
            let s = t.signals[e.signal]
            out += ["\(e.atomIndex + 1)", Elements.symbol(e.element), String(format: "%.3f", e.sigma),
                    e.delta.map { String(format: "%.3f", $0) } ?? "", s.delta.map { String(format: "%.3f", $0) } ?? "",
                    s.atoms.map { "\($0 + 1)" }.joined(separator: " ")].joined(separator: sep) + "\n"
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
