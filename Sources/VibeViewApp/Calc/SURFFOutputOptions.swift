import Foundation
import enum MolCompute.SURFFRelax

/// Where Auto-Optimise keeps its SURFF runs (Settings ▸ Auto-Optimise). Each relaxation is one ORCA run in its own
/// folder; converged runs are deleted by default (there is one per edit), failed or unconverged ones are kept.
enum SURFFOutputOptions {
    static let folderKey = "vibeview.surff.outputFolder"          // "" = default
    static let deleteConvergedKey = "vibeview.surff.deleteConverged"
    static let optimizerKey = "vibeview.surff.optimizer"
    static let convergenceKey = "vibeview.surff.convergence"
    static let maxIterationsKey = "vibeview.surff.maxIterations"     // 0 = ORCA's default (3 × atoms)
    static let maxIterationsRange = 0...20000

    /// The optimiser settings from Settings ▸ Auto-Optimise.
    static var relaxOptions: SURFFRelax.Options {
        let d = UserDefaults.standard
        let n = d.object(forKey: maxIterationsKey) as? Int ?? SURFFRelax.Options.defaultMaxIterations
        return SURFFRelax.Options(
            optimizer: d.string(forKey: optimizerKey).flatMap(SURFFRelax.Optimizer.init) ?? .lopt,
            convergence: d.string(forKey: convergenceKey).flatMap(SURFFRelax.Convergence.init) ?? .normal,
            maxIterations: n > 0 ? min(n, maxIterationsRange.upperBound) : nil)
    }

    static var customFolder: URL? {
        guard let p = UserDefaults.standard.string(forKey: folderKey), !p.isEmpty else { return nil }
        return URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
    }
    /// On unless switched off.
    static var deleteConverged: Bool { UserDefaults.standard.object(forKey: deleteConvergedKey) as? Bool ?? true }

    /// <calculations folder>/surff_runs (~/calcs/vibeview/surff_runs).
    static var defaultFolder: URL { CalcFolders.root.appendingPathComponent("surff_runs", isDirectory: true) }
    static var folder: URL { customFolder ?? defaultFolder }

    /// A fresh run folder, e.g. `<folder>/aspirin-surff-20261209-193012-3f2a`.
    @MainActor static func runDirectory(name: String) -> URL {
        folder.appendingPathComponent("\(JobQueue.safeName(name))-surff-\(JobQueue.stamp())-\(UUID().uuidString.prefix(4).lowercased())", isDirectory: true)
    }
}
