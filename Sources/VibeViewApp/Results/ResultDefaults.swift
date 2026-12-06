import Foundation
import MolAnalysis

/// Defaults for result pictures (Settings ▸ Results): orbital isovalue, density isovalues, molecular surface,
/// MD playback. The orbital look (mode, grid quality, colours) is `OrbitalLook`, stored on its own.
enum ResultDefaults {
    static let orbitalIsoKey = "vibeview.defaults.orbitalIsovalue"
    static let totalIsoKey = "vibeview.defaults.iso.total"
    static let spinIsoKey = "vibeview.defaults.iso.spin"
    static let espIsoKey = "vibeview.defaults.iso.esp"
    static let excitedIsoKey = "vibeview.defaults.iso.excited"
    static let ntoIsoKey = "vibeview.defaults.iso.nto"
    static let surfaceKey = "vibeview.defaults.surface"
    static let mdWholeKey = "vibeview.defaults.md.whole"
    static let mdAlignKey = "vibeview.defaults.md.align"
    static let mdSpeedKey = "vibeview.defaults.md.speed"
    /// MD playback: frames timed to the display refresh (V-Sync), and "as fast as possible" instead of a rate.
    static let mdVSyncKey = "vibeview.defaults.md.vsync"
    static let mdMaxSpeedKey = "vibeview.defaults.md.maxSpeed"
    /// Highest playback rate on the speed slider (frames per second).
    static let mdMaxRate = 240.0
    /// Memory for trajectory frames, MB (0 = no limit: every frame is kept).
    static let mdBudgetKey = "vibeview.defaults.md.budgetMB"

    static let factory: [String: Double] = [orbitalIsoKey: 0.03, totalIsoKey: 0.02, spinIsoKey: 0.004, espIsoKey: 0.002, excitedIsoKey: 0.002, ntoIsoKey: 0.04, mdSpeedKey: 15]

    static func double(_ key: String) -> Double {
        let v = UserDefaults.standard.double(forKey: key)
        return v > 0 ? v : factory[key] ?? 0.02
    }
    static func bool(_ key: String, _ fallback: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? fallback }

    static var orbitalIsovalue: Double { double(orbitalIsoKey) }

    /// Bytes allowed for trajectory frames; above it every n-th frame is kept. nil = no limit.
    static var mdBudgetBytes: Int? {
        let mb = UserDefaults.standard.object(forKey: mdBudgetKey) as? Int ?? 1024
        return mb > 0 ? mb << 20 : nil
    }

    static var surface: MolSurfaceSettings {
        get {
            guard let d = UserDefaults.standard.data(forKey: surfaceKey), var s = try? JSONDecoder().decode(MolSurfaceSettings.self, from: d) else { return MolSurfaceSettings() }
            s.atoms = nil
            return s
        }
        set { var s = newValue; s.atoms = nil; if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: surfaceKey) } }
    }

    /// Everything on this page back to how VibeView ships.
    static func reset() {
        for k in [orbitalIsoKey, totalIsoKey, spinIsoKey, espIsoKey, excitedIsoKey, ntoIsoKey, surfaceKey, mdWholeKey, mdAlignKey, mdSpeedKey, mdBudgetKey, mdVSyncKey, mdMaxSpeedKey] {
            UserDefaults.standard.removeObject(forKey: k)
        }
        OrbitalLook().save()
    }
}
