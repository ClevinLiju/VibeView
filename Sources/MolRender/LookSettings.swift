import Foundation

/// Fog (depth cueing) range in scene units. Position 0.35 and strength 1 give the original fixed range
/// (d − 0.3r … d + 1.2r); a later position starts the fog further back, a lower strength stretches it so the back of
/// the molecule only partly fades.
public enum FogRange {
    public static func range(distance d: Double, radius r0: Double, strength: Double, position: Double) -> (start: Double, end: Double) {
        let r = max(r0, 0.1)
        let s0 = d - r + 2 * r * min(max(position, 0), 1)
        let end = s0 + 1.5 * r / min(max(strength, 0.1), 1)
        let start = max(0, s0)
        return (start, max(end, start + 0.01))
    }
}

/// Depth blur: strength 0…1 → camera f-stop 0.5…0.015 (geometric; smaller = stronger). SceneKit's camera treats
/// scene units as metres, so a molecule a few Å deep seen from ~20 Å only blurs visibly at these tiny f-stops.
public enum DepthBlur {
    public static func fStop(strength: Double) -> Double {
        0.5 * pow(0.015 / 0.5, min(max(strength, 0), 1))
    }
}

/// The tunable look (⋯ Display sliders): sizes and effects, remembered for new windows. Decoding fills any missing
/// key from `default`, so a look saved by an older build still loads.
public struct LookSettings: Codable, Equatable, Sendable {
    public var atomScale: Double
    public var bondRadius: Double
    public var ambientOcclusionIntensity: Double
    public var ambientOcclusionRadius: Double
    public var shadows: Bool
    public var fogStrength: Double
    public var fogPosition: Double
    public var depthOfField: Bool
    public var depthBlurStrength: Double
    public var outline: Bool
    public var outlineWidth: Double
    public var outlineColor: RGBA?

    public static let `default` = LookSettings(from: RenderOptions())

    public init(from o: RenderOptions) {
        atomScale = o.atomScale; bondRadius = o.bondRadius
        ambientOcclusionIntensity = o.ambientOcclusionIntensity; ambientOcclusionRadius = o.ambientOcclusionRadius
        shadows = o.shadows
        fogStrength = o.fogStrength; fogPosition = o.fogPosition
        depthOfField = o.depthOfField; depthBlurStrength = o.depthBlurStrength
        outline = o.outline; outlineWidth = o.outlineWidth; outlineColor = o.outlineColor
    }

    public func apply(to o: inout RenderOptions) {
        o.atomScale = atomScale; o.bondRadius = bondRadius
        o.ambientOcclusionIntensity = ambientOcclusionIntensity; o.ambientOcclusionRadius = ambientOcclusionRadius
        o.shadows = shadows
        o.fogStrength = fogStrength; o.fogPosition = fogPosition
        o.depthOfField = depthOfField; o.depthBlurStrength = depthBlurStrength
        o.outline = outline; o.outlineWidth = outlineWidth; o.outlineColor = outlineColor
    }

    private enum K: String, CodingKey {
        case atomScale, bondRadius, ambientOcclusionIntensity, ambientOcclusionRadius, shadows, fogStrength, fogPosition
        case depthOfField, depthBlurStrength, outline, outlineWidth, outlineColor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let d = LookSettings.default
        atomScale = try c.decodeIfPresent(Double.self, forKey: .atomScale) ?? d.atomScale
        bondRadius = try c.decodeIfPresent(Double.self, forKey: .bondRadius) ?? d.bondRadius
        ambientOcclusionIntensity = try c.decodeIfPresent(Double.self, forKey: .ambientOcclusionIntensity) ?? d.ambientOcclusionIntensity
        ambientOcclusionRadius = try c.decodeIfPresent(Double.self, forKey: .ambientOcclusionRadius) ?? d.ambientOcclusionRadius
        shadows = try c.decodeIfPresent(Bool.self, forKey: .shadows) ?? d.shadows
        fogStrength = try c.decodeIfPresent(Double.self, forKey: .fogStrength) ?? d.fogStrength
        fogPosition = try c.decodeIfPresent(Double.self, forKey: .fogPosition) ?? d.fogPosition
        depthOfField = try c.decodeIfPresent(Bool.self, forKey: .depthOfField) ?? d.depthOfField
        depthBlurStrength = try c.decodeIfPresent(Double.self, forKey: .depthBlurStrength) ?? d.depthBlurStrength
        outline = try c.decodeIfPresent(Bool.self, forKey: .outline) ?? d.outline
        outlineWidth = try c.decodeIfPresent(Double.self, forKey: .outlineWidth) ?? d.outlineWidth
        outlineColor = try c.decodeIfPresent(RGBA.self, forKey: .outlineColor) ?? d.outlineColor
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(atomScale, forKey: .atomScale); try c.encode(bondRadius, forKey: .bondRadius)
        try c.encode(ambientOcclusionIntensity, forKey: .ambientOcclusionIntensity)
        try c.encode(ambientOcclusionRadius, forKey: .ambientOcclusionRadius)
        try c.encode(shadows, forKey: .shadows)
        try c.encode(fogStrength, forKey: .fogStrength); try c.encode(fogPosition, forKey: .fogPosition)
        try c.encode(depthOfField, forKey: .depthOfField); try c.encode(depthBlurStrength, forKey: .depthBlurStrength)
        try c.encode(outline, forKey: .outline); try c.encode(outlineWidth, forKey: .outlineWidth)
        try c.encodeIfPresent(outlineColor, forKey: .outlineColor)
    }
}
