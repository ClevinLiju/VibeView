import Foundation
import MolCore
import MolIO

/// Why the open file cannot draw orbital surfaces and what the user can do about it (port of the Windows 0.5.1
/// engine's `noSurfacesReason` and the Orbitals panel's pop-up). Shown once per file and reason.
@MainActor enum OrbitalDiagnostics {
    struct Explanation { var key: String; var reason: String; var steps: [String] }

    private static var shown = Set<String>()

    /// nil when surfaces can be drawn (a wavefunction, or a cube holding MOs).
    static func explain(_ e: EditorModel) -> Explanation? {
        if e.wavefunction != nil { return nil }
        if let vols = e.result?.volumes, vols.keys.contains(where: { $0.hasPrefix("MO ") }) || vols.count == 1 { return nil }
        let url = e.fileURL
        let name = url?.lastPathComponent ?? (e.molecule.title.isEmpty ? "this file" : e.molecule.title)
        let stem = url.map { CompanionFiles.baseName(of: $0.lastPathComponent) } ?? "job"
        var parts: [String] = []

        // A checkpoint next to the file: the formchk route.
        if let chk = e.companions.first(where: { $0.role == .binary && $0.url.pathExtension.lowercased() == "chk" }) {
            let c = chk.url.lastPathComponent
            if chk.note.contains("formchk not found") {
                parts.append("The orbitals are in the binary checkpoint \(c), but formchk was not found. Set the Gaussian path in Preferences ▸ Programs, then reopen the file; or run `formchk \(c) \(stem).fchk` and open the .fchk.")
            } else if let r = chk.note.range(of: "automatic formchk failed") {
                parts.append("The orbitals are in the binary checkpoint \(c), but the automatic conversion failed (\(chk.note[r.lowerBound...].trimmingCharacters(in: CharacterSet(charactersIn: "() ")))). Run `formchk \(c) \(stem).fchk` and open the .fchk.")
            } else {
                parts.append("The orbitals are in the binary checkpoint \(c). Convert it with `formchk \(c) \(stem).fchk` and open the .fchk.")
            }
        }
        if let wfc = e.companions.first(where: { $0.role == .wavefunction && !$0.used }) {
            parts.append("\(wfc.url.lastPathComponent) next to the file was not used: \(wfc.note).")
        }
        let text: String? = url.flatMap { u in
            let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? Int.max
            return size < 400_000_000 ? (try? String(contentsOf: u, encoding: .utf8)) : nil
        }
        let format = url.flatMap { u in text.flatMap { MoleculeFileFormat.detect(contents: $0, fileName: u.lastPathComponent) } ?? MoleculeFileFormat.detect(url: u) }
        var steps: [String] = []

        switch format {
        case .gaussianOutput?:
            if let t = text {
                let g = GaussianLogOrbitals.diagnose(t)
                if !g.hasCoefficients {
                    parts.append("\(name) does not print the MO coefficients.")
                } else if let f = g.failure {
                    var s = "\(name) prints MO coefficients, but they cannot be used: \(f)."
                    if !g.hasBasisPrintout { s += " Add gfinput to the route so the basis set is printed in the log." }
                    if g.basisName != nil, !g.libraryHasBasis, !g.hasBasisPrintout {
                        s += " Basis sets VibeView can rebuild without gfinput: \(StandardBasisLibrary.names.joined(separator: ", "))."
                    }
                    parts.append(s)
                }
            }
            steps = ["Open the formatted checkpoint (\(stem).fchk), or put it next to the log file: VibeView picks it up automatically.",
                     "Only a .chk? Convert it with formchk: formchk \(stem).chk \(stem).fchk (VibeView runs formchk for you when it finds Gaussian: Preferences ▸ Programs).",
                     "Re-running? Keep %chk=… in the input, or add pop=full gfinput to print the orbital coefficients (output=wfn writes a wavefunction file)."]
        case .orcaOutput?:
            if let t = text {
                let o = OrcaOutputOrbitals.diagnose(t)
                if !o.hasCoefficients || !o.hasBasisPrintout {
                    var missing: [String] = []
                    if !o.hasBasisPrintout { missing.append("! PrintBasis") }
                    if !o.hasCoefficients { missing.append("%output Print[P_MOs] 1 end") }
                    parts.append("\(name) does not print the \(o.hasCoefficients ? "basis set" : (o.hasBasisPrintout ? "MO coefficients" : "basis set or MO coefficients")). Add \(missing.joined(separator: " and ")) to the input.")
                } else {
                    parts.append("\(name) prints MO coefficients, but they cannot be used: \(o.failure ?? "unknown format").")
                }
            }
            steps = ["Open a Molden file of the run (\(stem).molden.input), or put it next to the output: VibeView picks it up automatically.",
                     "Only the .gbw? Convert it with orca_2mkl \(stem) -molden.",
                     "Re-running? Add ! PrintBasis and %output Print[P_MOs] 1 end to print the orbital coefficients."]
        case .qchemOutput?:
            parts.append("Q-Chem outputs do not carry orbitals VibeView can read.")
            steps = ["Open the .fchk written by Q-Chem (GUI = 2 in $rem), or a Molden file (MOLDEN_FORMAT TRUE)."]
        case .xtbOutput?:
            steps = ["Re-run xtb with --molden and open the molden.input it writes."]
        case .cube?:
            parts.append("This cube file holds no orbital (its data sets are not named \"MO n\").")
        case .formattedCheckpoint?, .molden?, .aimWavefunction?:
            parts.append("\(name) has orbital energies but no basis set / MO coefficients.")
        default:
            steps = ["Open a file that contains the wavefunction: Gaussian .fchk, Molden (.molden, .molden.input), AIM .wfn/.wfx, or an orbital cube.",
                     "Re-run the calculation with the orbitals written out (Gaussian %chk + formchk, ORCA orca_2mkl -molden, xtb --molden)."]
        }
        let reason = parts.isEmpty
            ? "\(name) lists the orbital energies but not the molecular-orbital coefficients (the wavefunction), so VibeView can draw the level diagram but not the orbital shapes."
            : parts.joined(separator: " ")
        return Explanation(key: (url?.path ?? name) + "|" + reason, reason: reason, steps: steps)
    }

    /// Shows the explanation once per file and reason.
    static func presentIfNeeded(_ e: EditorModel, window: Ptr?) {
        guard let x = explain(e), shown.insert(x.key).inserted else { return }
        var detail = x.reason
        if !x.steps.isEmpty { detail += "\n\nWhat you can do:\n" + x.steps.map { "• " + $0 }.joined(separator: "\n") }
        detail += "\n\nThe level diagram, energies and occupations stay available. This message is shown once for this file."
        detail += "\n\nCompute with xtb runs a fast GFN2-xTB single point (semi-empirical, minimal basis) on this geometry and shows its orbitals."
        Dialogs.alert(window: window, "Orbital surfaces unavailable", detail: detail, buttons: ["Open File…", "Compute with xtb", "OK"], cancel: 2, defaultButton: 2) { i in
            if i == 0 { MainWindow.focused?.openDialog() }
            if i == 1 { e.computeWavefunctionXTB() }
        }
    }
}
