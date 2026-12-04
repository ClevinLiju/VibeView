import AppKit
import MolCompute

/// After VibeView quits unexpectedly, the next launch offers to report it: a GitHub issue opens in the browser with
/// the version, macOS and the crashing call stack filled in, and the full crash report (home folder hidden) is put
/// on the clipboard. Nothing is sent unless the user submits the issue. Settings ▸ General turns the offer off.
@MainActor
enum CrashReporting {
    static let repository = "ClevinLiju/VibeView"
    static let offerKey = "vibeview.crash.offerReport"
    static let lastSeenKey = "vibeview.crash.lastSeen"
    static var offerEnabled: Bool { UserDefaults.standard.object(forKey: offerKey) as? Bool ?? true }

    static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "development build"
    }

    /// Call once at launch (after the window-restore question). Only reports written since the last launch count.
    static func checkAtLaunch() {
        // VIBEVIEW_CRASH_AUTO=print logs the offer (headline and issue link) to stderr instead of asking (tests);
        // other headless and test runs never show the question.
        let printOnly = AppEnv.value("CRASH_AUTO")?.lowercased() == "print"
        guard printOnly || (AppEnv.value("SNAPSHOT_DIR") == nil && AppEnv.value("README_SHOTS") == nil && AppEnv.value("RESTORE_AUTO") == nil) else { return }
        let d = UserDefaults.standard
        let since = d.object(forKey: lastSeenKey) as? Date
        d.set(Date(), forKey: lastSeenKey)
        // The first launch with this feature doesn't dig up old crashes.
        guard offerEnabled, let since else { return }
        // macOS writes the report a few seconds after the crash: look again shortly if it isn't there yet.
        if let r = CrashReport.latest(since: since) { offer(r); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            MainActor.assumeIsolated { if let r = CrashReport.latest(since: since) { offer(r) } }
        }
    }

    static func offer(_ r: CrashReport) {
        if AppEnv.value("CRASH_AUTO")?.lowercased() == "print" {
            FileHandle.standardError.write(Data("crash-report: \(r.headline)\n\(r.issueURL(repository: repository)?.absoluteString ?? "")\n".utf8))
            return
        }
        let a = NSAlert()
        a.messageText = "VibeView quit unexpectedly last time"
        a.informativeText = """
            Reporting it helps get it fixed. Report on GitHub opens a new issue in your browser with the version, \
            macOS and where it crashed filled in, and copies the full crash report to the clipboard. Nothing is sent \
            until you submit the issue; add what you were doing when it happened.

            \(r.headline)
            """
        a.addButton(withTitle: "Report on GitHub…")
        a.addButton(withTitle: "Not Now")
        a.addButton(withTitle: "Show Report")
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Don't offer to report crashes"
        let choice = a.runModal()
        if a.suppressionButton?.state == .on { UserDefaults.standard.set(false, forKey: offerKey) }
        switch choice {
        case .alertFirstButtonReturn: report(r)
        case .alertThirdButtonReturn: if let u = r.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        default: break
        }
    }

    /// Copies the full report (home folder hidden) and opens the pre-filled issue.
    static func report(_ r: CrashReport) {
        if let u = r.url, let text = try? String(contentsOf: u, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(CrashReport.redacted(text), forType: .string)
        }
        if let url = r.issueURL(repository: repository) { NSWorkspace.shared.open(url) }
    }

    /// Help ▸ Report a Problem…: a new issue with the version and macOS filled in (and the latest crash, if recent).
    static func reportProblem() {
        if let r = CrashReport.latest(since: Date().addingTimeInterval(-3 * 86400)) {
            let a = NSAlert()
            a.messageText = "Include the last crash?"
            a.informativeText = "VibeView crashed \(RelativeDateTimeFormatter().localizedString(for: r.date ?? Date(), relativeTo: Date())): \(r.headline)"
            a.addButton(withTitle: "Report the Crash")
            a.addButton(withTitle: "Something Else")
            if a.runModal() == .alertFirstButtonReturn { report(r); return }
        }
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let body = """
            **What happened, and what did you expect?**

            <!-- steps to reproduce, and the file if it's about opening one -->

            **Details**

            - VibeView: \(appVersion)
            - macOS: \(os)
            """
        if let url = CrashReport.newIssueURL(repository: repository, title: "", body: body) { NSWorkspace.shared.open(url) }
    }
}
