import Foundation
import AppKit
import simd
import MolCore
import MolIO
import MolAnalysis

extension EditorModel {
    /// Atoms used to align frames and measure RMSD (protein CA atoms, else heavy atoms of the solute).
    var mdFitAtoms: [Int] {
        if let c = mdFitCache { return c }
        let a = MDFrames.fitAtoms(molecule)
        mdFitCache = a
        return a
    }

    /// `m` at MD frame `frame` (whole molecules / aligned as chosen), or nil when no frame is being shown.
    func mdMolecule(_ m: Molecule, frame: Int?) -> Molecule? {
        guard let f = frame, let t = md, f >= 0, f < t.frameCount, t.atomCount == m.atoms.count else { return nil }
        var out = m
        var p = t.positions(f)
        let box = t.box(f)
        let wb = mdWholeBonds ?? m.bonds
        if mdWhole, let box { MDFrames.makeWhole(&p, bonds: wb, box: box) }
        if mdAlign, f > 0 {
            var ref = t.positions(0)
            if mdWhole, let b0 = t.box(0) { MDFrames.makeWhole(&ref, bonds: wb, box: b0) }
            p = MDFrames.aligned(p, onto: ref, atoms: mdFitAtoms)
        }
        out.positions = p
        // Bonds across the box only make sense once molecules are whole.
        out.bonds = mdWhole ? (mdBonds ?? m.bonds) : m.bonds
        if box != nil && !mdAlign { out.cell = box }
        return out
    }

    /// File ▸ Load MD Trajectory…
    func chooseTrajectoryFile() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.mdTrajectory, .data]
        p.allowsOtherFileTypes = true
        p.message = "Choose an XTC, TRR, DCD or AMBER trajectory with the same atoms as the structure (\(molecule.atoms.count))"
        if let dir = fileURL?.deletingLastPathComponent() { p.directoryURL = dir }
        guard p.runModal() == .OK, let url = p.url else { return }
        guard MDTrajectoryFormat.isTrajectory(url) else { statusMessage = "\(url.lastPathComponent) is not a trajectory (xtc, trr, dcd, mdcrd)"; return }
        loadTrajectory(url)
    }

    /// Plays `url` over the open structure (same atom count).
    func loadTrajectory(_ url: URL) {
        let atoms = molecule.atoms.count
        guard atoms > 0 else { statusMessage = "Open the structure (PDB, GRO…) first, then add its trajectory."; return }
        let every = ResultDefaults.mdBudgetBytes.map { MDTrajectoryLoader.suggestedStride(url: url, atoms: atoms, budget: $0) } ?? 1
        busyMessage = "Reading \(url.lastPathComponent)…"
        Task.detached(priority: .userInitiated) {
            do {
                var t = try MDTrajectoryLoader.read(url: url, atoms: atoms, every: every)
                t.topologyPath = await MainActor.run { self.fileURL?.path }
                let traj = t
                await MainActor.run {
                    self.busyMessage = nil
                    self.attachTrajectory(traj)
                }
            } catch {
                await MainActor.run {
                    self.busyMessage = nil
                    self.statusMessage = "\(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
        }
    }

    func attachTrajectory(_ t: MDTrajectory) {
        frameIndex = nil
        md = t
        var withPBC = molecule
        if let b0 = t.box(0) { withPBC.bonds = MDFrames.periodicBonds(molecule, positions: t.positions(0), box: b0) }
        mdWholeBonds = withPBC.bonds
        mdBonds = MDFrames.persistentBonds(withPBC, t)
        mdFrame = pendingMDFrame.map { min(max($0, 0), t.frameCount - 1) } ?? 0
        pendingMDFrame = nil
        resultsTab = .md
        showResults = true
        let name = t.sourcePath.map { ($0 as NSString).lastPathComponent } ?? "trajectory"
        statusMessage = "\(name): \(t.frameCount) frames" + (t.stride > 1 ? " (every \(t.stride)th frame kept to stay within the memory limit in Settings ▸ Results)" : "")
    }

    /// A trajectory opened as a document: find the structure that goes with it, show it, then play the frames.
    func openTrajectoryDocument(_ url: URL) {
        guard let topo = MDTrajectoryLoader.findTopology(for: url) else {
            statusMessage = "\(url.lastPathComponent): no structure with the same atoms next to it. Open the PDB or GRO file, then drop the trajectory on its window."
            let a = NSAlert()
            a.messageText = "No structure found for “\(url.lastPathComponent)”"
            a.informativeText = "A trajectory holds only coordinates. Put the starting structure (PDB, GRO or mmCIF, same atoms) next to it, or open that structure and drop the trajectory onto its window."
            a.runModal()
            return
        }
        busyMessage = "Reading \(topo.lastPathComponent)…"
        Task.detached(priority: .userInitiated) {
            do {
                let loaded = try IOBridge.read(url: topo)
                let m = IOBridge.prepared(loaded.molecule, perceiveOrders: loaded.molecule.atoms.count < 2000)
                let records: PDBProteinRecords? = ["pdb", "ent", "cif", "mmcif"].contains(topo.pathExtension.lowercased())
                    ? (try? String(contentsOf: topo, encoding: .utf8)).map(PDBProteinRecords.parseAny) : nil
                await MainActor.run {
                    self.busyMessage = nil
                    self.molecule = m            // the document's starting structure (not an edit)
                    if let records { self.viewport.renderer.proteinRecords = records }
                    self.statusMessage = "Structure from \(topo.lastPathComponent)"
                    self.loadTrajectory(url)
                }
            } catch {
                await MainActor.run { self.busyMessage = nil; self.statusMessage = "\(topo.lastPathComponent): \(error.localizedDescription)" }
            }
        }
    }

    /// Makes the frame on screen the structure (undoable) and leaves the trajectory.
    func useMDFrame() {
        guard let m = mdMolecule(molecule, frame: mdFrame) else { return }
        let f = (mdFrame ?? 0) + 1
        mdPlaying = false
        mdFrame = nil
        replaceMolecule(m, actionName: "Use Frame \(f)")
    }

    func closeTrajectory() {
        mdPlaying = false
        mdFrame = nil
        md = nil
        if resultsTab == .md { resultsTab = .trajectory }
    }

    /// "frame 12 / 500 · 24.0 ps".
    var mdFrameLabel: String {
        guard let t = md else { return "" }
        let f = mdFrame ?? 0
        var s = "frame \(f + 1) / \(t.frameCount)"
        if let time = t.time(f) { s += String(format: " · %.1f ps", time) }
        return s
    }
}
