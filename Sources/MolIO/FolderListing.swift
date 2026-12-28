import Foundation

/// What the Files browser shows for one folder: its subfolders and the files VibeView can open, folders first,
/// then files, each in Explorer/Finder order ("file2" before "file10"). Hidden files and packages are skipped.
/// (macOS 0.6.1 FolderListing; the Windows engine serves it as `files.list`, Methods+Files.swift.)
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

    public static func isOpenable(_ url: URL, extra: Set<String> = []) -> Bool {
        let e = url.pathExtension.lowercased()
        return openableExtensions.contains(e) || extra.contains(e) || POSCARFormat.matchesFileName(url.lastPathComponent)
            || MoleculeFileFormat.knownName(url.lastPathComponent) != nil
    }

    /// Entries directly inside `folder` (not recursive). An unreadable folder gives an empty list.
    /// `extraExtensions` (lowercase, no dot) are listed as well, e.g. the Windows app's `.vibeview` sessions.
    public static func entries(in folder: URL, extraExtensions: Set<String> = []) -> [Entry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return [] }
        var folders: [Entry] = [], files: [Entry] = []
        for u in urls {
            if u.lastPathComponent.hasPrefix(".") { continue }   // skipsHiddenFiles does not cover dot files everywhere
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isHidden == true { continue }
            if v?.isDirectory == true {
                #if os(macOS)
                if v?.isPackage == true { continue }   // bundles (.app…) are files on macOS
                #endif
                // Elsewhere swift-corelibs-foundation flags folders such as "x.app" as packages, but
                // Windows has no packages: they are ordinary folders.
                folders.append(Entry(url: u, isFolder: true))
            } else if isOpenable(u, extra: extraExtensions) {
                files.append(Entry(url: u, isFolder: false))
            }
        }
        let order: (Entry, Entry) -> Bool = { naturalLess($0.name, $1.name) }
        return folders.sorted(by: order) + files.sorted(by: order)
    }

    /// Explorer/Finder order: case-insensitive, runs of digits compared by value ("mol2" < "mol10").
    /// (localizedStandardCompare is not reliable in swift-corelibs-foundation on Windows.)
    public static func naturalLess(_ a: String, _ b: String) -> Bool {
        let x = Array(a.lowercased().unicodeScalars), y = Array(b.lowercased().unicodeScalars)
        var i = 0, j = 0
        let isDigit: (Unicode.Scalar) -> Bool = { $0.value >= 48 && $0.value <= 57 }
        while i < x.count && j < y.count {
            if isDigit(x[i]) && isDigit(y[j]) {
                var i2 = i, j2 = j
                while i2 < x.count && isDigit(x[i2]) { i2 += 1 }
                while j2 < y.count && isDigit(y[j2]) { j2 += 1 }
                // Compare digit runs by value: strip leading zeros, then length, then digits.
                let ra = x[i..<i2].drop { $0 == "0" }, rb = y[j..<j2].drop { $0 == "0" }
                if ra.count != rb.count { return ra.count < rb.count }
                for (p, q) in zip(ra, rb) where p != q { return p.value < q.value }
                if (i2 - i) != (j2 - j) { return (i2 - i) < (j2 - j) }
                i = i2; j = j2
            } else {
                if x[i] != y[j] { return x[i].value < y[j].value }
                i += 1; j += 1
            }
        }
        if (x.count - i) != (y.count - j) { return (x.count - i) < (y.count - j) }
        return a < b
    }
}
