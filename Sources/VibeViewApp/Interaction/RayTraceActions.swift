import AppKit
import MolRender
import MolAnalysis

/// Ray-traced picture export (File ▸ Export Image… ▸ Ray-traced, or `export image … raytrace`): the scene is taken
/// from the view on the main thread, traced on all cores in the background (status bar progress, cancellable) and
/// written when done.
extension EditorModel {
    enum RayTraceQuality: Int, CaseIterable {
        case draft = 4, good = 16, best = 64
        var title: String {
            switch self { case .draft: "Draft (fast)"; case .good: "Good"; case .best: "Best (slow)" }
        }
    }

    func rayTraceExport(to url: URL, options o: ImageExportOptions, samples: Int) {
        let job = renderer.rayTraceJob(o, samples: samples)
        guard !job.scene.isEmpty else { statusMessage = "Nothing to ray-trace: the view is empty."; return }
        let w = job.settings.width, h = job.settings.height
        let prog = beginActivity("Ray tracing \(url.lastPathComponent) (\(w)×\(h))…", key: "raytrace")
        Task.detached(priority: .userInitiated) {
            let t0 = Date()
            let image = RayTracer.render(job.scene, camera: job.camera, settings: job.settings, progress: prog)
            var failure: String?
            if let image {
                do { try MoleculeRenderer.writeImage(image, to: url, options: o) } catch { failure = error.localizedDescription }
            }
            let secs = Date().timeIntervalSince(t0)
            let failureMessage = failure
            await MainActor.run {
                self.endActivity(prog)
                guard image != nil else { return }   // cancelled
                if let failureMessage { self.statusMessage = "Couldn't save \(url.lastPathComponent): \(failureMessage)"; return }
                var msg = String(format: "Ray-traced %@ (%d×%d, %d samples) in %.1f s", url.lastPathComponent, w, h, job.settings.samplesPerPixel, secs)
                if !job.omitted.isEmpty { msg += " · not drawn: " + job.omitted.joined(separator: ", ") }
                self.statusMessage = msg
            }
        }
    }
}
