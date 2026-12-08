import Foundation
import MolCore
import MolRender

// ⋯ Display ▸ sliders (MolRender `LookSettings`, `FogRange`, `DepthBlur`).

extension Checks {
    static let renderLook: [Check] = [
        Check("render.look.fogDefaultsMatchOld") {
            let o = RenderOptions()
            let r = FogRange.range(distance: 20, radius: 5, strength: o.fogStrength, position: o.fogPosition)
            try expectClose(r.start, 20 - 5 * 0.3, tol: 1e-9)
            try expectClose(r.end, 20 + 5 * 1.2, tol: 1e-9)
        },
        Check("render.look.fogRangeOrdered") {
            for s in [0.0, 0.1, 0.5, 1.0, 2.0] { for p in [0.0, 0.35, 1.0, 1.5] {
                let r = FogRange.range(distance: 2, radius: 5, strength: s, position: p)
                try expect(r.end > r.start && r.start >= 0, "s \(s) p \(p): \(r)")
            } }
        },
        Check("render.look.fogPositionMovesStart") {
            let a = FogRange.range(distance: 20, radius: 5, strength: 1, position: 0)
            let b = FogRange.range(distance: 20, radius: 5, strength: 1, position: 1)
            try expect(a.start < b.start, "\(a) \(b)")
            let weak = FogRange.range(distance: 20, radius: 5, strength: 0.3, position: 0.35)
            try expect(weak.end > a.end, "weaker fog reaches full colour further back")
        },
        Check("render.look.fStopMonotonic") {
            // SceneKit treats scene units as metres; a molecule a few Å deep at ~20 Å needs very small f-stops to blur.
            try expectClose(DepthBlur.fStop(strength: 0), 0.5, tol: 1e-9)
            try expectClose(DepthBlur.fStop(strength: 1), 0.015, tol: 1e-9)
            var last = Double.infinity
            for k in 0...10 { let f = DepthBlur.fStop(strength: Double(k) / 10); try expect(f < last, "decreasing"); last = f }
            try expect(DepthBlur.fStop(strength: -1) == 0.5 && DepthBlur.fStop(strength: 3) == 0.015, "clamped")
        },
        Check("render.look.roundTrip") {
            var o = RenderOptions()
            o.atomScale = 0.31; o.bondRadius = 0.2; o.ambientOcclusionIntensity = 2.2; o.ambientOcclusionRadius = 0.9
            o.shadows = false; o.fogStrength = 0.4; o.fogPosition = 0.8; o.depthOfField = true; o.depthBlurStrength = 0.7
            o.outline = true; o.outlineWidth = 2.5; o.outlineColor = RGBA(1, 0, 0)
            let data = try JSONEncoder().encode(LookSettings(from: o))
            var back = RenderOptions()
            try JSONDecoder().decode(LookSettings.self, from: data).apply(to: &back)
            try expect(LookSettings(from: back) == LookSettings(from: o), "round trip")
            try expect(back.outlineColor == RGBA(1, 0, 0) && back.depthBlurStrength == 0.7)
        },
        Check("render.look.optionsRoundTripKeepsLook") {
            // Sessions and window restore store RenderOptions itself (lenient decoder in RenderTypes).
            var o = RenderOptions()
            o.fogStrength = 0.4; o.fogPosition = 0.9; o.depthBlurStrength = 1; o.depthOfField = true
            o.outline = true; o.outlineWidth = 3; o.shadows = false; o.bondRadius = 0.2
            let back = try JSONDecoder().decode(RenderOptions.self, from: try JSONEncoder().encode(o))
            try expect(LookSettings(from: back) == LookSettings(from: o), "\(LookSettings(from: back))")
        },
        Check("render.look.decodesPartialJSON") {
            let l = try JSONDecoder().decode(LookSettings.self, from: Data(#"{"atomScale":0.3}"#.utf8))
            var expected = LookSettings.default; expected.atomScale = 0.3
            try expect(l == expected, "\(l)")
            try expect(LookSettings.default == LookSettings(from: RenderOptions()), "default = fresh options")
        },
    ]
}
