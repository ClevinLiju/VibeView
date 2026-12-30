import Foundation
import MolCore
import MolBuild
import enum MolIO.FolderListing
import enum MolCompute.ProgramLocator

// Library sidebar ▸ My Fragments (macOS 2c7e232 / ddd0007 / 42261e9 / ff77034, VibeViewApp/Palette/MyFragments.swift).
// The engine owns the files: one JSON per fragment (MolBuild `UserFragments` format, version 1, interchangeable with
// macOS) in %APPDATA%\VibeView\Fragments (`VIBEVIEW_FRAGMENTS_DIR` overrides it). Every fragment read or written is
// registered with `FragmentLibrary`, so the `placeFragment` edit op places it like a built-in one. Pins of built-in
// fragments are a front-end setting (settings.json `pinnedFragments`, as macOS keeps them in UserDefaults).
//
// fragments.list → {directory, fragments: [UserFragment]}           (sorted by name; corrupt/foreign files skipped)
// fragments.save {docId, atoms?, name} → {fragment}                  (the selection, or the structure; one H = attachment)
// fragments.fromSmiles {smiles, name?} → {fragment}
// fragments.rename {id, name} → {fragment}
// fragments.setAnchor {id, anchor, preview?} → {fragment}             (preview: nothing written, for the picker)
// fragments.delete {id} → {deleted}
// UserFragment = {id, name, category: "user", categoryTitle, anchor, leaving, molecule, sketch, candidates: [{atom, label}]}
// sketch (also on every `build.fragments` entry) = {nodes: [{x, y, label, z}], edges: [{a, b, order}], stub: {anchor, x, y}|null}

enum MyFragmentFiles {
    /// Tests (selftest) point this at a scratch folder.
    nonisolated(unsafe) static var directoryOverride: URL?
    static var directory: URL {
        if let o = directoryOverride { return o }
        if let s = UserFolders.sandbox { return s.appendingPathComponent("Fragments", isDirectory: true) }
        if let d = ProcessInfo.processInfo.environment["VIBEVIEW_FRAGMENTS_DIR"], !d.isEmpty { return URL(fileURLWithPath: d, isDirectory: true) }
        return ProgramLocator.managedDirectory.appendingPathComponent("Fragments", isDirectory: true)
    }
    static func url(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }

    /// The file of a saved fragment: <id>.json, or whatever it is called when it was renamed or copied into the folder.
    static func file(_ id: String) -> URL? {
        func holds(_ u: URL) -> Bool { (try? Data(contentsOf: u)).flatMap { try? UserFragments.decode($0) }?.id == id }
        let own = url(id)
        if holds(own) { return own }
        return savedFiles().first(where: holds)
    }

    /// Every .json file in the folder (which may be a link to one kept elsewhere).
    private static func savedFiles() -> [URL] {
        (FolderListing.items(in: directory) ?? []).filter { !$0.isFolder && $0.url.pathExtension.lowercased() == "json" }.map(\.url)
    }

    /// Every readable fragment in the folder (registered), sorted by name. A file copied in the folder becomes a fragment of its
    /// own, with a new id: otherwise renaming or deleting one of the two could take the other.
    static func loadAll() -> [Fragment] {
        let files = savedFiles().sorted { $0.lastPathComponent < $1.lastPathComponent }
        let read = files.compactMap { u in (try? Data(contentsOf: u)).flatMap { try? UserFragments.decode($0) }.map { (u, $0) } }
        var out: [Fragment] = [], taken = Set(read.filter { $0.lastPathComponent == $1.id + ".json" }.map { $1.id })
        for (u, one) in read {
            var f = one
            if u.lastPathComponent != f.id + ".json", !taken.insert(f.id).inserted {
                f = Fragment(id: newID(), name: f.name, category: f.category, molecule: f.molecule, anchor: f.anchor, leaving: f.leaving)
                guard (try? UserFragments.encode(f).write(to: u, options: .atomic)) != nil else { continue }
            }
            FragmentLibrary.register(f)
            out.append(f)
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// One saved fragment by id (registered), nil if there is no such file.
    static func load(id: String) -> Fragment? {
        guard UserFragments.isValidID(id), let u = file(id), let d = try? Data(contentsOf: u), let f = try? UserFragments.decode(d) else { return nil }
        FragmentLibrary.register(f)
        return f
    }

    static func write(_ f: Fragment) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try UserFragments.encode(f).write(to: file(f.id) ?? url(f.id), options: .atomic)
        } catch { throw RPCError.io("Couldn't save the fragment: \(error.localizedDescription)") }
        FragmentLibrary.register(f)
    }

    static func newID() -> String { "user-" + UUID().uuidString.lowercased() }

    static func cleanName(_ s: String?) throws -> String {
        let n = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw RPCError.badRequest("the fragment needs a name") }
        return String(n.prefix(120))
    }

    // MARK: JSON

    static func sketchJSON(_ s: FragmentSketch) -> JSON {
        let nodes: [JSON] = s.nodes.map { obj(["x": $0.p.x, "y": $0.p.y, "label": $0.label.map { JSON.string($0) } ?? JSON.null, "z": $0.z]) }
        let edges: [JSON] = s.edges.map { obj(["a": $0.a, "b": $0.b, "order": $0.order]) }
        var stub: JSON = .null
        if let a = s.stubAnchor, let t = s.stubTo { stub = obj(["anchor": a, "x": t.x, "y": t.y]) }
        return obj(["nodes": JSON.array(nodes), "edges": JSON.array(edges), "stub": stub])
    }

    static func json(_ f: Fragment) -> JSON {
        let m = f.molecule
        let cands: [JSON] = UserFragments.anchorCandidates(f).map { obj(["atom": $0, "label": "\(Elements.symbol(m.atoms[$0].atomicNumber))\($0 + 1)"]) }
        return obj(["id": f.id, "name": f.name, "category": "user", "categoryTitle": "My Fragments",
                    "anchor": f.anchor, "leaving": f.leaving, "molecule": JSONShapes.molecule(m),
                    "sketch": sketchJSON(FragmentSketch.make(f)), "candidates": JSON.array(cands)])
    }

    static func saved(_ id: String) throws -> Fragment {
        guard let f = load(id: id) else { throw RPCError.notFound("no saved fragment '\(id)'") }
        return f
    }
}

extension Engine {
    func fragmentsList() -> JSON {
        let list: [JSON] = MyFragmentFiles.loadAll().map { MyFragmentFiles.json($0) }
        return obj(["directory": MyFragmentFiles.directory.path, "fragments": JSON.array(list)])
    }

    func fragmentsSave(_ p: Params) async throws -> JSON {
        let d = try await store.get(try p.docId())
        let m = d.molecule
        guard !m.atoms.isEmpty else { throw RPCError.badRequest("the structure is empty") }
        let atoms = try p.optInts("atoms") ?? []
        try checkAtoms(atoms, in: m)
        let name = try MyFragmentFiles.cleanName(p.optString("name"))
        let f: Fragment
        do { f = try UserFragments.make(id: MyFragmentFiles.newID(), name: name, from: m, selection: Set(atoms)) }
        catch let e as UserFragments.Failure { throw RPCError.badRequest(e.message) }
        try MyFragmentFiles.write(f)
        return obj(["fragment": MyFragmentFiles.json(f)])
    }

    func fragmentsFromSmiles(_ p: Params) throws -> JSON {
        let smi = try p.string("smiles").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !smi.isEmpty else { throw RPCError.badRequest("type a SMILES") }
        let m: Molecule
        do { m = try SMILES3D.build(smi) } catch { throw RPCError.parse("Couldn't build '\(smi)': \(error.localizedDescription)") }
        let name = try MyFragmentFiles.cleanName(p.optString("name") ?? smi)
        let f: Fragment
        do { f = try UserFragments.make(id: MyFragmentFiles.newID(), name: name, from: m, selection: []) }
        catch let e as UserFragments.Failure { throw RPCError.badRequest(e.message) }
        try MyFragmentFiles.write(f)
        return obj(["fragment": MyFragmentFiles.json(f)])
    }

    func fragmentsRename(_ p: Params) throws -> JSON {
        let f = try MyFragmentFiles.saved(try p.string("id"))
        let name = try MyFragmentFiles.cleanName(p.optString("name"))
        var m = f.molecule; m.title = name
        let g = Fragment(id: f.id, name: name, category: f.category, molecule: m, anchor: f.anchor, leaving: f.leaving)
        try MyFragmentFiles.write(g)
        return obj(["fragment": MyFragmentFiles.json(g)])
    }

    func fragmentsSetAnchor(_ p: Params) throws -> JSON {
        let f = try MyFragmentFiles.saved(try p.string("id"))
        let a = try p.int("anchor")
        guard let g = UserFragments.withAnchor(f, a) else { throw RPCError.badRequest("atom \(a + 1) carries no hydrogen to replace") }
        if !p.bool("preview", default: false) { try MyFragmentFiles.write(g) }
        return obj(["fragment": MyFragmentFiles.json(g)])
    }

    func fragmentsDelete(_ p: Params) throws -> JSON {
        let id = try p.string("id")
        guard UserFragments.isValidID(id) else { throw RPCError.badRequest("not a saved fragment id: '\(id)'") }
        let u = MyFragmentFiles.file(id) ?? MyFragmentFiles.url(id)
        let existed = FileManager.default.fileExists(atPath: u.path)
        if existed {
            do { try FileManager.default.removeItem(at: u) } catch { throw RPCError.io("Couldn't delete the fragment: \(error.localizedDescription)") }
        }
        return obj(["deleted": existed])
    }
}
