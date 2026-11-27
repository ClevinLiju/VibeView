import Foundation
import CGtk
import MolAnalysis

// Linux port of VibeViewApp/Results/SpectrumMath.swift (broadening helpers, persisted display settings and the
// line-shape controls).

struct SpecPoint: Equatable { var x: Double; var y: Double }

struct SpecStick: Equatable {
    var x: Double
    var height: Double
    var index: Int          // index into the source array
}

/// Line-broadening helpers for the results panels. Curves are peak-height normalised: an isolated stick of
/// height h gives a band of height h for every line shape (MolAnalysis `LineShapeProfile`).
enum SpectrumMath {
    static let hartreeToKcal = 627.5095
    static let hartreeToEV = 27.211386
    static let evNanometer = 1239.841984

    /// Broadened curve on an x grid (widths of `profile` in x units, e.g. cm⁻¹). Empty for sticks only.
    static func broaden(_ sticks: [SpecStick], profile: LineShapeProfile, from lo: Double, to hi: Double, count: Int = 1600) -> [SpecPoint] {
        guard profile.hasCurve else { return [] }
        let xs = grid(lo, hi, count)
        let ys = profile.broaden(centers: sticks.map(\.x), weights: sticks.map(\.height), at: xs, normalization: .height)
        return zip(xs, ys).map { SpecPoint(x: $0, y: $1) }
    }

    /// Broadening in energy (profile widths in eV), sampled on a wavelength (nm) grid.
    static func broadenInEV(energiesEV: [(e: Double, h: Double)], profile: LineShapeProfile, fromNM lo: Double, toNM hi: Double, count: Int = 900) -> [SpecPoint] {
        guard profile.hasCurve else { return [] }
        let nms = grid(lo, hi, count)
        let ys = profile.broaden(centers: energiesEV.map(\.e), weights: energiesEV.map(\.h),
                                 at: nms.map { evNanometer / $0 }, normalization: .height)
        return zip(nms, ys).map { SpecPoint(x: $0, y: $1) }
    }

    private static func grid(_ lo: Double, _ hi: Double, _ n: Int) -> [Double] {
        guard n > 1, hi > lo else { return [lo] }
        let step = (hi - lo) / Double(n - 1)
        return (0..<n).map { lo + Double($0) * step }
    }

    static func nearest(_ sticks: [SpecStick], to x: Double) -> SpecStick? {
        sticks.min { abs($0.x - x) < abs($1.x - x) }
    }
}

/// The user's last line-shape / display choice for one panel kind, saved to UserDefaults on every change.
final class SpectrumDisplayStore {
    let key: String
    var settings: SpectrumDisplaySettings { didSet { if settings != oldValue { settings.save(key: key) } } }

    init(key: String, default def: SpectrumDisplaySettings) {
        self.key = key
        settings = SpectrumDisplaySettings.load(key: key, default: def)
    }

    static func vibrational() -> SpectrumDisplayStore { .init(key: SpectrumDisplaySettings.vibrationalKey, default: .vibrationalDefault) }
    static func electronic() -> SpectrumDisplayStore { .init(key: SpectrumDisplaySettings.electronicKey, default: .electronicDefault) }
}

/// Line-shape picker plus the width controls that shape needs. Widths are FWHM in `unit`.
@MainActor final class LineShapeControls {
    let root: Ptr
    private let extra: Ptr
    private(set) var profile: LineShapeProfile
    private let unit: String
    private let range: ClosedRange<Double>
    private let format: String
    private let changed: (LineShapeProfile) -> Void
    private var voigtLabel: Ptr?

    init(profile: LineShapeProfile, unit: String, range: ClosedRange<Double>, format: String,
         _ changed: @escaping (LineShapeProfile) -> Void) {
        self.profile = profile; self.unit = unit; self.range = range; self.format = format; self.changed = changed
        extra = Gtk.hbox(8)
        let kinds = LineShapeKind.allCases
        root = Gtk.hbox(8)
        let dd = Gtk.dropdown(kinds.map(\.displayName), selected: kinds.firstIndex(of: profile.kind) ?? 0) { _ in }
        W(dd).tooltip("Line shape used to broaden the sticks. Curves are peak-height normalised.")
        Signal.pointer(dd, "notify::selected") { [weak self] _ in
            guard let self else { return }
            let i = Gtk.dropdownSelected(dd)
            guard kinds.indices.contains(i), kinds[i] != self.profile.kind else { return }
            self.profile.kind = kinds[i]
            self.rebuild()
            self.changed(self.profile)
        }
        Gtk.append(root, dd)
        Gtk.append(root, extra)
        rebuild()
    }

    private func rebuild() {
        Gtk.clear(extra)
        voigtLabel = nil
        switch profile.kind {
        case .gaussian, .lorentzian:
            Gtk.append(extra, width("FWHM", \.fwhm))
        case .pseudoVoigt:
            Gtk.append(extra, width("FWHM", \.fwhm))
            Gtk.append(extra, ResL.caption("η"))
            let val = ResL.caption(String(format: "%.2f", profile.eta), dim: false, xalign: 1)
            W(val).size(30, -1).tooltip("Lorentzian fraction: η·Lorentzian + (1 − η)·Gaussian, same FWHM")
            let s = Gtk.scale(profile.eta, 0, 1, step: 0.01) { [weak self] v in
                guard let self else { return }
                self.profile.eta = v
                Gtk.setLabel(val, String(format: "%.2f", v))
                self.changed(self.profile)
            }
            W(s).size(70, -1).hexpand(false)
            Gtk.append(extra, s)
            Gtk.append(extra, val)
        case .voigt:
            Gtk.append(extra, width("Gauss", \.gaussianFWHM))
            Gtk.append(extra, width("Lorentz", \.lorentzianFWHM))
            let l = ResL.caption(String(format: "→ \(format) \(unit)", profile.effectiveFWHM))
            W(l).tooltip("FWHM of the resulting Voigt band")
            voigtLabel = l
            Gtk.append(extra, l)
        case .sticks:
            break
        }
    }

    private func width(_ label: String, _ kp: WritableKeyPath<LineShapeProfile, Double>) -> Ptr {
        let box = Gtk.hbox(4)
        W(box).tooltip("\(label) FWHM in \(unit)")
        let val = ResL.caption(String(format: "\(format) \(unit)", profile[keyPath: kp]), dim: false, xalign: 1)
        W(val).size(54, -1).css("vv-res-num")
        let v0 = min(max(profile[keyPath: kp], range.lowerBound), range.upperBound)
        let s = Gtk.scale(v0, range.lowerBound, range.upperBound, step: (range.upperBound - range.lowerBound) / 200) { [weak self] v in
            guard let self else { return }
            self.profile[keyPath: kp] = v
            Gtk.setLabel(val, String(format: "\(self.format) \(self.unit)", v))
            if let vl = self.voigtLabel { Gtk.setLabel(vl, String(format: "→ \(self.format) \(self.unit)", self.profile.effectiveFWHM)) }
            self.changed(self.profile)
        }
        W(s).size(80, -1).hexpand(false)
        Gtk.append(box, ResL.caption(label))
        Gtk.append(box, s)
        Gtk.append(box, val)
        return box
    }
}
