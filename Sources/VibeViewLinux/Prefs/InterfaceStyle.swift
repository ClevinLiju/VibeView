import Foundation
import CGtk
import MolRender

/// Linux port of VibeViewApp/Shell/InterfaceStyle.swift (Preferences ▸ General ▸ Interface). "Graphite" is a flat,
/// near-black workspace: the dark theme with GTK's named colours overridden to near-black neutrals and a silver
/// accent, and a near-black 3D background for new windows that have no background of their own. Same key as macOS.
enum InterfaceStyle: String, CaseIterable {
    case classic, graphite
    var title: String { self == .classic ? "Classic (follows the system)" : "Graphite (dark, flat)" }

    static let key = "vibeview.interfaceStyle"
    static var current: InterfaceStyle { InterfaceStyle(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .classic }

    /// Former Graphite 3D background (0.5.2–0.5.3); no longer applied (0.5.4 uses the theme background).
    static let graphiteBackground = RGBA(0.067, 0.071, 0.078)

    /// GTK named-colour overrides (GTK 4 default theme / libadwaita names).
    static let graphiteCSS = """
    @define-color window_bg_color #141518;
    @define-color window_fg_color #e6e6e6;
    @define-color view_bg_color #111214;
    @define-color view_fg_color #e6e6e6;
    @define-color headerbar_bg_color #0f1012;
    @define-color headerbar_fg_color #e6e6e6;
    @define-color headerbar_backdrop_color #0f1012;
    @define-color sidebar_bg_color #1b1c1f;
    @define-color sidebar_backdrop_color #1b1c1f;
    @define-color card_bg_color #1b1c1f;
    @define-color popover_bg_color #1b1c1f;
    @define-color dialog_bg_color #1b1c1f;
    @define-color accent_color #d1d1d1;
    @define-color accent_bg_color #5a5d63;
    @define-color accent_fg_color #ffffff;
    @define-color theme_selected_bg_color #5a5d63;
    window, .background { background-color: #141518; }
    headerbar { background-color: #0f1012; box-shadow: none; border-bottom: 1px solid alpha(white, 0.06); }
    .vv-card, .vv-hint { background-color: alpha(#1b1c1f, 0.97); border: 1px solid alpha(white, 0.07); box-shadow: 0 4px 12px alpha(black, 0.45); }
    .vv-pill { background-color: alpha(#1b1c1f, 0.97); border: 1px solid alpha(white, 0.07); }
    """

    @MainActor private static var provider: OpaquePointer?

    /// Apply the current style: Graphite forces the dark theme and adds the colour overrides; Classic removes them
    /// and follows the system again. Open viewports follow the light/dark switch as with a system change.
    @MainActor static func apply() {
        let display = gdk_display_get_default()
        if let p = provider {
            gtk_style_context_remove_provider_for_display(display, p)
            provider = nil
        }
        if current == .graphite {
            let p = gtk_css_provider_new()
            gtk_css_provider_load_from_string(p, graphiteCSS)
            gtk_style_context_add_provider_for_display(display, OpaquePointer(p), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) + 1)
            provider = OpaquePointer(p)
        }
        AppTheme.applyInterfaceStyle()
        AppTheme.applyToEditors()
    }
}
