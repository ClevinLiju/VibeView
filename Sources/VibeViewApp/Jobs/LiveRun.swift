import SwiftUI
import Charts
import Combine
import simd
import MolCore
import MolIO

/// A running optimisation shown in the window it was started from: step, energy, energy curve, and the structure moving
/// to the newest geometry. The document isn't touched: the geometry is only drawn, and the view goes back (or on to the
/// result) when the job ends. Editing the structure stops the drawing, not the job.
@MainActor
final class LiveRun: ObservableObject {
    static let enabledKey = "vibeview.jobs.liveView"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    let jobID: UUID
    let title: String
    @Published private(set) var steps = 0
    @Published private(set) var energies: [Double] = []
    /// The structure on show follows the calculation.
    @Published var follows = true { didSet { show() } }
    /// False once the structure was edited: its atoms are no longer the calculation's.
    @Published private(set) var canFollow = true

    private weak var editor: EditorModel?
    private let start: Molecule
    private var newest: [Vec3] = []
    private var edits: AnyCancellable?

    /// Follows a queued job from `editor`'s structure (nothing for jobs that don't move the atoms, or with the setting off).
    static func follow(_ id: UUID, in editor: EditorModel) {
        guard enabled, let job = JobQueue.shared.job(id), [.optimize, .optFreq, .transitionState].contains(job.setup.jobType) else { return }
        editor.liveRun?.stop()
        editor.liveRun = LiveRun(job: job, editor: editor)
    }

    private init(job: JobRun, editor: EditorModel) {
        jobID = job.id
        title = job.program.title
        self.editor = editor
        start = editor.molecule
        edits = editor.$molecule.dropFirst().sink { [weak self] m in
            guard let self, m.atoms.count != self.start.atoms.count || m.positions != self.start.positions
                    || m.atoms.map(\.atomicNumber) != self.start.atoms.map(\.atomicNumber) else { return }
            self.canFollow = false
            self.editor?.viewport.showLive(nil)
        }
        let isXTB = job.program == .xtb
        let url = isXTB ? job.directory.appendingPathComponent("xtbopt.log") : job.outputURL
        Task { [weak self] in
            var tail = LiveTail(url: url, isXTB: isXTB)
            while let self, let j = JobQueue.shared.job(self.jobID), j.status.isActive, self.editor?.liveRun === self {
                if j.status == .running {
                    let t = tail
                    tail = await Task.detached(priority: .utility) { var t = t; t.read(); return t }.value
                    self.update(tail.reader)
                }
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
            self?.stop()
        }
    }

    private func update(_ r: OptimizationStepReader) {
        guard r.steps != steps || r.energies.count != energies.count else { return }
        steps = r.steps; energies = r.energies
        // Outputs in a frame of their own (standard orientation) are turned back onto the structure.
        guard r.positions.count == start.atoms.count, r.positions != newest else { return }
        let k = Geometry.kabsch(moving: r.positions, target: start.positions)
        newest = r.positions.map { k.rotation * $0 + k.translation }
        show()
    }

    private func show() {
        editor?.viewport.showLive(follows && canFollow && !newest.isEmpty ? newest : nil)
    }

    func stop() {
        edits = nil
        guard let e = editor, e.liveRun === self else { return }
        e.viewport.showLive(nil)
        e.liveRun = nil
    }
}

/// The part of a growing output not read yet, fed line by line to the step reader.
private struct LiveTail: Sendable {
    let url: URL
    let isXTB: Bool
    var reader = OptimizationStepReader()
    private var offset: UInt64 = 0
    private var partial = Data()

    init(url: URL, isXTB: Bool) { self.url = url; self.isXTB = isXTB }

    mutating func read() {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        guard (try? h.seek(toOffset: offset)) != nil else { return }
        while let chunk = try? h.read(upToCount: 4 << 20), !chunk.isEmpty {
            offset += UInt64(chunk.count)
            partial.append(chunk)
            guard let end = partial.lastIndex(of: 0x0A) else { continue }
            let text = String(decoding: partial[partial.startIndex...end], as: UTF8.self)
            partial = Data(partial[partial.index(after: end)...])
            for l in text.split(whereSeparator: \.isNewline) { if isXTB { reader.feedXTB(l) } else { reader.feed(l) } }
        }
    }
}

/// The card over the 3D view.
struct LiveRunCard: View {
    @ObservedObject var run: LiveRun

    private var energyText: String? { run.energies.last.map { String(format: "%.6f Eh", $0) } }
    private var changeText: String? {
        guard run.energies.count > 1 else { return nil }
        let d = (run.energies[run.energies.count - 1] - run.energies[run.energies.count - 2]) * 627.509474
        return String(format: "ΔE %+.3f kcal/mol", d)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("\(run.title) optimising" + (run.steps > 0 ? " · step \(run.steps)" : "")).font(.callout.weight(.medium)).monospacedDigit()
                Spacer(minLength: 8)
                Button { JobQueue.shared.cancel(run.jobID) } label: { Image(systemName: "stop.fill").font(.caption) }
                    .buttonStyle(.plain).help("Stop the calculation").accessibilityLabel("Stop the calculation")
            }
            if let e = energyText {
                HStack(spacing: 8) {
                    Text(e)
                    if let c = changeText { Text(c).foregroundStyle(.secondary) }
                }
                .font(.caption.monospacedDigit())
            }
            if run.energies.count > 1 {
                let lo = run.energies.min() ?? 0
                let pts = run.energies.enumerated().map { SpecPoint(x: Double($0.offset + 1), y: ($0.element - lo) * 627.509474) }
                Chart(pts) { p in
                    LineMark(x: .value("Step", p.x), y: .value("ΔE", p.y)).foregroundStyle(Color.accentColor)
                }
                .chartXAxis(.hidden)
                .chartXScale(domain: 1...Double(run.energies.count))
                .chartYAxis { AxisMarks(values: .automatic(desiredCount: 2)) { AxisGridLine(); AxisValueLabel().font(.system(size: 8)) } }
                .frame(height: 44)
                .help("Energy above the lowest so far (kcal/mol)")
            }
            Toggle("Structure follows the calculation", isOn: $run.follows)
                .toggleStyle(.checkbox).font(.caption).disabled(!run.canFollow)
                .help(run.canFollow ? "Draw the newest geometry; the document changes only when the job ends" : "The structure was edited, so it no longer matches the calculation")
        }
        .padding(10).frame(width: 250)
        .panelCard(radius: 12)
    }
}
