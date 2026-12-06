import SwiftUI
import AppKit
import MolCore
import MolRender

/// Custom atom colours (stored on each atom as `Atom.customColor`) and the viewer background colour.
enum ColorConvert {
    static func simd(_ c: Color) -> SIMD3<Double> {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? NSColor(c)
        return SIMD3(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
    }
    static func color(_ v: SIMD3<Double>) -> Color { Color(.sRGB, red: v.x, green: v.y, blue: v.z) }
    static func color(_ c: RGBA) -> Color { Color(.sRGB, red: c.r, green: c.g, blue: c.b) }
    static func rgba(_ c: Color) -> RGBA { let v = simd(c); return RGBA(v.x, v.y, v.z) }

    /// Swatches offered in the right-click Colour menu.
    static let presets: [(String, SIMD3<Double>)] = [
        ("Red", SIMD3(0.90, 0.16, 0.16)), ("Orange", SIMD3(1.00, 0.55, 0.10)), ("Yellow", SIMD3(1.00, 0.85, 0.15)),
        ("Green", SIMD3(0.25, 0.75, 0.30)), ("Teal", SIMD3(0.15, 0.70, 0.70)), ("Blue", SIMD3(0.20, 0.45, 0.95)),
        ("Purple", SIMD3(0.60, 0.35, 0.85)), ("Pink", SIMD3(1.00, 0.50, 0.75)), ("White", SIMD3(0.97, 0.97, 0.97)),
        ("Grey", SIMD3(0.55, 0.55, 0.58)), ("Black", SIMD3(0.12, 0.12, 0.13)),
    ]
}

extension EditorModel {
    /// Give `atoms` a custom colour (nil = back to the element colour). Successive changes within a second
    /// (dragging in the colour wheel) are one undo step.
    func setAtomColor(_ atoms: Set<Int>, _ color: SIMD3<Double>?) {
        let valid = atoms.filter { molecule.atoms.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let name = color == nil ? "Reset Atom Colour" : "Colour Atoms"
        apply(name, coalesce: true) { m in for i in valid { m.atoms[i].customColor = color } }
    }

    /// The colour an atom is drawn with now (custom or element).
    func displayColor(of i: Int) -> SIMD3<Double> {
        guard molecule.atoms.indices.contains(i) else { return SIMD3(0.5, 0.5, 0.5) }
        if let c = molecule.atoms[i].customColor { return c }
        let e = ElementPalette.color(molecule.atoms[i].atomicNumber)
        return SIMD3(e.r, e.g, e.b)
    }

    func atomsOfElement(_ z: Int) -> Set<Int> { Set(molecule.atoms.indices.filter { molecule.atoms[$0].atomicNumber == z }) }
}

/// Inspector row: colour well for the selected atoms, reset, and (for one atom) colour every atom of its element.
struct AtomColorRow: View {
    @ObservedObject var editor: EditorModel
    let atoms: Set<Int>
    var body: some View {
        let first = atoms.min() ?? 0
        let anyCustom = atoms.contains { editor.molecule.atoms.indices.contains($0) && editor.molecule.atoms[$0].customColor != nil }
        LabeledContent("Colour") {
            HStack(spacing: 6) {
                ColorPicker("", selection: Binding(get: { ColorConvert.color(editor.displayColor(of: first)) },
                                                  set: { editor.setAtomColor(atoms, ColorConvert.simd($0)) }), supportsOpacity: false)
                    .labelsHidden()
                    .help(atoms.count == 1 ? "Colour of this atom" : "Colour of the \(atoms.count) selected atoms")
                if anyCustom {
                    Button("Reset") { editor.setAtomColor(atoms, nil) }
                        .controlSize(.small).help("Back to the element colour")
                }
            }
        }
        if atoms.count == 1, editor.molecule.atoms.indices.contains(first) {
            let z = editor.molecule.atoms[first].atomicNumber
            Button("Apply to All \(ElementInfo.symbol(z)) Atoms") {
                guard editor.molecule.atoms.indices.contains(first) else { return }
                editor.setAtomColor(editor.atomsOfElement(z), editor.molecule.atoms[first].customColor)
            }
            .controlSize(.small)
            .disabled(editor.molecule.atoms[first].customColor == nil)
            .help("Give every \(ElementInfo.name(z)) atom this colour")
        }
    }
}

/// Inspector row: the viewer background (nil = follow the light/dark theme).
struct BackgroundColorRow: View {
    @ObservedObject var editor: EditorModel
    var body: some View {
        LabeledContent("Background") {
            HStack(spacing: 6) {
                ColorPicker("", selection: Binding(get: { ColorConvert.color(editor.renderOptions.resolvedBackground) },
                                                  set: { editor.renderOptions.backgroundColor = ColorConvert.rgba($0) }), supportsOpacity: false)
                    .labelsHidden()
                    .help("Viewer background colour (also used for exported images)")
                if editor.renderOptions.backgroundColor != nil {
                    Button("Theme") { editor.renderOptions.backgroundColor = nil }
                        .controlSize(.small).help("Follow the light or dark appearance again")
                }
            }
        }
    }
}
