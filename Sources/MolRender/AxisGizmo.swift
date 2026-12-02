import Foundation
import SwiftUI
import simd

/// Screen directions of the world X, Y and Z axes for the corner axis gizmo (updated as the camera turns).
@MainActor public final class AxisGizmoModel: ObservableObject {
    /// Per axis (x, y, z): screen direction (x right, y up) scaled by how much it lies in the screen plane,
    /// and depth (positive = toward the viewer).
    @Published public private(set) var axes: [(dir: CGVector, depth: Double)] = [
        (CGVector(dx: 1, dy: 0), 0), (CGVector(dx: 0, dy: 1), 0), (CGVector(dx: 0, dy: 0), 1),
    ]
    public init() {}

    func update(cameraOrientation q: simd_quatf) {
        let inv = q.inverse
        var out: [(CGVector, Double)] = []
        for w in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1)] {
            let v = inv.act(w)   // in camera space: x right, y up, z toward viewer
            out.append((CGVector(dx: CGFloat(v.x), dy: CGFloat(v.y)), Double(v.z)))
        }
        if !zip(out, axes).allSatisfy({ abs($0.0.dx - $1.dir.dx) < 0.001 && abs($0.0.dy - $1.dir.dy) < 0.001 }) {
            axes = out.map { (dir: $0.0, depth: $0.1) }
        }
    }
}

/// Small XYZ triad (X red, Y green, Z blue), drawn back to front.
public struct AxisGizmoView: View {
    @ObservedObject var model: AxisGizmoModel
    public init(model: AxisGizmoModel) { self.model = model }

    public var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let L = min(size.width, size.height) / 2 - 9
            let colors: [Color] = [Color(red: 0.93, green: 0.30, blue: 0.30), Color(red: 0.36, green: 0.78, blue: 0.40), Color(red: 0.35, green: 0.55, blue: 0.98)]
            let names = ["X", "Y", "Z"]
            for k in [0, 1, 2].sorted(by: { model.axes[$0].depth < model.axes[$1].depth }) {
                let d = model.axes[k].dir
                let end = CGPoint(x: c.x + d.dx * L, y: c.y - d.dy * L)
                let faded = model.axes[k].depth < -0.2
                var p = Path(); p.move(to: c); p.addLine(to: end)
                ctx.stroke(p, with: .color(colors[k].opacity(faded ? 0.45 : 1)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                let label = CGPoint(x: c.x + d.dx * (L + 7), y: c.y - d.dy * (L + 7))
                ctx.draw(Text(names[k]).font(.system(size: 10, weight: .semibold)).foregroundColor(colors[k].opacity(faded ? 0.5 : 1)), at: label)
            }
        }
        .frame(width: 58, height: 58)
        .allowsHitTesting(false)
    }
}
