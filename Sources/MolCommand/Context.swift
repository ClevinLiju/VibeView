import Foundation
import MolCore
import MolIO

/// The application side of the command language. Atom indices crossing this boundary are 0-BASED.
/// Only `molecule`, `selection` and `currentDirectory` are required; everything else has a
/// default (no-op, or throws "not supported") so the app can adopt features incrementally.
public protocol CommandContext: AnyObject {
    var molecule: Molecule { get }
    var selection: Set<Int> { get set }
    var currentDirectory: URL { get set }

    func open(urls: [URL]) throws
    func save(to url: URL, format: MoleculeFileFormat?) throws
    /// Throws when the command may not write `url` (AI agents: AgentFilePolicy). Asked before a command writes a file itself.
    func checkWrite(_ url: URL) throws
    func close()
    /// Replace the molecule as one undoable edit.
    func setMolecule(_ m: Molecule, actionName: String)
    func setHydrogensVisible(_ visible: Bool)
    func setHidden(_ atoms: Set<Int>, hidden: Bool)
    func setStyle(_ style: DisplayStyleName)
    func setColor(_ color: CommandColor, atoms: Set<Int>)
    /// nil turns labels off.
    func setLabels(_ kind: LabelKind?)
    func addMeasurement(atoms: [Int])
    func rotate(axis: Axis, degrees: Double)
    func fitView()
    func viewAlong(_ axis: Axis)
    func addHydrogens() throws
    func cleanGeometry() throws
    /// Synchronous entry point; the app may start its own Task.
    func runXTBOptimization(options: [String]) throws
    func showOrbital(_ which: OrbitalSelector) throws
    /// Orbitals ▸ Localised (Pipek–Mezey) on or off.
    /// `method`: "ibo", "pm" or nil (keep the current one).
    func setLocalizedOrbitals(_ on: Bool, method: String?) throws
    /// Orbital surface mode, one of `OrbitalLookMode.names`.
    func setOrbitalLook(_ mode: String) throws
    func setOrbitalIso(_ iso: OrbitalIsoSetting) throws
    /// Follows localised orbitals along the frames: `mode` "on"/"xtb", "orca" or "gaussian" (a single point per frame), or
    /// "off" to remove them. Returns what was started.
    func followPathOrbitals(_ mode: String) throws -> String
    /// Keeps an orbital on the view in its own colour; nil keeps the one shown, `.off` removes every kept orbital.
    /// Returns the kept orbital's name.
    func keepOrbital(_ which: OrbitalSelector?) throws -> String
    /// 1-based mode number; nil or 0 stops the animation.
    func showVibration(_ mode: Int?) throws
    func exportImage(to url: URL, width: Int?, height: Int?) throws
    /// Full-featured export used by `export image`; the default forwards to `exportImage(to:width:height:)`.
    func exportImage(_ request: ImageExportRequest, to url: URL) throws
    /// `export gif|mp4|mov`: returns a short summary (frames, size).
    func exportAnimation(_ request: AnimationExportRequest, to url: URL) throws -> String
    /// `export csv`.
    func exportTable(_ table: CSVTableName, to url: URL) throws
    /// `export structure`: the format comes from the extension; `allFrames` writes every frame of a trajectory
    /// (multi-frame formats); `selectedOnly` writes only the selected atoms. Returns a short summary.
    func exportStructure(to url: URL, allFrames: Bool, selectedOnly: Bool) throws -> String
    func undo() -> Bool
    func redo() -> Bool
    /// `symmetry show|hide` (SymmetryCommand.swift; default: ignored).
    func showSymmetry(_ request: SymmetryDisplayRequest, tolerance: Double)
}

public extension CommandContext {
    func open(urls: [URL]) throws { throw CommandError("open is not supported here") }
    func save(to url: URL, format: MoleculeFileFormat?) throws { throw CommandError("save is not supported here") }
    func checkWrite(_ url: URL) throws {}
    func close() {}
    func setMolecule(_ m: Molecule, actionName: String) {}
    func setHydrogensVisible(_ visible: Bool) {}
    func setHidden(_ atoms: Set<Int>, hidden: Bool) {}
    func setStyle(_ style: DisplayStyleName) {}
    func setColor(_ color: CommandColor, atoms: Set<Int>) {}
    func setLabels(_ kind: LabelKind?) {}
    func addMeasurement(atoms: [Int]) {}
    func rotate(axis: Axis, degrees: Double) {}
    func fitView() {}
    func viewAlong(_ axis: Axis) {}
    func addHydrogens() throws { throw CommandError("addh is not supported here") }
    func cleanGeometry() throws { throw CommandError("clean is not supported here") }
    func runXTBOptimization(options: [String]) throws { throw CommandError("xtb is not supported here") }
    func showOrbital(_ which: OrbitalSelector) throws { throw CommandError("orbital display is not supported here") }
    func setLocalizedOrbitals(_ on: Bool, method: String?) throws { throw CommandError("localised orbitals are not supported here") }
    func setOrbitalLook(_ mode: String) throws { throw CommandError("orbital display is not supported here") }
    func setOrbitalIso(_ iso: OrbitalIsoSetting) throws { throw CommandError("orbital display is not supported here") }
    func followPathOrbitals(_ mode: String) throws -> String { throw CommandError("orbital display is not supported here") }
    func keepOrbital(_ which: OrbitalSelector?) throws -> String { throw CommandError("orbital display is not supported here") }
    func showVibration(_ mode: Int?) throws { throw CommandError("vibration display is not supported here") }
    func exportImage(to url: URL, width: Int?, height: Int?) throws { throw CommandError("image export is not supported here") }
    func exportImage(_ request: ImageExportRequest, to url: URL) throws {
        try exportImage(to: url, width: request.width, height: request.height)
    }
    func exportAnimation(_ request: AnimationExportRequest, to url: URL) throws -> String { throw CommandError("animation export is not supported here") }
    func exportTable(_ table: CSVTableName, to url: URL) throws { throw CommandError("table export is not supported here") }
    func exportStructure(to url: URL, allFrames: Bool, selectedOnly: Bool) throws -> String {
        try save(to: url, format: nil)
        return "saved \(url.lastPathComponent)"
    }
    func undo() -> Bool { false }
    func redo() -> Bool { false }
}
