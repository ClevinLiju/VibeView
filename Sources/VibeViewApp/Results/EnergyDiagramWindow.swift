import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolAnalysis

/// One stationary point in the energy diagram, read from a calculation output.
struct DiagramEntry: Identifiable, Equatable {
    let id = UUID()
    var url: URL
    var label: String
    /// Hartree, by kind (only those the file provides).
    var energies: [EnergyKind: Double]
    var imaginaryModes: Int
    var isTransitionState: Bool

    func energy(_ kind: EnergyKind) -> (value: Double, fellBack: Bool)? {
        if let v = energies[kind] { return (v, false) }
        if let e = energies[.electronic] { return (e, true) }
        return nil
    }
}

/// Window ▸ Energy Diagram: stationary points from output files, ordered along the reaction, drawn as a
/// publication-quality energy profile.
@MainActor
final class EnergyDiagramModel: ObservableObject {
    static let shared = EnergyDiagramModel()
    @Published var entries: [DiagramEntry] = []
    @Published var kind: EnergyKind = .gibbs
    @Published var unit: DiagramUnit = .kcal
    @Published var referenceID: UUID?
    @Published var decimals = 1
    @Published var title = ""
    @Published var showValues = true
    @Published var showAxis = true
    @Published var highlightTS = true
    @Published var problems: [String] = []

    /// Read output files (in the background) and append them in the given order.
    func add(_ urls: [URL]) {
        let sorted = urls.filter { !$0.hasDirectoryPath }
        Task.detached(priority: .userInitiated) {
            var new: [DiagramEntry] = [], errs: [String] = []
            for u in sorted {
                do {
                    let f = try IOBridge.read(url: u)
                    guard let r = f.result else { errs.append("\(u.lastPathComponent): no calculation results"); continue }
                    var e: [EnergyKind: Double] = [:]
                    if let el = r.energies.last { e[.electronic] = el }
                    if let t = r.thermochemistry {
                        if let el = e[.electronic] ?? t.electronicEnergy {
                            e[.electronic] = el
                            if let z = t.zeroPointEnergy { e[.zpe] = el + z }
                        }
                        if let h = t.totalEnthalpy { e[.enthalpy] = h }
                        if let g = t.totalGibbs { e[.gibbs] = g }
                    }
                    guard !e.isEmpty else { errs.append("\(u.lastPathComponent): no energy found"); continue }
                    let imag = r.normalModes.filter { $0.frequency < 0 }.count
                    new.append(DiagramEntry(url: u, label: u.deletingPathExtension().lastPathComponent, energies: e,
                                            imaginaryModes: imag, isTransitionState: imag == 1))
                } catch {
                    errs.append("\(u.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let added = new, problems = errs
            await MainActor.run {
                self.entries += added
                self.problems = problems
                // Gibbs only when every structure has it; else the best common choice.
                for k in [EnergyKind.gibbs, .enthalpy, .zpe, .electronic] where self.entries.allSatisfy({ $0.energies[k] != nil }) {
                    if self.entries.count == added.count || self.entries.contains(where: { $0.energies[self.kind] == nil }) { self.kind = k }
                    break
                }
            }
        }
    }

    var diagram: EnergyDiagram {
        var d = EnergyDiagram(levels: entries.compactMap { e in
            e.energy(kind).map { EnergyLevel(id: e.id, label: e.label, energy: $0.value, isTransitionState: e.isTransitionState) }
        })
        d.unit = unit; d.kind = kind; d.decimals = decimals; d.title = title
        d.showValues = showValues; d.showAxis = showAxis; d.highlightTS = highlightTS
        if let r = referenceID, let i = d.levels.firstIndex(where: { $0.id == r }) { d.referenceIndex = i }
        return d
    }

    /// Structures that don't have the chosen energy (shown with E instead).
    var fallbacks: [String] { entries.filter { $0.energy(kind)?.fellBack == true }.map(\.label) }
}

struct EnergyDiagramView: View {
    @ObservedObject var model = EnergyDiagramModel.shared
    @State private var dropTargeted = false
    static let exportSize = CGSize(width: 760, height: 460)

    var body: some View {
        HSplitView {
            sidebar.frame(minWidth: 300, idealWidth: 340, maxWidth: 440)
            preview.frame(minWidth: 420)
        }
        .frame(minWidth: 820, minHeight: 520)
        .onPasteCommand(of: [.fileURL]) { providers in loadProviders(providers) }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Structures").font(.headline)
                Spacer()
                Button { chooseFiles() } label: { Label("Add Files…", systemImage: "plus") }
                if !model.entries.isEmpty {
                    Button(role: .destructive) { model.entries.removeAll(); model.referenceID = nil } label: { Image(systemName: "trash") }
                        .help("Remove all")
                }
            }
            if model.entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "chart.line.uptrend.xyaxis").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                    Text("Drop, paste (⌘V) or add output files for each stationary point: reactant, transition states, intermediates, product. Drag rows to put them in reaction order.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
                .background(RoundedRectangle(cornerRadius: 10).strokeBorder(dropTargeted ? Color.accentColor : Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            } else {
                List {
                    ForEach($model.entries) { $e in EntryRow(entry: $e, model: model) }
                        .onMove { model.entries.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { model.entries.remove(atOffsets: $0) }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) } }
            }
            ForEach(model.problems, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            if !model.fallbacks.isEmpty {
                Text("No \(model.kind.title.lowercased()) in \(model.fallbacks.joined(separator: ", ")); the electronic energy is used there.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            options
        }
        .padding(12)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { loadProviders($0); return true }
    }

    private var options: some View {
        Form {
            Picker("Energy", selection: $model.kind) {
                ForEach(EnergyKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Units", selection: $model.unit) {
                ForEach(DiagramUnit.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Zero at", selection: Binding(get: { model.referenceID ?? model.entries.first?.id }, set: { model.referenceID = $0 })) {
                ForEach(model.entries) { Text($0.label).tag(Optional($0.id)) }
            }
            .disabled(model.entries.isEmpty)
            Stepper("Decimals: \(model.decimals)", value: $model.decimals, in: 0...3)
            TextField("Title", text: $model.title, prompt: Text("optional"))
            Toggle("Show values", isOn: $model.showValues)
            Toggle("Show axis", isOn: $model.showAxis)
            Toggle("Transition states in red", isOn: $model.highlightTS)
        }
        .formStyle(.columns)
        .toggleStyle(.switch)
        .tint(Color(nsColor: .controlAccentColor))
        .controlSize(.small)
    }

    // MARK: Preview and export

    private var preview: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Preview").font(.headline)
                Spacer()
                Button { copyImage() } label: { Label("Copy Image", systemImage: "doc.on.doc") }.disabled(model.entries.isEmpty)
                Menu {
                    Button("PNG (4× resolution)…") { export("png") }
                    Button("PDF (vector)…") { export("pdf") }
                    Button("SVG (vector)…") { export("svg") }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .fixedSize().disabled(model.entries.isEmpty)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.white)
                if model.entries.isEmpty {
                    Text("The diagram appears here").foregroundStyle(.gray)
                } else {
                    DiagramCanvas(diagram: model.diagram)
                }
            }
            .aspectRatio(Self.exportSize.width / Self.exportSize.height, contentMode: .fit)
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func renderer(scale: CGFloat) -> ImageRenderer<some View> {
        let r = ImageRenderer(content: DiagramCanvas(diagram: model.diagram)
            .frame(width: Self.exportSize.width, height: Self.exportSize.height)
            .background(Color.white)
            .environment(\.colorScheme, .light))
        r.scale = scale
        return r
    }

    private func pngData() -> Data? {
        guard let cg = renderer(scale: 4).cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    private func pdfData() -> Data? {
        let data = NSMutableData()
        renderer(scale: 1).render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            ctx.beginPDFPage(nil); draw(ctx); ctx.endPDFPage(); ctx.closePDF()
        }
        return data.length > 0 ? data as Data : nil
    }

    private func copyImage() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let pdf = pdfData() { pb.setData(pdf, forType: .pdf) }
        if let png = pngData() { pb.setData(png, forType: .png) }
    }

    private func export(_ ext: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        panel.nameFieldStringValue = (model.title.isEmpty ? "energy-diagram" : model.title) + "." + ext
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let data: Data?
        switch ext {
        case "png": data = pngData()
        case "pdf": data = pdfData()
        default: data = Data(model.diagram.svg(width: Self.exportSize.width, height: Self.exportSize.height).utf8)
        }
        do { try data?.write(to: url) } catch { NSAlert(error: error).runModal() }
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose output files (Gaussian, ORCA, Q-Chem, xtb…), one per stationary point"
        if panel.runModal() == .OK { model.add(panel.urls) }
    }

    private func loadProviders(_ providers: [NSItemProvider]) {
        var urls: [URL] = []
        let group = DispatchGroup()
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { urls.append(u) } }; group.leave() }
        }
        group.notify(queue: .main) { model.add(urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) }
    }
}

private struct EntryRow: View {
    @Binding var entry: DiagramEntry
    @ObservedObject var model: EnergyDiagramModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).help("Drag to reorder")
            VStack(alignment: .leading, spacing: 2) {
                TextField("Label", text: $entry.label).textFieldStyle(.plain).font(.body.weight(.medium))
                HStack(spacing: 4) {
                    Text(entry.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    ForEach([EnergyKind.zpe, .enthalpy, .gibbs], id: \.self) { k in
                        if entry.energies[k] != nil { Text(badge(k)).padding(.horizontal, 3).background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3)) }
                    }
                    if entry.imaginaryModes > 0 { Text("\(entry.imaginaryModes) imag.").foregroundStyle(entry.imaginaryModes == 1 ? .secondary : Color.orange) }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("TS", isOn: $entry.isTransitionState).toggleStyle(.button).controlSize(.small)
                .help("Transition state (drawn in red; detected from one imaginary frequency)")
            Button { model.entries.removeAll { $0.id == entry.id } } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    private func badge(_ k: EnergyKind) -> String { switch k { case .zpe: "ZPE"; case .enthalpy: "H"; case .gibbs: "G"; case .electronic: "E" } }
}

/// Draws an EnergyDiagram's layout (black on white; transition states in red).
struct DiagramCanvas: View {
    let diagram: EnergyDiagram
    static let accent = Color(red: 0.82, green: 0.20, blue: 0.23)
    static let muted = Color(white: 0.40)

    var body: some View {
        Canvas { ctx, size in
            for p in diagram.layout(size: size) {
                switch p {
                case let .line(a, b, w, dashed, acc, mut):
                    var path = Path(); path.move(to: a); path.addLine(to: b)
                    ctx.stroke(path, with: .color(acc ? Self.accent : (mut ? Self.muted : .black)),
                               style: StrokeStyle(lineWidth: w, lineCap: .round, dash: dashed ? [5, 4] : []))
                case let .text(s, at, size, anchor, bold, acc, mut, vertical):
                    let t = ctx.resolve(Text(s).font(.system(size: size, weight: bold ? .semibold : .regular))
                        .foregroundColor(acc ? Self.accent : (mut ? Self.muted : .black)))
                    let unit: UnitPoint = anchor < 0 ? .leading : anchor > 0 ? .trailing : .center
                    if vertical {
                        var c = ctx
                        c.translateBy(x: at.x, y: at.y); c.rotate(by: .degrees(-90))
                        c.draw(t, at: .zero, anchor: .center)
                    } else {
                        ctx.draw(t, at: at, anchor: unit)
                    }
                }
            }
        }
    }
}
