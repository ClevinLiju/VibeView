import SwiftUI
import AppKit
import MolAnalysis
import MolRender

/// How orbital surfaces are drawn: colors for occupied and virtual orbitals, display mode and grid quality.
public struct OrbitalLook: Codable, Equatable, Sendable {
    public var occupied: OrbitalColorScheme = .occupied     // red (+) / blue (−)
    public var virtual: OrbitalColorScheme = .virtual       // green (+) / yellow (−)
    public var mode: SurfaceDisplayMode = .transparent
    public var quality: OrbitalGridQuality = .normal
    /// Glass mode: one hue per kind, a pale positive lobe and a dark negative one.
    public var glassOccupied: RGBA = RGBA(0.30, 0.45, 0.82)   // steel blue
    public var glassVirtual: RGBA = RGBA(0.58, 0.36, 0.82)    // violet
    /// When set, the isovalue is chosen so the lobes enclose this share of the orbital's electron (0.8 = 80 %)
    /// instead of the fixed isovalue.
    public var enclosedFraction: Double? = nil
    /// Opacity of glass lobes away from their rims (Settings ▸ Results).
    public var glassOpacity: Double = 0.6
    static let glassOpacityRange: ClosedRange<Double> = 0.15...0.9

    public init() {}
    private enum CodingKeys: String, CodingKey { case occupied, virtual, mode, quality, glassOccupied, glassVirtual, enclosedFraction, glassOpacity }
    // Settings saved by older versions lack the newer keys.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let def = OrbitalLook()
        occupied = try c.decodeIfPresent(OrbitalColorScheme.self, forKey: .occupied) ?? def.occupied
        virtual = try c.decodeIfPresent(OrbitalColorScheme.self, forKey: .virtual) ?? def.virtual
        mode = (try? c.decodeIfPresent(SurfaceDisplayMode.self, forKey: .mode)) ?? def.mode
        quality = (try? c.decodeIfPresent(OrbitalGridQuality.self, forKey: .quality)) ?? def.quality
        glassOccupied = try c.decodeIfPresent(RGBA.self, forKey: .glassOccupied) ?? def.glassOccupied
        glassVirtual = try c.decodeIfPresent(RGBA.self, forKey: .glassVirtual) ?? def.glassVirtual
        enclosedFraction = try c.decodeIfPresent(Double.self, forKey: .enclosedFraction)
        glassOpacity = (try c.decodeIfPresent(Double.self, forKey: .glassOpacity)).map {
            min(max($0, Self.glassOpacityRange.lowerBound), Self.glassOpacityRange.upperBound) } ?? def.glassOpacity
    }

    static let key = "vibeview.orbital.look"
    public static func load() -> OrbitalLook {
        guard let d = UserDefaults.standard.data(forKey: key), let l = try? JSONDecoder().decode(OrbitalLook.self, from: d) else { return OrbitalLook() }
        return l
    }
    func save() { if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) } }
    func scheme(occupied o: Bool) -> OrbitalColorScheme {
        guard mode == .glass else { return o ? occupied : virtual }
        return Self.glassPair(o ? glassOccupied : glassVirtual)
    }
    /// Pale tint (+) and dark shade (−) of one hue.
    static func glassPair(_ c: RGBA) -> OrbitalColorScheme {
        OrbitalColorScheme(positive: RGBA(c.r * 0.45 + 0.55, c.g * 0.45 + 0.55, c.b * 0.45 + 0.55),
                           negative: RGBA(c.r * 0.38, c.g * 0.38, c.b * 0.38))
    }
    /// Opacity of see-through lobes.
    var seeThroughOpacity: Double { mode == .glass ? glassOpacity : 0.55 }

    /// Modes offered in the picker (`.mesh` is the same look as wireframe).
    static let modes: [SurfaceDisplayMode] = [.solid, .transparent, .glass, .wireframe, .points]
}

extension SurfaceDisplayMode {
    var title: String {
        switch self { case .solid: "Solid"; case .transparent: "Transparent"; case .wireframe, .mesh: "Wireframe"; case .points: "Points"; case .glass: "Glass" }
    }
}

extension OrbitalGridQuality {
    var title: String { switch self { case .draft: "Draft"; case .normal: "Normal"; case .high: "High"; case .ultra: "Ultra" } }
}

extension RGBA {
    var color: Color { Color(red: r, green: g, blue: b, opacity: a) }
    init(_ c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        self.init(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent), Double(n.alphaComponent))
    }
}

/// Orbital appearance controls: colors (occupied / virtual), render mode, grid quality.
struct OrbitalLookControls: View {
    @ObservedObject var editor: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mode").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                Picker("Mode", selection: Binding(get: { editor.orbitalLook.mode }, set: { m in
                    // Glass pictures are usually drawn at a share of the density: start it at 80 % (switchable).
                    if m == .glass && editor.orbitalLook.mode != .glass && editor.orbitalLook.enclosedFraction == nil {
                        editor.orbitalLook.enclosedFraction = 0.8
                    }
                    editor.orbitalLook.mode = m
                })) {
                    ForEach(OrbitalLook.modes, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
                .help("Glass: see-through lobes with dark rims and a glossy finish, one hue per orbital kind (pale +, dark −), as IboView draws them")
            }
            HStack {
                Text("Quality").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                Slider(value: qualitySlider, in: 0...Double(OrbitalGridQuality.allCases.count - 1), step: 1)
                Text("\(editor.orbitalLook.quality.title) · \(String(format: "%.2f", editor.orbitalLook.quality.spacing)) Å")
                    .font(.caption).monospacedDigit().frame(width: 92, alignment: .trailing)
            }
            .help("Grid spacing used to compute the orbital: finer grids give smoother surfaces but take longer")
            // One row when the panel is wide enough, otherwise colours and Reset on two rows.
            if editor.orbitalLook.mode == .glass {
                HStack(spacing: 10) {
                    glassColor("Occupied", \.glassOccupied)
                    glassColor("Virtual", \.glassVirtual)
                    Spacer(minLength: 4)
                    resetButton
                }
            } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    colorPair("Occupied", \.occupied)
                    colorPair("Virtual", \.virtual)
                    Spacer(minLength: 4)
                    resetButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    colorPair("Occupied", \.occupied)
                    HStack(spacing: 10) {
                        colorPair("Virtual", \.virtual)
                        Spacer(minLength: 4)
                        resetButton
                    }
                }
            }
            }
        }
        .onChange(of: editor.orbitalLook) { _, l in l.save() }
    }

    private var qualitySlider: Binding<Double> {
        Binding(get: { Double(OrbitalGridQuality.allCases.firstIndex(of: editor.orbitalLook.quality) ?? 1) },
                set: { editor.orbitalLook.quality = OrbitalGridQuality.allCases[max(0, min(3, Int($0.rounded())))] })
    }

    private var resetButton: some View {
        Button("Reset") { let q = editor.orbitalLook.quality, m = editor.orbitalLook.mode, f = editor.orbitalLook.enclosedFraction
            let o = editor.orbitalLook.glassOpacity
            editor.orbitalLook = OrbitalLook(); editor.orbitalLook.quality = q; editor.orbitalLook.mode = m
            editor.orbitalLook.enclosedFraction = f; editor.orbitalLook.glassOpacity = o }
            .controlSize(.small).fixedSize().help("Back to the default colours")
    }

    private func glassColor(_ title: String, _ kp: WritableKeyPath<OrbitalLook, RGBA>) -> some View {
        HStack(spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            ColorPicker(title, selection: Binding(get: { editor.orbitalLook[keyPath: kp].color },
                                                  set: { editor.orbitalLook[keyPath: kp] = RGBA($0) }), supportsOpacity: false)
                .labelsHidden().help("\(title) orbitals: the positive lobe is a pale tint of this colour, the negative lobe a dark shade")
        }
    }

    private func colorPair(_ title: String, _ kp: WritableKeyPath<OrbitalLook, OrbitalColorScheme>) -> some View {
        HStack(spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                .layoutPriority(1)
            ColorPicker("+", selection: Binding(get: { editor.orbitalLook[keyPath: kp].positive.color },
                                                set: { editor.orbitalLook[keyPath: kp].positive = RGBA($0) }), supportsOpacity: false)
                .labelsHidden().help("\(title) orbitals, positive lobe")
            ColorPicker("−", selection: Binding(get: { editor.orbitalLook[keyPath: kp].negative.color },
                                                set: { editor.orbitalLook[keyPath: kp].negative = RGBA($0) }), supportsOpacity: false)
                .labelsHidden().help("\(title) orbitals, negative lobe")
        }
    }
}
