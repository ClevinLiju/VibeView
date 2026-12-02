import Foundation
import simd
import CGL
import MolCore
import MolAnalysis

/// GL objects for one context: programs, template meshes, instance buffers, render targets.
@MainActor final class GLResources {
    let sphereProg: GLProgram, cylProg: GLProgram, meshProg: GLProgram
    let ssaoProg: GLProgram, blurProg: GLProgram, compositeProg: GLProgram
    let atoms: GLInstances, halos: GLInstances
    let bonds: GLInstances, lines: GLInstances, haloCyl: GLInstances, shafts: GLInstances, heads: GLInstances
    var cartoon: GLMesh?
    /// Translucent dihedral planes (MoleculeRenderer.planeData).
    var planes: GLMesh?
    var iso: [(lobe: IsoMeshes.Lobe, tri: GLMesh?, edges: GLMesh?, points: GLMesh?, surface: Isosurface)] = []
    var emptyVAO: GLuint = 0
    var overlayTex: GLuint = 0
    var target: GLTarget?
    var ao: GLColorTarget?, aoBlur: GLColorTarget?
    var shadow: GLColorTarget?
    var output: GLColorTarget?
    var uploaded = (geometry: -1, highlight: -1, lines: -1, arrows: -1, cartoon: -1, iso: -1)
    /// Overlay layers (GLLayers.swift) and the layer revision they hold.
    var layerGroups: [GLLayerGroup] = []
    var uploadedLayers = -1
    /// Renderer whose data the buffers hold (a shared offscreen context serves several renderers).
    private weak var owner: MoleculeRenderer?
    let kernel: [SIMD3<Float>]
    let hasSampleShading: Bool

    init() throws {
        sphereProg = try GLProgram(vertex: GLShaders.sphereVertex, fragment: GLShaders.sphereFragment, name: "sphere")
        cylProg = try GLProgram(vertex: GLShaders.cylinderVertex, fragment: GLShaders.surfaceFragment, name: "cylinder")
        meshProg = try GLProgram(vertex: GLShaders.meshVertex, fragment: GLShaders.surfaceFragment, name: "mesh")
        ssaoProg = try GLProgram(vertex: GLShaders.fullscreenVertex, fragment: GLShaders.ssaoFragment, name: "ssao")
        blurProg = try GLProgram(vertex: GLShaders.fullscreenVertex, fragment: GLShaders.blurFragment, name: "blur")
        compositeProg = try GLProgram(vertex: GLShaders.fullscreenVertex, fragment: GLShaders.compositeFragment, name: "composite")

        let quad = GLMesh(floats: [-1, -1, 1, -1, 1, 1, -1, -1, 1, 1, -1, 1], layout: [2])
        let quad2 = GLMesh(floats: [-1, -1, 1, -1, 1, 1, -1, -1, 1, 1, -1, 1], layout: [2])
        atoms = GLInstances(template: quad, layout: [3, 1, 4, 3], firstLocation: 1)
        halos = GLInstances(template: quad2, layout: [3, 1, 4, 3], firstLocation: 1)
        let cylLayout = [3, 3, 1, 4, 3, 3]
        bonds = GLInstances(template: Self.cylinderTemplate(radial: 24, caps: true), layout: cylLayout, firstLocation: 2)
        lines = GLInstances(template: Self.cylinderTemplate(radial: 8, caps: true), layout: cylLayout, firstLocation: 2)
        haloCyl = GLInstances(template: Self.cylinderTemplate(radial: 20, caps: true), layout: cylLayout, firstLocation: 2)
        shafts = GLInstances(template: Self.cylinderTemplate(radial: 14, caps: true), layout: cylLayout, firstLocation: 2)
        heads = GLInstances(template: Self.coneTemplate(radial: 18), layout: cylLayout, firstLocation: 2)
        glGenVertexArrays(1, &emptyVAO)

        // SSAO hemisphere kernel (deterministic), denser near the origin.
        var k: [SIMD3<Float>] = []
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
        for i in 0..<16 {
            var v = SIMD3<Float>(rnd() * 2 - 1, rnd() * 2 - 1, rnd())
            v = simd_normalize(v) * rnd()
            var s = Float(i) / 16
            s = 0.1 + 0.9 * s * s
            k.append(v * s)
        }
        kernel = k
        var major: GLint = 0
        glGetIntegerv(E(GL_MAJOR_VERSION), &major)
        hasSampleShading = major >= 4
    }

    func release() {
        for p in [sphereProg, cylProg, meshProg, ssaoProg, blurProg, compositeProg] { glDeleteProgram(p.id) }
        for i in [atoms, halos, bonds, lines, haloCyl, shafts, heads] { i.release() }
        cartoon?.release(); cartoon = nil
        for l in iso { l.tri?.release(); l.edges?.release(); l.points?.release() }
        iso = []
        planes?.release(); planes = nil
        releaseLayers()
        if emptyVAO != 0 { glDeleteVertexArrays(1, &emptyVAO); emptyVAO = 0 }
        if overlayTex != 0 { glDeleteTextures(1, &overlayTex); overlayTex = 0 }
        target?.release(); ao?.release(); aoBlur?.release(); shadow?.release(); output?.release()
        target = nil; ao = nil; aoBlur = nil; shadow = nil; output = nil
    }

    // MARK: Templates

    /// Unit cylinder along +y in [0, 1] with optional flat caps: pos(3) normal(3).
    static func cylinderTemplate(radial n: Int, caps: Bool) -> GLMesh {
        var v: [Float] = []
        for k in 0..<n {
            let a0 = Float(k) / Float(n) * 2 * .pi, a1 = Float(k + 1) / Float(n) * 2 * .pi
            let (c0, s0, c1, s1) = (cos(a0), sin(a0), cos(a1), sin(a1))
            let q: [[Float]] = [[c0, 0, s0, c0, 0, s0], [c1, 0, s1, c1, 0, s1], [c1, 1, s1, c1, 0, s1],
                                [c0, 0, s0, c0, 0, s0], [c1, 1, s1, c1, 0, s1], [c0, 1, s0, c0, 0, s0]]
            for p in q { v += p }
            if caps {
                v += [0, 0, 0, 0, -1, 0, c1, 0, s1, 0, -1, 0, c0, 0, s0, 0, -1, 0]
                v += [0, 1, 0, 0, 1, 0, c0, 1, s0, 0, 1, 0, c1, 1, s1, 0, 1, 0]
            }
        }
        return GLMesh(floats: v, layout: [3, 3])
    }

    /// Cone from radius 1 at y = 0 to a tip at y = 1, with a base cap.
    static func coneTemplate(radial n: Int) -> GLMesh {
        var v: [Float] = []
        let ny: Float = 1 / sqrt(2)
        for k in 0..<n {
            let a0 = Float(k) / Float(n) * 2 * .pi, a1 = Float(k + 1) / Float(n) * 2 * .pi, am = (a0 + a1) / 2
            let (c0, s0, c1, s1) = (cos(a0), sin(a0), cos(a1), sin(a1))
            v += [c0, 0, s0, c0 * ny, ny, s0 * ny, c1, 0, s1, c1 * ny, ny, s1 * ny, 0, 1, 0, cos(am) * ny, ny, sin(am) * ny]
            v += [0, 0, 0, 0, -1, 0, c1, 0, s1, 0, -1, 0, c0, 0, s0, 0, -1, 0]
        }
        return GLMesh(floats: v, layout: [3, 3])
    }

    // MARK: Upload

    func upload(_ r: MoleculeRenderer) {
        if owner !== r {
            owner = r
            uploaded = (-1, -1, -1, -1, -1, -1)
        }
        if uploaded.geometry != r.geometryRevision {
            atoms.upload(r.geometry.atoms); bonds.upload(r.geometry.bonds)
            uploaded.geometry = r.geometryRevision
        }
        if uploaded.highlight != r.highlightRevision {
            halos.upload(r.highlightData.spheres); haloCyl.upload(r.highlightData.cylinders)
            uploaded.highlight = r.highlightRevision
        }
        if uploaded.lines != r.lineRevision {
            lines.upload(r.lineData)
            planes?.release()
            planes = r.planeData.indices.isEmpty ? nil : GLMesh(floats: r.planeData.vertices, layout: [3, 3, 4], indices: r.planeData.indices)
            uploaded.lines = r.lineRevision
        }
        if uploaded.arrows != r.arrowRevision {
            shafts.upload(r.arrowData.shafts); heads.upload(r.arrowData.heads)
            uploaded.arrows = r.arrowRevision
        }
        if uploaded.cartoon != r.cartoonRevision {
            cartoon?.release()
            cartoon = r.cartoonMesh.isEmpty ? nil : GLMesh(floats: r.cartoonMesh.vertices, layout: [3, 3, 4], indices: r.cartoonMesh.indices)
            uploaded.cartoon = r.cartoonRevision
        }
        if uploaded.iso != r.isoRevision {
            for l in iso { l.tri?.release(); l.edges?.release(); l.points?.release() }
            iso = []
            for (id, lobes) in r.isoLobes.sorted(by: { $0.key < $1.key }) {
                guard let s = r.isosurfaces[id], s.visible else { continue }
                for lobe in lobes {
                    var tri: GLMesh?, edges: GLMesh?, pts: GLMesh?
                    switch s.mode {
                    case .solid, .transparent:
                        if !lobe.triangles.isEmpty { tri = GLMesh(floats: lobe.vertices, layout: [3, 3, 4], indices: lobe.triangles) }
                    case .wireframe, .mesh:
                        if !lobe.edges.isEmpty { edges = GLMesh(floats: lobe.vertices, layout: [3, 3, 4], indices: lobe.edges, primitive: GL_LINES) }
                    case .points:
                        pts = GLMesh(floats: lobe.vertices, layout: [3, 3, 4], primitive: GL_POINTS)
                    }
                    iso.append((lobe, tri, edges, pts, s))
                }
            }
            uploaded.iso = r.isoRevision
        }
        uploadLayers(r)
    }

    // MARK: Render

    /// Tone curve of the composite shader (extended Reinhard, white point W = 1.5) and its inverse on [0, 1].
    static let tonemapWhite: Float = 1.5
    static func tonemap(_ x: Float) -> Float { let w2 = tonemapWhite * tonemapWhite; return x * (1 + x / w2) / (1 + x) }
    static func inverseTonemap(_ y: Float) -> Float {
        let y = max(0, min(1, y)), w2 = tonemapWhite * tonemapWhite
        return w2 / 2 * (-(1 - y) + ((1 - y) * (1 - y) + 4 * y / w2).squareRoot())
    }

    struct Lights {
        var key = SIMD3<Float>(-0.470, 0.435, 0.767), fill = SIMD3<Float>(0.624, -0.247, 0.741), rim = SIMD3<Float>(0.153, -0.199, -0.968)
        var keyCol = SIMD3<Float>(repeating: 0.82), fillCol = SIMD3<Float>(repeating: 0.2), rimCol = SIMD3<Float>(repeating: 0.18)
        var sky = SIMD3<Float>(repeating: 0.5), ground = SIMD3<Float>(repeating: 0.28)
    }

    static func lights(for o: RenderOptions) -> Lights {
        var l = Lights()
        let bg = o.resolvedBackground
        let dark = (bg.r + bg.g + bg.b) / 3 < 0.5
        l.key = simd_normalize(l.key); l.fill = simd_normalize(l.fill); l.rim = simd_normalize(l.rim)
        switch o.material {
        case .flat: break
        case .metallic:
            l.keyCol = .init(repeating: 1.05); l.fillCol = .init(repeating: 0.25); l.rimCol = .init(repeating: dark ? 0.5 : 0.3)
            l.sky = .init(repeating: dark ? 0.32 : 0.42); l.ground = .init(repeating: dark ? 0.14 : 0.22)
        default:
            l.keyCol = SIMD3(0.86, 0.84, 0.80); l.fillCol = SIMD3(0.17, 0.18, 0.21); l.rimCol = .init(repeating: dark ? 0.42 : 0.16)
            l.sky = SIMD3(0.50, 0.52, 0.56) * (dark ? 0.82 : 1.0); l.ground = SIMD3(0.27, 0.26, 0.25) * (dark ? 0.8 : 1.0)
        }
        return l
    }

    func setCommon(_ p: GLProgram, view: Mat4, proj: Mat4, ortho: Bool, o: RenderOptions, lights L: Lights,
                   fog: (on: Bool, start: Float, end: Float, color: SIMD3<Float>), shadowMat: Mat4?, vib: Float) {
        p.use()
        p.set("uView", view); p.set("uProj", proj)
        p.set("uOrtho", ortho)
        p.set("uVib", vib)
        let m = MaterialLibrary.pbrParameters(o.material)
        p.set("uMat", SIMD4(Float(m.roughness), Float(m.metalness), Float(m.clearCoat), Float(m.clearCoatRoughness)))
        p.set("uFlat", o.material == .flat)
        p.set("uUnlit", false)
        p.set("uKeyDir", L.key); p.set("uFillDir", L.fill); p.set("uRimDir", L.rim)
        p.set("uKeyCol", L.keyCol); p.set("uFillCol", L.fillCol); p.set("uRimCol", L.rimCol)
        p.set("uSky", L.sky); p.set("uGround", L.ground)
        p.set("uFogOn", fog.on); p.set("uFog", SIMD2(fog.start, fog.end)); p.set("uFogColor", fog.color)
        p.set("uDepthOnly", false)
        p.set("uAlpha", Float(1)); p.set("uFresnel", false); p.set("uWriteNormal", true)
        p.set("uHalo", false)
        p.set("uClip", SIMD2<Float>(0, 0))
        p.set("uPointSize", Float(3))
        if let s = shadowMat {
            p.set("uShadowOn", true); p.set("uShadowMat", s)
            p.set("uShadowMap", Int32(5))
            let dark = (o.resolvedBackground.r + o.resolvedBackground.g + o.resolvedBackground.b) / 3 < 0.5
            p.set("uShadowStrength", Float(dark ? 0.7 : 0.55))
            p.set("uShadowTexel", Float(1) / Float(shadow?.width ?? 2048))
        } else {
            p.set("uShadowOn", false)
            p.set("uShadowMap", Int32(5))
        }
    }

    /// Full frame: shadow map, scene (MSAA), SSAO, composite into `output` FBO.
    func render(renderer r: MoleculeRenderer, output outFBO: GLuint, width: Int, height: Int, samples: Int,
                fovScale: Double, overlay: OverlayImage?, transparent: Bool, options o: RenderOptions) throws {
        upload(r)
        let w = max(1, width), h = max(1, height)
        if target == nil || target!.width != Int32(w) || target!.height != Int32(h) || target!.samples != Int32(samples) {
            target?.release(); ao?.release(); aoBlur?.release()
            target = try GLTarget(width: w, height: h, samples: samples)
            ao = try GLColorTarget(width: w, height: h, internalFormat: GL_R8, format: GL_RED, type: GL_UNSIGNED_BYTE)
            aoBlur = try GLColorTarget(width: w, height: h, internalFormat: GL_R8, format: GL_RED, type: GL_UNSIGNED_BYTE)
        }
        guard let tgt = target else { return }
        let cam = r.camera
        let aspect = Double(w) / Double(h)
        let view = cam.viewMatrix()
        let proj = cam.projectionMatrix(aspect: aspect, fovScale: fovScale)
        let ortho = cam.projection == .orthographic
        let L = Self.lights(for: o)
        let vib = Float(r.vibration.gpuScale)
        let lit = o.material != .flat
        // The composite pass tone-maps lit frames; the clear and fog colours are pre-distorted with the inverse curve
        // so the background comes out exactly as the requested sRGB colour.
        var bgLin = linearRGBA(o.resolvedBackground)
        if lit { bgLin = SIMD4(Self.inverseTonemap(bgLin.x), Self.inverseTonemap(bgLin.y), Self.inverseTonemap(bgLin.z), bgLin.w) }
        let fogOn = o.depthCueing
        let bounds = r.cachedBounds
        let fog = (on: fogOn, start: Float(max(0, cam.distance - bounds.radius * 0.3)), end: Float(cam.distance + bounds.radius * 1.2),
                   color: SIMD3(bgLin.x, bgLin.y, bgLin.z))
        let (near, far) = cam.clipPlanes
        let pixelScale: Float = ortho ? Float(Double(h) / (2 * cam.orthographicScale * fovScale))
                                      : Float(Double(h) / (2 * tan(degToRad(cam.fieldOfView) / 2) * fovScale))

        // --- Shadow map (key light, orthographic, in camera space) ---
        var shadowMat: Mat4? = nil
        if o.shadows && lit && (!r.geometry.atoms.isEmpty || !r.geometry.bonds.isEmpty || cartoon != nil || iso.contains { $0.tri != nil }) {
            if shadow == nil { shadow = try GLColorTarget(width: 2048, height: 2048, internalFormat: GL_DEPTH_COMPONENT24, format: GL_DEPTH_COMPONENT, type: GL_UNSIGNED_INT, depthOnly: true) }
            if let sm = shadow {
                let centerWorld = bounds.center
                let cv = view.transform(SIMD4(centerWorld.x, centerWorld.y, centerWorld.z, 1))
                let centerView = SIMD3(cv.x, cv.y, cv.z)
                let R = max(bounds.radius, 1) * 1.15
                let ld = SIMD3<Double>(Double(L.key.x), Double(L.key.y), Double(L.key.z))
                let back = ld                                  // light camera looks along -ld
                let upRef = abs(ld.y) < 0.95 ? SIMD3<Double>(0, 1, 0) : SIMD3<Double>(1, 0, 0)
                let right = simd_normalize(simd_cross(upRef, back))
                let up = simd_cross(back, right)
                let eye = centerView + ld * R * 2
                let lightView = Mat4.view(right: right, up: up, back: back, eye: eye)   // view space -> light space
                let lightProj = Mat4.orthographic(halfWidth: R, halfHeight: R, near: 0.01, far: R * 4)
                let lightVP = lightView * view
                sm.bind()
                glClear(GLbitfield(GL_DEPTH_BUFFER_BIT))
                glEnable(E(GL_DEPTH_TEST)); glDepthMask(GLboolean(GL_TRUE)); glDisable(E(GL_BLEND))
                glEnable(E(GL_POLYGON_OFFSET_FILL)); glPolygonOffset(1.5, 4)
                drawOpaque(r, view: lightVP, proj: lightProj, ortho: true, o: o, L: L, fog: (false, 0, 0, .zero), shadowMat: nil,
                           vib: vib, pixelScale: Float(Double(sm.height) / (2 * R)), depthOnly: true)
                glDisable(E(GL_POLYGON_OFFSET_FILL))
                var bias = Mat4.identity
                bias[0, 0] = 0.5; bias[1, 1] = 0.5; bias[2, 2] = 0.5
                bias[3, 0] = 0.5; bias[3, 1] = 0.5; bias[3, 2] = 0.5
                shadowMat = bias * lightProj * lightView
                glActiveTexture(E(GL_TEXTURE5)); glBindTexture(E(GL_TEXTURE_2D), sm.tex)
                glActiveTexture(E(GL_TEXTURE0))
            }
        }

        // --- Scene pass ---
        tgt.bindForDrawing()
        let clear: SIMD4<Float> = transparent || o.transparentBackground ? .zero : SIMD4(bgLin.x, bgLin.y, bgLin.z, 1)
        var c0 = [clear.x, clear.y, clear.z, clear.w]
        var c1: [Float] = [0, 0, 0, 0]
        glDepthMask(GLboolean(GL_TRUE))
        glClearBufferfv(E(GL_COLOR), 0, &c0)
        glClearBufferfv(E(GL_COLOR), 1, &c1)
        glClear(GLbitfield(GL_DEPTH_BUFFER_BIT))
        glEnable(E(GL_DEPTH_TEST)); glDepthFunc(E(GL_LESS))
        glDisable(E(GL_BLEND))
        if samples > 1 { glEnable(E(GL_MULTISAMPLE)) }
        drawOpaque(r, view: view, proj: proj, ortho: ortho, o: o, L: L, fog: fog, shadowMat: shadowMat, vib: vib,
                   pixelScale: pixelScale, depthOnly: false, samples: samples)
        drawTranslucentLayers(r, view: view, proj: proj, ortho: ortho, o: o, L: L, fog: fog, shadowMat: shadowMat, vib: vib, pixelScale: pixelScale)
        drawTransparent(r, view: view, proj: proj, ortho: ortho, o: o, L: L, fog: fog, shadowMat: shadowMat, vib: vib, pixelScale: pixelScale)
        tgt.resolve()

        // --- SSAO ---
        let aoOn = o.ambientOcclusion && lit
        glDisable(E(GL_DEPTH_TEST)); glDisable(E(GL_BLEND))
        glBindVertexArray(emptyVAO)
        if aoOn, let aoT = ao, let blur = aoBlur {
            aoT.bind()
            ssaoProg.use()
            ssaoProg.set("uProj", proj); ssaoProg.set("uInvProj", proj.inverse)
            ssaoProg.set("uRadius", Float(max(0.2, o.ambientOcclusionRadius)))
            ssaoProg.set("uBias", Float(0.03))
            ssaoProg.set("uNoiseScale", SIMD2(Float(w) / 4, Float(h) / 4))
            let flat = kernel.flatMap { [$0.x, $0.y, $0.z] }
            flat.withUnsafeBufferPointer { glUniform3fv(ssaoProg.loc("uKernel"), 16, $0.baseAddress) }
            glActiveTexture(E(GL_TEXTURE0)); glBindTexture(E(GL_TEXTURE_2D), tgt.depthTex); ssaoProg.set("uDepth", Int32(0))
            glActiveTexture(E(GL_TEXTURE1)); glBindTexture(E(GL_TEXTURE_2D), tgt.normalTex); ssaoProg.set("uNormal", Int32(1))
            glDrawArrays(E(GL_TRIANGLES), 0, 3)
            blur.bind()
            blurProg.use()
            glActiveTexture(E(GL_TEXTURE0)); glBindTexture(E(GL_TEXTURE_2D), aoT.tex); blurProg.set("uAO", Int32(0))
            glActiveTexture(E(GL_TEXTURE1)); glBindTexture(E(GL_TEXTURE_2D), tgt.depthTex); blurProg.set("uDepth", Int32(1))
            blurProg.set("uTexel", SIMD2(1 / Float(w), 1 / Float(h)))
            glDrawArrays(E(GL_TRIANGLES), 0, 3)
        }

        // --- Composite ---
        glBindFramebuffer(E(GL_FRAMEBUFFER), outFBO)
        glViewport(0, 0, GLsizei(w), GLsizei(h))
        if outFBO != 0 {
            var b: [GLenum] = [E(GL_COLOR_ATTACHMENT0)]
            glDrawBuffers(1, &b)
        }
        compositeProg.use()
        glActiveTexture(E(GL_TEXTURE0)); glBindTexture(E(GL_TEXTURE_2D), tgt.colorTex); compositeProg.set("uColor", Int32(0))
        glActiveTexture(E(GL_TEXTURE1)); glBindTexture(E(GL_TEXTURE_2D), tgt.normalTex); compositeProg.set("uNormal", Int32(1))
        glActiveTexture(E(GL_TEXTURE2)); glBindTexture(E(GL_TEXTURE_2D), tgt.depthTex); compositeProg.set("uDepth", Int32(2))
        glActiveTexture(E(GL_TEXTURE3)); glBindTexture(E(GL_TEXTURE_2D), aoBlur?.tex ?? 0); compositeProg.set("uAO", Int32(3))
        compositeProg.set("uAOOn", aoOn)
        compositeProg.set("uAOStrength", Float(min(1, max(0, o.ambientOcclusionIntensity / 2.2))))
        compositeProg.set("uOutlineOn", o.outline)
        compositeProg.set("uOutlineWidth", Float(max(0.5, o.outlineWidth * r.currentPixelScale)))
        let oc = o.resolvedOutlineColor
        compositeProg.set("uOutlineColor", SIMD3(Float(oc.r), Float(oc.g), Float(oc.b)))
        compositeProg.set("uTexel", SIMD2(1 / Float(w), 1 / Float(h)))
        compositeProg.set("uNear", Float(near)); compositeProg.set("uFar", Float(far))
        compositeProg.set("uOrtho", ortho)
        compositeProg.set("uTonemap", lit)
        if let ov = overlay {
            // Upload on unit 4: uploadTexture binds to the active unit, and unit 3 holds the AO term.
            glActiveTexture(E(GL_TEXTURE4))
            ov.withBGRA { ptr in uploadTexture(&overlayTex, width: ov.width, height: ov.height, bgra: ptr) }
            glBindTexture(E(GL_TEXTURE_2D), overlayTex); compositeProg.set("uOverlay", Int32(4))
            compositeProg.set("uOverlayOn", true)
            compositeProg.set("uFlipOverlay", true)
        } else {
            compositeProg.set("uOverlayOn", false)
            compositeProg.set("uOverlay", Int32(4))
        }
        glDrawArrays(E(GL_TRIANGLES), 0, 3)
        glBindVertexArray(0)
        glActiveTexture(E(GL_TEXTURE0))
    }

    private func drawOpaque(_ r: MoleculeRenderer, view: Mat4, proj: Mat4, ortho: Bool, o: RenderOptions, L: Lights,
                            fog: (on: Bool, start: Float, end: Float, color: SIMD3<Float>), shadowMat: Mat4?, vib: Float,
                            pixelScale: Float, depthOnly: Bool, samples: Int = 1) {
        glDisable(E(GL_CULL_FACE))
        // A translucent main structure draws later (GLLayers.swift); it still casts shadows.
        let mainOpaque = depthOnly || r.drawnPrimaryOpacity >= 0.999
        // Atoms (sphere impostors; analytic anti-aliasing through alpha-to-coverage when multisampled)
        if atoms.count > 0 && mainOpaque {
            setCommon(sphereProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: vib)
            sphereProg.set("uPixelScale", pixelScale)
            sphereProg.set("uDepthOnly", depthOnly)
            if samples > 1 && !depthOnly { glEnable(E(GL_SAMPLE_ALPHA_TO_COVERAGE)); glEnable(E(GL_SAMPLE_ALPHA_TO_ONE)) }
            atoms.draw()
            glDisable(E(GL_SAMPLE_ALPHA_TO_COVERAGE)); glDisable(E(GL_SAMPLE_ALPHA_TO_ONE))
        }
        setCommon(cylProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: vib)
        cylProg.set("uDepthOnly", depthOnly)
        if mainOpaque { bonds.draw() }
        shafts.draw()
        heads.draw()
        if !depthOnly && lines.count > 0 {
            cylProg.set("uUnlit", true)
            lines.draw()
            cylProg.set("uUnlit", false)
        }
        if cartoon != nil || iso.contains(where: { $0.tri != nil || $0.edges != nil || $0.points != nil }) {
            setCommon(meshProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: 0)
            meshProg.set("uDepthOnly", depthOnly)
            if mainOpaque { cartoon?.draw() }
            for l in iso {
                let s = l.surface
                if let t = l.tri, s.mode == .solid, r.effectiveOpacity(s) >= 0.999 { t.draw() }
                if !depthOnly {
                    if let e = l.edges {
                        meshProg.set("uUnlit", true); meshProg.set("uWriteNormal", false)
                        // wireframe: slightly darker tone of the lobe color (mesh: full color)
                        meshProg.set("uAlpha", Float(1))
                        e.draw()
                        meshProg.set("uUnlit", false); meshProg.set("uWriteNormal", true)
                    }
                    if let p = l.points {
                        meshProg.set("uUnlit", true); meshProg.set("uWriteNormal", false)
                        glEnable(E(GL_PROGRAM_POINT_SIZE))
                        meshProg.set("uPointSize", Float(max(2, 3 * r.currentPixelScale)))
                        p.draw()
                        glDisable(E(GL_PROGRAM_POINT_SIZE))
                        meshProg.set("uUnlit", false); meshProg.set("uWriteNormal", true)
                    }
                }
            }
        }
        drawOpaqueLayers(view: view, proj: proj, ortho: ortho, o: o, L: L, fog: fog, shadowMat: shadowMat,
                         pixelScale: pixelScale, depthOnly: depthOnly, samples: samples)
    }

    private func drawTransparent(_ r: MoleculeRenderer, view: Mat4, proj: Mat4, ortho: Bool, o: RenderOptions, L: Lights,
                                 fog: (on: Bool, start: Float, end: Float, color: SIMD3<Float>), shadowMat: Mat4?, vib: Float, pixelScale: Float) {
        let translucentIso = iso.filter { $0.tri != nil && ($0.surface.mode == .transparent || r.effectiveOpacity($0.surface) < 0.999) }
        let anyHalo = halos.count > 0 || haloCyl.count > 0
        guard !translucentIso.isEmpty || anyHalo || planes != nil else { return }
        glEnable(E(GL_BLEND))
        glBlendFunc(E(GL_ONE), E(GL_ONE_MINUS_SRC_ALPHA))
        glDepthMask(GLboolean(GL_FALSE))
        glColorMaski(1, GLboolean(GL_FALSE), GLboolean(GL_FALSE), GLboolean(GL_FALSE), GLboolean(GL_FALSE))
        if !translucentIso.isEmpty {
            setCommon(meshProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: 0)
            glEnable(E(GL_CULL_FACE))
            // back faces first, then front faces, so overlapping lobes sort correctly
            for face in [GL_FRONT, GL_BACK] {
                glCullFace(E(face))
                for l in translucentIso {
                    let s = l.surface
                    let a = r.effectiveOpacity(s)
                    meshProg.set("uAlpha", Float(a))
                    meshProg.set("uFresnel", s.mode == .transparent)
                    l.tri?.draw()
                }
            }
            glDisable(E(GL_CULL_FACE))
        }
        if let pl = planes {
            // Dihedral planes: unlit, double-sided, 30 % opaque (vertex alpha).
            setCommon(meshProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: nil, vib: 0)
            meshProg.set("uUnlit", true); meshProg.set("uFresnel", false); meshProg.set("uAlpha", Float(1))
            pl.draw()
            meshProg.set("uUnlit", false)
        }
        if anyHalo {
            setCommon(sphereProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: nil, vib: vib)
            sphereProg.set("uPixelScale", pixelScale)
            sphereProg.set("uHalo", true)
            halos.draw()
            sphereProg.set("uHalo", false)
            if haloCyl.count > 0 {
                setCommon(cylProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: nil, vib: vib)
                cylProg.set("uUnlit", true)
                cylProg.set("uAlpha", Float(1))
                haloCyl.draw()
            }
        }
        glColorMaski(1, GLboolean(GL_TRUE), GLboolean(GL_TRUE), GLboolean(GL_TRUE), GLboolean(GL_TRUE))
        glDepthMask(GLboolean(GL_TRUE))
        glDisable(E(GL_BLEND))
    }
}

extension MoleculeRenderer {
    /// Device pixels per point for the frame being drawn (export overrides it).
    var currentPixelScale: Double { exportPixelScale ?? scaleFactor }
}
