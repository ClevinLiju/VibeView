import Foundation

/// Colour wash behind the library sidebar and the inspector (Classic interface). The user picks one tint colour;
/// the wash is a near-neutral base that blends towards the tint at the top and fades out down the panel.
public enum SidebarTint {
    /// Settings key holding the tint as `#RRGGBB`.
    public static let key = "vibeview.sidebarTint"
    /// Slate blue. With the dark base it gives the look of the glass sidebars over a blue wallpaper.
    public static let defaultHex = "#476F94"
    public static let defaultColor = RGBA(0x47 / 255.0, 0x6F / 255.0, 0x94 / 255.0)

    static let darkBase = RGBA(0.095, 0.105, 0.115)
    static let lightBase = RGBA(0.940, 0.945, 0.952)

    /// Gradient stops, top to bottom: (colour, location 0...1). How much of the tint each stop takes is
    /// stronger in dark mode, where a pale wash would vanish.
    public static func stops(tint: RGBA, dark: Bool) -> [(color: RGBA, location: Double)] {
        let base = dark ? darkBase : lightBase
        let amounts = dark ? [0.30, 0.075, 0.015] : [0.16, 0.04, 0.0]
        return zip(amounts, [0, 0.32, 1]).map { (base.mix(tint, $0), $1) }
    }

    /// `#RRGGBB` (the `#` is optional) to a colour, or nil if it isn't one.
    public static func color(hex: String) -> RGBA? {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return RGBA(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    public static func hex(_ c: RGBA) -> String {
        func b(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(c.r), b(c.g), b(c.b))
    }

    /// The stored tint, falling back to the default when the setting is empty or malformed.
    public static func resolve(_ stored: String) -> RGBA { color(hex: stored) ?? defaultColor }
}
