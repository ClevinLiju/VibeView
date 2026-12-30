// Display effects of the tunable look (macOS fd5a9b1 MoleculeRenderer / Lighting / OutlineTechnique; values and
// mappings in look-settings.js): depth cueing (fog toward the background), shadows from the key light, depth blur
// around the rotation centre, and a screen-space outline. Ambient occlusion strength and radius are applied by the
// viewport's applyLook (aoMapping) on its GTAO passes.
//
// Outline and depth blur share one depth pre-pass (the scene drawn with a packed-depth override material, overlays,
// layers and the impostor quads swapped out as for the AO G-buffer). The passes sit after the AO passes and before
// OutputPass, so they work in the linear, already tone-mapped image, and they cost nothing while their switch is off.
import * as THREE from 'three';
import { Pass, FullScreenQuad } from 'three/addons/postprocessing/Pass.js';
import { aoToggle } from './impostors.js';
import { fogRange, depthBlurCoefficient, resolvedOutlineColor, LOOK_DEFAULTS } from './look-settings.js';

const num = (v, d) => (Number.isFinite(v) ? v : d);

const QUAD_VERT = /* glsl */`
varying vec2 vUv;
void main() { vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }`;

// Distance from the camera plane (Å) of a packed-depth texel; background = a very large distance.
const DEPTH_FUNCS = /* glsl */`
#include <packing>
uniform sampler2D tDepth;
uniform float cameraNear, cameraFar;
float sceneDist(vec2 uv) {
  float d = unpackRGBAToDepth(texture2D(tDepth, uv));
  if (d >= 0.99999) return 1e6;
#if PERSPECTIVE_CAMERA == 1
  return -perspectiveDepthToViewZ(d, cameraNear, cameraFar);
#else
  return -orthographicDepthToViewZ(d, cameraNear, cameraFar);
#endif
}`;

// macOS OutlineTechnique: for each pixel, the largest depth step to 8 neighbours at the outline width, as a slope
// relative to the size of a pixel at that depth; silhouettes (and the steep rim of every sphere) give a large slope.
// The measure does not depend on the camera distance, so outlines stay stable while zooming.
const OUTLINE_FRAG = /* glsl */`
uniform sampler2D tColor;
uniform vec2 texel;
uniform float widthPx, pixelAngle, orthoPixel;
uniform vec3 color;
varying vec2 vUv;
${DEPTH_FUNCS}
void main() {
  vec4 c = texture2D(tColor, vUv);
  float z0 = sceneDist(vUv);
  if (z0 >= 1e6) { gl_FragColor = c; return; }
  float slope = 0.0;
  for (int k = 0; k < 8; k++) {
    float a = float(k) * 0.7853982;
    float z = sceneDist(vUv + texel * widthPx * vec2(cos(a), sin(a)));
    slope = max(slope, min(z - z0, 3.0 * abs(z0) + 50.0));   // (z0 < 0: behind the camera plane, orthographic view)
  }
#if PERSPECTIVE_CAMERA == 1
  slope /= widthPx * pixelAngle * z0;
#else
  slope /= widthPx * orthoPixel;
#endif
  float edge = smoothstep(5.0, 12.0, slope);
  gl_FragColor = vec4(mix(c.rgb, color * max(c.a, edge), edge), max(c.a, edge));
}`;

// Depth blur: a gather over a disc (golden-angle spiral). Each tap takes the sample's colour where the sample's own
// blur circle reaches this pixel (samples behind the centre only as far as the centre's circle), otherwise the
// centre's colour, so in-focus atoms stay crisp and out-of-focus ones spread over their surroundings.
const DOF_TAPS = 64;
const DOF_FRAG = /* glsl */`
uniform sampler2D tColor;
uniform vec2 texel;
uniform float focus, cocPerA, maxRadius;
varying vec2 vUv;
${DEPTH_FUNCS}
// The empty background counts as infinitely far (fully blurred), so a blurred atom's edge also fades inward.
float coc(float z) { return z >= 1e6 ? maxRadius : min(abs(z - focus) * cocPerA, maxRadius); }
void main() {
  vec4 c0 = texture2D(tColor, vUv);
  float z0 = sceneDist(vUv);
  float r0 = coc(z0);
  float search = maxRadius;
  // A per-pixel turn of the spiral trades the rings of a fixed pattern for fine grain.
  float spin = fract(sin(dot(gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
  vec4 sum = vec4(0.0);
  for (int i = 0; i < ${DOF_TAPS}; i++) {
    float r = search * sqrt((float(i) + 0.5) / ${DOF_TAPS}.0);
    float a = float(i) * 2.3999632 + spin;
    vec2 uv = vUv + texel * r * vec2(cos(a), sin(a));
    float zs = sceneDist(uv);
    float rs = coc(zs);
    float reach = zs < z0 ? rs : min(rs, r0);
    float w = clamp(reach - r + 1.0, 0.0, 1.0);
    sum += mix(c0, texture2D(tColor, uv), w);
  }
  gl_FragColor = sum / ${DOF_TAPS}.0;
}`;

/** Draws the scene's depth (packed RGBA) for the outline and depth-blur passes. */
class LookDepthPass extends Pass {
  constructor(fx) {
    super();
    this.fx = fx;
    this.needsSwap = false;
    this.target = new THREE.WebGLRenderTarget(1, 1, { minFilter: THREE.NearestFilter, magFilter: THREE.NearestFilter });
    this.material = new THREE.MeshDepthMaterial({ depthPacking: THREE.RGBADepthPacking, blending: THREE.NoBlending });
    this.clear = new THREE.Color();
  }
  setSize(w, h) { this.target.setSize(w, h); }
  render(renderer) {
    const vp = this.fx.vp;
    const hide = [vp.overlayGroup, vp.layerGroup, ...(vp.aoExcluded || [])];
    const was = hide.map((g) => g.visible);
    for (const g of hide) g.visible = false;
    aoToggle(vp, false);
    renderer.getClearColor(this.clear);
    const alpha = renderer.getClearAlpha(), auto = renderer.autoClear;
    vp.scene.overrideMaterial = this.material;
    renderer.setClearColor(0xffffff, 1);
    renderer.autoClear = false;
    renderer.setRenderTarget(this.target);
    renderer.clear();
    renderer.render(vp.scene, vp.camera);
    vp.scene.overrideMaterial = null;
    renderer.setClearColor(this.clear, alpha);
    renderer.autoClear = auto;
    hide.forEach((g, i) => { g.visible = was[i]; });
    aoToggle(vp, true);
  }
  dispose() { this.target.dispose(); this.material.dispose(); }
}

/** A full-screen shader pass reading the previous image and the look depth. */
class LookShaderPass extends Pass {
  constructor(fx, fragmentShader, uniforms) {
    super();
    this.fx = fx;
    this.material = new THREE.ShaderMaterial({
      defines: { PERSPECTIVE_CAMERA: 1 },
      uniforms: {
        tColor: { value: null }, tDepth: { value: null }, texel: { value: new THREE.Vector2() },
        cameraNear: { value: 0.1 }, cameraFar: { value: 100 }, ...uniforms,
      },
      vertexShader: QUAD_VERT, fragmentShader, depthTest: false, depthWrite: false,
    });
    this.quad = new FullScreenQuad(this.material);
  }
  render(renderer, writeBuffer, readBuffer) {
    const u = this.material.uniforms, cam = this.fx.vp.camera;
    const persp = cam.isPerspectiveCamera ? 1 : 0;
    if (this.material.defines.PERSPECTIVE_CAMERA !== persp) { this.material.defines.PERSPECTIVE_CAMERA = persp; this.material.needsUpdate = true; }
    u.tColor.value = readBuffer.texture;
    u.tDepth.value = this.fx.depthPass.target.texture;
    u.texel.value.set(1 / readBuffer.width, 1 / readBuffer.height);
    u.cameraNear.value = cam.near; u.cameraFar.value = cam.far;
    this.update(u, readBuffer);
    renderer.setRenderTarget(this.renderToScreen ? null : writeBuffer);
    this.quad.render(renderer);
  }
  update() {}
  dispose() { this.material.dispose(); this.quad.dispose(); }
}

export class LookEffects {
  /** `vp`: the Viewport. Add `passes` to its composer once, call apply() after option changes, update() per camera change. */
  constructor(vp) {
    this.vp = vp;
    this.fog = new THREE.Fog(0x000000, 1, 100);
    this.depthPass = new LookDepthPass(this);
    const fx = this;
    this.outlinePass = new LookShaderPass(this, OUTLINE_FRAG, {
      widthPx: { value: 1.2 }, pixelAngle: { value: 0.001 }, orthoPixel: { value: 0.01 }, color: { value: new THREE.Color() },
    });
    this.outlinePass.update = (u, rb) => {
      const o = fx.vp.options;
      u.widthPx.value = Math.max(0.5, num(o.outlineWidth, LOOK_DEFAULTS.outlineWidth) * fx.pixelScale(rb));
      const halfH = fx.vp.distance * Math.tan(THREE.MathUtils.degToRad(fx.vp.persp.fov / 2));
      u.pixelAngle.value = (2 * Math.tan(THREE.MathUtils.degToRad(fx.vp.persp.fov / 2))) / rb.height;
      u.orthoPixel.value = (2 * halfH) / rb.height;
    };
    this.dofPass = new LookShaderPass(this, DOF_FRAG, { focus: { value: 10 }, cocPerA: { value: 0 }, maxRadius: { value: 1 } });
    this.dofPass.update = (u, rb) => {
      const o = fx.vp.options;
      u.focus.value = fx.vp.distance; // focus stays on the rotation centre
      u.cocPerA.value = depthBlurCoefficient(num(o.depthBlurStrength, LOOK_DEFAULTS.depthBlurStrength), fx.vp.distance) * rb.height;
      // The largest blur circle in the scene (its depth around the focus), capped at 3.5 % of the image height; the
      // taps spread over this radius only, so small blurs stay smooth.
      const b = fx.sceneBounds();
      const reach = b.radius + Math.abs(b.center.distanceTo(fx.vp.camera.position) - fx.vp.distance);
      u.maxRadius.value = Math.min(Math.max(1.5, u.cocPerA.value * reach), Math.max(1.5, 0.035 * rb.height));
    };
    this.bounds = { version: -1, mol: null, center: new THREE.Vector3(), radius: 3 };
  }

  /** Composer passes, in order (after the AO passes, before OutputPass). */
  get passes() { return [this.depthPass, this.outlinePass, this.dofPass]; }

  /** Device pixels per point for widths (outline): the export scale while exporting, else the drawing-buffer ratio. */
  pixelScale(rb) {
    const vp = this.vp;
    if (vp.lookExportScale) return vp.lookExportScale;
    return rb && vp.height ? rb.height / vp.height : vp.renderer.getPixelRatio();
  }

  /** Bounding sphere of the structure (cached per displayed-positions version) for the fog range and shadow box. */
  sceneBounds() {
    const vp = this.vp, b = this.bounds;
    if (b.version !== vp.positionsVersion || b.mol !== vp.molecule) {
      const s = vp.boundingSphere();
      b.center.copy(s.center); b.radius = s.radius; b.version = vp.positionsVersion; b.mol = vp.molecule;
    }
    return b;
  }

  /** Options → effects (from the viewport's applyLook). */
  apply() {
    const vp = this.vp, o = vp.options;
    const flat = o.material === 'flat';
    this.outlinePass.enabled = !!o.outline;
    this.dofPass.enabled = !!o.depthOfField;
    this.depthPass.enabled = this.outlinePass.enabled || this.dofPass.enabled;
    if (o.outline) {
      const bg = vp.backgroundColor();
      const s = bg.getRGB({ r: 0, g: 0, b: 0 }, THREE.SRGBColorSpace);
      const rgb = resolvedOutlineColor(o.outlineColor, (s.r + s.g + s.b) / 3 < 0.5);
      this.outlinePass.material.uniforms.color.value.setRGB(rgb[0], rgb[1], rgb[2], THREE.SRGBColorSpace);
    }
    vp.scene.fog = o.depthCueing ? this.fog : null;
    if (o.depthCueing) this.fog.color.copy(vp.backgroundColor());
    // Shadows (macOS LightingRig: key light, off for the flat material; softness and darkness as SceneKit's).
    const key = vp.lights.key;
    const on = !!o.shadows && !flat;
    vp.renderer.shadowMap.enabled = true;
    vp.renderer.shadowMap.type = THREE.PCFShadowMap;
    if (key.castShadow !== on) key.castShadow = on;
    if (on) {
      const s = vp.backgroundColor().getRGB({ r: 0, g: 0, b: 0 }, THREE.SRGBColorSpace);
      key.shadow.intensity = (s.r + s.g + s.b) / 3 < 0.5 ? 0.6 : 0.42;
      key.shadow.mapSize.set(2048, 2048);
      key.shadow.radius = 3.5;
      key.shadow.bias = -0.0004;
      key.shadow.normalBias = 0.02;
    }
    this.update();
  }

  /** New geometry (rebuild): bounds again, then update(). */
  structureChanged() { this.bounds.version = -1; this.update(); }

  /** Camera or structure changed: fog range, shadow box and the shadow flags of the structure's meshes. */
  update() {
    const vp = this.vp, o = vp.options;
    const key = vp.lights.key;
    if (!key.userData.restPosition) key.userData.restPosition = key.position.clone();
    const needBounds = o.depthCueing || key.castShadow;
    if (!needBounds) {
      if (!key.position.equals(key.userData.restPosition)) { key.position.copy(key.userData.restPosition); key.target.position.set(0, 0, 0); }
      return;
    }
    const b = this.sceneBounds();
    const camPos = vp.camera.position;
    const fwd = new THREE.Vector3(0, 0, -1).applyQuaternion(vp.orientation);
    const depth = Math.max(0.1, b.center.clone().sub(camPos).dot(fwd)); // fog depth is measured along the view axis
    if (o.depthCueing) {
      const r = fogRange(depth, b.radius, num(o.fogStrength, LOOK_DEFAULTS.fogStrength), num(o.fogPosition, LOOK_DEFAULTS.fogPosition));
      this.fog.near = r.start; this.fog.far = r.end;
    }
    if (key.castShadow) {
      // Same direction as always (the rig follows the camera); the light moves to the structure's centre (offset toward
      // the light) so its shadow camera frames the structure.
      const local = b.center.clone().sub(camPos).applyQuaternion(vp.orientation.clone().invert());
      const dir = key.userData.restPosition.clone().normalize();
      const R = Math.max(b.radius, 1);
      key.target.position.copy(local);
      key.position.copy(local).addScaledVector(dir, 2 * R + 2);
      const sc = key.shadow.camera;
      sc.left = -R; sc.right = R; sc.top = R; sc.bottom = -R; sc.near = 0.5; sc.far = 4 * R + 4;
      sc.updateProjectionMatrix();
      this.syncShadowFlags();
    }
  }

  /** Opaque meshes of the structure cast and receive shadows; impostor quads, dashed and translucent ones do not. */
  syncShadowFlags() {
    const vp = this.vp;
    const imp = vp.impostorAO?.mesh;
    vp.molGroup.traverse((m) => {
      if (!m.isMesh) return;
      const mat = Array.isArray(m.material) ? m.material[0] : m.material;
      const on = m !== imp && !m.userData.impostorProxy && !!mat && !mat.transparent && mat.toneMapped !== false;
      m.castShadow = on; m.receiveShadow = on;
    });
  }
}
