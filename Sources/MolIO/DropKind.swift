import Foundation

/// What VibeView does with a file or folder dropped on a window or the Dock icon.
public enum DropKind: Equatable, Sendable {
    /// Add to the Files sidebar.
    case folder
    /// A saved `.vibeview` session.
    case session
    /// SMILES or CSV/TSV list: opens as a collection (grid of 2D drawings).
    case collection
    /// MD coordinates (XTC, TRR, DCD, mdcrd): played on the window's structure when the atom counts agree,
    /// otherwise opened with the structure found next to it.
    case trajectory
    /// Anything else: opened as a structure or calculation document.
    case structure

    public static func classify(_ url: URL) -> DropKind {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            // Packages such as .app are folders too, but nobody browses those for structures.
            return url.pathExtension.isEmpty || !["app", "bundle", "framework"].contains(url.pathExtension.lowercased()) ? .folder : .structure
        }
        return classify(fileExtension: url.pathExtension)
    }

    public static func classify(fileExtension ext: String) -> DropKind {
        switch ext.lowercased() {
        case "vibeview": return .session
        case "smi", "smiles", "csv", "tsv": return .collection
        case _ where MDTrajectoryFormat.forExtension(ext) != nil: return .trajectory
        default: return .structure
        }
    }
}
