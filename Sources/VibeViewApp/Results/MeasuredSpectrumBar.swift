import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers
import MolIO

/// A measured spectrum laid over a computed one, with how it is read and scaled. Kept per window until it closes.
struct MeasuredOverlay: Equatable {
    var spectrum: MeasuredSpectrum
    var fileName: String
    var xUnit: MeasuredSpectrum.XUnit
    var yKind: MeasuredSpectrum.YKind
    /// The file didn't give all units: they were guessed from the numbers.
    var guessed: Bool
    /// Scale the strongest measured band to the strongest computed one.
    var match = true
    var height = 1.0

    init(url: URL, kind: MeasuredSpectrum.Kind) throws {
        spectrum = try MeasuredSpectrum.read(url: url)
        fileName = url.lastPathComponent
        (xUnit, yKind, guessed) = spectrum.guessUnits(for: kind)
    }

    /// Points for the chart (peak lists as separate peaks), or nil when nothing lies in its range.
    func points(_ axes: MeasuredSpectrum.ChartAxes) -> [SpecPoint]? {
        spectrum.fitted(xUnit: xUnit, yKind: yKind, match: match, height: height, to: axes)
            .map { MeasuredSpectrum.thinned($0).map { SpecPoint(x: $0.x, y: $0.y) } }
    }
}

extension EditorModel {
    func chooseMeasuredSpectrum(_ kind: MeasuredSpectrum.Kind) {
        let panel = NSOpenPanel()
        panel.title = "Measured Spectrum"
        panel.message = "A JCAMP-DX file (.dx, .jdx) or two columns of numbers (.csv, .txt)"
        panel.allowedContentTypes = MeasuredSpectrum.fileExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadMeasuredSpectrum(url, kind: kind)
    }

    @discardableResult
    func loadMeasuredSpectrum(_ url: URL, kind: MeasuredSpectrum.Kind) -> Bool {
        do {
            let o = try MeasuredOverlay(url: url, kind: kind)
            measuredSpectra[kind] = o
            statusMessage = (["Measured spectrum: \(o.spectrum.x.count) points"] + o.spectrum.notes).joined(separator: ". ")
            return true
        } catch {
            statusMessage = "\(url.lastPathComponent): \((error as? MolIOError)?.description ?? error.localizedDescription)"
            return false
        }
    }
}

/// "Measured…" button, or the loaded spectrum's settings.
struct MeasuredSpectrumBar: View {
    @ObservedObject var editor: EditorModel
    let kind: MeasuredSpectrum.Kind
    let axes: MeasuredSpectrum.ChartAxes

    private var binding: Binding<MeasuredOverlay>? {
        guard let o = editor.measuredSpectra[kind] else { return nil }
        return Binding(get: { editor.measuredSpectra[kind] ?? o }, set: { editor.measuredSpectra[kind] = $0 })
    }

    var body: some View {
        if let o = binding {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Rectangle().fill(MeasuredSpectrumBar.colour).frame(width: 14, height: 2)
                    Text(o.wrappedValue.fileName).font(.caption).lineLimit(1).truncationMode(.middle).help(o.wrappedValue.spectrum.title)
                    Picker("x", selection: o.xUnit) { ForEach(MeasuredSpectrum.XUnit.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().help("Unit of the file's x values")
                    Picker("y", selection: o.yKind) { ForEach(MeasuredSpectrum.YKind.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().help("What the file's y values are")
                    if axes.fitsMeasured(o.wrappedValue.yKind) {
                        Toggle("Match height", isOn: o.match).toggleStyle(.checkbox).font(.caption)
                            .help("Scale the strongest measured band to the strongest computed one; off shows the values as measured")
                    }
                    Slider(value: o.height, in: 0.1...3).frame(minWidth: 50, maxWidth: 90).help("Height of the measured spectrum")
                    Button { editor.measuredSpectra[kind] = nil } label: { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                        .buttonStyle(.plain).help("Remove the measured spectrum").accessibilityLabel("Remove the measured spectrum")
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
                if o.wrappedValue.points(axes) == nil {
                    Label("Nothing of it lies in this range: check the x unit.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(StatusColour.warning)
                } else if o.wrappedValue.guessed {
                    Text("The file doesn't name its units; they were guessed from the numbers.").font(.caption2).foregroundStyle(.secondary)
                }
            }
        } else {
            HStack {
                Button("Overlay Measured Spectrum…") { editor.chooseMeasuredSpectrum(kind) }.controlSize(.small)
                    .help("Draw a measured spectrum (JCAMP-DX, CSV or text) over the computed one")
                Spacer(minLength: 0)
            }
        }
    }

    static let colour = Color(red: 0.85, green: 0.35, blue: 0.55)
}

/// The measured curve (or peaks) as chart marks; `xSign` −1 on the reversed wavenumber axis.
struct MeasuredMarks: ChartContent {
    let points: [SpecPoint]
    let isPeaks: Bool
    var xSign = 1.0
    var base = 0.0
    var body: some ChartContent {
        ForEach(points) { p in
            if isPeaks {
                RuleMark(x: .value("Measured", xSign * p.x), yStart: .value("", base), yEnd: .value("", p.y))
                    .foregroundStyle(MeasuredSpectrumBar.colour.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1.4))
            } else {
                LineMark(x: .value("Measured", xSign * p.x), y: .value("Intensity", p.y), series: .value("Series", "measured"))
                    .foregroundStyle(MeasuredSpectrumBar.colour).lineStyle(StrokeStyle(lineWidth: 1.2))
            }
        }
    }
}
