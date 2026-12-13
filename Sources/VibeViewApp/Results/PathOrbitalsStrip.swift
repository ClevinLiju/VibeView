import SwiftUI
import MolAnalysis

/// Under the trajectory / IRC chart: follow the localised orbitals along the frames and keep the ones that react.
struct PathOrbitalsStrip: View {
    @ObservedObject var editor: EditorModel
    @State private var error: String? = nil
    /// ORCA / Gaussian run being set up (shows the sheet).
    @State private var jobSettings: PathJobSettings? = nil

    private var running: Bool { editor.activities.contains { $0.key == "path" } }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").foregroundStyle(.secondary)
            if let p = editor.pathOrbitals {
                Text("Orbitals").font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(p.tracks.enumerated().prefix(8)), id: \.offset) { t, tr in trackChip(t, tr) }
                    }
                }
                Menu {
                    ForEach(Array(p.tracks.enumerated()), id: \.offset) { t, tr in
                        Toggle(String(format: "%@  (%.2f)", tr.title, tr.change), isOn: Binding(
                            get: { editor.keptOrbitals.contains { $0.track == t } }, set: { _ in editor.toggleKeptTrack(t) }))
                    }
                    Divider()
                    Button("Show Reacting") { editor.keepReactingTracks() }
                    Button("Clear") { editor.keptOrbitals.removeAll { $0.track != nil } }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help("Every orbital along the path, with how much it changes")
            } else {
                Menu(running ? "Following Orbitals…" : "Follow Orbitals Along the Path") {
                    Button(XTBAvailability.isInstalled ? "With xtb (fast)" : "With xtb (not installed)") { run { editor.computePathOrbitals(then: $0) } }
                        .disabled(!XTBAvailability.isInstalled)
                        .help(XTBAvailability.help("A GFN2-xTB single point at each point (up to \(EditorModel.pathFrameLimit)): seconds for small molecules."))
                    Button(JobQueue.shared.isAvailable(.orca) ? "With ORCA…" : "With ORCA (not installed)") { jobSettings = editor.defaultPathJobSettings(.orca) }
                        .disabled(!JobQueue.shared.isAvailable(.orca))
                        .help(JobQueue.shared.isAvailable(.orca) ? "A DFT single point with ORCA at each point, run in the Job Queue (orbitals converted with orca_2mkl)." : "ORCA not installed")
                    Button(JobQueue.shared.isAvailable(.gaussian) ? "With Gaussian…" : "With Gaussian (not installed)") { jobSettings = editor.defaultPathJobSettings(.gaussian) }
                        .disabled(!JobQueue.shared.isAvailable(.gaussian))
                        .help(JobQueue.shared.isAvailable(.gaussian) ? "A DFT single point with Gaussian at each point, run in the Job Queue (orbitals converted with formchk)." : "Gaussian not installed")
                }
                .menuStyle(.borderlessButton).fixedSize()
                .disabled(running)
                .help("Intrinsic bond orbitals at every point, matched from point to point. The ones that change most take part in the reaction; they are kept on the view and follow the point slider. After Knizia and Klein, Angew. Chem. Int. Ed. 54, 5518 (2015).")
                if let error { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2) }
            }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .sheet(item: Binding(get: { jobSettings.map { IdentifiedSettings(value: $0) } }, set: { jobSettings = $0?.value })) { item in
            PathJobSheet(settings: item.value, points: editor.pathGeometries.molecules.count) { s in
                jobSettings = nil
                if let s { run { editor.computePathOrbitalsWithJobs(s, then: $0) } }
            }
        }
    }

    /// Starts a path run and keeps the reacting orbitals when it finishes.
    private func run(_ start: (@escaping @MainActor (String?) -> Void) -> Void) {
        error = nil
        start { e in
            error = e
            if e == nil, editor.keptOrbitals.allSatisfy({ $0.track == nil }) { editor.keepReactingTracks() }
        }
    }

    private func trackChip(_ t: Int, _ tr: PathOrbitals.Track) -> some View {
        let kept = editor.keptOrbitals.first { $0.track == t }
        return Button { editor.toggleKeptTrack(t) } label: {
            HStack(spacing: 4) {
                Circle().fill(kept?.color.color ?? Color.secondary.opacity(0.3)).frame(width: 8, height: 8)
                Text(tr.title).font(.caption).lineLimit(1)
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(kept == nil ? Color.clear : Color.accentColor.opacity(0.15), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.3)))
        }
        .buttonStyle(.plain)
        .help(String(format: "Changes by %.2f of an electron pair along the path. Click to %@ it on the view.", tr.change, kept == nil ? "keep" : "remove"))
    }
}

private struct IdentifiedSettings: Identifiable {
    var value: PathJobSettings
    var id: String { value.program.rawValue }
}

/// Level of theory for following orbitals with ORCA or Gaussian.
struct PathJobSheet: View {
    @State var settings: PathJobSettings
    let points: Int
    let done: (PathJobSettings?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Follow Orbitals with \(settings.program.title)").font(.headline)
            Form {
                TextField("Method", text: $settings.method)
                TextField("Basis set", text: $settings.basis)
                Stepper("Points: \(min(settings.maxPoints, points)) of \(points)", value: $settings.maxPoints, in: 2...max(2, min(points, 60)))
                Stepper("Cores: \(settings.nprocs)", value: $settings.nprocs, in: 1...max(1, ProcessInfo.processInfo.activeProcessorCount))
            }
            Text("One single point per point, queued in the Job Queue (each can be watched or cancelled there); the orbitals are converted after each run and matched once all are done. Started from the document's own level of theory when it states one.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Run \(min(settings.maxPoints, points)) Single Points") { done(settings) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(settings.method.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
