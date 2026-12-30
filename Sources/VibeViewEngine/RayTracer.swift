import Foundation
import MolAnalysis

// Ray-traced image export (macOS 6c6b59a, Sources/MolRender/RayTracer.swift), ported to the engine: a small CPU ray
// tracer for publication pictures of what the 3D view shows: exact spheres (atoms), capped cylinders (bonds) and
// triangles (cartoon, orbital and molecular surfaces), with a key light and soft shadows, a fill light, specular
// highlights, ray-traced ambient occlusion, transparency and jittered antialiasing. Pure computation on all cores.
//
// On macOS the scene comes from the SceneKit renderer (RayTraceExport.swift); on Windows the front end builds it from
// the three.js scene (windows/renderer/src/raytrace.js) and sends it with `render.rayTrace` (Methods+RayTrace.swift).
// Differences from macOS: the result is RGBA bytes with straight (not premultiplied) alpha, which the front end turns
// into PNG/JPEG/TIFF; the vector helpers below are concrete Float functions (no `simd` module on Windows).

@inline(__always) private func dot3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
@inline(__always) private func cross3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inline(__always) private func norm3(_ v: SIMD3<Float>) -> SIMD3<Float> { v / dot3(v, v).squareRoot() }
@inline(__always) private func min3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)) }
@inline(__always) private func max3(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)) }

/// Primitives to trace, in Å. Colours are sRGB 0…1; `alpha` < 1 makes a surface see-through (below 0.9 it also stops
/// casting shadows and ambient occlusion).
struct RayTraceScene: Sendable {
    struct Sphere: Sendable { var center: SIMD3<Float>; var radius: Float; var color: SIMD3<Float>; var alpha: Float = 1 }
    struct Cylinder: Sendable { var a: SIMD3<Float>; var b: SIMD3<Float>; var radius: Float; var color: SIMD3<Float>; var alpha: Float = 1 }
    struct Triangle: Sendable {
        var p: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        var n: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        var c: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
        var alpha: Float = 1
    }
    var spheres: [Sphere] = []
    var cylinders: [Cylinder] = []
    var triangles: [Triangle] = []
    init() {}
    var isEmpty: Bool { spheres.isEmpty && cylinders.isEmpty && triangles.isEmpty }
    var primitiveCount: Int { spheres.count + cylinders.count + triangles.count }

    mutating func addSphere(_ c: SIMD3<Float>, _ r: Float, _ color: SIMD3<Float>, alpha: Float = 1) {
        spheres.append(Sphere(center: c, radius: r, color: color, alpha: alpha))
    }
    mutating func addCylinder(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r: Float, _ color: SIMD3<Float>, alpha: Float = 1) {
        cylinders.append(Cylinder(a: a, b: b, radius: r, color: color, alpha: alpha))
    }
    mutating func addTriangle(_ p0: SIMD3<Float>, _ p1: SIMD3<Float>, _ p2: SIMD3<Float>,
                              normals: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)? = nil,
                              colors: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), alpha: Float = 1) {
        let fn = norm3(cross3(p1 - p0, p2 - p0))
        guard fn.x.isFinite else { return }   // degenerate
        triangles.append(Triangle(p: (p0, p1, p2), n: normals ?? (fn, fn, fn), c: colors, alpha: alpha))
    }
}

/// A pinhole (or orthographic) camera: `forward`, `up` and `right` are unit vectors.
struct RayTraceCamera: Sendable {
    var origin: SIMD3<Float>
    var forward: SIMD3<Float>
    var up: SIMD3<Float>
    var right: SIMD3<Float>
    /// tan(vertical field of view / 2), for perspective.
    var tanHalfFovY: Float
    var orthographic = false
    /// Half the visible height in Å, for orthographic.
    var orthoHalfHeight: Float = 10
    init(origin: SIMD3<Float>, forward: SIMD3<Float>, up: SIMD3<Float>, tanHalfFovY: Float) {
        self.origin = origin; self.forward = norm3(forward)
        self.right = norm3(cross3(self.forward, up))
        self.up = cross3(self.right, self.forward)
        self.tanHalfFovY = tanHalfFovY
    }
}

struct RayTraceSettings: Sendable {
    var width = 1600
    var height = 1200
    /// Antialiasing samples per pixel (jittered); soft shadows and AO converge with them.
    var samplesPerPixel = 16
    /// Ambient-occlusion rays per pixel, spread over the samples.
    var aoRays = 32
    /// How far AO looks for occluders (Å).
    var aoDistance: Float = 3.5
    var shadows = true
    /// sRGB background; alpha 0 for a transparent PNG.
    var background = SIMD4<Float>(1, 1, 1, 1)
    /// Specular strength (0 for a matte look) and sharpness.
    var specular: Float = 0.35
    var shininess: Float = 48
    /// Unlit, flat colours (illustration look).
    var flat = false
    /// Clipping plane: what has n·p + c < 0 isn't there (the front end closes cut atoms and bonds with caps).
    var clip: (normal: SIMD3<Float>, constant: Float)?
    init() {}
}

/// A traced picture: RGBA, 8 bits per channel, straight alpha, rows top to bottom.
struct RayTraceImage: Sendable {
    var width: Int
    var height: Int
    var rgba: [UInt8]
    func pixel(_ x: Int, _ y: Int) -> SIMD4<Int> {
        let o = (y * width + x) * 4
        return SIMD4(Int(rgba[o]), Int(rgba[o + 1]), Int(rgba[o + 2]), Int(rgba[o + 3]))
    }
}

enum RayTracer {
    /// Renders `scene` from `camera`. Returns nil when cancelled through `progress` or `cancelled`.
    static func render(_ scene: RayTraceScene, camera: RayTraceCamera, settings: RayTraceSettings,
                       progress: GridProgress? = nil, cancelled: (@Sendable () -> Bool)? = nil) -> RayTraceImage? {
        let w = max(1, settings.width), h = max(1, settings.height)
        let bvh = RTBVH(scene)
        progress?.begin(h)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let spp = max(1, settings.samplesPerPixel)
        let aoPerSample = settings.aoRays > 0 ? max(1, (settings.aoRays + spp - 1) / spp) : 0
        let tracer = RTShader(bvh: bvh, scene: scene, camera: camera, settings: settings, aoPerSample: aoPerSample,
                              aspect: Float(w) / Float(h))
        let flag = RTCancelBox()
        pixels.withUnsafeMutableBufferPointer { buf in
            let base = UnsafeSendablePointer(base: buf.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                if flag.value || (progress?.isCancelled ?? false) || (cancelled?() ?? false) { flag.value = true; return }
                let stack = UnsafeMutablePointer<Int32>.allocate(capacity: 128)
                defer { stack.deallocate() }
                var rng = RTRNG(seed: UInt64(y) &* 0x9E3779B97F4A7C15 &+ 1)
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
                    // Premultiplied linear → straight-alpha sRGB 8-bit (alpha stays linear).
                    let a = max(0, min(1, acc.w))
                    let rgb = a > 0 ? SIMD3(acc.x, acc.y, acc.z) / a : .zero
                    let o = (y * w + x) * 4
                    let p = base.base
                    p[o] = UInt8(min(255, (srgb(rgb.x) * 255).rounded()))
                    p[o + 1] = UInt8(min(255, (srgb(rgb.y) * 255).rounded()))
                    p[o + 2] = UInt8(min(255, (srgb(rgb.z) * 255).rounded()))
                    p[o + 3] = UInt8((a * 255).rounded())
                }
                progress?.step()
            }
        }
        if flag.value { return nil }
        return RayTraceImage(width: w, height: h, rgba: pixels)
    }

    @inline(__always) static func linear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    @inline(__always) static func srgb(_ c: Float) -> Float {
        let x = max(0, min(1, c))
        return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
    }
    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3(linear(c.x), linear(c.y), linear(c.z)) }
}

private final class RTCancelBox: @unchecked Sendable { var value = false }
private struct UnsafeSendablePointer: @unchecked Sendable { let base: UnsafeMutablePointer<UInt8> }

/// xorshift64*: fast per-row random numbers in [0, 1).
struct RTRNG {
    var s: UInt64
    init(seed: UInt64) { s = seed == 0 ? 0x2545F4914F6CDD1D : seed }
    @inline(__always) mutating func next() -> Float {
        s ^= s >> 12; s ^= s << 25; s ^= s >> 27
        return Float((s &* 0x2545F4914F6CDD1D) >> 40) / Float(1 << 24)
    }
}

// MARK: - Bounding-volume hierarchy

struct RTBVH: @unchecked Sendable {
    struct Node { var lo: SIMD3<Float>; var hi: SIMD3<Float>; var start: Int32; var count: Int32 }   // count 0: children at start, start+1
    /// Primitive references: kind (0 sphere, 1 cylinder, 2 triangle) in the top 2 bits, index below.
    var prims: [UInt32] = []
    var nodes: [Node] = []

    static func ref(_ kind: UInt32, _ i: Int) -> UInt32 { kind << 30 | UInt32(i) }

    private struct Box { var lo: SIMD3<Float>; var hi: SIMD3<Float>; var c: SIMD3<Float> }

    init(_ scene: RayTraceScene) {
        var boxes: [Box] = []
        boxes.reserveCapacity(scene.primitiveCount)
        for (i, s) in scene.spheres.enumerated() {
            let r = SIMD3<Float>(repeating: s.radius)
            boxes.append(Box(lo: s.center - r, hi: s.center + r, c: s.center)); prims.append(Self.ref(0, i))
        }
        for (i, c) in scene.cylinders.enumerated() {
            let r = SIMD3<Float>(repeating: c.radius)
            boxes.append(Box(lo: min3(c.a, c.b) - r, hi: max3(c.a, c.b) + r, c: (c.a + c.b) / 2)); prims.append(Self.ref(1, i))
        }
        for (i, t) in scene.triangles.enumerated() {
            let lo = min3(t.p.0, min3(t.p.1, t.p.2)), hi = max3(t.p.0, max3(t.p.1, t.p.2))
            boxes.append(Box(lo: lo, hi: hi, c: (lo + hi) / 2)); prims.append(Self.ref(2, i))
        }
        guard !prims.isEmpty else { return }
        var order = Array(0..<prims.count)
        nodes.reserveCapacity(prims.count * 2 / 3 + 1)
        nodes.append(Node(lo: .zero, hi: .zero, start: 0, count: 0))
        // Iterative build (Windows threads have small stacks): (node, start, end).
        var work: [(Int, Int, Int)] = [(0, 0, order.count)]
        while let (ni, s, e) = work.popLast() {
            var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
            var clo = lo, chi = hi
            for k in s..<e { let b = boxes[order[k]]; lo = min3(lo, b.lo); hi = max3(hi, b.hi); clo = min3(clo, b.c); chi = max3(chi, b.c) }
            nodes[ni].lo = lo; nodes[ni].hi = hi
            let n = e - s
            let ext = chi - clo
            if n <= 4 || max(ext.x, max(ext.y, ext.z)) < 1e-6 {
                nodes[ni].start = Int32(s); nodes[ni].count = Int32(n); continue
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
            work.append((left, s, mid))
            work.append((left + 1, mid, e))
        }
        prims = order.map { prims[$0] }
    }
}

// MARK: - Tracing and shading

struct RTHit {
    var t: Float = .infinity
    var prim: UInt32 = 0
    var u: Float = 0, v: Float = 0
    var capSign: Float = 0   // cylinders: 0 body, ±1 cap
}

struct RTShader: @unchecked Sendable {
    let bvh: RTBVH
    let scene: RayTraceScene
    let camera: RayTraceCamera
    let settings: RayTraceSettings
    let aoPerSample: Int
    let aspect: Float
    let key: SIMD3<Float>, fill: SIMD3<Float>
    let bg: SIMD4<Float>   // linear, premultiplied

    init(bvh: RTBVH, scene: RayTraceScene, camera: RayTraceCamera, settings: RayTraceSettings, aoPerSample: Int, aspect: Float) {
        self.bvh = bvh; self.scene = scene; self.camera = camera; self.settings = settings
        self.aoPerSample = aoPerSample; self.aspect = aspect
        // Key light from the upper left, towards the viewer; fill from the lower right.
        key = norm3(camera.right * -0.45 + camera.up * 0.65 - camera.forward * 0.62)
        fill = norm3(camera.right * 0.55 + camera.up * -0.2 - camera.forward * 0.8)
        let b = settings.background
        bg = SIMD4(RayTracer.linear(b.x) * b.w, RayTracer.linear(b.y) * b.w, RayTracer.linear(b.z) * b.w, b.w)
    }

    /// Premultiplied linear colour for the ray through (u, v) in normalised device coordinates.
    func trace(u: Float, v: Float, rng: inout RTRNG, stack: UnsafeMutablePointer<Int32>) -> SIMD4<Float> {
        var o: SIMD3<Float>, d: SIMD3<Float>
        if camera.orthographic {
            o = camera.origin + camera.right * (u * camera.orthoHalfHeight * aspect) + camera.up * (v * camera.orthoHalfHeight)
            d = camera.forward
        } else {
            o = camera.origin
            d = norm3(camera.forward + camera.right * (u * camera.tanHalfFovY * aspect) + camera.up * (v * camera.tanHalfFovY))
        }
        var out = SIMD4<Float>(0, 0, 0, 0)
        var tmin: Float = 1e-4
        for _ in 0..<8 {   // see-through layers
            var hit = RTHit()
            guard intersect(o, d, tmin, &hit, stack: stack, anyHit: false) else { break }
            let (p, nRaw, albedo, alpha, ngRaw) = surface(o, d, hit)
            // The geometric normal faces the viewer; the shading normal is put on its side (interpolated triangle
            // normals can point the other way near silhouettes).
            let ng = dot3(ngRaw, d) > 0 ? -ngRaw : ngRaw
            let n = dot3(nRaw, ng) < 0 ? -nRaw : nRaw
            let c = shade(p, n, ng, d, albedo, rng: &rng, stack: stack)
            let a = (1 - out.w) * alpha
            out += SIMD4(c * a, a)
            if out.w > 0.995 { break }
            o = p; tmin = 1e-3
        }
        return out + bg * (1 - out.w)
    }

    /// `n` is the shading normal, `ng` the geometric one (both towards the viewer). Secondary rays leave from the
    /// geometric surface and AO rays stay above it: with the smooth normals of a coarse triangle mesh (the cartoon)
    /// they would otherwise hit the neighbouring triangles and speckle the surface (Windows; macOS offsets along n).
    func shade(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ ng: SIMD3<Float>, _ d: SIMD3<Float>, _ albedoSRGB: SIMD3<Float>, rng: inout RTRNG,
               stack: UnsafeMutablePointer<Int32>) -> SIMD3<Float> {
        let albedo = RayTracer.linear(albedoSRGB)
        if settings.flat { return albedo }
        let origin = p + ng * 2e-3
        // Ambient occlusion: cosine-weighted rays over the hemisphere, limited in distance.
        var ao: Float = 1
        if aoPerSample > 0 {
            var blocked = 0
            let (t1, t2) = basis(n)
            for _ in 0..<aoPerSample {
                let r1 = rng.next(), r2 = rng.next()
                let phi = 2 * Float.pi * r1, sr = r2.squareRoot()
                var dir = t1 * (cos(phi) * sr) + t2 * (sin(phi) * sr) + n * (1 - r2).squareRoot()
                let below = dot3(dir, ng)
                if below < 0 { dir -= ng * (2 * below) }   // mirrored above the geometric surface
                var h = RTHit(); h.t = settings.aoDistance
                if intersect(origin, dir, 1e-3, &h, stack: stack, anyHit: true) { blocked += 1 }
            }
            ao = 1 - 0.9 * Float(blocked) / Float(aoPerSample)
        }
        // Key light with a soft shadow (direction jittered inside a small cone).
        var lit: Float = 1
        let wobble = SIMD3<Float>(rng.next(), rng.next(), rng.next()) - SIMD3<Float>(repeating: 0.5)
        let jitter = norm3(key + wobble * 0.08)
        let nl = dot3(n, jitter)
        if settings.shadows && nl > 0 {
            var h = RTHit()
            if intersect(origin, jitter, 1e-3, &h, stack: stack, anyHit: true) { lit = 0 }
        }
        let diffuse = max(0, nl) * 0.9 * lit
        let fillTerm = max(0, dot3(n, fill)) * 0.22
        let ambient = 0.26 * ao
        let hv = norm3(jitter - d)
        let spec = settings.specular * pow(max(0, dot3(n, hv)), settings.shininess) * lit
        let fillLight: Float = fillTerm * (0.6 + 0.4 * ao)
        let light: Float = ambient + diffuse + fillLight
        return albedo * light + SIMD3<Float>(repeating: spec)
    }

    func basis(_ n: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let a = abs(n.x) > 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        let t1 = norm3(cross3(a, n))
        return (t1, cross3(n, t1))
    }

    /// Position, shading normal, sRGB colour, alpha and geometric normal at a hit.
    func surface(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ h: RTHit) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, Float, SIMD3<Float>) {
        let p = o + d * h.t
        let kind = h.prim >> 30, i = Int(h.prim & 0x3FFF_FFFF)
        switch kind {
        case 0:
            let s = scene.spheres[i]
            let n = (p - s.center) / s.radius
            return (p, n, s.color, s.alpha, n)
        case 1:
            let c = scene.cylinders[i]
            let ba = c.b - c.a
            if h.capSign != 0 { let n = norm3(ba) * h.capSign; return (p, n, c.color, c.alpha, n) }
            let y = dot3(p - c.a, ba) / dot3(ba, ba)
            let n = norm3(p - (c.a + ba * y))
            return (p, n, c.color, c.alpha, n)
        default:
            let t = scene.triangles[i]
            let w = 1 - h.u - h.v
            let n = norm3(t.n.0 * w + t.n.1 * h.u + t.n.2 * h.v)
            let flatN = norm3(cross3(t.p.1 - t.p.0, t.p.2 - t.p.0))
            return (p, n.x.isFinite ? n : flatN, t.c.0 * w + t.c.1 * h.u + t.c.2 * h.v, t.alpha, flatN)
        }
    }

    /// Nearest hit beyond `tmin` (closer than `hit.t`), or any opaque hit when `anyHit` (shadow and AO rays).
    func intersect(_ o: SIMD3<Float>, _ d: SIMD3<Float>, _ tmin: Float, _ hit: inout RTHit,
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
            let tn = max3(min3(t0, t1), SIMD3(repeating: tmin)), tf = min3(max3(t0, t1), SIMD3(repeating: hit.t))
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
    func kept(_ p: SIMD3<Float>) -> Bool {
        guard let c = settings.clip else { return true }
        return dot3(p, c.normal) + c.constant >= 0
    }

    @inline(__always)
    func hitPrim(_ ref: UInt32, _ o: SIMD3<Float>, _ d: SIMD3<Float>, _ tmin: Float, _ hit: inout RTHit, skipTransparent: Bool) -> Bool {
        let kind = ref >> 30, i = Int(ref & 0x3FFF_FFFF)
        switch kind {
        case 0:
            let s = scene.spheres[i]
            if skipTransparent && s.alpha < 0.9 { return false }
            let oc = o - s.center
            let b = dot3(oc, d), c = dot3(oc, oc) - s.radius * s.radius
            let disc = b * b - c
            if disc < 0 { return false }
            let sq = disc.squareRoot()
            var t = -b - sq
            if t < tmin || !kept(o + d * t) { t = -b + sq }
            if t < tmin || t >= hit.t || !kept(o + d * t) { return false }
            hit.t = t; hit.prim = ref; hit.capSign = 0
            return true
        case 1:
            let cy = scene.cylinders[i]
            if skipTransparent && cy.alpha < 0.9 { return false }
            // Capped cylinder (after Inigo Quilez).
            let ba = cy.b - cy.a, oc = o - cy.a
            let baba = dot3(ba, ba), bard = dot3(ba, d), baoc = dot3(ba, oc)
            let k2 = baba - bard * bard
            let k1 = baba * dot3(oc, d) - baoc * bard
            let k0 = baba * dot3(oc, oc) - baoc * baoc - cy.radius * cy.radius * baba
            let disc = k1 * k1 - k2 * k0
            if disc < 0 { return false }
            let sq = disc.squareRoot()
            var best: Float = .infinity, cap: Float = 0
            if abs(k2) > 1e-12 {
                let ta = (-k1 - sq) / k2, tb = (-k1 + sq) / k2
                if ta > tmin { let y = baoc + ta * bard; if y > 0 && y < baba && kept(o + d * ta) { best = ta } }
                if tb > tmin && tb < best { let y = baoc + tb * bard; if y > 0 && y < baba && kept(o + d * tb) { best = tb } }
            }
            if abs(bard) > 1e-12 {
                let r2 = cy.radius * cy.radius
                let t0 = -baoc / bard   // cap at a
                if t0 > tmin && t0 < best { let q = oc + d * t0; if dot3(q, q) <= r2 && kept(o + d * t0) { best = t0; cap = -1 } }
                let t1 = (baba - baoc) / bard   // cap at b
                if t1 > tmin && t1 < best { let q = oc + d * t1 - ba; if dot3(q, q) <= r2 && kept(o + d * t1) { best = t1; cap = 1 } }
            }
            if best >= hit.t { return false }
            hit.t = best; hit.prim = ref; hit.capSign = cap
            return true
        default:
            let tr = scene.triangles[i]
            if skipTransparent && tr.alpha < 0.9 { return false }
            let e1 = tr.p.1 - tr.p.0, e2 = tr.p.2 - tr.p.0
            let pv = cross3(d, e2)
            let det = dot3(e1, pv)
            if abs(det) < 1e-12 { return false }
            let invDet = 1 / det
            let tv = o - tr.p.0
            let u = dot3(tv, pv) * invDet
            if u < 0 || u > 1 { return false }
            let qv = cross3(tv, e1)
            let v = dot3(d, qv) * invDet
            if v < 0 || u + v > 1 { return false }
            let t = dot3(e2, qv) * invDet
            if t < tmin || t >= hit.t || !kept(o + d * t) { return false }
            hit.t = t; hit.prim = ref; hit.u = u; hit.v = v; hit.capSign = 0
            return true
        }
    }
}
