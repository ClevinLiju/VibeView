import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MolCore
import MolAnalysis
import MolRender

/// The chains as wrapped lines of one-letter codes under the 3D view, with the secondary structure above them in the cartoon's
/// colours. The selection is the one of the 3D view: click or drag selects residues, double-click zooms to one.
struct SequencePanel: View {
    @ObservedObject var editor: EditorModel
    @State private var data: StructureSequence?
    @State private var loading = true
    @State private var search = ""
    @State private var hits: [StructureSequence.Hit] = []
    @State private var hit = 0
    @State private var hover: Spot?
    @State private var dragFrom: Spot?
    @State private var before: Set<Int> = []
    @FocusState private var searching: Bool

    struct Spot: Equatable { var chain: Int, cell: Int }
    /// One line on the screen: a chain's title, or some of its residues.
    private struct Line: Identifiable {
        var id: Int
        var chain: Int
        var range: Range<Int>?
        var y: CGFloat
        var height: CGFloat { range == nil ? SequencePanel.titleHeight : SequencePanel.lineHeight }
    }
    static let cell: CGFloat = 11, lineHeight: CGFloat = 36, titleHeight: CGFloat = 24, gutter: CGFloat = 52

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let data, !data.chains.isEmpty { sequences(data) } else {
                Text(loading ? "Reading the sequence…" : "This structure has no protein or nucleic acid chains.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(editor.molecule.atoms.count)|\(editor.molecule.assembly ?? "")|\(editor.recordsRevision)") {
            loading = true
            if let s = await editor.loadStructureSequence() { data = s; find(select: false) }
            loading = false
        }
        .onAppear { if let t = editor.sequenceFind { search = t; editor.sequenceFind = nil } }
        .onChange(of: editor.sequenceFind) { _, t in if let t { search = t; editor.sequenceFind = nil; find(select: false) } }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("Sequence").font(.headline)
            Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            TextField("Find a motif or a number", text: $search)
                .textFieldStyle(.roundedBorder).frame(width: 180).focused($searching)
                .help("NXS finds N, any residue, S; N[ST] finds NS and NT; 87 or A:87 finds a residue. Return goes to the next match")
                .onSubmit { if hits.isEmpty { find(select: true) } else { hit = (hit + 1) % hits.count; selectHit() } }
                .onChange(of: search) { _, _ in find(select: false) }
            if !search.isEmpty { Text(hits.isEmpty ? "No match" : "\(min(hit + 1, hits.count)) of \(hits.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            Menu("FASTA") {
                Button("Copy All Chains") { copy(selected: false) }
                Button("Copy Selected Residues") { copy(selected: true) }.disabled(editor.selection.isEmpty)
                Divider()
                Button("Save…") { save() }
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(data?.chains.isEmpty ?? true)
            Button { editor.showSequence = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("Hide the sequence").accessibilityLabel("Hide the sequence")
        }
        .controlSize(.small).padding(.horizontal, 10).padding(.vertical, 6)
    }

    private var status: String {
        guard let data else { return "" }
        if let h = hover, data.chains.indices.contains(h.chain), data.chains[h.chain].cells.indices.contains(h.cell) {
            let c = data.chains[h.chain], x = c.cells[h.cell]
            if x.name.isEmpty { return "Chain \(c.id) \(x.number): not in the structure" }
            let ss = data.secondaryStructure(x).map { s in
                switch s.kind { case .helix: " · helix"; case .strand: " · strand"; case .loop, .nucleic: "" }
            } ?? ""
            return "\(x.name) \(x.number)\(c.id.isEmpty ? "" : " · chain \(c.id)")" + (x.group < 0 ? " · not resolved" : ss)
        }
        let n = selectedGroups(data).count
        return n > 0 ? "\(n) residue\(n == 1 ? "" : "s") selected" : "\(data.chains.count) chain\(data.chains.count == 1 ? "" : "s")"
    }

    private func selectedGroups(_ d: StructureSequence) -> Set<Int> {
        let g = d.residues.atomGroup
        return Set(editor.selection.compactMap { $0 < g.count && g[$0] >= 0 ? g[$0] : nil })
    }

    // MARK: Lines

    private func perLine(_ width: CGFloat) -> Int { max(10, Int((width - Self.gutter - 24) / Self.cell) / 10 * 10) }

    private func lines(_ d: StructureSequence, _ width: CGFloat) -> [Line] {
        let n = perLine(width)
        var out: [Line] = [], y: CGFloat = 0
        func add(_ chain: Int, _ range: Range<Int>?) { let l = Line(id: out.count, chain: chain, range: range, y: y); out.append(l); y += l.height }
        for (c, chain) in d.chains.enumerated() {
            add(c, nil)
            for a in stride(from: 0, to: chain.cells.count, by: n) { add(c, a..<min(a + n, chain.cells.count)) }
        }
        return out
    }

    private func sequences(_ d: StructureSequence) -> some View {
        GeometryReader { geo in
            let all = lines(d, geo.size.width), selected = selectedGroups(d)
            let colours = d.atomCount == editor.molecule.atoms.count ? CartoonLayerBuilder.residueColors(d.protein, options: editor.renderOptions) : []
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(all) { l in
                            Group {
                                if let r = l.range { residues(d, l.chain, r, selected, colours) } else { title(d.chains[l.chain]) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).frame(height: l.height)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { v in
                        if let s = spot(v.location, all), let g = group(d, s) { editor.focusResidue(atoms: d.residues.atoms[g]) }
                    })
                    .simultaneousGesture(SpatialTapGesture().onEnded { v in tap(spot(v.location, all), d) })
                    .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { v in drag(v, all, d) }.onEnded { _ in dragFrom = nil })
                    .onContinuousHover { p in if case .active(let q) = p { hover = spot(q, all) } else { hover = nil } }
                }
                .onChange(of: hit) { _, _ in reveal(all, scroll) }
                .onChange(of: hits) { _, _ in reveal(all, scroll) }
            }
        }
    }

    private func reveal(_ all: [Line], _ scroll: ScrollViewProxy) {
        guard hits.indices.contains(hit), let l = all.first(where: { $0.chain == hits[hit].chain && $0.range?.contains(hits[hit].start) == true }) else { return }
        withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(l.id, anchor: .center) }
    }

    private func title(_ c: StructureSequence.Chain) -> some View {
        HStack(spacing: 6) {
            Text("Chain \(c.id.isEmpty ? "–" : c.id)").fontWeight(.semibold)
            Text(c.name.isEmpty ? c.kind.rawValue : c.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Text("\(c.count) residues\(c.full && c.missing > 0 ? ", \(c.missing) not resolved" : "")").foregroundStyle(.secondary)
        }
        .font(.callout).padding(.leading, 10)
    }

    private func residues(_ d: StructureSequence, _ chain: Int, _ range: Range<Int>, _ selected: Set<Int>, _ colours: [RGBA]) -> some View {
        let cells = d.chains[chain].cells
        let found = hits.filter { $0.chain == chain && $0.start < range.upperBound && $0.start + $0.length > range.lowerBound }
        return Canvas { ctx, size in
            func x(_ i: Int) -> CGFloat { Self.gutter + CGFloat(i - range.lowerBound) * Self.cell }
            ctx.draw(Text(cells[range.lowerBound].number).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.secondary),
                     at: CGPoint(x: Self.gutter - 6, y: 24), anchor: .trailing)
            for h in found {
                let a = max(h.start, range.lowerBound), b = min(h.start + h.length, range.upperBound)
                ctx.fill(Path(roundedRect: CGRect(x: x(a), y: 16, width: CGFloat(b - a) * Self.cell, height: 16), cornerRadius: 3), with: .color(.yellow.opacity(0.35)))
            }
            for i in range {
                let c = cells[i], on = c.group >= 0 && selected.contains(c.group)
                let colour = colours.indices.contains(c.residue) ? Color(red: colours[c.residue].r, green: colours[c.residue].g, blue: colours[c.residue].b) : Color.secondary
                if on { ctx.fill(Path(CGRect(x: x(i), y: 16, width: Self.cell, height: 16)), with: .color(.accentColor.opacity(0.4))) }
                if c.residue >= 0 {
                    // Helix: a thick bar; strand: an arrow; anything else: a line.
                    let kind = d.protein.ss[c.residue].kind
                    let last = i + 1 >= cells.count || cells[i + 1].residue != c.residue + 1 || d.protein.ss[cells[i + 1].residue].kind != kind
                    switch kind {
                    case .helix: ctx.fill(Path(CGRect(x: x(i), y: 5, width: Self.cell + 0.3, height: 7)), with: .color(colour))
                    case .strand where last:
                        var p = Path()
                        p.move(to: CGPoint(x: x(i), y: 3)); p.addLine(to: CGPoint(x: x(i) + Self.cell, y: 8.5)); p.addLine(to: CGPoint(x: x(i), y: 14)); p.closeSubpath()
                        ctx.fill(p, with: .color(colour))
                    case .strand: ctx.fill(Path(CGRect(x: x(i), y: 6.5, width: Self.cell + 0.3, height: 4)), with: .color(colour))
                    case .loop, .nucleic: ctx.fill(Path(CGRect(x: x(i), y: 7.8, width: Self.cell + 0.3, height: 1.4)), with: .color(colour))
                    }
                }
                let text = Text(String(c.letter)).font(.system(size: 12, weight: c.modified && !c.name.isEmpty ? .bold : .regular, design: .monospaced))
                ctx.draw(text.foregroundStyle(c.group < 0 ? Color.secondary.opacity(0.6) : Color.primary), at: CGPoint(x: x(i) + Self.cell / 2, y: 24))
                if (i - range.lowerBound) % 10 == 9, i + 1 < range.upperBound {
                    ctx.fill(Path(CGRect(x: x(i + 1) - 0.3, y: 30, width: 0.6, height: 4)), with: .color(.secondary))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Chain \(d.chains[chain].id), from residue \(cells[range.lowerBound].number)")
        .accessibilityValue(String(cells[range].map(\.letter)))
    }

    // MARK: Pointer

    private func spot(_ p: CGPoint, _ all: [Line]) -> Spot? {
        guard let l = all.last(where: { $0.y <= p.y }), p.y < l.y + l.height, let r = l.range else { return nil }
        let i = r.lowerBound + Int(((p.x - Self.gutter) / Self.cell).rounded(.down))
        return p.x >= Self.gutter && r.contains(i) ? Spot(chain: l.chain, cell: i) : nil
    }
    /// While dragging, the ends of a line count for what lies beyond them.
    private func nearest(_ p: CGPoint, _ all: [Line]) -> Spot? {
        guard let l = all.last(where: { $0.y <= max(0, p.y) }) else { return nil }
        guard let r = l.range else { return Spot(chain: l.chain, cell: 0) }
        return Spot(chain: l.chain, cell: min(max(r.lowerBound + Int(((p.x - Self.gutter) / Self.cell).rounded(.down)), r.lowerBound), r.upperBound - 1))
    }
    private func group(_ d: StructureSequence, _ s: Spot) -> Int? { let g = d.chains[s.chain].cells[s.cell].group; return g >= 0 ? g : nil }
    private func atoms(_ d: StructureSequence, _ a: Spot, _ b: Spot) -> Set<Int> {
        let (a, b) = (a.chain, a.cell) <= (b.chain, b.cell) ? (a, b) : (b, a)
        var out = Set<Int>()
        for c in a.chain...b.chain {
            let n = d.chains[c].cells.count, lo = c == a.chain ? a.cell : 0, hi = c == b.chain ? b.cell : n - 1
            guard lo <= hi else { continue }
            for x in d.chains[c].cells[lo...hi] where x.group >= 0 { out.formUnion(d.residues.atoms[x.group]) }
        }
        return out.filter { $0 < editor.molecule.atoms.count }
    }

    private func tap(_ s: Spot?, _ d: StructureSequence) {
        guard let s else { editor.selection = []; return }
        let own = atoms(d, s, s), keys = NSEvent.modifierFlags
        if keys.contains(.command) || keys.contains(.shift) {
            if !own.isEmpty, own.isSubset(of: editor.selection) { editor.selection.subtract(own) } else { editor.selection.formUnion(own) }
        } else { editor.selection = own }
    }

    private func drag(_ v: DragGesture.Value, _ all: [Line], _ d: StructureSequence) {
        if dragFrom == nil {
            dragFrom = nearest(v.startLocation, all)
            before = NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty ? [] : editor.selection
        }
        guard let a = dragFrom, let b = nearest(v.location, all) else { return }
        let s = before.union(atoms(d, a, b))
        if s != editor.selection { editor.selection = s }
        hover = b
    }

    // MARK: Finding and FASTA

    private func find(select: Bool) {
        let t = search.trimmingCharacters(in: .whitespaces)
        hits = t.isEmpty ? [] : data.flatMap { $0.find(number: t) ?? $0.find(motif: t) } ?? []
        hit = 0
        if select { selectHit() }
    }
    private func selectHit() {
        guard let d = data, hits.indices.contains(hit) else { return }
        let h = hits[hit]
        editor.selection = atoms(d, Spot(chain: h.chain, cell: h.start), Spot(chain: h.chain, cell: h.start + h.length - 1))
    }

    private func fasta(selected: Bool) -> String {
        guard let d = data else { return "" }
        return d.fasta(source: d.entryID.isEmpty ? editor.tableName : d.entryID, selected: selected ? selectedGroups(d) : nil)
    }
    private func copy(selected: Bool) {
        let t = fasta(selected: selected)
        guard !t.isEmpty else { editor.statusMessage = "No residues selected"; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
        editor.statusMessage = "Copied the sequence (FASTA)"
    }
    private func save() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(editor.tableName).fasta"
        p.allowedContentTypes = [UTType(filenameExtension: "fasta") ?? .plainText]
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try fasta(selected: false).write(to: u, atomically: true, encoding: .utf8); editor.statusMessage = "Saved \(u.lastPathComponent)" }
        catch { editor.statusMessage = "Couldn't save: \(error.localizedDescription)" }
    }
}
