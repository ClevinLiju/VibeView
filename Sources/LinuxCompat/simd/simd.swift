// Linux replacement for Apple's `simd` module (only built on Linux, see Package.swift).
//
// The Swift standard library already provides the SIMD2/3/4 vector types on every platform; what Apple's
// `simd` module adds on top are the C-style free functions (`simd_dot`, `simd_cross`, …), quaternions
// (`simd_quatd`, `simd_quatf`) and small matrices (`simd_double3x3`, `simd_float4x4`, …). This module
// re-implements the subset VibeView uses with the same names and semantics, so the sources compile
// unchanged on both platforms.

// MARK: - Type aliases

public typealias simd_double2 = SIMD2<Double>
public typealias simd_double3 = SIMD3<Double>
public typealias simd_double4 = SIMD4<Double>
public typealias simd_float2 = SIMD2<Float>
public typealias simd_float3 = SIMD3<Float>
public typealias simd_float4 = SIMD4<Float>
public typealias simd_int2 = SIMD2<Int32>
public typealias simd_int3 = SIMD3<Int32>
public typealias simd_int4 = SIMD4<Int32>

// MARK: - Vector functions

@inlinable public func simd_dot<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { (a * b).sum() }
@inlinable public func simd_length_squared<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: FloatingPoint { (v * v).sum() }
@inlinable public func simd_length<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: FloatingPoint { (v * v).sum().squareRoot() }
@inlinable public func simd_distance<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length(a - b) }
@inlinable public func simd_distance_squared<V: SIMD>(_ a: V, _ b: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length_squared(a - b) }
/// Unit vector in the direction of `v` (NaN for a zero vector, as on Apple platforms).
@inlinable public func simd_normalize<V: SIMD>(_ v: V) -> V where V.Scalar: FloatingPoint { v / simd_length(v) }
@inlinable public func simd_precise_normalize<V: SIMD>(_ v: V) -> V where V.Scalar: FloatingPoint { simd_normalize(v) }
@inlinable public func simd_fast_normalize<V: SIMD>(_ v: V) -> V where V.Scalar: FloatingPoint { simd_normalize(v) }
@inlinable public func simd_cross<S: FloatingPoint & SIMDScalar>(_ a: SIMD3<S>, _ b: SIMD3<S>) -> SIMD3<S> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inlinable public func simd_min<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: Comparable { pointwiseMin(a, b) }
@inlinable public func simd_max<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar: Comparable { pointwiseMax(a, b) }
@inlinable public func simd_clamp<V: SIMD>(_ v: V, _ lo: V, _ hi: V) -> V where V.Scalar: Comparable { pointwiseMin(pointwiseMax(v, lo), hi) }
@inlinable public func simd_mix<V: SIMD>(_ a: V, _ b: V, _ t: V) -> V where V.Scalar: FloatingPoint { a + (b - a) * t }
@inlinable public func simd_abs<V: SIMD>(_ v: V) -> V where V.Scalar: FloatingPoint {
    var r = v
    for i in r.indices { r[i] = Swift.abs(r[i]) }
    return r
}
@inlinable public func simd_reduce_add<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: FloatingPoint { v.sum() }
@inlinable public func simd_reduce_max<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: FloatingPoint { v.max() }
@inlinable public func simd_reduce_min<V: SIMD>(_ v: V) -> V.Scalar where V.Scalar: FloatingPoint { v.min() }

// MARK: - Quaternions

/// Quaternion `ix i + iy j + iz k + r`, stored as `vector = (ix, iy, iz, r)` like Apple's simd_quatd/simd_quatf.
public struct SIMDQuaternion<S: BinaryFloatingPoint & SIMDScalar>: Hashable, @unchecked Sendable {
    public var vector: SIMD4<S>

    @inlinable public init() { vector = SIMD4(0, 0, 0, 0) }
    @inlinable public init(vector: SIMD4<S>) { self.vector = vector }
    @inlinable public init(ix: S, iy: S, iz: S, r: S) { vector = SIMD4(ix, iy, iz, r) }
    @inlinable public init(real: S, imag: SIMD3<S>) { vector = SIMD4(imag.x, imag.y, imag.z, real) }
    /// Rotation by `angle` radians about `axis` (normalized here, as Apple's simd_quaternion does).
    @inlinable public init(angle: S, axis: SIMD3<S>) {
        let h = Double(angle) / 2
        let s = S(sin(h))
        let l = simd_length(axis)
        let u = l > 0 ? axis / l : axis
        vector = SIMD4(u.x * s, u.y * s, u.z * s, S(cos(h)))
    }
    /// The shortest rotation taking unit vector `from` onto unit vector `to`.
    public init(from: SIMD3<S>, to: SIMD3<S>) {
        let d = simd_dot(from, to)
        if d >= 1 - S(1e-7) { self.init(ix: 0, iy: 0, iz: 0, r: 1); return }
        if d <= -1 + S(1e-7) {
            var axis = simd_cross(SIMD3<S>(1, 0, 0), from)
            if simd_length_squared(axis) < S(1e-12) { axis = simd_cross(SIMD3<S>(0, 1, 0), from) }
            self.init(angle: S.pi, axis: simd_normalize(axis))
            return
        }
        let c = simd_cross(from, to)
        self.init(vector: SIMD4(c.x, c.y, c.z, 1 + d))
        self = simd_normalize(self)
    }
    /// Rotation quaternion of a (proper, orthonormal) rotation matrix.
    public init(_ m: SIMDMatrix3x3<S>) {
        let t = m[0][0] + m[1][1] + m[2][2]
        if t > 0 {
            let s = (t + 1).squareRoot() * 2
            self.init(ix: (m[1][2] - m[2][1]) / s, iy: (m[2][0] - m[0][2]) / s, iz: (m[0][1] - m[1][0]) / s, r: s / 4)
        } else if m[0][0] > m[1][1] && m[0][0] > m[2][2] {
            let s = (1 + m[0][0] - m[1][1] - m[2][2]).squareRoot() * 2
            self.init(ix: s / 4, iy: (m[0][1] + m[1][0]) / s, iz: (m[2][0] + m[0][2]) / s, r: (m[1][2] - m[2][1]) / s)
        } else if m[1][1] > m[2][2] {
            let s = (1 + m[1][1] - m[0][0] - m[2][2]).squareRoot() * 2
            self.init(ix: (m[0][1] + m[1][0]) / s, iy: s / 4, iz: (m[1][2] + m[2][1]) / s, r: (m[2][0] - m[0][2]) / s)
        } else {
            let s = (1 + m[2][2] - m[0][0] - m[1][1]).squareRoot() * 2
            self.init(ix: (m[2][0] + m[0][2]) / s, iy: (m[1][2] + m[2][1]) / s, iz: s / 4, r: (m[0][1] - m[1][0]) / s)
        }
    }

    @inlinable public var real: S { get { vector.w } set { vector.w = newValue } }
    @inlinable public var imag: SIMD3<S> {
        get { SIMD3(vector.x, vector.y, vector.z) }
        set { vector.x = newValue.x; vector.y = newValue.y; vector.z = newValue.z }
    }
    @inlinable public var length: S { simd_length(vector) }
    @inlinable public var normalized: SIMDQuaternion { SIMDQuaternion(vector: vector / simd_length(vector)) }
    @inlinable public var conjugate: SIMDQuaternion { SIMDQuaternion(real: real, imag: -imag) }
    @inlinable public var inverse: SIMDQuaternion { SIMDQuaternion(vector: conjugate.vector / simd_length_squared(vector)) }
    /// Rotation angle in radians (0...2π).
    public var angle: S { 2 * S(atan2(Double(simd_length(imag)), Double(real))) }
    /// Unit rotation axis ((1,0,0) for the identity, as on Apple platforms).
    public var axis: SIMD3<S> {
        let l = simd_length(imag)
        return l > 0 ? imag / l : SIMD3(1, 0, 0)
    }
    /// Rotates `v` by this (unit) quaternion.
    @inlinable public func act(_ v: SIMD3<S>) -> SIMD3<S> {
        let u = imag, s = real
        let t = 2 * simd_cross(u, v)
        return v + s * t + simd_cross(u, t)
    }

    @inlinable public static func * (a: SIMDQuaternion, b: SIMDQuaternion) -> SIMDQuaternion {
        let r = a.real * b.real - simd_dot(a.imag, b.imag)
        let i = a.real * b.imag + b.real * a.imag + simd_cross(a.imag, b.imag)
        return SIMDQuaternion(real: r, imag: i)
    }
    @inlinable public static func * (a: SIMDQuaternion, s: S) -> SIMDQuaternion { SIMDQuaternion(vector: a.vector * s) }
    @inlinable public static func * (s: S, a: SIMDQuaternion) -> SIMDQuaternion { SIMDQuaternion(vector: a.vector * s) }
    @inlinable public static func / (a: SIMDQuaternion, s: S) -> SIMDQuaternion { SIMDQuaternion(vector: a.vector / s) }
    @inlinable public static func + (a: SIMDQuaternion, b: SIMDQuaternion) -> SIMDQuaternion { SIMDQuaternion(vector: a.vector + b.vector) }
    @inlinable public static func - (a: SIMDQuaternion, b: SIMDQuaternion) -> SIMDQuaternion { SIMDQuaternion(vector: a.vector - b.vector) }
    @inlinable public static prefix func - (a: SIMDQuaternion) -> SIMDQuaternion { SIMDQuaternion(vector: -a.vector) }
    @inlinable public static func *= (a: inout SIMDQuaternion, b: SIMDQuaternion) { a = a * b }
}

public typealias simd_quatd = SIMDQuaternion<Double>
public typealias simd_quatf = SIMDQuaternion<Float>

@inlinable public func simd_normalize<S>(_ q: SIMDQuaternion<S>) -> SIMDQuaternion<S> { q.normalized }
@inlinable public func simd_length<S>(_ q: SIMDQuaternion<S>) -> S { q.length }
@inlinable public func simd_dot<S>(_ a: SIMDQuaternion<S>, _ b: SIMDQuaternion<S>) -> S { simd_dot(a.vector, b.vector) }
@inlinable public func simd_conjugate<S>(_ q: SIMDQuaternion<S>) -> SIMDQuaternion<S> { q.conjugate }
@inlinable public func simd_inverse<S>(_ q: SIMDQuaternion<S>) -> SIMDQuaternion<S> { q.inverse }
@inlinable public func simd_mul<S>(_ a: SIMDQuaternion<S>, _ b: SIMDQuaternion<S>) -> SIMDQuaternion<S> { a * b }
@inlinable public func simd_act<S>(_ q: SIMDQuaternion<S>, _ v: SIMD3<S>) -> SIMD3<S> { q.act(v) }
@inlinable public func simd_angle<S>(_ q: SIMDQuaternion<S>) -> S { q.angle }
@inlinable public func simd_axis<S>(_ q: SIMDQuaternion<S>) -> SIMD3<S> { q.axis }

/// Spherical linear interpolation along the shortest arc (as Apple's simd_slerp).
public func simd_slerp<S>(_ q0: SIMDQuaternion<S>, _ q1: SIMDQuaternion<S>, _ t: S) -> SIMDQuaternion<S> {
    var b = q1
    var d = simd_dot(q0.vector, q1.vector)
    if d < 0 { b = -b; d = -d }
    if d > 1 - S(1e-6) { return SIMDQuaternion(vector: q0.vector + (b.vector - q0.vector) * t).normalized }
    let theta = S(acos(Double(min(1, d))))
    let s = S(sin(Double(theta)))
    let w0 = S(sin(Double((1 - t) * theta))) / s, w1 = S(sin(Double(t * theta))) / s
    return SIMDQuaternion(vector: q0.vector * w0 + b.vector * w1)
}
public func simd_slerp_longest<S>(_ q0: SIMDQuaternion<S>, _ q1: SIMDQuaternion<S>, _ t: S) -> SIMDQuaternion<S> { simd_slerp(q0, q1, t) }

// MARK: - 3x3 matrices (column major, like Apple's simd)

public struct SIMDMatrix3x3<S: BinaryFloatingPoint & SIMDScalar>: Hashable, @unchecked Sendable {
    public var columns: (SIMD3<S>, SIMD3<S>, SIMD3<S>)

    @inlinable public init() { columns = (.zero, .zero, .zero) }
    @inlinable public init(columns: (SIMD3<S>, SIMD3<S>, SIMD3<S>)) { self.columns = columns }
    @inlinable public init(_ c0: SIMD3<S>, _ c1: SIMD3<S>, _ c2: SIMD3<S>) { columns = (c0, c1, c2) }
    @inlinable public init(_ cols: [SIMD3<S>]) { precondition(cols.count == 3); columns = (cols[0], cols[1], cols[2]) }
    @inlinable public init(diagonal d: SIMD3<S>) { columns = (SIMD3(d.x, 0, 0), SIMD3(0, d.y, 0), SIMD3(0, 0, d.z)) }
    @inlinable public init(_ scalar: S) { self.init(diagonal: SIMD3(repeating: scalar)) }
    @inlinable public init(rows: [SIMD3<S>]) {
        precondition(rows.count == 3)
        columns = (SIMD3(rows[0].x, rows[1].x, rows[2].x), SIMD3(rows[0].y, rows[1].y, rows[2].y), SIMD3(rows[0].z, rows[1].z, rows[2].z))
    }
    /// Rotation matrix of a unit quaternion.
    public init(_ q: SIMDQuaternion<S>) {
        let x = q.vector.x, y = q.vector.y, z = q.vector.z, w = q.vector.w
        columns = (SIMD3(1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w)),
                   SIMD3(2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w)),
                   SIMD3(2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y)))
    }

    @inlinable public subscript(column: Int) -> SIMD3<S> {
        get {
            switch column { case 0: return columns.0; case 1: return columns.1; case 2: return columns.2
            default: preconditionFailure("column index out of range") }
        }
        set {
            switch column { case 0: columns.0 = newValue; case 1: columns.1 = newValue; case 2: columns.2 = newValue
            default: preconditionFailure("column index out of range") }
        }
    }
    @inlinable public subscript(column: Int, row: Int) -> S {
        get { self[column][row] }
        set { var c = self[column]; c[row] = newValue; self[column] = c }
    }

    @inlinable public var transpose: SIMDMatrix3x3 {
        SIMDMatrix3x3(SIMD3(columns.0.x, columns.1.x, columns.2.x), SIMD3(columns.0.y, columns.1.y, columns.2.y),
                      SIMD3(columns.0.z, columns.1.z, columns.2.z))
    }
    @inlinable public var determinant: S { simd_dot(columns.0, simd_cross(columns.1, columns.2)) }
    /// Inverse (adjugate / determinant). A singular matrix gives non-finite entries, as on Apple platforms.
    @inlinable public var inverse: SIMDMatrix3x3 {
        let a = columns.0, b = columns.1, c = columns.2
        let r0 = simd_cross(b, c), r1 = simd_cross(c, a), r2 = simd_cross(a, b)
        let inv = 1 / simd_dot(a, r0)
        // The rows of the inverse are the cross products; transpose them into columns.
        return SIMDMatrix3x3(rows: [r0 * inv, r1 * inv, r2 * inv])
    }

    public static func == (l: SIMDMatrix3x3, r: SIMDMatrix3x3) -> Bool {
        l.columns.0 == r.columns.0 && l.columns.1 == r.columns.1 && l.columns.2 == r.columns.2
    }
    public func hash(into h: inout Hasher) { h.combine(columns.0); h.combine(columns.1); h.combine(columns.2) }

    @inlinable public static func * (m: SIMDMatrix3x3, v: SIMD3<S>) -> SIMD3<S> { m.columns.0 * v.x + m.columns.1 * v.y + m.columns.2 * v.z }
    @inlinable public static func * (v: SIMD3<S>, m: SIMDMatrix3x3) -> SIMD3<S> {
        SIMD3(simd_dot(v, m.columns.0), simd_dot(v, m.columns.1), simd_dot(v, m.columns.2))
    }
    @inlinable public static func * (a: SIMDMatrix3x3, b: SIMDMatrix3x3) -> SIMDMatrix3x3 { SIMDMatrix3x3(a * b.columns.0, a * b.columns.1, a * b.columns.2) }
    @inlinable public static func * (s: S, m: SIMDMatrix3x3) -> SIMDMatrix3x3 { SIMDMatrix3x3(m.columns.0 * s, m.columns.1 * s, m.columns.2 * s) }
    @inlinable public static func * (m: SIMDMatrix3x3, s: S) -> SIMDMatrix3x3 { s * m }
    @inlinable public static func + (a: SIMDMatrix3x3, b: SIMDMatrix3x3) -> SIMDMatrix3x3 {
        SIMDMatrix3x3(a.columns.0 + b.columns.0, a.columns.1 + b.columns.1, a.columns.2 + b.columns.2)
    }
    @inlinable public static func - (a: SIMDMatrix3x3, b: SIMDMatrix3x3) -> SIMDMatrix3x3 {
        SIMDMatrix3x3(a.columns.0 - b.columns.0, a.columns.1 - b.columns.1, a.columns.2 - b.columns.2)
    }
    @inlinable public static prefix func - (a: SIMDMatrix3x3) -> SIMDMatrix3x3 { SIMDMatrix3x3(-a.columns.0, -a.columns.1, -a.columns.2) }
    @inlinable public static func *= (a: inout SIMDMatrix3x3, b: SIMDMatrix3x3) { a = a * b }
    @inlinable public static func += (a: inout SIMDMatrix3x3, b: SIMDMatrix3x3) { a = a + b }
}

public typealias simd_double3x3 = SIMDMatrix3x3<Double>
public typealias simd_float3x3 = SIMDMatrix3x3<Float>
public typealias double3x3 = SIMDMatrix3x3<Double>
public typealias float3x3 = SIMDMatrix3x3<Float>
public let matrix_identity_double3x3 = simd_double3x3(diagonal: SIMD3<Double>(1, 1, 1))
public let matrix_identity_float3x3 = simd_float3x3(diagonal: SIMD3<Float>(1, 1, 1))

@inlinable public func simd_mul<S>(_ m: SIMDMatrix3x3<S>, _ v: SIMD3<S>) -> SIMD3<S> { m * v }
@inlinable public func simd_mul<S>(_ a: SIMDMatrix3x3<S>, _ b: SIMDMatrix3x3<S>) -> SIMDMatrix3x3<S> { a * b }
@inlinable public func simd_transpose<S>(_ m: SIMDMatrix3x3<S>) -> SIMDMatrix3x3<S> { m.transpose }
@inlinable public func simd_inverse<S>(_ m: SIMDMatrix3x3<S>) -> SIMDMatrix3x3<S> { m.inverse }
@inlinable public func simd_determinant<S>(_ m: SIMDMatrix3x3<S>) -> S { m.determinant }

// MARK: - 4x4 matrices (column major)

public struct SIMDMatrix4x4<S: BinaryFloatingPoint & SIMDScalar>: Hashable, @unchecked Sendable {
    public var columns: (SIMD4<S>, SIMD4<S>, SIMD4<S>, SIMD4<S>)

    @inlinable public init() { columns = (.zero, .zero, .zero, .zero) }
    @inlinable public init(columns: (SIMD4<S>, SIMD4<S>, SIMD4<S>, SIMD4<S>)) { self.columns = columns }
    @inlinable public init(_ c0: SIMD4<S>, _ c1: SIMD4<S>, _ c2: SIMD4<S>, _ c3: SIMD4<S>) { columns = (c0, c1, c2, c3) }
    @inlinable public init(diagonal d: SIMD4<S>) {
        columns = (SIMD4(d.x, 0, 0, 0), SIMD4(0, d.y, 0, 0), SIMD4(0, 0, d.z, 0), SIMD4(0, 0, 0, d.w))
    }
    public init(_ q: SIMDQuaternion<S>) {
        let r = SIMDMatrix3x3(q)
        self.init(SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(0, 0, 0, 1))
    }

    @inlinable public subscript(column: Int) -> SIMD4<S> {
        get {
            switch column { case 0: return columns.0; case 1: return columns.1; case 2: return columns.2; case 3: return columns.3
            default: preconditionFailure("column index out of range") }
        }
        set {
            switch column { case 0: columns.0 = newValue; case 1: columns.1 = newValue; case 2: columns.2 = newValue; case 3: columns.3 = newValue
            default: preconditionFailure("column index out of range") }
        }
    }
    @inlinable public subscript(column: Int, row: Int) -> S {
        get { self[column][row] }
        set { var c = self[column]; c[row] = newValue; self[column] = c }
    }

    @inlinable public var transpose: SIMDMatrix4x4 {
        var r = SIMDMatrix4x4()
        for c in 0..<4 { for k in 0..<4 { r[c, k] = self[k, c] } }
        return r
    }

    /// General inverse by Gauss-Jordan elimination with partial pivoting.
    public var inverse: SIMDMatrix4x4 {
        var a = [[S]](repeating: [S](repeating: 0, count: 8), count: 4)
        for r in 0..<4 { for c in 0..<4 { a[r][c] = self[c, r] }; a[r][4 + r] = 1 }
        for col in 0..<4 {
            var piv = col
            for r in col + 1..<4 where abs(a[r][col]) > abs(a[piv][col]) { piv = r }
            a.swapAt(col, piv)
            let p = a[col][col]
            for k in 0..<8 { a[col][k] /= p }
            for r in 0..<4 where r != col {
                let f = a[r][col]
                if f != 0 { for k in 0..<8 { a[r][k] -= f * a[col][k] } }
            }
        }
        var out = SIMDMatrix4x4()
        for r in 0..<4 { for c in 0..<4 { out[c, r] = a[r][4 + c] } }
        return out
    }

    public static func == (l: SIMDMatrix4x4, r: SIMDMatrix4x4) -> Bool {
        l.columns.0 == r.columns.0 && l.columns.1 == r.columns.1 && l.columns.2 == r.columns.2 && l.columns.3 == r.columns.3
    }
    public func hash(into h: inout Hasher) { h.combine(columns.0); h.combine(columns.1); h.combine(columns.2); h.combine(columns.3) }

    @inlinable public static func * (m: SIMDMatrix4x4, v: SIMD4<S>) -> SIMD4<S> {
        m.columns.0 * v.x + m.columns.1 * v.y + m.columns.2 * v.z + m.columns.3 * v.w
    }
    @inlinable public static func * (a: SIMDMatrix4x4, b: SIMDMatrix4x4) -> SIMDMatrix4x4 {
        SIMDMatrix4x4(a * b.columns.0, a * b.columns.1, a * b.columns.2, a * b.columns.3)
    }
    @inlinable public static func * (s: S, m: SIMDMatrix4x4) -> SIMDMatrix4x4 {
        SIMDMatrix4x4(m.columns.0 * s, m.columns.1 * s, m.columns.2 * s, m.columns.3 * s)
    }
    @inlinable public static func *= (a: inout SIMDMatrix4x4, b: SIMDMatrix4x4) { a = a * b }
}

public typealias simd_float4x4 = SIMDMatrix4x4<Float>
public typealias simd_double4x4 = SIMDMatrix4x4<Double>
public typealias float4x4 = SIMDMatrix4x4<Float>
public typealias double4x4 = SIMDMatrix4x4<Double>
public let matrix_identity_float4x4 = simd_float4x4(diagonal: SIMD4<Float>(1, 1, 1, 1))
public let matrix_identity_double4x4 = simd_double4x4(diagonal: SIMD4<Double>(1, 1, 1, 1))

@inlinable public func simd_mul<S>(_ m: SIMDMatrix4x4<S>, _ v: SIMD4<S>) -> SIMD4<S> { m * v }
@inlinable public func simd_mul<S>(_ a: SIMDMatrix4x4<S>, _ b: SIMDMatrix4x4<S>) -> SIMDMatrix4x4<S> { a * b }
@inlinable public func simd_transpose<S>(_ m: SIMDMatrix4x4<S>) -> SIMDMatrix4x4<S> { m.transpose }
@inlinable public func simd_inverse<S>(_ m: SIMDMatrix4x4<S>) -> SIMDMatrix4x4<S> { m.inverse }

// Foundation's math functions without importing Foundation (Glibc).
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
