import Foundation
import MolCore
import MolIO
import MolAnalysis
import MolCommand
import MolSIMD

// Summary ▸ Wavefunction (macOS 8e4b2b9 Results/WavefunctionSection.swift): population analysis, bond orders and the
// dipole computed from the wavefunction (MolAnalysis WavefunctionAnalysis.swift, AOIntegrals.swift).
//
//   analysis.wavefunction {docId, numerical? = true, addCharges?: bool}
//     -> {basisFunctionCount, shellCount, primitiveCount, pureFunctions, electronCount, alphaElectrons, betaElectrons,
//         isUnrestricted, isOpenShell, electronsFromDensity, integratedElectrons, maxNormalizationError,
//         spinContamination, frontier: [{label, homo, lumo, homoIndex}], gap, dipoleDebye: [x,y,z], dipoleTotalDebye,
//         schemes: [{key, title, chargeScheme}], atoms: [{z, symbol, atom, name}], charges: {key: [q]},
//         spinPopulations: {key: [s]}, mayerValences, ecpCoreElectrons, bonds: [{a, b, mayer, wiberg}],
//         matchesStructure, chargesAdded?: [scheme names]}
//   (cancellable, progress). Values are per wavefunction nucleus; `atoms[k].atom` is the structure's atom (0-based)
//   it corresponds to (null if none). `addCharges` writes the charges into the document's result as the schemes
//   "Mulliken (wavefunction)", "Löwdin (wavefunction)" and "Becke", so doc.result lists them for colouring.
//
// Console: `wfn [charges mulliken|lowdin|becke]` and `name` (MolCommand/WavefunctionCommand.swift) send the view
// changes `wfn` and `identify` (wavefunction.js, naming.js).

/// Finished analyses by document wavefunction (plain values only, see `WfnReport`).
final class WavefunctionAnalysisCache: @unchecked Sendable {
    static let shared = WavefunctionAnalysisCache()
    private let lock = NSLock()
    private var reports: [String: WfnReport] = [:]
    private var order: [String] = []

    func report(_ key: String) -> WfnReport? { lock.lock(); defer { lock.unlock() }; return reports[key] }
    func store(_ key: String, _ r: WfnReport) {
        lock.lock(); defer { lock.unlock() }
        if reports[key] == nil { order.append(key) }
        reports[key] = r
        while order.count > 16 { reports[order.removeFirst()] = nil }
    }
    /// The newest report for a document's wavefunction, whichever integration it used.
    func any(_ prefix: String) -> WfnReport? {
        lock.lock(); defer { lock.unlock() }
        return order.reversed().first { $0.hasPrefix(prefix) }.flatMap { reports[$0] }
    }
    static func key(_ docId: String, _ wf: Wavefunction, numerical: Bool) -> String {
        DensityGridCache.prefix(docId, wf) + "wfn|\(numerical)"
    }
}

/// `WavefunctionAnalysis` without SIMD values (it crosses async boundaries; see MolSIMD/AsyncCapture.swift).
struct WfnReport: Sendable {
    var json: [String: JSON]
    var atomicNumbers: [Int]
    var charges: [String: [Double]]          // by scheme key (mulliken, lowdin, becke)
    var spin: [String: [Double]]
    var bonds: [(a: Int, b: Int, mayer: Double, wiberg: Double)]
    var dipoleDebye: [Double]
    var electronCount: Int
    var electronsFromDensity: Double

    static func make(_ a: WavefunctionAnalysis) -> WfnReport {
        let n = a.atomCount
        var bonds: [(a: Int, b: Int, mayer: Double, wiberg: Double)] = []
        for (i, j) in a.bondedPairs(threshold: 0.1) {
            bonds.append((i, j, a.bondOrder(i, j), a.wibergBondOrders.count == n * n ? a.bondOrder(i, j, wiberg: true) : .nan))
        }
        bonds.sort { $0.mayer > $1.mayer }
        let d = a.dipoleDebye
        var charges: [String: [Double]] = [:], spin: [String: [Double]] = [:]
        for (s, q) in a.charges { charges[s.rawValue] = q }
        for (s, q) in a.spinPopulations { spin[s.rawValue] = q }
        let frontier: [JSON] = a.frontier.map { f in obj(["label": f.label, "homo": f.homo, "lumo": f.lumo, "homoIndex": f.homoIndex]) }
        let schemes = WavefunctionAnalysis.ChargeScheme.allCases.filter { a.charges[$0] != nil }
        let json: [String: JSON] = [
            "basisFunctionCount": a.basisFunctionCount.json, "shellCount": a.shellCount.json, "primitiveCount": a.primitiveCount.json,
            "pureFunctions": a.pureFunctions.json, "electronCount": a.electronCount.json, "alphaElectrons": a.alphaElectrons.json,
            "betaElectrons": a.betaElectrons.json, "isUnrestricted": a.isUnrestricted.json, "isOpenShell": a.isOpenShell.json,
            "electronsFromDensity": a.electronsFromDensity.json, "integratedElectrons": a.integratedElectrons.json,
            "maxNormalizationError": a.maxNormalizationError.json, "spinContamination": a.spinContamination.json,
            "frontier": .array(frontier), "gap": a.gap.json,
            "dipoleDebye": [d.x, d.y, d.z].json, "dipoleTotalDebye": simd_length(d).json,
            "nuclearCharges": a.nuclearCharges.json, "ecpCoreElectrons": a.ecpCoreElectrons.json,
            "mayerValences": a.mayerValences.json, "molecularCharge": a.molecularCharge.json,
            "schemes": .array(schemes.map { s in obj(["key": s.rawValue, "title": s.title, "chargeScheme": WfnReport.chargeSchemeName(s)]) }),
            "charges": charges.json, "spinPopulations": spin.json,
            "bonds": .array(bonds.map { b in obj(["a": b.a, "b": b.b, "mayer": b.mayer, "wiberg": b.wiberg.isNaN ? nil : b.wiberg]) }),
        ]
        return WfnReport(json: json, atomicNumbers: a.atomicNumbers, charges: charges, spin: spin, bonds: bonds,
                         dipoleDebye: [d.x, d.y, d.z], electronCount: a.electronCount, electronsFromDensity: a.electronsFromDensity)
    }

    /// The charge-scheme name the analysis adds to the result (macOS EditorModel.wavefunctionSchemeName).
    static func chargeSchemeName(_ s: WavefunctionAnalysis.ChargeScheme) -> String {
        s == .becke ? "Becke" : "\(s.title) (wavefunction)"
    }
    static func chargeSchemeName(key: String) -> String? {
        WavefunctionAnalysis.ChargeScheme(rawValue: key).map { chargeSchemeName($0) }
    }

    /// Structure atom (0-based) for each wavefunction nucleus: by index when the elements agree, else the nearest
    /// atom of the same element within 0.3 Å.
    static func atomMap(_ z: [Int], nuclei: [Vec3], molecule m: Molecule) -> [Int?] {
        if m.atoms.count == z.count, zip(m.atoms, z).allSatisfy({ $0.atomicNumber == $1 }) { return Array(0..<z.count) }
        var used = Set<Int>()
        return z.indices.map { k in
            guard k < nuclei.count else { return nil }
            let best = m.atoms.indices.filter { m.atoms[$0].atomicNumber == z[k] && !used.contains($0) }
                .min { VecMath.distance(m.atoms[$0].position, nuclei[k]) < VecMath.distance(m.atoms[$1].position, nuclei[k]) }
            guard let b = best, VecMath.distance(m.atoms[b].position, nuclei[k]) < 0.3 else { return nil }
            used.insert(b)
            return b
        }
    }

    /// Console text (macOS FeatureCommands `wfn`).
    func consoleText(map: [Int?]) -> String {
        let d = dipoleDebye
        var lines = [String(format: "electrons %d (Tr PS %.4f), dipole %.3f D", electronCount, electronsFromDensity,
                            (d[0] * d[0] + d[1] * d[1] + d[2] * d[2]).squareRoot())]
        func name(_ k: Int) -> String { "\(Elements.symbol(atomicNumbers[k]))\((map.indices.contains(k) ? map[k] ?? k : k) + 1)" }
        for k in atomicNumbers.indices {
            let q = WavefunctionAnalysis.ChargeScheme.allCases.compactMap { s in
                charges[s.rawValue].map { String(format: "%@ %+.4f", s.title, $0[k]) }
            }
            lines.append("\(name(k)): " + q.joined(separator: "  "))
        }
        for b in bonds where b.mayer >= 0.5 {
            lines.append(String(format: "bond %@-%@ Mayer %.3f", name(b.a), name(b.b), b.mayer))
        }
        return lines.joined(separator: "\n")
    }
}

extension Engine {
    func analysisWavefunction(_ p: Params) async throws -> JSON {
        let docId = try p.docId()
        let d = try await store.get(docId)
        guard let wf = d.wavefunction else {
            throw RPCError.notFound("no wavefunction: " + (WavefunctionDiagnostics.noSurfacesReason(d) ?? "open a .fchk, Molden or .wfn file to analyse it"))
        }
        let missing = DensitySurface.missingOccupiedOrbitals(wf)
        if missing > 0 { throw RPCError.notFound(DensitySurface.Failure.missingOccupied(missing).description) }
        let numerical = p.bool("numerical", default: true)
        let key = WavefunctionAnalysisCache.key(docId, wf, numerical: numerical)
        let charge = d.molecule.charge
        let report: WfnReport
        if let r = WavefunctionAnalysisCache.shared.report(key) {
            report = r
        } else {
            report = try await withProgress { prog in
                try await Offload.run(AsyncCapture((wf, numerical, charge, prog))) { input, cancelled -> WfnReport? in
                    let (wf, numerical, charge, prog) = input.value
                    prog.begin(numerical ? 5 : 4)
                    guard let a = WavefunctionAnalysis.compute(wf, options: .init(molecularCharge: charge, numericalIntegration: numerical),
                                                               progress: { _ in prog.step() },
                                                               isCancelled: { cancelled() || prog.isCancelled }) else { return nil }
                    return WfnReport.make(a)
                }
            }
            try Task.checkCancellation()
            WavefunctionAnalysisCache.shared.store(key, report)
        }
        let map = WfnReport.atomMap(report.atomicNumbers, nuclei: WavefunctionSurfaces.atomPositions(wf), molecule: d.molecule)
        var out = report.json
        out["atoms"] = .array(report.atomicNumbers.enumerated().map { k, z in
            obj(["z": z, "symbol": Elements.symbol(z), "atom": map[k], "name": "\(Elements.symbol(z))\((map[k] ?? k) + 1)"])
        })
        let matches = map.compactMap { $0 }.count == d.molecule.atoms.count && map.allSatisfy { $0 != nil }
        out["matchesStructure"] = .bool(matches)
        if p.optBool("addCharges") == true {
            guard matches else { throw RPCError.badRequest("The wavefunction's atoms don't match the structure.") }
            let n = d.molecule.atoms.count
            let added = try await store.mutate(docId) { doc -> [String] in
                var added: [String] = []
                var r = doc.result ?? CalculationResult()
                var x = r.extrasOrEmpty
                var charges = x.charges
                for s in WavefunctionAnalysis.ChargeScheme.allCases {
                    guard let q = report.charges[s.rawValue] else { continue }
                    var v = [Double](repeating: 0, count: n)
                    for (k, i) in map.enumerated() { if let i, k < q.count { v[i] = q[k] } }
                    let name = WfnReport.chargeSchemeName(s)
                    charges[name] = v
                    added.append(name)
                }
                x.charges = charges
                r.extrasOrEmpty = x
                doc.result = r
                return added
            }
            out["chargesAdded"] = added.json
        }
        return .object(out)
    }
}

// MARK: - console `wfn`, `name`

extension EngineCommandContext: WavefunctionCommandHost {
    func wavefunctionAnalysis(chargeScheme: String?) throws -> String {
        guard let wf = doc.wavefunction else { throw CommandError("needs the wavefunction: open the .fchk, Molden or .wfn file") }
        let prefix = DensityGridCache.prefix(doc.id, wf) + "wfn|"
        guard let r = WavefunctionAnalysisCache.shared.any(prefix) else {
            wfnDisplay = obj(["analyse": true, "charges": chargeScheme])
            return "analysing the wavefunction; run `wfn` again for the numbers"
        }
        if let s = chargeScheme {
            wfnDisplay = obj(["analyse": true, "charges": s])
            return "atoms coloured by \(WfnReport.chargeSchemeName(key: s) ?? s) charges"
        }
        wfnDisplay = obj(["analyse": true, "quiet": true])   // the numbers are printed here already
        let map = WfnReport.atomMap(r.atomicNumbers, nuclei: WavefunctionSurfaces.atomPositions(wf), molecule: molecule)
        return r.consoleText(map: map)
    }

    func identifyStructure() throws -> String {
        guard !molecule.atoms.isEmpty else { throw CommandError("nothing to identify: the structure is empty") }
        identifyRequest = true
        return "asking PubChem what this structure is (only the structure is sent)…"
    }
}
