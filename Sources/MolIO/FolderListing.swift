import Foundation

/// What the Files browser shows for one folder: its subfolders and the files VibeView can open, folders first,
/// then files, each in Finder order ("file2" before "file10"). Hidden files and packages are skipped.
public enum FolderListing {
    public struct Entry: Sendable, Hashable, Identifiable {
        public let url: URL
        public let isFolder: Bool
        public var id: URL { url }
        public var name: String { url.lastPathComponent }
    }

    /// Extensions shown as openable: every format's extensions, plus `.inp`/`.input` (ORCA, Molden companions).
    public static let openableExtensions: Set<String> = {
        var s = Set(MoleculeFileFormat.allCases.flatMap(\.fileExtensions))
        s.insert("input")
        return s
    }()

    public static func isOpenable(_ url: URL) -> Bool {
        openableExtensions.contains(url.pathExtension.lowercased()) || POSCARFormat.matchesFileName(url.lastPathComponent)
            || MoleculeFileFormat.knownName(url.lastPathComponent) != nil
    }

    /// Entries directly inside `folder` (not recursive). An unreadable folder gives an empty list.
    public static func entries(in folder: URL) -> [Entry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return [] }
        var folders: [Entry] = [], files: [Entry] = []
        for u in urls {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if v?.isPackage != true { folders.append(Entry(url: u, isFolder: true)) }
            } else if isOpenable(u) {
                files.append(Entry(url: u, isFolder: false))
            }
        }
        let order: (Entry, Entry) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return folders.sorted(by: order) + files.sorted(by: order)
    }
}
