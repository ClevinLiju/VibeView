import Foundation
#if os(Windows)
import WinSDK
#endif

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

    /// One name in a folder, as the system lists it.
    public struct Item: Sendable {
        public let url: URL
        public let isFolder: Bool
        public let isHidden: Bool
    }

    /// Everything directly in `folder`, in no particular order; nil when it can't be listed (not there, or no permission).
    public static func items(in folder: URL) -> [Item]? {
        #if os(Windows)
        // Names and attributes in one go, without opening a file. Foundation's contentsOfDirectory(at:) gives up at the first entry
        // that may not be opened or is a broken link (the root of every drive has one: nothing was shown there), finds nothing in
        // a folder that is itself a link, and opens each file, which the virus scanner then reads.
        var data = WIN32_FIND_DATAW()
        let search = (systemPath(folder) + "*").withCString(encodedAs: UTF16.self) {
            FindFirstFileExW($0, FindExInfoBasic, &data, FindExSearchNameMatch, nil, DWORD(FIND_FIRST_EX_LARGE_FETCH))
        }
        guard let search, search != INVALID_HANDLE_VALUE else {
            return GetLastError() == DWORD(ERROR_FILE_NOT_FOUND) ? [] : nil   // []: an empty drive
        }
        defer { FindClose(search) }
        var out: [Item] = []
        repeat {
            let name = withUnsafeBytes(of: &data.cFileName) { String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self) }
            if name == "." || name == ".." { continue }
            let attributes = data.dwFileAttributes
            var isFolder = attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            // A junction (…3) or symbolic link (…C) counts as what it leads to; a broken one is left out.
            if attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0, [0xA000_0003, 0xA000_000C].contains(data.dwReserved0) {
                var leadsToFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(name, isDirectory: false).path, isDirectory: &leadsToFolder) else { continue }
                isFolder = leadsToFolder.boolValue
            }
            out.append(Item(url: folder.appendingPathComponent(name, isDirectory: isFolder), isFolder: isFolder,
                            isHidden: attributes & DWORD(FILE_ATTRIBUTE_HIDDEN) != 0))
        } while FindNextFileW(search, &data)
        return out
        #else
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isHiddenKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { return nil }
        return urls.map { u in
            let v = try? u.resourceValues(forKeys: keys)
            #if os(macOS)
            let isPackage = v?.isPackage == true   // bundles (.app…) are files on macOS
            #else
            let isPackage = false                  // swift-corelibs-foundation flags any folder called "x.app"
            #endif
            return Item(url: u, isFolder: v?.isDirectory == true && !isPackage, isHidden: v?.isHidden == true)
        }
        #endif
    }

    /// Whether `url` is a folder, also one without the permission to look inside (FileManager.fileExists takes that for missing).
    public static func isFolder(_ url: URL) -> Bool {
        #if os(Windows)
        let attributes = systemPath(url).withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        return attributes != INVALID_FILE_ATTRIBUTES && attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
        #else
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
        #endif
    }

    #if os(Windows)
    /// `folder` as Windows takes it, ending in "\"; a long one without ".." and with the prefix that lifts the limit of 260 characters.
    private static func systemPath(_ folder: URL) -> String {
        var p = folder.path.replacingOccurrences(of: "/", with: "\\")
        if p.hasPrefix("\\"), p.dropFirst(2).first == ":" { p.removeFirst() }   // "/C:/x"
        if !p.hasSuffix("\\") { p += "\\" }
        guard p.utf16.count > 240, !p.hasPrefix("\\\\?\\") else { return p }
        var full = [UInt16](repeating: 0, count: 32_768)
        let n = p.withCString(encodedAs: UTF16.self) { GetFullPathNameW($0, DWORD(full.count), &full, nil) }
        if n > 0, Int(n) < full.count { p = String(decoding: full.prefix(Int(n)), as: UTF16.self) }
        return p.hasPrefix("\\\\") ? "\\\\?\\UNC\\" + p.dropFirst(2) : "\\\\?\\" + p
    }
    #endif

    /// Entries directly inside `folder` (not recursive). An unreadable folder gives an empty list.
    /// `extraExtensions` (lowercase, no dot) are listed as well, e.g. the Windows app's `.vibeview` sessions.
    public static func entries(in folder: URL, extraExtensions: Set<String> = []) -> [Entry] {
        entries(items(in: folder) ?? [], extraExtensions: extraExtensions)
    }

    /// What the browser shows of a listing, in its order.
    public static func entries(_ items: [Item], extraExtensions: Set<String> = []) -> [Entry] {
        var folders: [Entry] = [], files: [Entry] = []
        for i in items where !i.isHidden && !i.url.lastPathComponent.hasPrefix(".") {
            if i.isFolder { folders.append(Entry(url: i.url, isFolder: true)) }
            else if isOpenable(i.url, extra: extraExtensions) { files.append(Entry(url: i.url, isFolder: false)) }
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
