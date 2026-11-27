import MolCore
import MolAnalysis

// Platform-neutral isosurface description (moved out of Isosurface.swift so the Linux OpenGL renderer shares it).

/// How an isosurface is drawn.
/// - `solid`: shaded PBR lobes; honours `Isosurface.opacity` (default 1 = opaque).
/// - `transparent`: shaded lobes at `Isosurface.transparentOpacity` (default 0.55) with a fresnel edge boost;
///   back faces are drawn before front faces so overlapping lobes sort correctly.
/// - `wireframe`: unique mesh edges as lines in a constant-lit tone slightly darker than the lobe color.
/// - `mesh`: like `wireframe` but self-lit in the full lobe color (legacy look).
/// - `points`: one point per vertex.
public enum SurfaceDisplayMode: String, Sendable, Codable, CaseIterable { case solid, transparent, wireframe, mesh, points }

/// Sign colors for orbital-like lobes. Users may override either color.
public struct OrbitalColorScheme: Sendable, Hashable, Codable {
    public var positive: RGBA
    public var negative: RGBA
    public init(positive: RGBA, negative: RGBA) { self.positive = positive; self.negative = negative }
    /// Occupied orbitals: red positive phase, blue negative phase.
    public static let occupied = OrbitalColorScheme(positive: RGBA(0.89, 0.22, 0.20), negative: RGBA(0.17, 0.40, 0.90))
    /// Virtual orbitals: green positive phase, yellow negative phase.
    public static let virtual = OrbitalColorScheme(positive: RGBA(0.18, 0.70, 0.38), negative: RGBA(0.97, 0.79, 0.16))
    public static func forOccupation(occupied: Bool) -> OrbitalColorScheme { occupied ? .occupied : .virtual }
}

public struct Isosurface: Sendable {
    public var id: String
    public var meshes: [IsoSurfaceMesh]
    public var positiveColor: RGBA = RGBA(0.15, 0.35, 0.95)
    public var negativeColor: RGBA = RGBA(0.95, 0.25, 0.15)
    /// Opacity for `.solid` (1 = opaque).
    public var opacity: Double = 1
    /// Opacity for `.transparent`.
    public var transparentOpacity: Double = 0.55
    public var mode: SurfaceDisplayMode = .solid
    public var visible: Bool = true
    /// Taubin smoothing iterations applied to each lobe when the node is built (0 = off).
    public var smoothingIterations: Int = 4
    public init(id: String, meshes: [IsoSurfaceMesh]) { self.id = id; self.meshes = meshes }
    public init(id: String, meshes: [IsoSurfaceMesh], colors: OrbitalColorScheme) {
        self.init(id: id, meshes: meshes); apply(colors)
    }
    public mutating func apply(_ scheme: OrbitalColorScheme) { positiveColor = scheme.positive; negativeColor = scheme.negative }
    /// Convenience: one optional mesh per lobe (their `sign` is forced to match).
    public init(id: String, positive: IsoSurfaceMesh?, negative: IsoSurfaceMesh?) {
        var m: [IsoSurfaceMesh] = []
        if var p = positive { p.sign = .positive; m.append(p) }
        if var n = negative { n.sign = .negative; m.append(n) }
        self.init(id: id, meshes: m)
    }
}
