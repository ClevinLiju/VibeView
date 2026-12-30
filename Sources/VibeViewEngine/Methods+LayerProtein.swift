import Foundation
import MolCore
import MolIO
import MolSIMD

// Layers aligned by sequence (`atoms: "protein"` of layer.align, .load, .add, .addFrames and .rmsd): the chains of both structures
// as sequences with their Cα atoms, and the fit of MolCore/ProteinSuperposition.swift.

enum LayerProtein {
    /// The protein chains of a structure; residues come from its file or from its residue tags, else from its bonds.
    static func chains(_ m: Molecule, path: String?, cancelled: () -> Bool) -> [ProteinChain] {
        guard let s = SecondaryStructure.analyze(m, pdbPath: path, model: 0, mode: "file", cancelled: cancelled) else { return [] }
        func list(_ key: String) -> [JSON] { s[key]?.arrayValue ?? [] }
        let parents = path.flatMap { PDBCache.shared.get($0, assembly: m.assembly) }?.polymers.parents ?? [:]
        let count = list("ca").count - (s["nucleotideCount"]?.intValue ?? 0)
        var out: [ProteinChain] = []
        for (r, (chain, (name, ca))) in zip(list("chain"), zip(list("name"), list("ca"))).enumerated() where r < count {
            guard let id = chain.stringValue, let a = ca.intValue, m.atoms.indices.contains(a) else { continue }
            if out.last?.id != id { out.append(ProteinChain(id: id, letters: [], ca: [])) }
            out[out.count - 1].letters.append(PolymerSequence.letter(name.stringValue ?? "", parents: parents).letter)
            out[out.count - 1].ca.append(m.atoms[a].position)
        }
        return out
    }

    static func align(_ l: inout EngineLayer, onto target: [ProteinChain], _ o: LayerOps.Options, cancelled: () -> Bool) {
        do {
            let own = chains(l.source, path: l.path, cancelled: cancelled)
            l.chains = own.map(\.id)
            let f = try ProteinSuperposition.fit(own, onto: target, movingChain: o.chain, targetChain: o.targetChain, cancelled: cancelled)
            l.molecule = l.source
            for i in l.molecule.atoms.indices { l.molecule.atoms[i].position = f.apply(l.source.atoms[i].position) }
            l.fit = .init(atoms: .heavy, rmsd: f.rmsd, heavyRMSD: f.rmsd, matched: f.matched, method: .order, reordered: false, protein: f)
            l.problem = nil
        } catch { l.molecule = l.source; l.fit = nil; l.problem = "\(error)" }
    }

    /// "0.42 Å over 129 of 141 Cα (chain A on B, 43% identical)"
    static func summary(_ f: ProteinFit) -> String {
        String(format: "%.2f Å over %d of %d Cα (chain %@ on %@, %.0f%% identical)", f.rmsd, f.matched, f.aligned, f.movingChain, f.targetChain, f.identity)
    }
}

extension Engine {
    /// Aligns layers off the request task.
    func alignedLayers(_ ls: [EngineLayer], onto ref: Molecule, path: String?, _ o: LayerOps.Options) async throws -> [EngineLayer] {
        try await Offload.run(AsyncCapture(Unchecked((ls, ref, path, o)))) { box, cancelled -> Unchecked<[EngineLayer]>? in
            var (ls, ref, path, o) = box.value.value
            let target = o.protein ? LayerProtein.chains(ref, path: path, cancelled: cancelled) : []
            for i in ls.indices {
                if cancelled() { return nil }
                if o.protein { LayerProtein.align(&ls[i], onto: target, o, cancelled: cancelled); ls[i].targetChains = target.map(\.id) } else { LayerOps.align(&ls[i], onto: ref, o) }
            }
            return Unchecked(ls)
        }.value
    }
}
