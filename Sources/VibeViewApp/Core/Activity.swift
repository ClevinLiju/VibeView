import Foundation
import MolAnalysis

/// A long computation shown in the window's status bar (progress, title, cancel).
struct Activity: Identifiable {
    let id = UUID()
    /// One activity per kind ("orbital", "density", "surface"): a new one replaces and cancels the old.
    let key: String
    var title: String
    let progress: GridProgress
    let started = Date()
}

extension EditorModel {
    /// Starts an activity (cancelling an older one of the same kind) and returns its progress.
    @discardableResult
    func beginActivity(_ title: String, key: String) -> GridProgress {
        for a in activities where a.key == key { a.progress.cancel() }
        activities.removeAll { $0.key == key }
        let p = GridProgress()
        activities.append(Activity(key: key, title: title, progress: p))
        return p
    }

    func endActivity(_ p: GridProgress) { activities.removeAll { $0.progress === p } }

    func cancelActivity(_ a: Activity) {
        a.progress.cancel()
        activities.removeAll { $0.id == a.id }
        switch a.key {
        case "orbital": orbitalStatus = "Cancelled."
        case "density": densityInfo = "Cancelled."
        case "surface": molSurfaceInfo = "Cancelled."
        default: break
        }
        statusMessage = "\(a.title.replacingOccurrences(of: "…", with: "")) cancelled"
    }
}
