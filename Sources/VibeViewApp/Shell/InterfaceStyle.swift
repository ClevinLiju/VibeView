import SwiftUI
import MolRender

/// Settings ▸ General ▸ Interface. "Graphite" is a flat, dark workspace: dark chrome, quiet neutral
/// controls, floating panels as rounded cards, the dark theme's 3D background, and 2D drawings on white paper cards.
enum InterfaceStyle: String, CaseIterable, Identifiable {
    case classic, graphite
    var id: String { rawValue }
    var title: String { self == .classic ? "Classic (follows macOS)" : "Graphite (dark, flat)" }

    static let key = "vibeview.interfaceStyle"
    static var current: InterfaceStyle { InterfaceStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .classic }

    /// Former Graphite 3D background (0.5.2–0.5.3); windows that still carry it are moved back to the theme.
    static let graphiteBackground = RGBA(0.067, 0.071, 0.078)
    /// Panel card fill and edge for Graphite.
    static let cardFill = Color(red: 0.105, green: 0.110, blue: 0.122)
    static let cardEdge = Color.white.opacity(0.07)

    var colorScheme: ColorScheme? { self == .graphite ? .dark : nil }
    /// Neutral silver accent (Graphite), or the system accent.
    var tint: Color? { self == .graphite ? Color(white: 0.82) : nil }
}

/// Background for floating panels (layers, measurements…): material in Classic, a flat card in Graphite.
struct PanelCardBackground: ViewModifier {
    @AppStorage(InterfaceStyle.key) private var style = InterfaceStyle.classic.rawValue
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat = 12

    func body(content: Content) -> some View {
        if style == InterfaceStyle.graphite.rawValue {
            content
                .background(InterfaceStyle.cardFill.opacity(0.97), in: RoundedRectangle(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(contrast == .increased ? Color.white.opacity(0.6) : InterfaceStyle.cardEdge))
                .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.94), in: RoundedRectangle(cornerRadius: radius))
                .overlay { if contrast == .increased { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.6)) } }
                .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        }
    }
}

/// Backdrop for the library sidebar and the inspector in Classic: a wash of the sidebar colour (Settings ▸ General),
/// strongest at the top. The system glass only tints like this over a matching wallpaper (it picks up whatever is
/// behind the window), so the colour is painted in and looks the same over any desktop, and in screenshots.
/// Graphite stays neutral.
struct SidebarBackdrop: ViewModifier {
    @AppStorage(InterfaceStyle.key) private var style = InterfaceStyle.classic.rawValue
    @AppStorage(SidebarTint.key) private var tintHex = SidebarTint.defaultHex
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if style == InterfaceStyle.graphite.rawValue {
            content
        } else {
            let stops = SidebarTint.stops(tint: SidebarTint.resolve(tintHex), dark: colorScheme == .dark).map {
                Gradient.Stop(color: Color(red: $0.color.r, green: $0.color.g, blue: $0.color.b), location: $0.location)
            }
            content.background {
                LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            }
        }
    }
}

extension View {
    func panelCard(radius: CGFloat = 12) -> some View { modifier(PanelCardBackground(radius: radius)) }
    func sidebarBackdrop() -> some View { modifier(SidebarBackdrop()) }
}
