import SceneKit
import AppKit
import simd
import MolCore

// MARK: - SceneKit conversion helpers (internal, shared by all builders)

extension SCNVector3 {
    init(_ v: Vec3) { self.init(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z)) }
    init(_ v: SIMD3<Float>) { self.init(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z)) }
    var vec3: Vec3 { Vec3(Double(x), Double(y), Double(z)) }
}

extension RGBA {
    public var nsColor: NSColor { NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a)) }
    public var cgColor: CGColor { nsColor.cgColor }
}
