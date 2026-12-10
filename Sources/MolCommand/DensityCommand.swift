import Foundation
import MolCore

// `density total|spin|esp|elf|nci|off [<isovalue>]` and `excited <n> [difference|hole|electron|nto|nto-electron|off] [<isovalue>]`
// (macOS 7638c55 FeatureCommands.swift): the electron or spin density from the wavefunction, and pictures of an
// excited state from its orbital-pair amplitudes. Contexts that know the wavefunction adopt `DensityCommandHost`.

public protocol DensityCommandHost: AnyObject {
    /// `kind`: "total", "spin", "esp", "elf" or "nci"; nil hides the density. Returns the console line.
    func showDensity(_ kind: String?, isovalue: Double?) throws -> String
    /// `n` is 1-based; `picture`: difference, holeElectron, holeNTO or electronNTO, nil hides it.
    func showExcitedState(_ n: Int, picture: String?, isovalue: Double?) throws -> String
}

extension CommandRegistry {
    /// NCI isovalues are reduced gradients s (0…2); every other isovalue lies between 0 and 1.
    static func densityIsovalue(_ s: String?, max hi: Double = 1) throws -> Double? {
        guard let s else { return nil }
        guard let iso = Double(s), iso > 0, iso < hi else { throw CommandError("isovalue: a number between 0 and \(String(format: "%g", hi))") }
        return iso
    }

    static let densityCommand = CommandDefinition(
        name: "density", aliases: [], usage: "density total|spin|esp|elf|nci|off [<isovalue>]",
        summary: "Draw the electron density, the spin density (α − β), the ESP-mapped density, the electron localisation function (elf, isovalue 0–1) or non-covalent interactions (nci, isovalue = reduced gradient s, default 0.5) from the wavefunction (.fchk, Molden, .wfn or printed orbitals)."
    ) { inv in
        guard let host = inv.context as? DensityCommandHost else { throw CommandError("densities are not available here") }
        let args = inv.arguments.map { $0.lowercased() }
        guard let what = args.first else { throw CommandError("usage: density total|spin|esp|elf|nci|off [isovalue]") }
        if what == "off" || what == "hide" { return CommandOutput(try host.showDensity(nil, isovalue: nil)) }
        let kind: String
        switch what {
        case "total", "electron", "rho": kind = "total"
        case "spin": kind = "spin"
        case "esp", "potential", "mep": kind = "esp"
        case "elf": kind = "elf"
        case "nci", "rdg": kind = "nci"
        default: throw CommandError("density: say total, spin, esp, elf, nci or off")
        }
        return CommandOutput(try host.showDensity(kind, isovalue: try densityIsovalue(args.count > 1 ? args[1] : nil, max: kind == "nci" ? 2 : 1)))
    }

    static let excitedCommand = CommandDefinition(
        name: "excited", aliases: ["state"], usage: "excited <n> [difference|hole|electron|nto|nto-electron|off] [<isovalue>]",
        summary: "Draw excited state n: the difference density (default), hole and electron densities, or the main natural transition orbitals. Needs the output and its .fchk or Molden file."
    ) { inv in
        guard let host = inv.context as? DensityCommandHost else { throw CommandError("excited-state pictures are not available here") }
        let args = inv.arguments.map { $0.lowercased() }
        if args.first == "off" || args.first == "hide" { return CommandOutput(try host.showExcitedState(1, picture: nil, isovalue: nil)) }
        guard let n = args.first.flatMap(Int.init) else { throw CommandError("usage: excited <n> [difference|hole|electron|nto|nto-electron|off] [isovalue]") }
        var pic: String? = "difference"
        if args.count > 1 {
            switch args[1] {
            case "difference", "diff", "delta": pic = "difference"
            case "hole", "electron", "hole-electron", "holeelectron", "both": pic = "holeElectron"
            case "nto", "hole-nto", "nto-hole": pic = "holeNTO"
            case "nto-electron", "electron-nto", "particle": pic = "electronNTO"
            case "off": pic = nil
            default: throw CommandError("excited: unknown picture '\(args[1])'")
            }
        }
        return CommandOutput(try host.showExcitedState(n, picture: pic, isovalue: try densityIsovalue(args.count > 2 ? args[2] : nil)))
    }
}
