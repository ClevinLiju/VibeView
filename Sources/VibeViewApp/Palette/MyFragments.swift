import SwiftUI
import AppKit
import MolCore
import MolBuild

/// Library sidebar ▸ My Fragments: fragments the user saved (from a structure, a selection or a SMILES) and built-in
/// fragments they pinned. Saved ones live as JSON in `~/Library/Application Support/VibeView/Fragments/`
/// (`VIBEVIEW_FRAGMENTS_DIR` overrides it) and are registered with `FragmentLibrary`, so sketching uses them like any
/// other fragment. Shared by every window.
@MainActor
final class MyFragmentsStore: ObservableObject {
    static let shared = MyFragmentsStore()
    @Published private(set) var saved: [Fragment] = []
    @Published private(set) var pinned: [String] = UserDefaults.standard.stringArray(forKey: pinnedKey) ?? []
    /// With `VIBEVIEW_FRAGMENTS_DIR` set (tests, README shots) pins go to their own key, never the user's list.
    private static var pinnedKey: String { AppEnv.isSet("FRAGMENTS_DIR") ? "vibeview.fragments.pinned.test" : "vibeview.fragments.pinned" }

    static var directory: URL {
        if let d = AppEnv.value("FRAGMENTS_DIR") { return URL(fileURLWithPath: d, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VibeView/Fragments", isDirectory: true)
    }

    private init() { load() }

    func load() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil)) ?? []
        var out: [Fragment] = []
        for u in files where u.pathExtension == "json" {
            guard let d = try? Data(contentsOf: u), let f = try? UserFragments.decode(d) else { continue }   // skip foreign/corrupt files
            FragmentLibrary.register(f)
            out.append(f)
        }
        saved = out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func url(_ id: String) -> URL { Self.directory.appendingPathComponent(id + ".json") }

    func write(_ f: Fragment) throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        try UserFragments.encode(f).write(to: url(f.id), options: .atomic)
        FragmentLibrary.register(f)
        FragmentThumbnails.invalidate(f.id)
        saved.removeAll { $0.id == f.id }
        saved.append(f)
        saved.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func delete(_ id: String) {
        try? FileManager.default.removeItem(at: url(id))
        saved.removeAll { $0.id == id }
        for e in EditorRegistry.live where e.payload == .fragment(id) { e.payload = .element(6) }
    }

    func rename(_ id: String, to name: String) throws {
        guard let f = saved.first(where: { $0.id == id }) else { return }
        var m = f.molecule; m.title = name
        try write(Fragment(id: f.id, name: name, category: f.category, molecule: m, anchor: f.anchor, leaving: f.leaving))
    }

    func setAnchor(_ id: String, _ anchor: Int) throws {
        guard let f = saved.first(where: { $0.id == id }), let g = UserFragments.withAnchor(f, anchor) else { return }
        try write(g)
    }

    func isPinned(_ id: String) -> Bool { pinned.contains(id) }
    func pin(_ id: String) { guard !pinned.contains(id) else { return }; pinned.append(id); savePins() }
    func unpin(_ id: String) { pinned.removeAll { $0 == id }; savePins() }
    private func savePins() { UserDefaults.standard.set(pinned, forKey: Self.pinnedKey) }

    static func newID() -> String { "user-" + UUID().uuidString.lowercased() }
}

// MARK: - Actions with prompts (AppKit alerts, so they work from the sidebar and the 3D view's menu alike)

@MainActor
enum MyFragmentsActions {
    /// Save the selection (or the whole structure) as a fragment. One selected hydrogen marks the attachment.
    static func saveAsFragment(_ editor: EditorModel) {
        guard !editor.molecule.atoms.isEmpty else { return }
        let suggested = editor.molecule.title.isEmpty ? "My fragment" : editor.molecule.title
        guard let name = prompt(title: "Save as Fragment", info: saveInfo(editor), value: suggested, button: "Save") else { return }
        do {
            let f = try UserFragments.make(id: MyFragmentsStore.newID(), name: name, from: editor.molecule, selection: editor.selection)
            try MyFragmentsStore.shared.write(f)
            editor.statusMessage = "Saved “\(name)” to My Fragments"
        } catch { fail(error) }
    }

    private static func saveInfo(_ e: EditorModel) -> String {
        let sel = e.selection
        if sel.count == 1, let i = sel.first, e.molecule.atoms.indices.contains(i), e.molecule.atoms[i].atomicNumber == 1 {
            return "The whole structure, attached through the selected hydrogen."
        }
        if !sel.isEmpty && sel.count < e.molecule.atoms.count {
            return "The \(sel.count) selected atoms, attached where the selection is cut from the rest. Right-click the fragment later to change the attachment point."
        }
        return "The whole structure. Select one hydrogen first to choose where it attaches, or right-click the fragment later ▸ Set Attachment Point."
    }

    static func fromSMILES() {
        guard let smi = prompt(title: "Fragment from SMILES", info: "The fragment is built in 3D and attaches through its first carbon with a hydrogen (change it later by right-clicking).",
                               value: "", button: "Next", placeholder: "e.g. CC(C)(C)OC(=O)") else { return }
        do {
            let m = try SMILES3D.build(smi)
            guard let name = prompt(title: "Name the Fragment", info: smi, value: smi, button: "Save") else { return }
            try MyFragmentsStore.shared.write(try UserFragments.make(id: MyFragmentsStore.newID(), name: name, from: m, selection: []))
        } catch { fail(error) }
    }

    static func rename(_ f: Fragment) {
        guard let name = prompt(title: "Rename Fragment", info: "", value: f.name, button: "Rename") else { return }
        do { try MyFragmentsStore.shared.rename(f.id, to: name) } catch { fail(error) }
    }

    static func setAttachment(_ f: Fragment) {
        let candidates = UserFragments.anchorCandidates(f)
        guard !candidates.isEmpty else { return }
        let box = AnchorBox(f.anchor)
        let a = NSAlert()
        a.messageText = "Set Attachment Point"
        a.informativeText = "Choose the atom that bonds to the structure; one of its hydrogens is replaced."
        let host = NSHostingView(rootView: AnchorPicker(fragment: f, candidates: candidates, box: box))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        a.accessoryView = host
        a.addButton(withTitle: "Set"); a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do { try MyFragmentsStore.shared.setAnchor(f.id, box.anchor) } catch { fail(error) }
    }

    static func confirmDelete(_ f: Fragment) {
        let a = NSAlert()
        a.messageText = "Delete “\(f.name)”?"
        a.informativeText = "It is removed from My Fragments. Structures already built with it are not changed."
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { MyFragmentsStore.shared.delete(f.id) }
    }

    private static func prompt(title: String, info: String, value: String, button: String, placeholder: String = "") -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = value; field.placeholderString = placeholder
        a.accessoryView = field
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private static func fail(_ error: Error) {
        let a = NSAlert()
        a.messageText = "Couldn't save the fragment"
        a.informativeText = error.localizedDescription
        a.runModal()
    }
}

@MainActor private final class AnchorBox: ObservableObject {
    @Published var anchor: Int
    init(_ a: Int) { anchor = a }
}

/// Atom list for Set Attachment Point, with the fragment's drawing showing the chosen stub.
private struct AnchorPicker: View {
    let fragment: Fragment
    let candidates: [Int]
    @ObservedObject var box: AnchorBox

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            let preview = UserFragments.withAnchor(fragment, box.anchor) ?? fragment
            Image(nsImage: NSImage(size: NSSize(width: 120, height: 120), flipped: true) { r in
                FragmentSketch.make(preview).draw(in: r, ink: .labelColor, accent: .controlAccentColor); return true
            })
            .frame(width: 120, height: 120)
            Picker("Bonds through", selection: $box.anchor) {
                ForEach(candidates, id: \.self) { i in
                    Text("\(ElementInfo.symbol(fragment.molecule.atoms[i].atomicNumber))\(i + 1)").tag(i)
                }
            }
            .pickerStyle(.radioGroup).labelsHidden()
        }
        .padding(8)
    }
}

// MARK: - Sidebar section

struct MyFragmentsSection: View {
    @ObservedObject var editor: EditorModel
    @ObservedObject var store = MyFragmentsStore.shared
    let search: String

    var body: some View {
        let pinned = store.pinned.compactMap { FragmentLibrary.fragment(id: $0) }.filter(matches)
        let saved = store.saved.filter(matches)
        Section {
            if store.pinned.isEmpty && store.saved.isEmpty {
                Text("Save a structure or selection with +, or right-click a fragment below ▸ Add to My Fragments.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(pinned) { f in
                FragmentRow(editor: editor, id: f.id, name: f.name)
                    .contextMenu { Button("Remove from My Fragments") { store.unpin(f.id) } }
            }
            ForEach(saved) { f in
                FragmentRow(editor: editor, id: f.id, name: f.name, generation: FragmentThumbnails.generation(of: f.id))
                    .contextMenu {
                        Button("Rename…") { MyFragmentsActions.rename(f) }
                        Button("Set Attachment Point…") { MyFragmentsActions.setAttachment(f) }
                        Divider()
                        Button("Delete…") { MyFragmentsActions.confirmDelete(f) }
                    }
            }
        } header: {
            HStack {
                Text("My Fragments")
                Spacer()
                Menu {
                    Button(editor.selection.isEmpty ? "Save Structure as Fragment…" : "Save Selection as Fragment…") { MyFragmentsActions.saveAsFragment(editor) }
                        .disabled(editor.molecule.atoms.isEmpty)
                    Button("From SMILES…") { MyFragmentsActions.fromSMILES() }
                } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Add a fragment")
            }
        }
    }

    private func matches(_ f: Fragment) -> Bool { search.isEmpty || f.name.localizedCaseInsensitiveContains(search) }
}

/// One fragment row (thumbnail + name); click to sketch with it.
struct FragmentRow: View {
    @ObservedObject var editor: EditorModel
    let id: String
    let name: String
    var generation = 0
    var body: some View {
        let on = editor.payload == .fragment(id)
        Button {
            editor.payload = .fragment(id); editor.tool = .build
        } label: {
            HStack(spacing: 8) {
                FragmentThumbnail(id: id, side: 30, generation: generation)
                Text(name)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Color.accentColor : Color.primary)
        .fontWeight(on ? .semibold : .regular)
    }
}
