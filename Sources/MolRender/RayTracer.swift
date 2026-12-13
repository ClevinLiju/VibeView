import Foundation
import simd
import CoreGraphics
import MolAnalysis

// A small CPU ray tracer for publication pictures of what the 3D view shows: exact spheres (atoms), capped cylinders
// (bonds) and triangles (cartoon, orbital and molecular surfaces), with a key light and soft shadows, a fill light,
// specular highlights, ray-traced ambient occlusion, transparency and jittered antialiasing. Pure computation on all
// cores; RayTraceExport.swift builds the scene from a MoleculeRenderer.

/// Primitives to trace, in Å. Colours are sRGB 0…1; `alpha` < 1 makes a surface see-through (below 0.9 it also stops
/// casting shadows and ambient occlusion).
public struct RayTraceScene: Sendable {
    public struct Sphere: Sendable { public var center: SIMD3<Float>; public var radius: Float; public var color: SIMD3<Float>; public var alpha: Float = 1 }
    public struct Cylinder: Sendable { public var a: SIMD3<Float>; public var b: SIMD3<Float>; public var radius: Float; public var color: SIMD3<Float>; public var alpha: Float = 1 }
    public struct Triangle: Sendable {
        public var p: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        public var n: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        public var c: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        public var alpha: Float = 1
    }
    public var spheres: [Sphere] = []
    public var cylinders: [Cylinder] = []
    public var triangles: [Triangle] = []
    public init() {}
    public var isEmpty: Bool { spheres.isEmpty && cylinders.isEmpty && triangles.isEmpty }
    public var primitiveCount: Int { spheres.count + cylinders.count + triangles.count }

    public mutating func addSphere(_ c: SIMD3<Float>, _ r: Float, _ color: SIMD3<Float>, alpha: Float = 1) {
        spheres.append(Sphere(center: c, radius: r, color: color, alpha: alpha))
    }
    public mutating func addCylinder(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r: Float, _ color: SIMD3<Float>, alpha: Float = 1) {
        cylinders.append(Cylinder(a: a, b: b, radius: r, color: color, alpha: alpha))
    }
    public mutating func addTriangle(_ p0: SIMD3<Float>, _ p1: SIMD3<Float>, _ p2: SIMD3<Float>,
                                     normals: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)? = nil,
                                     colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), alpha: Float = 1) {
        let fn = simd_normalize(simd_cross(p1 - p0, p2 - p0))
        guard fn.x.isFinite else { return }   // degenerate
        triangles.append(Triangle(p: (p0, p1, p2), n: normals ?? (fn, fn, fn), c: colors, alpha: alpha))
    }
}

/// A pinhole (or orthographic) camera: `forward`, `up` and `right` are unit vectors.
public struct RayTraceCamera: Sendable {
    public var origin: SIMD3<Float>
    public var forward: SIMD3<Float>
    public var up: SIMD3<Float>
    public var right: SIMD3<Float>
    /// tan(vertical field of view / 2), for perspective.
    public var tanHalfFovY: Float
    public var orthographic = false
    /// Half the visible height in Å, for orthographic.
    public var orthoHalfHeight: Float = 10
    public init(origin: SIMD3<Float>, forward: SIMD3<Float>, up: SIMD3<Float>, tanHalfFovY: Float) {
        self.origin = origin; self.forward = simd_normalize(forward)
        self.right = simd_normalize(simd_cross(self.forward, up))
        self.up = simd_cross(self.right, self.forward)
        self.tanHalfFovY = tanHalfFovY
    }
}

public struct RayTraceSettings: Sendable {
    public var width = 1600
    public var height = 1200
    /// Antialiasing samples per pixel (jittered); soft shadows and AO converge with them.
    public var samplesPerPixel = 16
    /// Ambient-occlusion rays per pixel, spread over the samples.
    public var aoRays = 32
    /// How far AO looks for occluders (Å).
    public var aoDistance: Float = 3.5
    public var shadows = true
    /// sRGB background; alpha 0 for a transparent PNG.
    public var background = SIMD4<Float>(1, 1, 1, 1)
    /// Specular strength (0 for a matte look) and sharpness.
    public var specular: Float = 0.35
    public var shininess: Float = 48
    /// Unlit, flat colours (illustration look).
    public var flat = false
    public init() {}
}

public enum RayTracer {
    /// Renders `scene` from `camera`. Returns nil when cancelled through `progress`.
    public static func render(_ scene: RayTraceScene, camera: RayTraceCamera, settings: RayTraceSettings,
                              progress: GridProgress? = nil) -> CGImage? {
        let w = max(1, settings.width), h = max(1, settings.height)
        let bvh = BVH(scene)
        progress?.begin(h)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let spp = max(1, settings.samplesPerPixel)
        let aoPerSample = settings.aoRays > 0 ? max(1, (settings.aoRays + spp - 1) / spp) : 0
        let tracer = Shader(bvh: bvh, scene: scene, camera: camera, settings: settings, aoPerSample: aoPerSample,
                            aspect: Float(w) / Float(h))
        let cancelled = pixels.withUnsafeMutableBufferPointer { buf -> Bool in
            let base = buf.baseAddress!
            let flag = CancelBox()
            DispatchQueue.concurrentPerform(iterations: h) { y in
                if flag.value || (progress?.isCancelled ?? false) { flag.value = true; return }
                let stack = UnsafeMutablePointer<Int32>.allocate(capacity: 128)
                defer { stack.deallocate() }
                var rng = RNG(seed: UInt64(y) &* 0x9E3779B97F4A7C15 &+ 1)
                let n = Int(Double(spp).squareRoot().rounded(.up))
                for x in 0..<w {
                    var acc = SIMD4<Float>(0, 0, 0, 0)
                    for s in 0..<spp {
                        // Stratified jitter inside the pixel.
                        let sx = (Float(s % n) + rng.next()) / Float(n), sy = (Float(s / n % n) + rng.next()) / Float(n)
                        let u = (Float(x) + sx) / Float(w) * 2 - 1
                        let v = 1 - (Float(y) + sy) / Float(h) * 2
                        acc += tracer.trace(u: u, v: v, rng: &rng, stack: stack)
                    }
                    acc /= Float(spp)
                    // Premultiplied linear → sRGB 8-bit (alpha stays linear).
                    let a = max(0, min(1, acc.w))
                    let rgb = a > 0 ? SIMD3(acc.x, acc.y, acc.z) / a : .zero
                    let o = (y * w + x) * 4
                    base[o] = UInt8(min(255, (srgb(rgb.x) * a * 255).rounded()))
                    base[o + 1] = UInt8(min(255, (srgb(rgb.y) * a * 255).rounded()))
                    base[o + 2] = UInt8(min(255, (srgb(rgb.z) * a * 255).rounded()))
                    base[o + 3] = UInt8((a * 255).rounded())
                }
                progress?.step()
            }
            return flag.value
        }
        if cancelled { return nil }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    @inline(__always) static func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    @inline(__always) static func srgb(_ c: Float) -> Float {
        let x = max(0, min(1, c))
        return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
    }
    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(linear(c.x), linear(c.y), linear(c.z)) }
}

/// A cancel flag shared by the render threads (locked: plain reads and writes from several threads race).
private final class CancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

/// xorshift64*: fast per-row random numbers in [0, 1).
struct RNG {
    var s: UInt64
    init(seed: UInt64) { s = seed == 0 ? 0x2545F4914F6CDD1D : seed }
    @inline(__always) mutating func next() -> Float {
        s ^= s >> 12; s ^= s << 25; s ^= s >> 27
        return Float((s &* 0x2545F4914F6CDD1D) >> 40) / Float(1 << 24)
    }
}

// MARK: - Bounding-volume hierarchy

struct BVH {
    struct Node { var lo: SIMD3<Float>; var hi: SIMD3<Float>; var start: Int32; var count: Int32 }   // count 0: children at start, start+1
    /// Primitive references: kind (0 sphere, 1 cylinder, 2 triangle) in the top 2 bits, index below.
    var prims: [UInt32] = []
    var nodes: [Node] = []

    static func ref(_ kind: UInt32, _ i: Int) -> UInt32 { kind << 30 | UInt32(i) }

    init(_ scene: RayTraceScene) {
        var boxes: [(lo: SIMD3<Float>, hi: SIMD3<Float>, c: SIMD3<Float>)] = []
        boxes.reserveCapacity(scene.primitiveCount)
        for (i, s) in scene.spheres.enumerated() {
            let r = SIMD3<Float>(repeating: s.radius)
            boxes.append((s.center - r, s.center + r, s.center)); prims.append(Self.ref(0, i))
        }
        for (i, c) in scene.cylinders.enumerated() {
            let r = SIMD3<Float>(repeating: c.radius)
            boxes.append((simd_min(c.a, c.b) - r, simd_max(c.a, c.b) + r, (c.a + c.b) / 2)); prims.append(Self.ref(1, i))
        }
        for (i, t) in scene.triangles.enumerated() {
            let lo = simd_min(t.p.0, simd_min(t.p.1, t.p.2)), hi = simd_max(t.p.0, simd_max(t.p.1, t.p.2))
            boxes.append((lo, hi, (lo + hi) / 2)); prims.append(Self.ref(2, i))
        }
        guard !prims.isEmpty else { return }
        var order = Array(0..<prims.count)
        nodes.reserveCapacity(prims.count * 2 / 3 + 1)
        nodes.append(Node(lo: .zero, hi: .zero, start: 0, count: 0))
        build(0, &order, 0, order.count, boxes)
        prims = order.map { prims[$0] }
    }

    private mutating func build(_ ni: Int, _ order: inout [Int], _ s: Int, _ e: Int, _ boxes: [(lo: SIMD3<Float>, hi: SIMD3<Float>, c: SIMD3<Float>)]) {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        var clo = lo, chi = hi
        for k in s..<e { let b = boxes[order[k]]; lo = simd_min(lo, b.lo); hi = simd_max(hi, b.hi); clo = simd_min(clo, b.c); chi = simd_max(chi, b.c) }
        nodes[ni].lo = lo; nodes[ni].hi = hi
        let n = e - s
        let ext = chi - clo
        if n <= 4 || max(ext.x, max(ext.y, ext.z)) < 1e-6 {
            nodes[ni].start = Int32(s); nodes[ni].count = Int32(n); return
        }
        let axis = ext.x > ext.y ? (ext.x > ext.z ? 0 : 2) : (ext.y > ext.z ? 1 : 2)
        let mid = s + n / 2
        // Median split along the longest axis of the centres.
        var slice = Array(order[s..<e])
        slice.sort { boxes[$0].c[axis] < boxes[$1].c[axis] }
        order.replaceSubrange(s..<e, with: slice)
        let left = nodes.count
        nodes.append(Node(lo: .zero, hi: .zero, start: 0, count: 0))
        nodes.append(Node(lo: .zero, hi: .zero, start: 0, count: 0))
        nodes[ni].start = Int32(left); nodes[ni].count = 0
        build(left, &order, s, mid, boxes)
        build(left + 1, &order, mid, e, boxes)
    }
}

// MARK: - Tracing and shading

struct Hit {
    var t: Float = .infinity
    var prim: UInt32 = 0
    var u: Float = 0, v: Float = 0
    var capSign: Float = 0   // cylinders: 0 body, ±1 cap
}

struct Shader {
    let bvh: BVH
    let scene: RayTraceScene
    let camera: RayTraceCamera
    let settings: RayTraceSettings
    let aoPerSample: Int
    let aspect: Float
    let key: SIMD3<Float>, fill: SIMD3<Float>
    let bg: SIMD4<Float>   // linear, premultiplied

    init(bvh: BVH, scene: RayTraceScene, camera: RayTraceCamera, settings: RayTraceSettings, aoPerSample: Int, aspect: Float) {
        self.bvh = bvh; self.scene = scene; self.camera = camera; self.settings = settings
        self.aoPerSample = aoPerSample; self.aspect = aspect
        // Key light from the upper left, towards the viewer; fill from the lower right.
        let kr: SIMD3<Float> = camera.right * -0.45, ku: SIMD3<Float> = camera.up * 0.65, kf: SIMD3<Float> = camera.forward * 0.62
        key = simd_normalize(kr + ku - kf)
        let fr: SIMD3<Float> = camera.right * 0.55, fu: SIMD3<Float> = camera.up * -0.2, ff: SIMD3<Float> = camera.forward * 0.8
        fill = simd_normalize(fr + fu - ff)
        let b = settings.background
        bg = SIMD4(RayTracer.linear(b.x) * b.w, RayTracer.linear(b.y) * b.w, RayTracer.linear(b.z) * b.w, b.w)
    }

    /// Premultiplied linear colour for the ray through (u, v) in normalised device coordinates.
    func trace(u: Float, v: Float, rng: inout RNG, stack: UnsafeMutablePointer<Int32>) -> SIMD4<Float> {
        var o: SIMD3<Float>, d: SIMD3<Float>
        if camera.orthographic {
            let dx: SIMD3<Float> = camera.right * (u * camera.orthoHalfHeight * aspect)
            let dy: SIMD3<Float> = camera.up * (v * camera.orthoHalfHeight)
            o = camera.origin + dx + dy
            d = camera.forward
        } else {
            o = camera.origin
            let dx: SIMD3<Float> = camera.right * (u * camera.tanHalfFovY * aspect)
            let dy: SIMD3<Float> = camera.up * (v * camera.tanHalfFovY)
            d = simd_normalize(camera.forward + dx + dy)
        }
        var out = SIMD4<Float>(0, 0, 0, 0)
        var tmin: Float = 1e-4
        for _ in 0..<8 {   // see-through layers
            var hit = Hit()
            guard intersect(o, d, tmin, &hit, stack: stack, anyHit: false) else { break }
            let (p, nRaw, albedo, alpha) = surface(o, d, hit)
            var n = nRaw
            if simd_dot(n, d) > 0 { n = -n }
            let c = shade(p, n, d, albedo, rng: &rng, stack: stack)
            let a = (1 - out.w) * alpha
            out += SIMD4(c * a, a)
            if out.w > 0.995 { break }
            o = p; tmin = 1e-3
        }
        return out + bg * (1 - out.w)
    }

    func shade(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ d: SIMD3<Float>, _ albedoSRGB: SIMD3<Float>, rng: inout RNG,
               stack: UnsafeMutablePointer<Int32>) -> SIMD3<Float> {
        let albedo = RayTracer.linear(albedoSRGB)
        if settings.flat { return albedo }
        let origin = p + n * 2e-3
        // Ambient occlusion: cosine-weighted rays over the hemisphere, limited in distance.
        var ao: Float = 1
        if aoPerSample > 0 {
            var blocked = 0
            let (t1, t2) = basis(n)
            for _ in 0..<aoPerSample {
                let r1 = rng.next(), r2 = rng.next()
                let phi = 2 * Float.pi * r1, sr = r2.squareRoot()
                let ax: SIMD3<Float> = t1 * (cos(phi) * sr), ay: SIMD3<Float> = t2 * (sin(phi) * sr)
                let az: SIMD3<Float> = n * (1 - r2).squareRoot()
                let dir = ax + ay + az
                var h = Hit(); h.t = settings.aoDistance
                if intersect(origin, dir, 1e-3, &h, stack: stack, anyHit: true) { blocked += 1 }
            }
            ao = 1 - 0.9 * Float(blocked) / Float(aoPerSample)
        }
        // Key light with a soft shadow (direction jittered inside a small cone).
        var lit: Float = 1
        let wobble = SIMD3<Float>(rng.next(), rng.next(), rng.next()) - SIMD3<Float>(repeating: 0.5)
        let jitter = simd_normalize(key + wobble * 0.08)
        let nl = simd_dot(n, jitter)
        if settings.shadows && nl > 0 {
            var h = Hit()
            if intersect(origin, jitter, 1e-3, &h, stack: stack, anyHit: true) { lit = 0 }
        }
        let diffuse = max(0, nl) * 0.9 * lit
        let fillTerm = max(0, simd_dot(n, fill)) * 0.22
        let ambient = 0.26 * ao
        let hv = simd_normalize(jitter - d)
        let spec = settings.specular * pow(max(0, simd_dot(n, hv)), settings.shininess) * lit
        let fillLight: Float = fillTerm * (0.6 + 0.4 * ao)
        let light: Float = ambient + diffuse + fillLight
        return albedo * light + SIMD3<Float>(repeating: spec)
    }

    func basis(_ n: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let a = abs(n.x) > 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        let t1 = simd_normalize(simd_cross(a, n))
        return (t1, simd_cross(n, t1))
    }

    /// Position, normal, sRGB colour and alpha at a hit.
    func surface(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ h: Hit) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, Float) {
        let p = o + d * h.t
        let kind = h.prim >> 30, i = Int(h.prim & 0x3FFF_FFFF)
        switch kind {
        case 0:
            let s = scene.spheres[i]
            return (p, (p - s.center) / s.radius, s.color, s.alpha)
        case 1:
            let c = scene.cylinders[i]
            let ba = c.b - c.a
            if h.capSign != 0 { return (p, simd_normalize(ba) * h.capSign, c.color, c.alpha) }
            let y = simd_dot(p - c.a, ba) / simd_dot(ba, ba)
            return (p, simd_normalize(p - (c.a + ba * y)), c.color, c.alpha)
        default:
            let t = scene.triangles[i]
            let w = 1 - h.u - h.v
            let n0: SIMD3<Float> = t.n.0 * w, n1: SIMD3<Float> = t.n.1 * h.u, n2: SIMD3<Float> = t.n.2 * h.v
            let n = simd_normalize(n0 + n1 + n2)
            let c0: SIMD3<Float> = t.c.0 * w, c1: SIMD3<Float> = t.c.1 * h.u, c2: SIMD3<Float> = t.c.2 * h.v
            let flatN = simd_normalize(simd_cross(t.p.1 - t.p.0, t.p.2 - t.p.0))
            return (p, n.x.isFinite ? n : flatN, c0 + c1 + c2, t.alpha)
        }
    }

    /// Nearest hit beyond `tmin` (closer than `hit.t`), or any opaque hit when `anyHit` (shadow and AO rays).
    func intersect(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ tmin: Float, _ hit: inout Hit,
                   stack: UnsafeMutablePointer<Int32>, anyHit: Bool) -> Bool {
        guard !bvh.nodes.isEmpty else { return false }
        let inv = SIMD3<Float>(1 / d.x, 1 / d.y, 1 / d.z)
        var sp = 0
        stack[0] = 0; sp = 1
        var found = false
        while sp > 0 {
            sp -= 1
            let node = bvh.nodes[Int(stack[sp])]
            // Slab test.
            let t0 = (node.lo - o) * inv, t1 = (node.hi - o) * inv
            let tn = simd_max(simd_min(t0, t1), SIMD3(repeating: tmin)), tf = simd_min(simd_max(t0, t1), SIMD3(repeating: hit.t))
            if max(tn.x, max(tn.y, tn.z)) > min(tf.x, min(tf.y, tf.z)) { continue }
            if node.count == 0 {
                if sp < 126 { stack[sp] = node.start; stack[sp + 1] = node.start + 1; sp += 2 }
                continue
            }
            for k in Int(node.start)..<Int(node.start + node.count) {
                let ref = bvh.prims[k]
                if hitPrim(ref, o, d, tmin, &hit, skipTransparent: anyHit) {
                    found = true
                    if anyHit { return true }
                }
            }
        }
        return found
    }

    @inline(__always)
    func hitPrim(_ ref: UInt32, _ o: SIMD3<Float>, _ d: SIMD3<Float>, _ tmin: Float, _ hit: inout Hit, skipTransparent: Bool) -> Bool {
        let kind = ref >> 30, i = Int(ref & 0x3FFF_FFFF)
        switch kind {
        case 0:
            let s = scene.spheres[i]
            if skipTransparent && s.alpha < 0.9 { return false }
            let oc = o - s.center
            let b = simd_dot(oc, d), c = simd_dot(oc, oc) - s.radius * s.radius
            let disc = b * b - c
            if disc < 0 { return false }
            let sq = disc.squareRoot()
            var t = -b - sq
            if t < tmin { t = -b + sq }
            if t < tmin || t >= hit.t { return false }
            hit.t = t; hit.prim = ref; hit.capSign = 0
            return true
        case 1:
            let cy = scene.cylinders[i]
            if skipTransparent && cy.alpha < 0.9 { return false }
            // Capped cylinder (after Inigo Quilez).
            let ba = cy.b - cy.a, oc = o - cy.a
            let baba = simd_dot(ba, ba), bard = simd_dot(ba, d), baoc = simd_dot(ba, oc)
            let k2 = baba - bard * bard
            let k1 = baba * simd_dot(oc, d) - baoc * bard
            let k0 = baba * simd_dot(oc, oc) - baoc * baoc - cy.radius * cy.radius * baba
            let disc = k1 * k1 - k2 * k0
            if disc < 0 { return false }
            let sq = disc.squareRoot()
            var best: Float = .infinity, cap: Float = 0
            if abs(k2) > 1e-12 {
                let ta = (-k1 - sq) / k2, tb = (-k1 + sq) / k2
                if ta > tmin { let y = baoc + ta * bard; if y > 0 && y < baba { best = ta } }
                if tb > tmin && tb < best { let y = baoc + tb * bard; if y > 0 && y < baba { best = tb } }
            }
            if abs(bard) > 1e-12 {
                let r2 = cy.radius * cy.radius
                let t0 = -baoc / bard   // cap at a
                if t0 > tmin && t0 < best { let q = oc + d * t0; if simd_dot(q, q) <= r2 { best = t0; cap = -1 } }
                let t1 = (baba - baoc) / bard   // cap at b
                if t1 > tmin && t1 < best { let q = oc + d * t1 - ba; if simd_dot(q, q) <= r2 { best = t1; cap = 1 } }
            }
            if best >= hit.t { return false }
            hit.t = best; hit.prim = ref; hit.capSign = cap
            return true
        default:
            let tr = scene.triangles[i]
            if skipTransparent && tr.alpha < 0.9 { return false }
            let e1 = tr.p.1 - tr.p.0, e2 = tr.p.2 - tr.p.0
            let pv = simd_cross(d, e2)
            let det = simd_dot(e1, pv)
            if abs(det) < 1e-12 { return false }
            let invDet = 1 / det
            let tv = o - tr.p.0
            let u = simd_dot(tv, pv) * invDet
            if u < 0 || u > 1 { return false }
            let qv = simd_cross(tv, e1)
            let v = simd_dot(d, qv) * invDet
            if v < 0 || u + v > 1 { return false }
            let t = simd_dot(e2, qv) * invDet
            if t < tmin || t >= hit.t { return false }
            hit.t = t; hit.prim = ref; hit.u = u; hit.v = v; hit.capSign = 0
            return true
        }
    }
}
