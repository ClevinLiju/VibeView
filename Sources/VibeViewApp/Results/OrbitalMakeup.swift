import Foundation
import MolAnalysis

extension EditorModel {
    /// Works out which atoms each orbital of a spin set sits on (Mulliken shares), once, in the background; the
    /// orbital list shows it when the pointer rests on a row.
    func ensureOrbitalMakeup(beta: Bool) {
        guard orbitalMakeup[beta] == nil, let wf = wavefunction,
              !activities.contains(where: { $0.key == "makeup" }) else { return }
        let prog = beginActivity("Orbital make-up…", key: "makeup")
        Task.detached(priority: .utility) {
            let shares = OrbitalComposition.shares(wf, spin: beta ? .beta : .alpha, isCancelled: { prog.isCancelled })
            let text = shares.map { OrbitalComposition.describe($0, atomicNumbers: wf.atomicNumbers) }
            await MainActor.run {
                self.endActivity(prog)
                if !prog.isCancelled, self.wavefunction == wf, !text.isEmpty { self.orbitalMakeup[beta] = text }
            }
        }
    }

    /// The make-up of MO `mo` (1-based), if worked out.
    func orbitalMakeupText(_ mo: Int, beta: Bool) -> String? {
        guard let list = orbitalMakeup[beta], mo >= 1, mo <= list.count, !list[mo - 1].isEmpty else { return nil }
        return list[mo - 1]
    }
}
