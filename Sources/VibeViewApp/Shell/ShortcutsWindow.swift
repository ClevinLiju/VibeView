import SwiftUI

/// Help ▸ Keyboard Shortcuts (⌘/): every shortcut in one searchable window.
/// Keep this list in step with the menus in VibeViewApp.swift and the 3D view's keys (MoleculeSCNView.keyDown).
struct ShortcutEntry: Identifiable, Hashable {
    let keys: String
    let action: String
    var id: String { keys + action }
}

struct ShortcutSection: Identifiable {
    let title: String
    let entries: [ShortcutEntry]
    var id: String { title }
}

enum ShortcutCatalog {
    private static func e(_ k: String, _ a: String) -> ShortcutEntry { ShortcutEntry(keys: k, action: a) }

    static let sections: [ShortcutSection] = [
        ShortcutSection(title: "Files", entries: [
            e("⌘N", "New window"),
            e("⌘O", "Open"),
            e("⇧⌘O", "Find molecule by name or ID"),
            e("⌘S", "Save"),
            e("⇧⌘A", "Add layer from files"),
            e("⌥⌘S", "Save session"),
            e("⌥⌘O", "Open session"),
            e("⇧⌘E", "Export image"),
            e("⌘W", "Close window"),
        ]),
        ShortcutSection(title: "Edit", entries: [
            e("⌘Z", "Undo"),
            e("⇧⌘Z", "Redo"),
            e("⌘C", "Copy the selection or structure as XYZ (3D view focused)"),
            e("⌘V", "Paste coordinates, a structure file or SMILES (3D view focused)"),
            e("⌥⌘V", "Paste structure (from anywhere in the window)"),
            e("⇧⌘V", "Paste over the selected atom (a hydrogen or another atom with one bond)"),
            e("T or ⇧L", "Label the atom under the pointer in the 2D editor (R1, Ar…)"),
            e("⌥⇧⌘C", "Copy image"),
            e("⌥⌘A", "Select all atoms"),
            e("⇧⌘I", "Invert selection"),
            e("⌫ or ⌘⌫", "Delete selected atoms"),
        ]),
        ShortcutSection(title: "Tools", entries: [
            e("⌘1", "Orbit"),
            e("⌘2", "Pick (lasso)"),
            e("⌘3", "Shift (move the selection)"),
            e("⌘4", "Sketch"),
            e("⌘5", "Link (bonds)"),
            e("⌘6", "Gauge (measure)"),
            e("⇧⌘H", "Add hydrogens"),
            e("⌥⇧⌘H", "Remove hydrogens"),
            e("⌥⌘K", "Optimise with xtb"),
        ]),
        ShortcutSection(title: "View", entries: [
            e("⌘K", "Command palette"),
            e("⌃⌘1 … ⌃⌘5", "Ball and stick, tubes, wireframe, space filling, cartoon"),
            e("⌃⌘H", "Show or hide hydrogens"),
            e("⌘0", "Fit to window"),
            e("⌥⌘L", "Library sidebar"),
            e("⌥⌘I", "Inspector"),
            e("⇧⌘C", "Command line"),
            e("⌥⌘R", "Results panel"),
            e("⌥⌘Z", "Z-matrix"),
            e("⌥⌘D", "2D drawing and SMILES"),
            e("⇧⌘L", "Layers"),
        ]),
        ShortcutSection(title: "3D view (when it has focus)", entries: [
            e("F", "Fit to view"),
            e("1 / ⌃1", "Look from the front / back"),
            e("3 / ⌃3", "Look from the right / left"),
            e("7 / ⌃7", "Look from the top / bottom"),
            e("O", "Toggle orthographic and perspective"),
            e("Drag", "Orbit"),
            e("⌥-drag or right-drag", "Pan"),
            e("⇧-drag", "Box select"),
            e("⌥⇧-drag", "Lasso select"),
            e("Scroll or pinch", "Zoom (trackpad: two-finger scroll orbits)"),
            e("⌥-click atom (Sketch)", "Grow a bonded atom"),
            e("⌥-click bond", "Delete the bond"),
        ]),
        ShortcutSection(title: "Calculate and windows", entries: [
            e("⌥⌘C", "New calculation"),
            e("⌥⌘X", "xtb settings"),
            e("⌥⌘J", "Job queue"),
            e("⌥⌘E", "Energy diagram"),
            e("⌘,", "Settings"),
            e("⌘/", "This list"),
        ]),
    ]

    static func filtered(_ query: String) -> [ShortcutSection] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return sections }
        return sections.compactMap { s in
            let hits = s.entries.filter { $0.action.lowercased().contains(q) || $0.keys.lowercased().contains(q) || s.title.lowercased().contains(q) }
            return hits.isEmpty ? nil : ShortcutSection(title: s.title, entries: hits)
        }
    }
}

struct ShortcutsView: View {
    @State private var query = ""

    var body: some View {
        let sections = ShortcutCatalog.filtered(query)
        ScrollView {
            if sections.isEmpty {
                Text("No shortcut matches “\(query)”").foregroundStyle(.secondary).padding(40)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 28, alignment: .top)], alignment: .leading, spacing: 24) {
                ForEach(sections) { s in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.title).font(.headline)
                        ForEach(s.entries) { en in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(en.keys)
                                    .font(.system(.body, design: .rounded).monospacedDigit())
                                    .frame(width: 130, alignment: .trailing)
                                    .foregroundStyle(.primary)
                                Text(en.action).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .padding(24)
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search shortcuts")
        .frame(minWidth: 420, minHeight: 360)
    }
}
