import AppKit
import Combine
import UserNotifications

/// The Dock icon while calculations run (a bar: finished jobs of the batch, or a full pale bar for a single one, whose
/// length nobody knows), and a notification when one that took a while ends with VibeView in the background.
@MainActor
final class JobAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = JobAlerts()
    static let notifyKey = "vibeview.jobs.notify"
    static var notifies: Bool { UserDefaults.standard.object(forKey: notifyKey) as? Bool ?? true }
    private var watch: AnyCancellable?
    private var active: Set<UUID> = []
    private var batch: Set<UUID> = []

    /// Notifications need an app bundle (a development build has none).
    private var canNotify: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func install() {
        if canNotify { UNUserNotificationCenter.current().delegate = self }
        watch = JobQueue.shared.$jobs.receive(on: RunLoop.main).sink { [weak self] in self?.update($0) }
    }

    private func update(_ jobs: [JobRun]) {
        let now = Set(jobs.filter { $0.status.isActive || $0.isPostProcessing }.map(\.id))
        if active.isEmpty, !now.isEmpty, canNotify, Self.notifies {
            // Asked the first time a calculation is started, when it is clear what for.
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        for j in jobs where active.contains(j.id) && !now.contains(j.id) { ended(j) }
        guard now != active else { return }
        active = now
        batch = now.isEmpty ? [] : batch.union(now)
        let tile = NSApp.dockTile
        if now.isEmpty { tile.contentView = nil } else {
            let v = tile.contentView as? DockProgressView ?? DockProgressView()
            v.fraction = batch.count > 1 ? Double(batch.count - now.count) / Double(batch.count) : nil
            tile.contentView = v
        }
        tile.display()
    }

    private func ended(_ j: JobRun) {
        guard Self.notifies, canNotify, !NSApp.isActive, j.autoOpen || j.program == .xtb, j.elapsed() > 10, j.status != .cancelled else { return }
        let c = UNMutableNotificationContent()
        c.title = j.status == .finished(normal: true) ? "Calculation finished" : "Calculation failed"
        c.body = "\(j.name) (\(j.program.title))"
        c.sound = .default
        c.userInfo = ["job": j.id.uuidString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: j.id.uuidString, content: c, trigger: nil))
    }
}

private final class DockProgressView: NSView {
    /// nil: running, length unknown.
    var fraction: Double?
    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage.draw(in: bounds)
        let r = NSRect(x: bounds.width * 0.12, y: bounds.height * 0.06, width: bounds.width * 0.76, height: bounds.height * 0.10)
        func pill(_ r: NSRect, _ c: NSColor) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill() }
        pill(r.insetBy(dx: -2, dy: -2), .black.withAlphaComponent(0.65))
        if let fraction {
            var f = r; f.size.width = max(r.height, r.width * min(1, fraction))
            pill(f, .controlAccentColor)
        } else { pill(r, .controlAccentColor.withAlphaComponent(0.75)) }
    }
}
