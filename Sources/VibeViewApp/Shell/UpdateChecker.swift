import AppKit
import MolCompute

/// Looks for a newer VibeView on GitHub: once a day at launch (Settings ▸ General ▸ Check for updates) and from
/// VibeView ▸ Check for Updates…. A newer release is offered with Download (the disk image), Later, or Skip This
/// Version. The check is one anonymous request to GitHub's public release list.
@MainActor
enum UpdateChecker {
    static let enabledKey = "vibeview.update.checkAutomatically"
    static let lastCheckKey = "vibeview.update.lastCheck"
    static let skippedKey = "vibeview.update.skippedVersion"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// The running version; `VIBEVIEW_UPDATE_CURRENT` stands in for it in tests. nil for development builds.
    static var currentVersion: String? {
        if let v = AppEnv.value("UPDATE_CURRENT") { return v }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// Call once at launch, after the restore and crash questions.
    static func checkAtLaunch() {
        let printOnly = AppEnv.value("UPDATE_AUTO")?.lowercased() == "print"
        guard printOnly || (AppEnv.value("SNAPSHOT_DIR") == nil && AppEnv.value("README_SHOTS") == nil && AppEnv.value("RESTORE_AUTO") == nil) else { return }
        guard enabled, currentVersion != nil else { return }
        let d = UserDefaults.standard
        if !printOnly, let last = d.object(forKey: lastCheckKey) as? Date, Date().timeIntervalSince(last) < 20 * 3600 { return }
        Task { await check(manual: false) }
    }

    /// Checks now. `manual`: also report "up to date" and errors, and ignore a skipped version.
    static func check(manual: Bool) async {
        guard let current = currentVersion else {
            if manual { info("This is a development build", "Updates are checked in the released app.") }
            return
        }
        guard !OnlineAccess.isOff else {
            if manual { info("VibeView is set to never go online", "Turn that off in Settings ▸ General ▸ Privacy to check for updates.") }
            return
        }
        UserDefaults.standard.set(Date(), forKey: lastCheckKey)
        do {
            guard let r = try await UpdateCheck.latest(repository: CrashReporting.repository) else {
                if manual { info("No releases found", "") }
                return
            }
            let newer = UpdateCheck.isNewer(r.version, than: current)
            if AppEnv.value("UPDATE_AUTO")?.lowercased() == "print" {
                FileHandle.standardError.write(Data("update-check: current \(current), latest \(r.version), newer \(newer)\n\(r.dmgURL?.absoluteString ?? r.pageURL.absoluteString)\n".utf8))
                return
            }
            guard newer else {
                if manual { info("VibeView is up to date", "You have the newest version, \(current).") }
                return
            }
            if !manual, UserDefaults.standard.string(forKey: skippedKey) == r.version { return }
            offer(r, current: current)
        } catch {
            if manual { info("Couldn't check for updates", (error as? LocalizedError)?.errorDescription ?? "GitHub couldn't be reached.") }
        }
    }

    static func offer(_ r: ReleaseInfo, current: String) {
        let a = NSAlert()
        a.messageText = "VibeView \(r.version) is available"
        let notes = UpdateCheck.summary(r.notes)
        a.informativeText = "You have \(current)." + (notes.isEmpty ? "" : "\n\n" + notes)
        a.addButton(withTitle: "Download")
        a.addButton(withTitle: "Later")
        a.addButton(withTitle: "Skip This Version")
        switch a.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(r.dmgURL ?? r.pageURL)
        case .alertThirdButtonReturn: UserDefaults.standard.set(r.version, forKey: skippedKey)
        default: break
        }
    }

    private static func info(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
