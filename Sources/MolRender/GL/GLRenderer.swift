import Foundation
import simd
import CGL
import MolCore
import MolAnalysis

/// Pointer modifier keys (Linux). `.command` is the platform's primary modifier (Ctrl on Linux), so the selection
/// semantics match macOS: click = select, shift = add, primary = toggle.
public struct PointerModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let shift = PointerModifiers(rawValue: 1)
    public static let command = PointerModifiers(rawValue: 2)   // Ctrl on Linux
    public static let option = PointerModifiers(rawValue: 4)    // Alt
    public static let control = PointerModifiers(rawValue: 8)   // Super / secondary
}

/// Result of a click on the 3D view.
public struct PickEvent: Sendable {
    public var target: PickTarget
    public var modifiers: PointerModifiers
    public var clickCount: Int
    /// View coordinates in points, origin top-left.
    public var location: CGPoint
    public init(target: PickTarget, modifiers: PointerModifiers, clickCount: Int, location: CGPoint) {
        self.target = target; self.modifiers = modifiers; self.clickCount = clickCount; self.location = location
    }
}

/// OpenGL molecule renderer (Linux counterpart of the SceneKit MoleculeRenderer, same public API where it makes sense).
///
/// The renderer owns the scene description, camera, selection and interaction state; drawing happens in whatever
/// OpenGL 3.3+ context is current when `draw(...)` is called (a GtkGLArea for the live view, an EGL pbuffer for
/// offscreen export). Coordinates of pointer events are in view points with the origin at the top left.
@MainActor public final class MoleculeRenderer {
    public let camera = CameraController()

    public private(set) var molecule = Molecule()
    public var options: RenderOptions { didSet { refreshAtomMask(); optionsChanged(from: oldValue) } }

    public var proteinRecords: PDBProteinRecords? {
        didSet { protein = nil; if options.style == .cartoon { refreshAtomMask(); rebuildAll() } }
    }
    public private(set) var protein: ProteinStructure?
    public private(set) var cartoonStats = CartoonLayerBuilder.Stats()
    /// Focused residue (click a water, ligand or residue): neighbours drawn explicitly, contacts dashed (GLFocusSymmetry.swift).
    public var focus: ResidueFocus? { didSet { if focus != oldValue { refreshAtomMask(); rebuildAll() } } }
    /// Point-group elements drawn over the structure (inspector ▸ Symmetry).
    public var symmetryOverlay: SymmetryOverlay? { didSet { if symmetryOverlay != oldValue { linesDirty = true; requestDisplay() } } }

    public var selection: Set<Int> = [] {
        didSet { if selection != oldValue { highlightsDirty = true; requestDisplay(); onSelectionChange?(selection) } }
    }
    public internal(set) var hovered: PickTarget = .none {
        didSet {
            guard hovered != oldValue else { return }
            highlightsDirty = true; requestDisplay()
            onHover?(hovered)
            if let cb = onHoverInfo { cb(HoverInfo.make(hovered, molecule: molecule, location: lastHoverLocation)) }
        }
    }
    public var onHoverInfo: ((HoverInfo) -> Void)?
    var lastHoverLocation: CGPoint?

    public var dragTool: DragTool = .rotate
    public var centerOnDoubleClick = true
    public var autoSelect = true
    public var onPick: ((PickEvent) -> Void)?
    public var onHover: ((PickTarget) -> Void)?
    public var onSelectionChange: ((Set<Int>) -> Void)?
    public var onBoxSelect: ((Set<Int>, PointerModifiers) -> Void)?
    public var onLassoSelect: ((Set<Int>, PointerModifiers) -> Void)?
    public var onSelectionMoved: ((_ before: [Vec3], _ after: [Vec3]) -> Void)?
    public var onMeasurementValues: (([Double]) -> Void)?

    /// Asks the host view to redraw (GtkGLArea: queue_render).
    public var onNeedsDisplay: (() -> Void)?
    /// Asks the host view to start calling `tick(dt:)` every frame (until `needsFrames` turns false).
    public var onNeedsFrames: (() -> Void)?
    /// Makes the live view's GL context current (for exports from the app). nil = use an offscreen EGL context.
    public var makeContextCurrent: (() -> Bool)?

    /// Size of the live view in points and device pixels per point.
    public var viewSize = CGSize(width: 800, height: 600) { didSet { if viewSize != oldValue { requestDisplay() } } }
    public var scaleFactor: Double = 1 { didSet { if scaleFactor != oldValue { requestDisplay() } } }

    /// Extra molecules drawn over the main one (see `OverlayLayer`, GL/GLLayers.swift). Display only: not picked.
    public var overlayLayers: [OverlayLayer] = [] { didSet { if overlayLayers != oldValue { rebuildLayerData() } } }
    /// Opacity (0…1) of the main structure, so overlays underneath can show through.
    public var primaryOpacity: Double = 1 { didSet { if primaryOpacity != oldValue { requestDisplay() } } }
    /// Instance data of the drawn overlay layers and its revision (globally unique, see GLLayers.swift).
    var layerData: [GLLayerData] = []
    var layerRevision = 0

    public private(set) var isosurfaces: [String: Isosurface] = [:]
    /// Multiplies the opacity of every isosurface (1 = as each surface asks; below 1 solid surfaces turn translucent).
    public var isoOpacityScale: Double = 1 {
        didSet { if isoOpacityScale != oldValue { requestDisplay() } }
    }
    /// Opacity an isosurface is drawn with (its mode's opacity times `isoOpacityScale`).
    public func effectiveOpacity(_ s: Isosurface) -> Double {
        max(0.02, min(1, (s.mode == .transparent ? s.transparentOpacity : s.opacity) * isoOpacityScale))
    }
    var surfaceBounds: [String: (lo: Vec3, hi: Vec3)] = [:]
    public private(set) var vibration: VibrationAnimator!
    public private(set) var trajectory: TrajectoryPlayer!
    let interaction = InteractionState()

    /// Seconds the last full scene rebuild took.
    public private(set) var lastRebuildSeconds = 0.0
    var cachedBounds: (center: Vec3, radius: Double) = (.zero, 5)

    // Scene data (CPU) and revision counters; GL resources upload when their copy is older.
    var geometry = SceneData()
    var highlightData: (spheres: [Float], cylinders: [Float]) = ([], [])
    var lineData: [Float] = []
    /// Translucent dihedral planes; rebuilt with `lineData` (same revision).
    var planeData: (vertices: [Float], indices: [UInt32]) = ([], [])
    var arrowData: (shafts: [Float], heads: [Float]) = ([], [])
    var cartoonMesh = ColoredMesh()
    var isoLobes: [String: [IsoMeshes.Lobe]] = [:]
    var geometryRevision = 0, highlightRevision = 0, lineRevision = 0, arrowRevision = 0, cartoonRevision = 0, isoRevision = 0
    var highlightsDirty = true
    var linesDirty = true
    /// Bumped on camera/coordinate changes (hover pick cache).
    var hoverRevision = 0
    /// GL objects of the live context.
    var live: GLResources?
    /// Device pixels per point while an export frame is drawn (outline width, point sizes); nil = live view.
    var exportPixelScale: Double?
    var hoverTooltipEnabled = true

    public init(molecule: Molecule = Molecule(), options: RenderOptions = RenderOptions()) {
        self.options = options
        camera.aspectProvider = { [weak self] in
            guard let s = self?.viewSize, s.height > 0 else { return 4.0 / 3.0 }
            return Double(s.width / s.height)
        }
        camera.onChange = { [weak self] in
            guard let self else { return }
            self.hoverRevision &+= 1
            self.requestDisplay()
        }
        camera.onNeedsFrames = { [weak self] in self?.onNeedsFrames?() }
        vibration = VibrationAnimator(renderer: self)
        trajectory = TrajectoryPlayer(renderer: self)
        camera.projection = options.projection
        setMolecule(molecule, fitCamera: true)
    }

    func requestDisplay() { onNeedsDisplay?() }

    /// True while something animates (camera motion, vibration, trajectory playback).
    public var needsFrames: Bool { camera.needsFrames || vibration.isAnimating || trajectory.isPlaying }

    /// Advance animations by `dt` seconds (called by the host's frame clock while `needsFrames`).
    public func tick(dt: Double) {
        let d = min(max(dt, 0), 0.1)
        if camera.needsFrames { camera.advanceAnimation(by: d) }
        if vibration.isAnimating { vibration.advance(by: d); requestDisplay() }
        if trajectory.isPlaying { trajectory.advance(by: d) }
    }

    // MARK: Molecule

    public func setMolecule(_ m: Molecule, fitCamera: Bool = false) {
        molecule = m
        if focus != nil { focus = nil }
        protein = nil
        selection = selection.filter { $0 < m.atoms.count }
        if case .atom(let i) = hovered, i >= m.atoms.count { hovered = .none }
        if case .bond(let i) = hovered, i >= m.bonds.count { hovered = .none }
        rebuildAll()
        if fitCamera { fitToView(animated: false) }
    }

    /// Fast path for animation: same atoms/bonds, new coordinates.
    public func updatePositions(_ positions: [Vec3]) {
        guard positions.count == molecule.atoms.count else { return }
        for i in positions.indices { molecule.atoms[i].position = positions[i] }
        hoverRevision &+= 1
        vibration?.positionsChangedExternally()
        if options.style == .cartoon, protein != nil { rebuildCartoon() }
        rebuildGeometry()
        rebuildOverlays()
    }

    public var currentColors: [RGBA] {
        var c = RenderMetrics.atomColors(for: molecule, options: options)
        if options.style == .cartoon, let p = protein, p.atomCount == molecule.atoms.count {
            CartoonLayerBuilder.recolorAtoms(&c, protein: p, molecule: molecule, records: proteinRecords, options: options)
        }
        return c
    }

    /// Atom positions as currently drawn (displaced while a normal mode plays).
    public var displayedPositions: [Vec3] {
        if let d = vibration.currentDisplacement, d.count == molecule.atoms.count {
            return zip(molecule.atoms, d).map { $0.position + $1 }
        }
        return molecule.atoms.map(\.position)
    }

    public func boundingSphere() -> (center: Vec3, radius: Double) {
        let atoms = molecule.atoms.indices.filter { RenderMetrics.isAtomVisible($0, in: molecule, options: options) }.map { molecule.atoms[$0] }
        let overlay = overlayPositions
        var pts = atoms.map(\.position) + overlay
        if let cell = options.unitCell, options.showUnitCell { pts += cell.corners }
        var surf: [Vec3] = []
        for (id, b) in surfaceBounds where isosurfaces[id]?.visible == true {
            for n in 0..<8 { surf.append(Vec3(n & 1 == 0 ? b.lo.x : b.hi.x, n & 2 == 0 ? b.lo.y : b.hi.y, n & 4 == 0 ? b.lo.z : b.hi.z)) }
        }
        pts += surf
        guard !pts.isEmpty else { return (.zero, 5) }
        var lo = pts[0], hi = pts[0]
        for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let c = (lo + hi) / 2
        var r = 0.0
        for a in atoms { r = max(r, simd_distance(a.position, c) + RenderMetrics.atomRadius(atomicNumber: a.atomicNumber, options: options)) }
        if let cell = options.unitCell, options.showUnitCell { for p in cell.corners { r = max(r, simd_distance(p, c)) } }
        for p in overlay { r = max(r, simd_distance(p, c) + 1.0) }
        for p in surf { r = max(r, 0.85 * simd_distance(p, c)) }
        return (c, max(r, 1))
    }

    public func fitToView(animated: Bool = true) {
        let s = boundingSphere()
        camera.fit(center: s.center, radius: s.radius, animated: animated)
    }

    // MARK: Isosurfaces

    public func setIsosurface(_ s: Isosurface) {
        isosurfaces[s.id] = s
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for m in s.meshes { for v in m.vertices where v.x.isFinite && v.y.isFinite && v.z.isFinite { lo = simd_min(lo, v); hi = simd_max(hi, v) } }
        surfaceBounds[s.id] = lo.x <= hi.x ? (Vec3(lo), Vec3(hi)) : nil
        isoLobes[s.id] = s.visible ? IsoMeshes.lobes(s) : []
        isoRevision += 1
        requestDisplay()
    }
    public func removeIsosurface(id: String) {
        isosurfaces[id] = nil; surfaceBounds[id] = nil; isoLobes[id] = nil
        isoRevision += 1
        requestDisplay()
    }
    public func removeAllIsosurfaces() {
        isosurfaces.removeAll(); surfaceBounds.removeAll(); isoLobes.removeAll()
        isoRevision += 1
        requestDisplay()
    }

    // MARK: Displacement vectors

    public func showDisplacementArrows(_ mode: NormalMode?, scale: Double = 1.5, color: RGBA = RGBA(0.1, 0.7, 0.2)) {
        arrowData = mode.map { SceneData.arrows(molecule: molecule, mode: $0, scale: scale, color: color) } ?? ([], [])
        arrowRevision += 1
        requestDisplay()
    }

    // MARK: Building

    func rebuildAll() {
        let t0 = Date.timeIntervalSinceReferenceDate
        defer { lastRebuildSeconds = Date.timeIntervalSinceReferenceDate - t0 }
        hoverRevision &+= 1
        refreshAtomMask()
        cachedBounds = boundingSphere()
        rebuildGeometry()
        rebuildCartoon()
        rebuildOverlays()
        if !overlayLayers.isEmpty || !layerData.isEmpty { rebuildLayerData(updateBounds: false) }
        vibration?.layersRebuilt()
    }

    func rebuildGeometry() {
        geometry = SceneData.geometry(molecule: molecule, options: options, colors: currentColors, disp: vibration?.gpuDisplacements)
        geometryRevision += 1
        highlightsDirty = true
        requestDisplay()
    }

    func rebuildOverlays() {
        highlightsDirty = true
        linesDirty = true
        if !options.measurements.isEmpty, let cb = onMeasurementValues { cb(measurementValues()) }
        requestDisplay()
    }

    /// Rebuilds highlight/line instance data if marked dirty (called before drawing).
    func refreshDirtyOverlays() {
        if highlightsDirty {
            highlightData = SceneData.highlights(molecule: molecule, options: options, selection: selection, hovered: hovered,
                                                 disp: vibration?.gpuDisplacements)
            highlightRevision += 1
            highlightsDirty = false
        }
        if linesDirty {
            var m = molecule
            if let d = vibration.currentDisplacement, d.count == m.atoms.count { for i in d.indices { m.atoms[i].position += d[i] } }
            lineData = SceneData.overlayLines(molecule: m, options: options)
            planeData = SceneData.measurementPlanes(molecule: m, options: options)
            if focus != nil || symmetryOverlay != nil {
                lineData += focusSymmetryLines()
                let extra = focusSymmetryPlanes()
                let base = UInt32(planeData.vertices.count / 10)
                planeData.vertices += extra.vertices
                planeData.indices += extra.indices.map { $0 + base }
            }
            lineRevision += 1
            linesDirty = false
        }
    }

    private func optionsChanged(from old: RenderOptions) {
        if old == options { return }
        let geometryChanged = old.style != options.style || old.colorScheme != options.colorScheme
            || old.atomScale != options.atomScale || old.bondRadius != options.bondRadius || old.tubeRadius != options.tubeRadius
            || old.wireWidth != options.wireWidth || old.splitBondColors != options.splitBondColors || old.bondColor != options.bondColor
            || old.showBondOrders != options.showBondOrders || old.aromaticStyle != options.aromaticStyle || old.dashedBonds != options.dashedBonds
            || old.showHydrogens != options.showHydrogens || old.geometryQuality != options.geometryQuality
            || old.cartoonColoring != options.cartoonColoring || old.cartoonHidesWater != options.cartoonHidesWater
        if geometryChanged {
            rebuildAll()
        } else {
            if old.unitCell != options.unitCell || old.showUnitCell != options.showUnitCell || old.labelMode != options.labelMode
                || old.labelSize != options.labelSize || old.measurements != options.measurements || old.pickNumbers != options.pickNumbers
                || old.showHydrogenBonds != options.showHydrogenBonds || old.hydrogenBondMaxDistance != options.hydrogenBondMaxDistance
                || old.hydrogenBondMinAngle != options.hydrogenBondMinAngle || old.hydrogenBondColor != options.hydrogenBondColor
                || old.selectionColor != options.selectionColor || old.hoverColor != options.hoverColor || old.theme != options.theme {
                rebuildOverlays()
            }
        }
        if old.projection != options.projection { camera.projection = options.projection }
        if old.slabNear != options.slabNear || old.slabFar != options.slabFar {
            camera.slabNear = options.slabNear; camera.slabFar = options.slabFar
        }
        requestDisplay()
    }

    // MARK: Cartoon

    func refreshAtomMask() {
        guard options.style == .cartoon else {
            if !options.atomMask.state.isEmpty { options.atomMask = .none }
            return
        }
        let p = proteinStructure()
        let mask = cartoonMask(p)
        if options.atomMask.state != mask.state { options.atomMask = mask }
    }

    @discardableResult public func proteinStructure() -> ProteinStructure {
        if let p = protein, p.atomCount == molecule.atoms.count { return p }
        let p = ProteinAnalysis.looksLikeProtein(molecule) ? ProteinAnalysis.analyze(molecule, records: proteinRecords) : {
            var e = ProteinStructure.empty
            e.atomCount = molecule.atoms.count
            e.polymerAtoms = [Bool](repeating: false, count: molecule.atoms.count); e.waterAtoms = e.polymerAtoms
            return e
        }()
        protein = p
        return p
    }

    func rebuildCartoon() {
        guard options.style == .cartoon else {
            if !cartoonMesh.isEmpty { cartoonMesh = ColoredMesh(); cartoonRevision += 1 }
            return
        }
        var st = CartoonLayerBuilder.Stats()
        cartoonMesh = ColoredMesh.cartoon(protein: proteinStructure(), molecule: molecule, options: options, stats: &st)
        cartoonStats = st
        cartoonRevision += 1
        requestDisplay()
    }

    // MARK: Queries

    public func hydrogenBonds() -> [HydrogenBond] {
        HydrogenBonds.find(in: molecule, maxDistance: options.hydrogenBondMaxDistance, minAngle: options.hydrogenBondMinAngle)
    }

    public func measurementValues() -> [Double] {
        let pos = displayedPositions
        return options.measurements.map { ms in
            guard ms.atoms.allSatisfy({ $0 >= 0 && $0 < pos.count }) else { return .nan }
            switch ms {
            case let .distance(a, b): return simd_distance(pos[a], pos[b])
            case let .angle(a, b, c): return VecMath.angle(pos[a], pos[b], pos[c])
            case let .dihedral(a, b, c, d): return VecMath.dihedral(pos[a], pos[b], pos[c], pos[d])
            }
        }
    }

    public func centerOn(atom i: Int, animated: Bool = true) {
        guard i >= 0, i < molecule.atoms.count else { return }
        var s = camera.state
        s.target = molecule.atoms[i].position
        camera.setState(s, animated: animated)
    }

    /// Å per view point at the camera target depth.
    public func worldPerPointAtTarget() -> Double {
        SelectionMoveMath.worldPerPoint(depth: camera.distance, verticalFOVDegrees: camera.fieldOfView,
                                        viewHeight: Double(viewSize.height), projection: camera.projection,
                                        orthographicScale: camera.orthographicScale)
    }

    // MARK: Projection helpers (view points, top-left origin)

    var viewAspect: Double { viewSize.height > 0 ? Double(viewSize.width / viewSize.height) : 4.0 / 3.0 }

    /// Screen position (points) and NDC depth of a world point; nil when behind the camera.
    public func project(_ p: Vec3) -> (point: CGPoint, depth: Double)? {
        let vp = camera.projectionMatrix(aspect: viewAspect) * camera.viewMatrix()
        let c = vp.transform(SIMD4(p.x, p.y, p.z, 1))
        guard c.w > 1e-9 || camera.projection == .orthographic else { return nil }
        let n = SIMD3(c.x, c.y, c.z) / c.w
        guard n.z >= -1, n.z <= 1 else { return nil }
        let x = (n.x * 0.5 + 0.5) * Double(viewSize.width)
        let y = (1 - (n.y * 0.5 + 0.5)) * Double(viewSize.height)
        return (CGPoint(x: x, y: y), n.z)
    }

    /// World-space pick ray through a view point.
    public func pickRay(at point: CGPoint) -> (origin: Vec3, direction: Vec3)? {
        guard viewSize.width > 0, viewSize.height > 0 else { return nil }
        let inv = (camera.projectionMatrix(aspect: viewAspect) * camera.viewMatrix()).inverse
        let nx = 2 * Double(point.x) / Double(viewSize.width) - 1
        let ny = 1 - 2 * Double(point.y) / Double(viewSize.height)
        func un(_ z: Double) -> Vec3 {
            let v = inv.transform(SIMD4(nx, ny, z, 1))
            return SIMD3(v.x, v.y, v.z) / v.w
        }
        let a = un(-1), b = un(1)
        let d = b - a
        guard a.x.isFinite, d.x.isFinite, simd_length(d) > 1e-12 else { return nil }
        return (a, d)
    }

    /// The world point under `point` at the depth of `reference`.
    public func unproject(_ point: CGPoint, atDepthOf reference: Vec3) -> Vec3 {
        guard let r = pickRay(at: point) else { return reference }
        let n = camera.lookDirection
        let denom = simd_dot(r.direction, n)
        guard abs(denom) > 1e-12 else { return reference }
        let t = simd_dot(reference - r.origin, n) / denom
        return r.origin + r.direction * t
    }

    /// Analytic hit-test at a view point.
    public func pick(at point: CGPoint) -> PickTarget {
        guard let r = pickRay(at: point) else { return .none }
        var m = molecule
        if let d = vibration.currentDisplacement, d.count == m.atoms.count { for i in d.indices { m.atoms[i].position += d[i] } }
        return PickMath.pick(origin: r.origin, dir: r.direction, molecule: m, options: options)?.0 ?? .none
    }

    /// Pickable atoms whose projection lies inside `rect` (view points).
    public func atomsInViewRect(_ rect: CGRect) -> Set<Int> {
        PickMath.atomsInRect(projected: projectedPickable(), rect: rect)
    }

    func projectedPickable() -> [CGPoint?] {
        let pos = displayedPositions
        var proj = [CGPoint?](repeating: nil, count: pos.count)
        for i in pos.indices where RenderMetrics.isAtomPickable(i, in: molecule, options: options) {
            proj[i] = project(pos[i])?.point
        }
        return proj
    }

    // MARK: GL lifecycle

    /// Drop the live context's GL objects (call from the host's unrealize while the context is current).
    public func releaseGL() {
        live?.release()
        live = nil
    }

    /// Draw the scene into `framebuffer` (0 or the GtkGLArea's FBO) of `width`×`height` device pixels.
    /// The live view's GL context must be current.
    public func draw(framebuffer: GLuint, width: Int, height: Int) throws {
        if live == nil { live = try GLResources() }
        guard let gl = live else { return }
        refreshDirtyOverlays()
        let overlay = OverlayPainter.paint(renderer: self, width: width, height: height, scale: scaleFactor, export: nil)
        try gl.render(renderer: self, output: framebuffer, width: width, height: height, samples: 4,
                      fovScale: 1, overlay: overlay, transparent: false, options: options)
    }
}
