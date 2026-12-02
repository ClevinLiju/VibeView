import Foundation
import simd
import CGL
import MolCore

// Overlay layers in the OpenGL renderer (Linux counterpart of OverlayLayers.swift): extra molecules drawn over the
// main structure with their own opacity and optional tint, and a translucent main structure (`primaryOpacity`).
//
// Opaque layers draw with the main structure (and cast shadows). Translucent groups (the main structure when its
// opacity is below 1, then every translucent layer in order) draw after the opaque scene, each in two passes:
// a depth pre-pass (so only the front surface of the group shows, like a SceneKit node with opacity), then a
// blended colour pass with the group's alpha. Overlays are never picked.

/// Instance data of one drawn overlay layer.
struct GLLayerData {
    var atoms: [Float]
    var bonds: [Float]
    var opacity: Double
    var isTranslucent: Bool { opacity < 0.999 }
}

/// GL buffers of one overlay layer.
@MainActor final class GLLayerGroup {
    let atoms: GLInstances, bonds: GLInstances
    var opacity: Double = 1
    init() {
        atoms = GLInstances(template: GLMesh(floats: [-1, -1, 1, -1, 1, 1, -1, -1, 1, 1, -1, 1], layout: [2]),
                            layout: [3, 1, 4, 3], firstLocation: 1)
        bonds = GLInstances(template: GLResources.cylinderTemplate(radial: 24, caps: true),
                            layout: [3, 3, 1, 4, 3, 3], firstLocation: 2)
    }
    func release() { atoms.release(); bonds.release() }
}

@MainActor private var layerRevisionCounter = 0

extension MoleculeRenderer {
    /// Positions of every visible overlay atom (for framing the view).
    var overlayPositions: [Vec3] { OverlayLayer.positions(overlayLayers) }

    /// Main-structure opacity as drawn.
    var drawnPrimaryOpacity: Double { max(0.02, min(1, primaryOpacity)) }

    /// Rebuild the overlay layers' instance data (layers or geometry options changed).
    func rebuildLayerData(updateBounds: Bool = true) {
        let o = OverlayLayer.baseOptions(options)
        layerData = OverlayLayer.drawn(overlayLayers).map { l in
            let g = SceneData.geometry(molecule: l.molecule, options: l.renderOptions(base: o), colors: l.atomColors(options: o), disp: nil)
            return GLLayerData(atoms: g.atoms, bonds: g.bonds, opacity: l.clampedOpacity)
        }
        // Globally unique, so a context shared by several renderers re-uploads when it switches renderer.
        layerRevisionCounter += 1
        layerRevision = layerRevisionCounter
        if updateBounds { cachedBounds = boundingSphere() }
        hoverRevision &+= 1
        requestDisplay()
    }

    /// Opacity of each drawn layer (in drawing order), for checks.
    public var drawnLayerOpacities: [Double] { layerData.map(\.opacity) }
    /// Atom instances of each drawn layer, for checks.
    public var drawnLayerAtomCounts: [Int] { layerData.map { $0.atoms.count / SceneData.sphereStride } }
}

extension GLResources {
    func uploadLayers(_ r: MoleculeRenderer) {
        guard uploadedLayers != r.layerRevision else { return }
        uploadedLayers = r.layerRevision
        while layerGroups.count > r.layerData.count { layerGroups.removeLast().release() }
        while layerGroups.count < r.layerData.count { layerGroups.append(GLLayerGroup()) }
        for (g, d) in zip(layerGroups, r.layerData) {
            g.atoms.upload(d.atoms); g.bonds.upload(d.bonds); g.opacity = d.opacity
        }
    }

    func releaseLayers() {
        for g in layerGroups { g.release() }
        layerGroups = []
        uploadedLayers = -1
    }

    /// Fully opaque layers, drawn with the opaque scene (also into the shadow map).
    func drawOpaqueLayers(view: Mat4, proj: Mat4, ortho: Bool, o: RenderOptions, L: Lights,
                          fog: (on: Bool, start: Float, end: Float, color: SIMD3<Float>), shadowMat: Mat4?,
                          pixelScale: Float, depthOnly: Bool, samples: Int) {
        let opaque = layerGroups.filter { $0.opacity >= 0.999 }
        guard !opaque.isEmpty else { return }
        setCommon(sphereProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: 0)
        sphereProg.set("uPixelScale", pixelScale)
        sphereProg.set("uDepthOnly", depthOnly)
        if samples > 1 && !depthOnly { glEnable(E(GL_SAMPLE_ALPHA_TO_COVERAGE)); glEnable(E(GL_SAMPLE_ALPHA_TO_ONE)) }
        for g in opaque { g.atoms.draw() }
        glDisable(E(GL_SAMPLE_ALPHA_TO_COVERAGE)); glDisable(E(GL_SAMPLE_ALPHA_TO_ONE))
        setCommon(cylProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: 0)
        cylProg.set("uDepthOnly", depthOnly)
        for g in opaque { g.bonds.draw() }
    }

    /// The translucent main structure, then the translucent layers (after the opaque scene, before isosurfaces/halos).
    func drawTranslucentLayers(_ r: MoleculeRenderer, view: Mat4, proj: Mat4, ortho: Bool, o: RenderOptions, L: Lights,
                               fog: (on: Bool, start: Float, end: Float, color: SIMD3<Float>), shadowMat: Mat4?,
                               vib: Float, pixelScale: Float) {
        var groups: [(atoms: GLInstances, bonds: GLInstances, mesh: GLMesh?, alpha: Float, vib: Float)] = []
        if r.drawnPrimaryOpacity < 0.999 { groups.append((atoms, bonds, cartoon, Float(r.drawnPrimaryOpacity), vib)) }
        for g in layerGroups where g.opacity < 0.999 { groups.append((g.atoms, g.bonds, nil, Float(max(0.02, g.opacity)), 0)) }
        guard !groups.isEmpty else { return }
        let T = GLboolean(GL_TRUE), F = GLboolean(GL_FALSE)
        for g in groups {
            // 1. Depth pre-pass: front surface only; normals cleared so SSAO and outlines treat it as see-through.
            glDisable(E(GL_BLEND))
            glColorMaski(0, F, F, F, F)
            glColorMaski(1, T, T, T, T)
            glDepthMask(T); glDepthFunc(E(GL_LESS))
            drawGroup(g.atoms, g.bonds, g.mesh, alpha: 1, depthOnly: true, view: view, proj: proj, ortho: ortho, o: o, L: L,
                      fog: fog, shadowMat: shadowMat, vib: g.vib, pixelScale: pixelScale)
            // 2. Colour pass, blended (premultiplied) where the pre-pass left the nearest surface.
            glColorMaski(0, T, T, T, T)
            glColorMaski(1, F, F, F, F)
            glDepthMask(F); glDepthFunc(E(GL_LEQUAL))
            glEnable(E(GL_BLEND)); glBlendFunc(E(GL_ONE), E(GL_ONE_MINUS_SRC_ALPHA))
            drawGroup(g.atoms, g.bonds, g.mesh, alpha: g.alpha, depthOnly: false, view: view, proj: proj, ortho: ortho, o: o, L: L,
                      fog: fog, shadowMat: shadowMat, vib: g.vib, pixelScale: pixelScale)
        }
        glColorMaski(1, T, T, T, T)
        glDepthMask(T); glDepthFunc(E(GL_LESS))
        glDisable(E(GL_BLEND))
    }

    private func drawGroup(_ a: GLInstances, _ b: GLInstances, _ mesh: GLMesh?, alpha: Float, depthOnly: Bool,
                           view: Mat4, proj: Mat4, ortho: Bool, o: RenderOptions, L: Lights,
                           fog: (on: Bool, start: Float, end: Float, color: SIMD3<Float>), shadowMat: Mat4?,
                           vib: Float, pixelScale: Float) {
        if a.count > 0 {
            setCommon(sphereProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: vib)
            sphereProg.set("uPixelScale", pixelScale)
            sphereProg.set("uDepthOnly", depthOnly)
            sphereProg.set("uAlpha", alpha)
            a.draw()
        }
        if b.count > 0 {
            setCommon(cylProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: vib)
            cylProg.set("uDepthOnly", depthOnly)
            cylProg.set("uAlpha", alpha)
            b.draw()
        }
        if let m = mesh {
            setCommon(meshProg, view: view, proj: proj, ortho: ortho, o: o, lights: L, fog: fog, shadowMat: shadowMat, vib: 0)
            meshProg.set("uDepthOnly", depthOnly)
            meshProg.set("uAlpha", alpha)
            m.draw()
        }
    }
}
