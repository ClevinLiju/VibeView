import Foundation
import simd
import MolCore
import MolAnalysis

// CPU-side scene description for the OpenGL renderer: flat float arrays ready for upload.
// Everything here is pure (no GL calls) so it can be built off the main thread if needed and checked headless.

/// Displacement arrow builder (pure part shared with the macOS renderer's semantics).
public enum DisplacementArrowBuilder {
    public static let minimumLength = 0.05
    public struct Arrow: Sendable, Equatable { public var atom: Int; public var start: Vec3; public var end: Vec3 }
    public static func arrows(molecule: Molecule, mode: NormalMode, scale: Double) -> [Arrow] {
        var out: [Arrow] = []
        for i in 0..<min(molecule.atoms.count, mode.displacements.count) {
            let d = mode.displacements[i] * scale
            let l = simd_length(d)
            guard l.isFinite, l >= minimumLength else { continue }
            let p = molecule.atoms[i].position
            out.append(Arrow(atom: i, start: p, end: p + d))
        }
        return out
    }
}

public enum UnitCellLayerBuilder {
    public static let axisColors = [RGBA(0.85, 0.15, 0.15), RGBA(0.15, 0.7, 0.2), RGBA(0.15, 0.3, 0.9)]
}

public enum MeasurementLayerBuilder {
    /// Overlay color for measurements (distinct from element/selection colors).
    public static let color = RGBA(0.95, 0.42, 0.05)
    /// Second dihedral plane (the first uses `color`).
    public static let dihedralSecondColor = RGBA(0.25, 0.6, 1.0)
    /// Pick-order badges (Modify Bond / Angle / Dihedral).
    public static let pickNumberColor = RGBA(0.2, 0.85, 1.0)

    /// The two parallelograms of a dihedral a-b-c-d, hinged on the b-c bond: (a, b, c) and (b, c, d).
    static func dihedralQuads(_ P: [Vec3]) -> [[Vec3]] {
        [[P[1], P[2], P[2] + (P[0] - P[1]), P[0]], [P[1], P[2], P[3], P[1] + (P[3] - P[2])]]
    }
}

extension Measurement {
    /// Å for distance, degrees for angle/dihedral (dihedral signed, -180...180); nil if an index is out of range.
    public func value(in molecule: Molecule) -> Double? {
        let idx = atoms
        guard idx.allSatisfy({ $0 >= 0 && $0 < molecule.atoms.count }) else { return nil }
        let p = idx.map { molecule.atoms[$0].position }
        switch self {
        case .distance: return VecMath.distance(p[0], p[1])
        case .angle: return VecMath.angle(p[0], p[1], p[2])
        case .dihedral: return VecMath.dihedral(p[0], p[1], p[2], p[3])
        }
    }
}

public enum LabelLayerBuilder {
    /// Label string for one atom (`index` is 0-based; shown 1-based). nil = no label.
    public static func text(for atom: Atom, index: Int, mode: LabelMode) -> String? {
        switch mode {
        case .none: return nil
        case .element: return ElementPalette.symbol(atom.atomicNumber)
        case .index: return "\(index + 1)"
        case .elementIndex: return "\(ElementPalette.symbol(atom.atomicNumber))\(index + 1)"
        case .charge: return String(format: "%+.3f", atom.charge)
        case .custom:
            guard let l = atom.label, !l.isEmpty else { return nil }
            return l
        }
    }
}

/// Material parameters per preset (same values as the macOS MaterialLibrary).
public enum MaterialLibrary {
    public static func pbrParameters(_ p: MaterialPreset) -> (roughness: Double, metalness: Double, clearCoat: Double, clearCoatRoughness: Double) {
        switch p {
        case .matte: return (0.82, 0, 0, 0)
        case .glossy: return (0.34, 0, 0.55, 0.07)
        case .satin: return (0.5, 0, 0.2, 0.28)
        case .ceramic: return (0.42, 0, 1.0, 0.03)
        case .metallic: return (0.3, 0.5, 0.3, 0.1)
        case .flat: return (1, 0, 0, 0)
        }
    }
}

/// sRGB (0...1) -> linear.
@inline(__always) func linear(_ c: Double) -> Float {
    let v = max(0, min(1, c))
    return Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
}
@inline(__always) func linearRGBA(_ c: RGBA) -> SIMD4<Float> { SIMD4(linear(c.r), linear(c.g), linear(c.b), Float(c.a)) }

struct SceneData {
    // Per-instance layouts (floats):
    //   sphere:   center(3) radius(1) color(4) disp(3)                         = 11
    //   cylinder: start(3) end(3) radius(1) color(4) dispStart(3) dispEnd(3)   = 17
    static let sphereStride = 11, cylinderStride = 17

    var atoms: [Float] = []           // opaque atom spheres
    var bonds: [Float] = []           // opaque bond cylinders (incl. dashes, ring circles)
    var unlitCylinders: [Float] = []  // measurement lines, H-bonds, cell edges (constant color)
    var arrowShafts: [Float] = []
    var arrowHeads: [Float] = []      // cones (same layout as cylinders)
    var halos: [Float] = []           // selection / hover sphere halos (translucent)
    var haloCylinders: [Float] = []   // hovered bond halo
    var displayedAtoms: [Int] = []

    static func appendSphere(_ a: inout [Float], _ c: Vec3, _ r: Double, _ col: SIMD4<Float>, _ d: Vec3 = .zero) {
        a += [Float(c.x), Float(c.y), Float(c.z), Float(r), col.x, col.y, col.z, col.w, Float(d.x), Float(d.y), Float(d.z)]
    }
    static func appendCylinder(_ a: inout [Float], _ s: Vec3, _ e: Vec3, _ r: Double, _ col: SIMD4<Float>,
                               _ ds: Vec3 = .zero, _ de: Vec3 = .zero) {
        a += [Float(s.x), Float(s.y), Float(s.z), Float(e.x), Float(e.y), Float(e.z), Float(r),
              col.x, col.y, col.z, col.w, Float(ds.x), Float(ds.y), Float(ds.z), Float(de.x), Float(de.y), Float(de.z)]
    }

    /// Atoms that get a sphere (wireframe: only isolated atoms, as markers).
    static func displayedAtoms(molecule: Molecule, options: RenderOptions) -> [Int] {
        var idx: [Int] = []
        idx.reserveCapacity(molecule.atoms.count)
        if options.style == .wireframe {
            var hasBond = [Bool](repeating: false, count: molecule.atoms.count)
            for b in molecule.bonds where RenderMetrics.isBondVisible(b, in: molecule, options: options) {
                hasBond[b.a] = true; hasBond[b.b] = true
            }
            for i in molecule.atoms.indices where RenderMetrics.isAtomVisible(i, in: molecule, options: options) && !hasBond[i] { idx.append(i) }
        } else {
            for i in molecule.atoms.indices where RenderMetrics.isAtomVisible(i, in: molecule, options: options) { idx.append(i) }
        }
        return idx
    }

    static func atomRadius(_ a: Atom, _ o: RenderOptions) -> Double {
        o.style == .wireframe ? 0.1 : RenderMetrics.atomRadius(atomicNumber: a.atomicNumber, options: o)
    }

    /// Builds the atom and bond instances. `disp` (per atom) animates a normal mode on the GPU (nil = none).
    static func geometry(molecule m: Molecule, options o: RenderOptions, colors: [RGBA], disp: [Vec3]?) -> SceneData {
        var s = SceneData()
        s.displayedAtoms = displayedAtoms(molecule: m, options: o)
        s.atoms.reserveCapacity(s.displayedAtoms.count * sphereStride)
        for i in s.displayedAtoms {
            let a = m.atoms[i]
            let c = i < colors.count ? colors[i] : ElementPalette.color(a.atomicNumber)
            appendSphere(&s.atoms, a.position, atomRadius(a, o), linearRGBA(c), disp?[i] ?? .zero)
        }
        let segs = BondGeometry.renderSegments(molecule: m, options: o, colors: colors)
        s.bonds.reserveCapacity(segs.count * cylinderStride)
        for seg in segs {
            var ds = Vec3.zero, de = Vec3.zero
            if let disp, seg.bondIndex >= 0, seg.bondIndex < m.bonds.count {
                let b = m.bonds[seg.bondIndex]
                let pa = m.atoms[b.a].position, pb = m.atoms[b.b].position
                let axis = pb - pa
                let l2 = simd_length_squared(axis)
                func f(_ p: Vec3) -> Double { l2 > 1e-12 ? max(0, min(1, simd_dot(p - pa, axis) / l2)) : 0 }
                let da = disp[b.a], db = disp[b.b]
                ds = da + (db - da) * f(seg.start)
                de = da + (db - da) * f(seg.end)
            }
            appendCylinder(&s.bonds, seg.start, seg.end, seg.radius, linearRGBA(seg.color), ds, de)
        }
        // Aromatic ring circles (style .circle): a ring of short cylinders.
        let bondR = RenderMetrics.bondRadius(options: o) * BondGeometry.multiRadiusFactor
        for ring in BondGeometry.aromaticRingCircles(molecule: m, options: o) {
            let u = RenderMath.perpendicular(to: ring.normal), v = simd_cross(ring.normal, u)
            let n = 36
            let col = linearRGBA(o.bondColor)
            for k in 0..<n {
                let a0 = Double(k) / Double(n) * 2 * .pi, a1 = Double(k + 1) / Double(n) * 2 * .pi
                let p0 = ring.center + (u * cos(a0) + v * sin(a0)) * ring.radius
                let p1 = ring.center + (u * cos(a1) + v * sin(a1)) * ring.radius
                appendCylinder(&s.bonds, p0, p1, bondR, col)
            }
        }
        return s
    }

    /// Selection / hover halos (translucent rim-lit shells).
    static func highlights(molecule m: Molecule, options o: RenderOptions, selection: Set<Int>, hovered: PickTarget,
                           disp: [Vec3]?) -> (spheres: [Float], cylinders: [Float]) {
        var sp: [Float] = [], cy: [Float] = []
        let sel = linearRGBA(o.selectionColor), hov = linearRGBA(o.hoverColor)
        func halo(_ i: Int, _ c: SIMD4<Float>, extra: Double) {
            guard i >= 0, i < m.atoms.count, RenderMetrics.isAtomPickable(i, in: m, options: o) else { return }
            let a = m.atoms[i]
            let r = RenderMetrics.atomRadius(atomicNumber: a.atomicNumber, options: o) * 1.25 + 0.1 + extra
            appendSphere(&sp, a.position, r, c, disp?[i] ?? .zero)
        }
        for i in selection.sorted() { halo(i, sel, extra: 0) }
        switch hovered {
        case .atom(let i): halo(i, hov, extra: 0.04)
        case .bond(let k):
            guard k >= 0, k < m.bonds.count else { break }
            let b = m.bonds[k]
            guard RenderMetrics.isBondVisible(b, in: m, options: o) else { break }
            let r = max(RenderMetrics.bondRadius(options: o), 0.06) * 1.6 + 0.04
            appendCylinder(&cy, m.atoms[b.a].position, m.atoms[b.b].position, r, hov, disp?[b.a] ?? .zero, disp?[b.b] ?? .zero)
        case .none: break
        }
        return (sp, cy)
    }

    /// Translucent dihedral planes (mesh layout position(3) normal(3) color(4)), drawn double-sided and unlit.
    static func measurementPlanes(molecule m: Molecule, options o: RenderOptions) -> (vertices: [Float], indices: [UInt32]) {
        var v: [Float] = [], idx: [UInt32] = []
        let colors = [MeasurementLayerBuilder.color, MeasurementLayerBuilder.dihedralSecondColor]
        for ms in o.measurements {
            guard case .dihedral = ms, ms.atoms.allSatisfy({ $0 >= 0 && $0 < m.atoms.count }) else { continue }
            let P = ms.atoms.map { m.atoms[$0].position }
            for (qi, q) in MeasurementLayerBuilder.dihedralQuads(P).enumerated() {
                let nrm = simd_cross(q[1] - q[0], q[3] - q[0])
                let n = simd_length(nrm) > 1e-9 ? simd_normalize(nrm) : Vec3(0, 0, 1)
                var c = linearRGBA(colors[qi]); c.w = 0.3
                let base = UInt32(v.count / 10)
                for p in q { v += [Float(p.x), Float(p.y), Float(p.z), Float(n.x), Float(n.y), Float(n.z), c.x, c.y, c.z, c.w] }
                idx += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        return (v, idx)
    }

    /// Unlit thin lines: measurement dashes, hydrogen bonds, unit-cell edges and axes.
    static func overlayLines(molecule m: Molecule, options o: RenderOptions) -> [Float] {
        var out: [Float] = []
        // Measurements (dashed orange).
        let mc = linearRGBA(MeasurementLayerBuilder.color)
        func dashed(_ p: Vec3, _ q: Vec3, radius: Double, color: SIMD4<Float>, dash: Double = 0.14, gap: Double = 0.09) {
            let len = simd_length(q - p)
            guard len > 1e-6 else { return }
            let count = min(300, max(1, Int((len / (dash + gap)).rounded(.up))))
            let dir = (q - p) / len
            var s = 0.0
            for _ in 0..<count {
                let e = min(len, s + dash)
                appendCylinder(&out, p + dir * s, p + dir * e, radius, color)
                s += dash + gap
                if s >= len { break }
            }
        }
        for ms in o.measurements {
            let at = ms.atoms
            guard at.allSatisfy({ $0 >= 0 && $0 < m.atoms.count }) else { continue }
            let P = at.map { m.atoms[$0].position }
            switch ms {
            case .distance: dashed(P[0], P[1], radius: 0.022, color: mc)
            case .angle: dashed(P[0], P[1], radius: 0.022, color: mc); dashed(P[1], P[2], radius: 0.022, color: mc)
            case .dihedral:
                // Solid outlines of the two translucent planes (the planes are drawn by `measurementPlanes`).
                let colors = [mc, linearRGBA(MeasurementLayerBuilder.dihedralSecondColor)]
                for (qi, q) in MeasurementLayerBuilder.dihedralQuads(P).enumerated() {
                    for k in 0..<4 { appendCylinder(&out, q[k], q[(k + 1) % 4], 0.018, colors[qi]) }
                }
            }
        }
        // Hydrogen bonds.
        if o.showHydrogenBonds {
            let hc = linearRGBA(o.hydrogenBondColor)
            for b in HydrogenBonds.find(in: m, maxDistance: o.hydrogenBondMaxDistance, minAngle: o.hydrogenBondMinAngle) {
                let a = m.atoms[b.hydrogen].position, c = m.atoms[b.acceptor].position
                let ra = RenderMetrics.atomRadius(atomicNumber: 1, options: o) * 0.9
                let rc = RenderMetrics.atomRadius(atomicNumber: m.atoms[b.acceptor].atomicNumber, options: o) * 0.9
                let d = c - a, len = simd_length(d)
                guard len > ra + rc + 0.1 else { continue }
                let u = d / len
                let seg = BondSegment(start: a + u * ra, end: c - u * rc, radius: 0.035, color: o.hydrogenBondColor, dashed: true, bondIndex: -1)
                var dashes = BondGeometry.expandDashes([seg])
                if dashes.count < 3 { dashes = [seg] }
                for s in dashes { appendCylinder(&out, s.start, s.end, 0.035, hc) }
            }
        }
        // Unit cell.
        if o.showUnitCell, let cell = o.unitCell {
            let fg = linearRGBA(o.theme.foreground.withAlpha(0.8))
            let corners = cell.corners
            for (i, j) in UnitCell.edges { appendCylinder(&out, corners[i], corners[j], 0.018, fg) }
            for (k, v) in [cell.a, cell.b, cell.c].enumerated() {
                let len = simd_length(v); guard len > 1e-6 else { continue }
                let axisLen = min(len, max(1.0, len / 3))
                appendCylinder(&out, cell.origin, cell.origin + v / len * axisLen, 0.04, linearRGBA(UnitCellLayerBuilder.axisColors[k]))
            }
        }
        return out
    }

    /// Displacement arrows: shafts (cylinders) and heads (cones).
    static func arrows(molecule m: Molecule, mode: NormalMode, scale: Double, color: RGBA) -> (shafts: [Float], heads: [Float]) {
        var sh: [Float] = [], hd: [Float] = []
        let c = linearRGBA(color)
        for a in DisplacementArrowBuilder.arrows(molecule: m, mode: mode, scale: scale) {
            let d = a.end - a.start
            let len = simd_length(d)
            let headLen = min(0.3, len * 0.4)
            let mid = a.start + d / len * (len - headLen)
            appendCylinder(&sh, a.start, mid, 0.04, c)
            appendCylinder(&hd, mid, a.end, 0.10, c)
        }
        return (sh, hd)
    }
}

/// Triangle mesh with per-vertex color: position(3) normal(3) color(4) = 10 floats.
struct ColoredMesh {
    var vertices: [Float] = []
    var indices: [UInt32] = []
    var isEmpty: Bool { indices.isEmpty }

    /// Cartoon: one mesh for all segments, per-vertex colors from the color groups.
    static func cartoon(protein p: ProteinStructure, molecule m: Molecule, options: RenderOptions,
                        stats: inout CartoonLayerBuilder.Stats) -> ColoredMesh {
        let t0 = Date.timeIntervalSinceReferenceDate
        stats = CartoonLayerBuilder.Stats()
        var out = ColoredMesh()
        guard p.atomCount == m.atoms.count, !p.isEmpty else { return out }
        let total = p.segments.reduce(0) { $0 + ($1.count >= 2 ? $1.count : 0) }
        guard total > 0 else { return out }
        let samplesPerResidue = total > 6000 ? 4 : total > 2000 ? 6 : 10
        let ringSize = total > 6000 ? 10 : 16
        let colors = CartoonLayerBuilder.residueColors(p, options: options)
        let P = m.atoms.map(\.position)
        var cosA = [Double](), sinA = [Double]()
        for k in 0..<ringSize { let a = Double(k) / Double(ringSize) * 2 * .pi; cosA.append(cos(a)); sinA.append(sin(a)) }
        for seg in p.segments where seg.count >= 2 {
            let mesh = CartoonLayerBuilder.segmentMesh(p, seg: seg, positions: P, colors: colors, S: samplesPerResidue, cosA: cosA, sinA: sinA)
            guard !mesh.verts.isEmpty else { continue }
            // Vertices are shared between colour groups at boundaries; duplicate per group to give flat per-group colour.
            for (c, tris) in mesh.triangles {
                let col = linearRGBA(c)
                var remap: [UInt32: UInt32] = [:]
                for idx in tris {
                    if let r = remap[idx] { out.indices.append(r); continue }
                    let v = mesh.verts[Int(idx)], n = Int(idx) < mesh.normals.count ? mesh.normals[Int(idx)] : SIMD3<Float>(0, 0, 1)
                    let ni = UInt32(out.vertices.count / 10)
                    out.vertices += [v.x, v.y, v.z, n.x, n.y, n.z, col.x, col.y, col.z, col.w]
                    remap[idx] = ni
                    out.indices.append(ni)
                }
            }
            stats.segments += 1
            stats.residues += seg.count
            stats.vertices += mesh.verts.count
            stats.triangles += mesh.triangles.reduce(0) { $0 + $1.1.count / 3 }
        }
        stats.seconds = Date.timeIntervalSinceReferenceDate - t0
        return out
    }
}

/// Pure mesh helpers used by the shared IsosurfaceSmoothing (the macOS version lives in the SceneKit Isosurface.swift).
public enum IsosurfaceGeometry {
    public static func uniqueEdges(_ indices: [UInt32]) -> [UInt32] { IsoMeshes.uniqueEdges(indices) }
    static func validIndices(_ mesh: IsoSurfaceMesh) -> [UInt32] { IsoMeshes.validIndices(mesh) }
    static func computeNormals(vertices: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        IsoMeshes.computeNormals(vertices: vertices, indices: indices)
    }
}

/// Isosurface lobe geometry for GL (triangles, unique edges or points), with Taubin smoothing like macOS.
enum IsoMeshes {
    struct Lobe {
        var vertices: [Float] = []      // pos(3) normal(3) color(4)
        var triangles: [UInt32] = []
        var edges: [UInt32] = []
        var color: RGBA
    }

    static func uniqueEdges(_ indices: [UInt32]) -> [UInt32] {
        var seen = Set<UInt64>()
        var out: [UInt32] = []
        var t = 0
        while t + 2 < indices.count {
            let a = indices[t], b = indices[t + 1], c = indices[t + 2]
            for (u, v) in [(a, b), (b, c), (c, a)] where u != v {
                let lo = min(u, v), hi = max(u, v)
                if seen.insert(UInt64(lo) << 32 | UInt64(hi)).inserted { out.append(lo); out.append(hi) }
            }
            t += 3
        }
        return out
    }

    static func validIndices(_ mesh: IsoSurfaceMesh) -> [UInt32] {
        let n = UInt32(clamping: mesh.vertices.count)
        var out: [UInt32] = []
        out.reserveCapacity(mesh.indices.count)
        var t = 0
        while t + 2 < mesh.indices.count {
            let a = mesh.indices[t], b = mesh.indices[t + 1], c = mesh.indices[t + 2]
            if a < n && b < n && c < n { out.append(a); out.append(b); out.append(c) }
            t += 3
        }
        return out
    }

    static func computeNormals(vertices: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        var nrm = [SIMD3<Float>](repeating: .zero, count: vertices.count)
        var t = 0
        while t + 2 < indices.count {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let n = simd_cross(vertices[b] - vertices[a], vertices[c] - vertices[a])
            nrm[a] += n; nrm[b] += n; nrm[c] += n
            t += 3
        }
        return nrm.map { v in
            let l = simd_length(v)
            return l > 1e-12 ? v / l : SIMD3<Float>(0, 0, 1)
        }
    }

    static func lobes(_ s: Isosurface) -> [Lobe] {
        var out: [Lobe] = []
        for var mesh in s.meshes where !mesh.vertices.isEmpty {
            if s.smoothingIterations > 0, s.mode != .points,
               !mesh.vertices.contains(where: { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }) {
                mesh = IsosurfaceSmoothing.taubin(mesh, iterations: s.smoothingIterations)
            }
            let verts = mesh.vertices.map { SIMD3<Float>($0.x.isFinite ? $0.x : 0, $0.y.isFinite ? $0.y : 0, $0.z.isFinite ? $0.z : 0) }
            let idx = validIndices(mesh)
            var normals = mesh.normals
            if normals.count != verts.count || normals.contains(where: { !($0.x.isFinite && $0.y.isFinite && $0.z.isFinite) }) {
                normals = computeNormals(vertices: verts, indices: idx)
            }
            let base = mesh.sign == .negative ? s.negativeColor : s.positiveColor
            let vcs = mesh.vertexColors ?? []
            let hasVC = vcs.count == verts.count
            var lobe = Lobe(color: base)
            lobe.vertices.reserveCapacity(verts.count * 10)
            for (k, v) in verts.enumerated() {
                let n = normals[k]
                let c: SIMD4<Float>
                if hasVC { let vc = vcs[k]; c = SIMD4(linear(Double(vc.x)), linear(Double(vc.y)), linear(Double(vc.z)), 1) }
                else { c = linearRGBA(base) }
                lobe.vertices += [v.x, v.y, v.z, n.x, n.y, n.z, c.x, c.y, c.z, 1]
            }
            lobe.triangles = idx
            if s.mode == .wireframe || s.mode == .mesh { lobe.edges = uniqueEdges(idx) }
            out.append(lobe)
        }
        return out
    }
}
