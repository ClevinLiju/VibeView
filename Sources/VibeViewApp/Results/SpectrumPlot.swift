import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PlotStick: Equatable {
    var x: Double
    var height: Double
    /// Index into the source array (mode, state, signal).
    var index: Int
    /// Conformer it belongs to in an average (position in `SpectrumPlotData.behind`); nil: the document's own.
    var conformer: Int?
    var label = ""
}

/// Everything a spectrum shows: drawn on screen and in exported pictures by `SpectrumCanvas`, and written as CSV.
struct SpectrumPlotData: Equatable {
    struct Curve: Equatable { var name: String; var points: [SpecPoint] }
    struct Label: Equatable { var x: Double; var text: String }
    struct Integral: Equatable { var points: [SpecPoint]; var text: String }
    struct Legend: Equatable { var text: String; var faint: Bool }

    var xName: String, yName: String
    /// The whole x range.
    var full: ClosedRange<Double>
    /// x falls to the right (wavenumbers, chemical shifts).
    var reversed = false
    var curve: [SpecPoint] = []
    /// The single conformers of an average, drawn faintly.
    var behind: [Curve] = []
    var sticks: [PlotStick] = []
    var measured: [SpecPoint] = []
    var measuredIsPeaks = false
    /// Where sticks start (100 for %T).
    var base = 0.0
    /// nil: from the data, with 0 inside.
    var yRange: ClosedRange<Double>?
    var showsYAxis = true
    /// Sticks as short marks below the axis (NMR) instead of bars.
    var sticksBelow = false
    var labels: [Label] = []
    var integrals: [Integral] = []
    var legend: [Legend] = []
    var format: (Double) -> String = { String(format: "%.0f", $0) }

    static func == (a: Self, b: Self) -> Bool {
        a.xName == b.xName && a.yName == b.yName && a.full == b.full && a.reversed == b.reversed && a.curve == b.curve && a.behind == b.behind
            && a.sticks == b.sticks && a.measured == b.measured && a.base == b.base && a.yRange == b.yRange && a.labels == b.labels
            && a.integrals == b.integrals && a.legend == b.legend
    }

    var yWindow: ClosedRange<Double> {
        if let yRange { return yRange }
        var lo = 0.0, hi = 0.0
        for c in [curve, measured] + behind.map(\.points) { for p in c where p.y.isFinite && full.contains(p.x) { lo = min(lo, p.y); hi = max(hi, p.y) } }
        if !sticksBelow { for s in sticks where full.contains(s.x) { lo = min(lo, s.height); hi = max(hi, s.height) } }
        if hi - lo < 1e-12 { return 0...1 }
        let size = hi - lo
        // Room for the texts above the peaks, and for the marks below the axis.
        let head = labels.isEmpty ? 0.07 : 0.32
        return (sticksBelow ? -0.07 * size : lo < 0 ? lo - 0.07 * size : 0)...(hi + head * size)
    }

    /// Curve (with the conformers), sticks and measured spectrum as a table.
    var csv: String {
        func cell(_ s: String) -> String { s.contains(where: { ",\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        func num(_ v: Double) -> String { String(format: "%.7g", v) }
        var out: [String] = []
        if !curve.isEmpty {
            let more = behind.filter { $0.points.count == curve.count }
            out.append(([xName, more.isEmpty ? yName : "mean " + yName] + more.map(\.name)).map(cell).joined(separator: ","))
            for i in curve.indices { out.append(([curve[i].x, curve[i].y] + more.map { $0.points[i].y }).map(num).joined(separator: ",")) }
            out.append("")
        }
        if !sticks.isEmpty {
            out.append("stick,\(sticksBelow ? "nuclei" : "height"),label")
            for s in sticks { out.append([num(s.x), num(s.height), cell(([s.conformer.flatMap { behind.indices.contains($0) ? behind[$0].name : nil }, s.label].compactMap { $0 }).joined(separator: " "))].joined(separator: ",")) }
        }
        if !legend.isEmpty { out += ["", "average"] + legend.map { cell($0.text) } }
        if !measured.isEmpty { out += ["", "measured x,y as plotted"] + measured.map { num($0.x) + "," + num($0.y) } }
        return out.joined(separator: "\n") + "\n"
    }
}

/// The plot itself. `selected`: index of the highlighted stick.
struct SpectrumCanvas: View {
    let data: SpectrumPlotData
    let window: ClosedRange<Double>
    var selected: Int?
    var hover: CGFloat?

    static let top: CGFloat = 8, bottom: CGFloat = 32, right: CGFloat = 10
    static func left(_ d: SpectrumPlotData) -> CGFloat { d.showsYAxis ? 56 : 12 }

    static func plotRect(_ size: CGSize, _ d: SpectrumPlotData) -> CGRect {
        CGRect(x: left(d), y: top, width: max(10, size.width - left(d) - right), height: max(10, size.height - top - bottom))
    }
    static func x(at px: CGFloat, in r: CGRect, _ w: ClosedRange<Double>, reversed: Bool) -> Double {
        let f = Double((px - r.minX) / r.width)
        return w.lowerBound + (reversed ? 1 - f : f) * (w.upperBound - w.lowerBound)
    }
    static func ticks(_ w: ClosedRange<Double>, about n: Double) -> [Double] {
        let raw = (w.upperBound - w.lowerBound) / max(1, n)
        guard raw > 0, raw.isFinite else { return [] }
        let p = pow(10, floor(log10(raw))), f = raw / p
        let step = (f < 1.5 ? 1 : f < 3.5 ? 2 : f < 7.5 ? 5 : 10) * p
        var k = (w.lowerBound / step).rounded(.up), out: [Double] = []
        while k * step <= w.upperBound + step * 1e-6, out.count < 200 { out.append(k == 0 ? 0 : k * step); k += 1 }
        return out
    }
    static func tickText(_ v: Double, step: Double) -> String {
        let a = abs(v)
        if a >= 1e5 || (a > 0 && a < 1e-3) { return String(format: "%.2g", v) }
        return String(format: "%.\(max(0, min(5, Int(ceil(-log10(max(step, 1e-9)) - 1e-9)))))f", v)
    }

    var body: some View { Canvas { ctx, size in draw(&ctx, size) } }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let r = Self.plotRect(size, data), yw = data.yWindow
        let wx = window.upperBound - window.lowerBound, wy = yw.upperBound - yw.lowerBound
        func px(_ x: Double) -> CGFloat {
            let f = (x - window.lowerBound) / wx
            return r.minX + CGFloat(data.reversed ? 1 - f : f) * r.width
        }
        func py(_ y: Double) -> CGFloat { r.maxY - CGFloat((y - yw.lowerBound) / wy) * r.height }
        func text(_ s: String, _ p: CGPoint, _ anchor: UnitPoint, size: CGFloat = 9.5, color: Color = .secondary) {
            ctx.draw(Text(s).font(.system(size: size)).foregroundStyle(color), at: p, anchor: anchor)
        }
        // Grid and axes.
        let xt = Self.ticks(window, about: Double(r.width / 75)), xStep = xt.count > 1 ? xt[1] - xt[0] : 1
        for t in xt {
            var l = Path(); l.move(to: CGPoint(x: px(t), y: r.minY)); l.addLine(to: CGPoint(x: px(t), y: r.maxY))
            ctx.stroke(l, with: .color(.secondary.opacity(0.16)), lineWidth: 0.5)
            text(Self.tickText(t, step: xStep), CGPoint(x: px(t), y: r.maxY + 3), .top)
        }
        if data.showsYAxis {
            let yt = Self.ticks(yw, about: Double(r.height / 38)), yStep = yt.count > 1 ? yt[1] - yt[0] : 1
            for t in yt {
                var l = Path(); l.move(to: CGPoint(x: r.minX, y: py(t))); l.addLine(to: CGPoint(x: r.maxX, y: py(t)))
                ctx.stroke(l, with: .color(.secondary.opacity(0.16)), lineWidth: 0.5)
                text(Self.tickText(t, step: yStep), CGPoint(x: r.minX - 4, y: py(t)), .trailing)
            }
            var side = ctx
            side.translateBy(x: 8, y: r.midY); side.rotate(by: .degrees(-90))
            side.draw(Text(data.yName).font(.system(size: 10)).foregroundStyle(Color.secondary), at: .zero, anchor: .center)
        }
        text(data.xName, CGPoint(x: r.midX, y: size.height - 1), .bottom, size: 10)
        var axis = Path(); axis.move(to: CGPoint(x: r.minX, y: py(data.base))); axis.addLine(to: CGPoint(x: r.maxX, y: py(data.base)))
        ctx.stroke(axis, with: .color(.secondary.opacity(0.5)), lineWidth: 0.8)

        var plot = ctx
        plot.clip(to: Path(r))
        func line(_ points: [SpecPoint]) -> Path {
            // Only what is in the window, with a neighbour on each side.
            var p = Path(), started = false
            var a = 0, b = points.count
            while a < b { let m = (a + b) / 2; if points[m].x < window.lowerBound { a = m + 1 } else { b = m } }
            for i in max(0, a - 1)..<points.count {
                let q = CGPoint(x: px(points[i].x), y: py(points[i].y))
                if started { p.addLine(to: q) } else { p.move(to: q); started = true }
                if points[i].x > window.upperBound { break }
            }
            return p
        }
        for c in data.behind where !c.points.isEmpty { plot.stroke(line(c.points), with: .color(.secondary.opacity(0.5)), lineWidth: 0.8) }
        for s in data.sticks where s.index != selected || s.conformer != nil { stick(s, on: false) }
        if !data.curve.isEmpty { plot.stroke(line(data.curve), with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round)) }
        if !data.measured.isEmpty {
            if data.measuredIsPeaks {
                for m in data.measured where window.contains(m.x) {
                    var l = Path(); l.move(to: CGPoint(x: px(m.x), y: py(data.base))); l.addLine(to: CGPoint(x: px(m.x), y: py(m.y)))
                    plot.stroke(l, with: .color(MeasuredSpectrumBar.colour.opacity(0.8)), lineWidth: 1.4)
                }
            } else { plot.stroke(line(data.measured), with: .color(MeasuredSpectrumBar.colour), lineWidth: 1.2) }
        }
        for s in data.sticks where s.index == selected && s.conformer == nil { stick(s, on: true) }
        func stick(_ s: PlotStick, on: Bool) {
            guard window.contains(s.x) else { return }
            var l = Path()
            l.move(to: CGPoint(x: px(s.x), y: py(data.base)))
            l.addLine(to: CGPoint(x: px(s.x), y: data.sticksBelow ? py(data.base) + 9 : py(s.height)))
            plot.stroke(l, with: .color(on ? .orange : .secondary.opacity(0.55)), lineWidth: on ? 2.6 : 1.1)
        }

        // NMR integrals: the tallest step takes a third of the plot.
        var ends: [CGPoint] = []
        for g in data.integrals {
            var p = Path()
            let pts = g.points.map { CGPoint(x: px($0.x), y: r.minY + r.height * (0.66 - 0.34 * CGFloat($0.y))) }
            guard let last = pts.last else { continue }
            p.addLines(pts)
            plot.stroke(p, with: .color(.purple.opacity(0.85)), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
            guard last.x > r.minX, last.x < r.maxX - 14 else { continue }
            let up: CGFloat = ends.contains { abs($0.x - last.x) < 24 && abs($0.y - last.y) < 12 } ? 13 : 0
            ends.append(CGPoint(x: last.x, y: last.y - up))
            text(g.text, CGPoint(x: last.x + 3, y: last.y - up), .leading, size: 10, color: .purple)
        }
        // Texts above the peaks, on up to three rows; one that would cover another is left out until there is room.
        var rows: [[ClosedRange<CGFloat>]] = Array(repeating: [], count: r.height > 110 ? 3 : 1)
        for l in data.labels where window.contains(l.x) {
            let t = ctx.resolve(Text(l.text).font(.system(size: 10)).foregroundStyle(Color.primary))
            let half = t.measure(in: size).width / 2 + 4
            guard 2 * half < r.width else { continue }
            let x = min(max(px(l.x), r.minX + half), r.maxX - half), span = (x - half)...(x + half)
            guard let k = rows.firstIndex(where: { $0.allSatisfy { !$0.overlaps(span) } }) else { continue }
            rows[k].append(span)
            ctx.draw(t, at: CGPoint(x: x, y: r.minY + 2 + CGFloat(k) * 13), anchor: .top)
        }
        drawLegend(&ctx, r, py: py, px: px)
        if let hover, r.minX...r.maxX ~= hover {
            var l = Path(); l.move(to: CGPoint(x: hover, y: r.minY)); l.addLine(to: CGPoint(x: hover, y: r.maxY))
            ctx.stroke(l, with: .color(.secondary.opacity(0.45)), style: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
            let x = Self.x(at: hover, in: r, window, reversed: data.reversed)
            let nearRight = hover > r.maxX - 60
            text(data.format(x), CGPoint(x: hover + (nearRight ? -4 : 4), y: r.maxY - 3), nearRight ? .bottomTrailing : .bottomLeading, color: .primary)
        }
    }

    private func drawLegend(_ ctx: inout GraphicsContext, _ r: CGRect, py: (Double) -> CGFloat, px: (Double) -> CGFloat) {
        guard !data.legend.isEmpty else { return }
        let lines = data.legend.map { l in (ctx.resolve(Text(l.text).font(.system(size: 10)).foregroundStyle(Color.primary)), l.faint) }
        let w = (lines.map { $0.0.measure(in: r.size).width }.max() ?? 0) + 34, h = CGFloat(lines.count) * 14 + 6
        guard w < r.width * 0.7, h < r.height * 0.7 else { return }
        let down = data.base > 0   // the bands point down (%T): a lower corner
        // The corner where the curve stays further away.
        func free(_ from: CGFloat, _ to: CGFloat) -> CGFloat {
            data.curve.reduce(CGFloat.infinity) { m, p in
                let x = px(p.x)
                return x >= from && x <= to ? min(m, down ? r.maxY - py(p.y) : py(p.y) - r.minY) : m
            }
        }
        let x = free(r.minX, r.minX + w) > free(r.maxX - w, r.maxX) ? r.minX + 6 : r.maxX - w
        let y = down ? r.maxY - h - 2 : r.minY + (data.labels.isEmpty ? 4 : 44)
        ctx.fill(Path(roundedRect: CGRect(x: x - 4, y: y, width: w, height: h), cornerRadius: 5), with: .style(.background.opacity(0.85)))
        for (i, l) in lines.enumerated() {
            let yy = y + 10 + CGFloat(i) * 14
            var p = Path(); p.move(to: CGPoint(x: x, y: yy)); p.addLine(to: CGPoint(x: x + 16, y: yy))
            ctx.stroke(p, with: .color(l.1 ? .secondary.opacity(0.6) : .accentColor), lineWidth: l.1 ? 1 : 2)
            ctx.draw(l.0, at: CGPoint(x: x + 22, y: yy), anchor: .leading)
        }
    }
}

/// A spectrum that zooms: pinch, or scroll with ⌘; drag or scroll to move the zoomed plot; double-click shows everything.
struct SpectrumPlot: View {
    let data: SpectrumPlotData
    /// The visible part; nil: everything.
    @Binding var window: ClosedRange<Double>?
    var selected: Int?
    var onPick: (PlotStick) -> Void = { _ in }

    @State private var dragStart: ClosedRange<Double>?
    @State private var pinchStart: ClosedRange<Double>?
    @State private var hover: CGFloat?

    static func visible(_ window: ClosedRange<Double>?, in full: ClosedRange<Double>) -> ClosedRange<Double> {
        window.map { clamp($0.lowerBound, $0.upperBound, full) ?? full } ?? full
    }
    /// A window inside `full`, at least a 5000th of it; nil when it is all of it.
    static func clamp(_ lo: Double, _ hi: Double, _ full: ClosedRange<Double>) -> ClosedRange<Double>? {
        let all = full.upperBound - full.lowerBound, span = min(all, max(all / 5000, hi - lo))
        guard span < all * 0.999 else { return nil }
        let c = min(full.upperBound - span / 2, max(full.lowerBound + span / 2, (lo + hi) / 2))
        return (c - span / 2)...(c + span / 2)
    }
    static func zoomed(_ w: ClosedRange<Double>, by f: Double, about at: Double, in full: ClosedRange<Double>) -> ClosedRange<Double>? {
        clamp(at - (at - w.lowerBound) * f, at + (w.upperBound - at) * f, full)
    }

    var body: some View {
        let w = Self.visible(window, in: data.full)
        GeometryReader { geo in
            let r = SpectrumCanvas.plotRect(geo.size, data)
            SpectrumCanvas(data: data, window: w, selected: selected, hover: hover)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture(count: 2).onEnded { _ in window = nil })
                .simultaneousGesture(SpatialTapGesture().onEnded { v in pick(v.location.x, r, w) })
                .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { v in
                    guard window != nil || dragStart != nil else { return }
                    let w0 = dragStart ?? w
                    if dragStart == nil { dragStart = w0 }
                    let d = Double(v.translation.width / r.width) * (w0.upperBound - w0.lowerBound) * (data.reversed ? 1 : -1)
                    window = Self.clamp(w0.lowerBound + d, w0.upperBound + d, data.full)
                }.onEnded { _ in dragStart = nil })
                .simultaneousGesture(MagnifyGesture().onChanged { v in
                    let w0 = pinchStart ?? w
                    if pinchStart == nil { pinchStart = w0 }
                    window = Self.zoomed(w0, by: 1 / max(0.05, Double(v.magnification)), about: SpectrumCanvas.x(at: v.startLocation.x, in: r, w0, reversed: data.reversed), in: data.full)
                }.onEnded { _ in pinchStart = nil })
                .onContinuousHover { p in if case .active(let q) = p { hover = q.x } else { hover = nil } }
                .background(ScrollCatcher { e, at in scroll(e, at, r, w) })
        }
        .accessibilityElement()
        .accessibilityLabel("Spectrum, \(data.yName) against \(data.xName)")
        .accessibilityValue("\(data.sticks.count) lines, shown from \(data.format(w.lowerBound)) to \(data.format(w.upperBound))")
        .help("Click a line to select it. Pinch or ⌘-scroll to zoom, drag to move, double-click to show everything.")
    }

    private func pick(_ px: CGFloat, _ r: CGRect, _ w: ClosedRange<Double>) {
        let x = SpectrumCanvas.x(at: px, in: r, w, reversed: data.reversed)
        if let s = data.sticks.filter({ w.contains($0.x) }).min(by: { abs($0.x - x) < abs($1.x - x) }) { onPick(s) }
    }

    private func scroll(_ e: NSEvent, _ at: CGFloat, _ r: CGRect, _ w: ClosedRange<Double>) -> Bool {
        let k = e.hasPreciseScrollingDeltas ? 1.0 : 12.0
        let dx = Double(e.scrollingDeltaX) * k, dy = Double(e.scrollingDeltaY) * k
        if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.control) {
            let c = min(max(SpectrumCanvas.x(at: at, in: r, w, reversed: data.reversed), w.lowerBound), w.upperBound)
            window = Self.zoomed(w, by: exp(-max(-60, min(60, dy)) * 0.012), about: c, in: data.full)
            return true
        }
        guard window != nil, abs(dx) > 0 || abs(dy) > 0 else { return false }
        let d = (abs(dx) > abs(dy) ? dx : dy) / Double(r.width) * (w.upperBound - w.lowerBound) * (data.reversed ? 1 : -1)
        window = Self.clamp(w.lowerBound + d, w.upperBound + d, data.full)
        return true
    }
}

/// Hands scroll events over its area to `action` (event, x in the view); true: used up.
private struct ScrollCatcher: NSViewRepresentable {
    let action: (NSEvent, CGFloat) -> Bool

    final class Catcher: NSView {
        var action: ((NSEvent, CGFloat) -> Bool)?
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
                guard let self, e.window === self.window, !self.isHiddenOrHasHiddenAncestor else { return e }
                let p = self.convert(e.locationInWindow, from: nil)
                guard self.visibleRect.contains(p) else { return e }
                return self.action?(e, p.x) == true ? nil : e
            }
        }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
    func makeNSView(context: Context) -> Catcher { let v = Catcher(); v.action = action; return v }
    func updateNSView(_ v: Catcher, context: Context) { v.action = action }
}

/// Zoom buttons and the Export menu above a spectrum.
struct SpectrumPlotTools: View {
    @ObservedObject var editor: EditorModel
    let data: SpectrumPlotData
    @Binding var window: ClosedRange<Double>?
    /// "ir", "ecd" …: ends the file name.
    let kind: String

    var body: some View {
        HStack(spacing: 6) {
            Button { zoom(0.6) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in").accessibilityLabel("Zoom in")
            Button { zoom(1 / 0.6) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out").disabled(window == nil).accessibilityLabel("Zoom out")
            Button("All") { window = nil }.fixedSize().help("Show the whole spectrum").disabled(window == nil)
            Menu("Export") {
                Button("Picture (PNG)…") { export(.png) }
                Button("Vector Picture (PDF)…") { export(.pdf) }
                Button("Data (CSV)…") { export(.commaSeparatedText) }
                Divider()
                Button("Copy Picture") { copyPicture() }
            }
            .menuStyle(.borderlessButton).fixedSize().help("Save the plot as it is shown, or its numbers")
        }
        .buttonStyle(.borderless).controlSize(.small)
    }

    private func zoom(_ f: Double) {
        let w = SpectrumPlot.visible(window, in: data.full)
        window = SpectrumPlot.zoomed(w, by: f, about: (w.lowerBound + w.upperBound) / 2, in: data.full)
    }

    private func copyPicture() {
        guard let png = SpectrumExport.png(data, window: window), let image = NSImage(data: png) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        editor.statusMessage = "Copied the spectrum"
    }

    private func export(_ type: UTType) {
        let p = NSSavePanel()
        p.allowedContentTypes = [type]
        p.nameFieldStringValue = "\(editor.tableName)_\(kind).\(type.preferredFilenameExtension ?? "csv")"
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            try SpectrumExport.write(data, window: window, type: type, to: url)
            editor.statusMessage = "Saved \(url.lastPathComponent)"
        } catch { editor.statusMessage = "Couldn't save: \(error.localizedDescription)" }
    }
}

@MainActor enum SpectrumExport {
    static let size = CGSize(width: 900, height: 460)

    private static func picture(_ d: SpectrumPlotData, _ window: ClosedRange<Double>?) -> some View {
        SpectrumCanvas(data: d, window: SpectrumPlot.visible(window, in: d.full)).padding(8)
    }

    /// 3600 × 1840 pixels on white.
    static func png(_ d: SpectrumPlotData, window: ClosedRange<Double>?) -> Data? { PictureExport.png(picture(d, window), size: size) }

    static func write(_ d: SpectrumPlotData, window: ClosedRange<Double>?, type: UTType, to url: URL) throws {
        if type == .commaSeparatedText { try d.csv.write(to: url, atomically: true, encoding: .utf8) }
        else { try PictureExport.write(picture(d, window), size: size, type: type, to: url) }
    }
}
