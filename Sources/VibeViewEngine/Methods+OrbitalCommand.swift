import Foundation
import MolCore
import MolIO
import MolCommand

/// `orbital …` in the console. Every command of a line is appended to `view.orbitalActions` in order, so
/// `orbital homo; orbital keep; orbital lumo` reaches the front end (orbitals.js) as three steps; `view.orbital` holds
/// the last one that shows, hides or localises.
extension EngineCommandContext {
    /// The orbital on the view, as the front end sends it with `command.execute` (`shownOrbital`).
    struct ShownOrbital {
        var index: Int   // 0-based
        var beta: Bool
        var label: String

        init(index: Int, beta: Bool, label: String) { self.index = index; self.beta = beta; self.label = label }
        init?(_ j: JSON?) {
            guard let j, let i = j["index"]?.intValue, i >= 0 else { return nil }
            index = i
            beta = j["spin"]?.stringValue == "beta"
            label = j["label"]?.stringValue ?? "MO \(i + 1)"
        }
        var json: [String: JSON] {
            ["index": index.json, "number": (index + 1).json, "spin": .string(beta ? "beta" : "alpha"), "label": .string(label)]
        }
    }

    /// Finds the orbital a selector names: alpha (or restricted) set, 1-based numbers.
    private func resolveOrbital(_ which: OrbitalSelector) throws -> ShownOrbital {
        var occupied: [Int] = []
        var all: [Int] = []
        if let wf = doc.wavefunction, wf.alpha.orbitalCount > 0 {
            all = Array(1...wf.alpha.orbitalCount)
            occupied = wf.alpha.occupiedCount > 0 ? Array(1...wf.alpha.occupiedCount) : []
        } else if let orbs = doc.result?.orbitals.filter({ $0.spin != .beta }), !orbs.isEmpty {
            all = orbs.map(\.index)
            occupied = orbs.filter(\.occupied).map(\.index)
        } else {
            throw CommandError("this document has no orbitals")
        }
        guard let homo = occupied.max() else { throw CommandError("no occupied orbitals") }
        let idx: Int
        let label: String
        switch which {
        case .homo(let k): (idx, _) = homo.addingReportingOverflow(k); label = k == 0 ? "HOMO" : "HOMO\(k > 0 ? "+" : "−")\(k.magnitude)"
        case .lumo(let k): (idx, _) = (homo + 1).addingReportingOverflow(k); label = k == 0 ? "LUMO" : "LUMO\(k > 0 ? "+" : "−")\(k.magnitude)"
        case .index(let n): idx = n; label = "MO \(n)"
        case .off: throw CommandError("no orbital named")
        }
        guard all.contains(idx) else { throw CommandError("no orbital \(idx)") }
        return ShownOrbital(index: idx - 1, beta: false, label: label)
    }

    func showOrbital(_ which: OrbitalSelector) throws {
        if which == .off {
            shownOrbital = nil
            orbital = obj(["off": true])
        } else {
            let o = try resolveOrbital(which)
            shownOrbital = o
            orbital = .object(o.json)
        }
        orbitalActions.append(orbital)
    }

    /// `orbital localised [on|off|ibo|pm]` / `orbital canonical` (Methods+Localization.swift): the Orbitals tab switches.
    func setLocalizedOrbitals(_ on: Bool, method: String?) throws {
        guard doc.wavefunction != nil else { throw CommandError("localised orbitals need a wavefunction (.fchk, Molden or .wfn file)") }
        orbital = obj(["localized": on, "method": method])
        orbitalActions.append(orbital)
    }

    func setOrbitalLook(_ mode: String) throws {
        guard OrbitalLookMode.names.contains(mode) else { throw CommandError("unknown orbital look '\(mode)'") }
        orbitalActions.append(obj(["look": mode]))
    }

    func setOrbitalIso(_ iso: OrbitalIsoSetting) throws {
        switch iso {
        case .value(let v): orbitalActions.append(obj(["iso": v]))
        case .enclosed(let f): orbitalActions.append(obj(["enclosed": f]))
        }
    }

    func keepOrbital(_ which: OrbitalSelector?) throws -> String {
        if which == .off { orbitalActions.append(obj(["keep": "off"])); return "" }
        let o: ShownOrbital
        if let w = which { o = try resolveOrbital(w) } else if let s = shownOrbital { o = s } else {
            throw CommandError("no orbital is shown: name one, e.g. 'orbital keep homo'")
        }
        // As with the Keep button: the shown orbital becomes the kept one, so the next one picked joins it.
        if let s = shownOrbital, s.index == o.index, s.beta == o.beta { shownOrbital = nil }
        orbitalActions.append(obj(["keep": JSON.object(o.json)]))
        return o.label.contains("(") || o.label.hasPrefix("MO ") ? o.label : "\(o.label) (MO \(o.index + 1))"
    }

    func followPathOrbitals(_ mode: String) throws -> String {
        guard mode != "off" else { orbitalActions.append(obj(["path": "off"])); return "path orbitals removed" }
        guard doc.pathGeometries.count > 1 else { throw CommandError("this document has no path (IRC, scan or optimisation frames)") }
        let program: QCProgram = mode == "orca" ? .orca : mode == "gaussian" ? .gaussian : .xtb
        // "on" with orbitals already followed only keeps the reacting ones again; the front end knows.
        if !(mode == "on" && pathOrbitalsReady) {
            guard programAvailable(program) else { throw CommandError("\(program.title) not installed") }
        }
        orbitalActions.append(obj(["path": mode]))
        if mode == "on" && pathOrbitalsReady { return "reacting orbitals kept along the path" }
        return program == .xtb ? "following orbitals along the path (xtb at each frame)…"
            : "following orbitals along the path (\(program.title) single points)…"
    }
}

extension EngineDocument {
    /// The geometries orbitals are followed along: an IRC or scan profile's points when they all have one, else the frames.
    var pathGeometries: [Molecule] {
        if pathIsProfile { return result?.extras?.profile?.points.compactMap(\.geometry) ?? [] }
        guard frames.count > 1, frames.allSatisfy({ $0.atoms.count == molecule.atoms.count }) else { return [] }
        return frames
    }

    /// Whether those geometries are the points of an IRC or scan profile.
    var pathIsProfile: Bool {
        guard let p = result?.extras?.profile, p.points.count > 1 else { return false }
        return p.points.allSatisfy { $0.geometry?.atoms.count == molecule.atoms.count }
    }
}
