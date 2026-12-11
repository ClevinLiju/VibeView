import AppKit
import ObjectiveC

/// Calculation outputs (.out, .log, .fchk…) open as documents but VibeView cannot write them. With SwiftUI's
/// autosave-in-place, any edit made the system try to write the structure back into the output and show
/// "The document could not be autosaved. The specified URL type isn't supported." Returning nil from
/// `autosavingFileType` turns autosaving off for such documents: the window just shows it is edited, closing asks
/// whether to save, and saving goes through Save As to a format VibeView writes.
enum ReadOnlyAutosave {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let original = #selector(getter: NSDocument.autosavingFileType)
        let replacement = #selector(NSDocument.vv_autosavingFileType)
        guard let m1 = class_getInstanceMethod(NSDocument.self, original),
              let m2 = class_getInstanceMethod(NSDocument.self, replacement) else { return }
        method_exchangeImplementations(m1, m2)
    }

    /// Whether the document's own type is one it can save to.
    static func canWriteOwnType(_ d: NSDocument) -> Bool {
        guard let t = d.fileType else { return true }   // untitled: autosaves to its default type
        return d.writableTypes(for: .saveOperation).contains(t)
    }
}

extension NSDocument {
    @objc func vv_autosavingFileType() -> String? {
        guard ReadOnlyAutosave.canWriteOwnType(self) else { return nil }
        return vv_autosavingFileType()   // the original implementation (exchanged)
    }
}
