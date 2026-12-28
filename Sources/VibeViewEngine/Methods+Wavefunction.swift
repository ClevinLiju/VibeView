import Foundation
import MolCore
import MolIO
import MolAnalysis

/// Why a document cannot draw orbital surfaces, and what the user can do about it (`analysis.orbitals`
/// `noSurfacesReason`, shown by the Orbitals panel in a pop-up). Also which orbitals have no coefficients when the
/// wavefunction was rebuilt from a log that prints only some of them (Gaussian pop=regular).
enum WavefunctionDiagnostics {
    /// 0-based indices of orbitals whose coefficients are all zero (not printed in the source file).
    static func missingOrbitals(_ set: MOCoefficients) -> [Int] {
        let n = set.basisCount
        guard n > 0 else { return [] }
        return set.coefficients.withUnsafeBufferPointer { c in
            (0..<set.orbitalCount).filter { mo in
                let row = c[(mo * n)..<((mo + 1) * n)]
                return !row.contains { $0 != 0 }
            }
        }
    }

    /// Human-readable reason surfaces cannot be drawn, nil when they can.
    static func noSurfacesReason(_ d: EngineDocument) -> String? {
        if d.wavefunction != nil || d.volumes.contains(where: { $0.name.hasPrefix("MO ") }) { return nil }
        let name = d.path.map { ($0 as NSString).lastPathComponent } ?? d.displayTitle
        let stem = d.path.map { CompanionFiles.baseName(of: ($0 as NSString).lastPathComponent) } ?? "job"
        var parts: [String] = []

        // A checkpoint next to the file: the formchk route.
        if let chk = d.companions.first(where: { $0.role == .binary && $0.url.pathExtension.lowercased() == "chk" }) {
            let c = chk.url.lastPathComponent
            if d.formchkPending {
                return "The orbitals are in the checkpoint \(c), which is being converted with formchk. They appear when the conversion finishes."
            }
            if chk.note.contains("formchk not found") {
                parts.append("The orbitals are in the binary checkpoint \(c), but formchk was not found. Add the Gaussian folder to PATH or set GAUSS_EXEDIR (or set the formchk path in Calculation Setup), then reopen the file; or run `formchk \(c) \(stem).fchk` and open the .fchk.")
            } else if let r = chk.note.range(of: "automatic formchk failed: "), ["from another calculation", "can't read", "no finished calculation"].contains(where: chk.note.contains) {
                var why = String(chk.note[r.upperBound...])
                if why.hasSuffix(")") { why.removeLast() }
                parts.append(why.prefix(1).uppercased() + why.dropFirst() + (why.hasSuffix(".") ? "" : "."))
            } else if let r = chk.note.range(of: "automatic formchk failed") {
                parts.append("The orbitals are in the binary checkpoint \(c), but the automatic conversion did not give them (\(chk.note[r.lowerBound...].trimmingCharacters(in: CharacterSet(charactersIn: "() ")))). Run `formchk \(c) \(stem).fchk` and open the .fchk.")
            } else {
                parts.append("The orbitals are in the binary checkpoint \(c). Convert it with `formchk \(c) \(stem).fchk` and open the .fchk.")
            }
        }
        if let wfc = d.companions.first(where: { $0.role == .wavefunction && !$0.used }) {
            parts.append("\(wfc.url.lastPathComponent) next to the file was not used: \(wfc.note).")
        }
        let text: String? = d.path.flatMap { p in
            (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int).flatMap { $0 < 400_000_000 ? $0 : nil } != nil
                ? (try? readText(URL(fileURLWithPath: p))) : nil
        }

        switch d.format {
        case .gaussianOutput?:
            if let t = text {
                let g = GaussianLogOrbitals.diagnose(t)
                if !g.hasCoefficients {
                    parts.append("\(name) does not print the MO coefficients. Add pop=full to the route (with gfinput, so the basis set is printed too), keep the %chk file and open its .fchk, or write a wavefunction file with output=wfn.")
                } else if let f = g.failure {
                    var s = "\(name) prints MO coefficients, but they cannot be used: \(f)."
                    if !g.hasBasisPrintout { s += " Add gfinput to the route so the basis set is printed in the log." }
                    if g.basisName != nil, !g.libraryHasBasis, !g.hasBasisPrintout {
                        s += " Basis sets VibeView can rebuild without gfinput: \(StandardBasisLibrary.names.joined(separator: ", "))."
                    }
                    parts.append(s)
                }
            } else if parts.isEmpty {
                parts.append("Gaussian logs carry orbitals only with pop=full (and gfinput). Open the .fchk of the run instead (formchk <name>.chk).")
            }
        case .orcaOutput?:
            var s: String
            if let t = text {
                let o = OrcaOutputOrbitals.diagnose(t)
                if !o.hasCoefficients || !o.hasBasisPrintout {
                    // Say what is missing from the output, and only suggest input lines the input does not have.
                    let asked = o.inputHasLargePrint || o.inputPrintsMOs
                    var missing: [String] = []
                    if !o.hasBasisPrintout && !o.inputHasPrintBasis { missing.append("! PrintBasis") }
                    if !o.hasCoefficients && !asked { missing.append("%output Print[P_MOs] 1 end") }
                    s = "\(name) does not print the \(o.hasCoefficients ? "basis set" : (o.hasBasisPrintout ? "MO coefficients" : "basis set or MO coefficients"))."
                    if !o.hasBasisPrintout && o.inputHasLargePrint && !o.inputHasPrintBasis {
                        s += " Its input has LargePrint, but the output has no BASIS SET IN INPUT FORMAT block, which VibeView needs with the coefficients."
                    }
                    if (!o.hasCoefficients && asked) || (!o.hasBasisPrintout && o.inputHasPrintBasis) {
                        s += " The input asks for \(!o.hasCoefficients && asked ? "the orbitals" : "the basis set"), but the output has no such block (the run may have stopped before it was printed)."
                    }
                    s += missing.isEmpty ? " Re-run it" : " Add \(missing.joined(separator: " and ")) to the input"
                } else {
                    s = "\(name) prints MO coefficients and the basis set, but VibeView could not read them: \(o.failure ?? "unknown format"). Open a Molden file of the run instead"
                }
            } else { s = "ORCA outputs carry orbitals only with ! PrintBasis and Print[P_MOs]" }
            s += ", or convert the orbitals with `orca_2mkl \(stem) -molden` and open \(stem).molden.input (VibeView picks it up automatically when it is next to the output)."
            parts.append(s)
        case .qchemOutput?:
            let q = text.map { QChemOutputOrbitals.diagnose($0) }
            if let f = q?.failure {
                parts.append("\(name) prints orbitals, but they cannot be used: \(f). Add PRINT_ORBITALS TRUE and MOLDEN_FORMAT TRUE to $rem, which print them with the basis set, and re-run it; or open the .fchk that GUI 2 writes.")
            } else {
                parts.append("\(name) does not print the orbitals. Add PRINT_ORBITALS TRUE and MOLDEN_FORMAT TRUE to $rem and re-run it: VibeView reads them from the output. Or add GUI 2 and open the .fchk it writes.")
            }
        case .xtbOutput?:
            parts.append("Re-run xtb with --molden and open the molden.input it writes.")
        case .cube?:
            parts.append("This cube file holds no orbital (its data sets are not named \"MO n\"). Use Surfaces to draw its isosurface.")
        case .formattedCheckpoint?, .molden?, .aimWavefunction?:
            parts.append("\(name) has orbital energies but no basis set / MO coefficients.")
        default:
            if parts.isEmpty {
                parts.append("\(name) has no wavefunction. Open a file that does: Gaussian .fchk (or .chk via formchk), Molden (.molden, .molden.input), AIM .wfn/.wfx, a Gaussian log with pop=full, a Q-Chem output with PRINT_ORBITALS and MOLDEN_FORMAT, an ORCA output with PrintBasis and Print[P_MOs], or an orbital cube.")
            }
        }
        return parts.isEmpty ? "No wavefunction (basis set and MO coefficients) was found for \(name)." : parts.joined(separator: " ")
    }
}
