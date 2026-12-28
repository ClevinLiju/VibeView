import SwiftUI

/// Colours that mean something (passed, warning, failed). With colour-blind-safe colours on (Settings ▸ General) passed is
/// blue and failed a red-orange, told apart with any form of colour blindness; cartoons switch palette too
/// (`RenderOptions.colourSafe`).
enum StatusColour {
    static let key = "vibeview.colourSafe"
    static var isSafe: Bool { UserDefaults.standard.bool(forKey: key) }
    static var good: Color { isSafe ? Color(red: 0.10, green: 0.50, blue: 0.85) : .green }
    static var warning: Color { isSafe ? Color(red: 0.90, green: 0.62, blue: 0.0) : .orange }
    static var bad: Color { isSafe ? Color(red: 0.84, green: 0.37, blue: 0.0) : .red }

    /// Settings changed: open windows follow at once.
    @MainActor static func apply(_ on: Bool) { for e in EditorRegistry.live { e.renderOptions.colourSafe = on; e.objectWillChange.send() } }
}
