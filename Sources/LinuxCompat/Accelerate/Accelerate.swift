// Linux replacement for the parts of Apple's Accelerate framework VibeView uses (only built on Linux).
//
// - BLAS (`cblas_dgemm`, …) comes from the system libblas (OpenBLAS when installed) via the CBLAS module.
// - The few vDSP / vForce routines are implemented here with the same names and argument conventions,
//   so MolAnalysis and MolBuild compile unchanged on both platforms.

@_exported import CBLAS
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public typealias vDSP_Length = UInt
public typealias vDSP_Stride = Int

// MARK: - Classic C-style vDSP

/// C[i·IC] = A[i·IA] · B   (scalar multiply)
@inlinable public func vDSP_vsmulD(_ a: UnsafePointer<Double>, _ ia: vDSP_Stride, _ b: UnsafePointer<Double>,
                                   _ c: UnsafeMutablePointer<Double>, _ ic: vDSP_Stride, _ n: vDSP_Length) {
    let s = b.pointee
    for i in 0..<Int(n) { c[i * ic] = a[i * ia] * s }
}

/// D[i·ID] = A[i·IA] · B + C[i·IC]   (scalar multiply and add)
@inlinable public func vDSP_vsmaD(_ a: UnsafePointer<Double>, _ ia: vDSP_Stride, _ b: UnsafePointer<Double>,
                                  _ c: UnsafePointer<Double>, _ ic: vDSP_Stride,
                                  _ d: UnsafeMutablePointer<Double>, _ id: vDSP_Stride, _ n: vDSP_Length) {
    let s = b.pointee
    for i in 0..<Int(n) { d[i * id] = a[i * ia] * s + c[i * ic] }
}

/// C = Σ A[i·IA] · B[i·IB]
@inlinable public func vDSP_dotprD(_ a: UnsafePointer<Double>, _ ia: vDSP_Stride, _ b: UnsafePointer<Double>, _ ib: vDSP_Stride,
                                   _ c: UnsafeMutablePointer<Double>, _ n: vDSP_Length) {
    var s = 0.0
    for i in 0..<Int(n) { s += a[i * ia] * b[i * ib] }
    c.pointee = s
}

/// vForce: y[i] = exp(x[i]) for i < n (in place allowed).
@inlinable public func vvexp(_ y: UnsafeMutablePointer<Double>, _ x: UnsafePointer<Double>, _ n: UnsafePointer<Int32>) {
    for i in 0..<Int(n.pointee) { y[i] = exp(x[i]) }
}

@inlinable public func vvexpf(_ y: UnsafeMutablePointer<Float>, _ x: UnsafePointer<Float>, _ n: UnsafePointer<Int32>) {
    for i in 0..<Int(n.pointee) { y[i] = expf(x[i]) }
}

// MARK: - Swift overlay (`vDSP.` namespace) for [Double]

public enum vDSP {
    @inlinable public static func add(_ a: [Double], _ b: [Double]) -> [Double] {
        precondition(a.count == b.count, "vDSP.add: count mismatch")
        var r = [Double](repeating: 0, count: a.count)
        for i in a.indices { r[i] = a[i] + b[i] }
        return r
    }
    /// a - b (Accelerate's argument order).
    @inlinable public static func subtract(_ a: [Double], _ b: [Double]) -> [Double] {
        precondition(a.count == b.count, "vDSP.subtract: count mismatch")
        var r = [Double](repeating: 0, count: a.count)
        for i in a.indices { r[i] = a[i] - b[i] }
        return r
    }
    @inlinable public static func multiply(_ s: Double, _ v: [Double]) -> [Double] { v.map { $0 * s } }
    @inlinable public static func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        precondition(a.count == b.count, "vDSP.multiply: count mismatch")
        var r = [Double](repeating: 0, count: a.count)
        for i in a.indices { r[i] = a[i] * b[i] }
        return r
    }
    @inlinable public static func multiply(_ a: [Double], _ b: [Double], result: inout [Double]) {
        precondition(a.count == b.count && result.count == a.count, "vDSP.multiply: count mismatch")
        for i in a.indices { result[i] = a[i] * b[i] }
    }
    @inlinable public static func multiply(_ s: Double, _ v: [Double], result: inout [Double]) {
        precondition(result.count == v.count, "vDSP.multiply: count mismatch")
        for i in v.indices { result[i] = v[i] * s }
    }
    @inlinable public static func dot(_ a: [Double], _ b: [Double]) -> Double {
        precondition(a.count == b.count, "vDSP.dot: count mismatch")
        if a.count >= 256 { return cblas_ddot(Int32(a.count), a, 1, b, 1) }
        var s = 0.0
        for i in a.indices { s += a[i] * b[i] }
        return s
    }
    @inlinable public static func sum(_ v: [Double]) -> Double { v.reduce(0, +) }
    @inlinable public static func sumOfSquares(_ v: [Double]) -> Double { v.reduce(0) { $0 + $1 * $1 } }
    @inlinable public static func maximumMagnitude(_ v: [Double]) -> Double { v.reduce(0) { Swift.max($0, Swift.abs($1)) } }
    @inlinable public static func maximum(_ v: [Double]) -> Double { v.max() ?? -.infinity }
    @inlinable public static func minimum(_ v: [Double]) -> Double { v.min() ?? .infinity }
    @inlinable public static func mean(_ v: [Double]) -> Double { v.isEmpty ? .nan : v.reduce(0, +) / Double(v.count) }
}
