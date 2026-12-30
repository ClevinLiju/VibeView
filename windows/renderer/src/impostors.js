// GPU sphere impostors for the atoms of big structures (macOS Sources/MolRender/AtomImpostors.swift).
//
// Above IMPOSTOR_MIN_ATOMS atoms (macOS AtomLayerBuilder.mergeThreshold) the atom InstancedMesh draws one camera-facing
// quad per atom instead of a tessellated sphere. The vertex shader turns the quad toward the camera (in front of the
// sphere, big enough to cover its outline in perspective and orthographic views); the fragment shader intersects the
// view ray with the exact sphere, discards the pixels that miss it, and gives every other pixel the sphere's normal,
// view position and depth (gl_FragDepth), so atoms are perfectly round at any zoom and overlapping spheres intersect
// along true curves. The instance matrices are the same as for meshed spheres (translation + uniform scale = radius),
// so updateMatrices(), trajectory playback and vibrations need nothing new.
//
// The ambient-occlusion G-buffer is rendered by GTAOPass with one override material for the whole scene, which would
// draw the quads flat. While the AO passes run, the impostor mesh is hidden and a low-poly sphere proxy sharing the
// same instance matrices takes its place (aoToggle, called from the viewport's AO visibility passes).
//
// Settings ▸ Viewer ▸ Fast sphere drawing (view option `fastSpheres`, on by default as on macOS) turns this on or off.
// Wireframe has no spheres worth it, and the protein cartoon draws its few ligand atoms (and the assembly copies that
// share the atom mesh) with meshes.
import * as THREE from 'three';

export const IMPOSTOR_MIN_ATOMS = 1200;

/** Should the atoms of `n` atoms in `options` be impostors? (`VIBEVIEW_SMOKE_IMPOSTORS=all` lowers the threshold.) */
export function useImpostors(options, n) {
  if (options.fastSpheres === false) return false;
  if (!['ballAndStick', 'spaceFilling', 'tube'].includes(options.style)) return false;
  const min = typeof window !== 'undefined' && window.__vibeviewImpostorMin != null ? window.__vibeviewImpostorMin : IMPOSTOR_MIN_ATOMS;
  return n > min;
}

let quad = null;
/** Unit quad: position.xy in −1…1 is the offset across the sphere (the shader ignores the rest). */
export function impostorGeometry() {
  if (quad) return quad;
  quad = new THREE.BufferGeometry();
  quad.setAttribute('position', new THREE.Float32BufferAttribute([-1, -1, 0, 1, -1, 0, 1, 1, 0, -1, 1, 0], 3));
  quad.setAttribute('normal', new THREE.Float32BufferAttribute([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1], 3));
  quad.setIndex([0, 1, 2, 0, 2, 3]);
  quad.boundingSphere = new THREE.Sphere(new THREE.Vector3(), 2);
  return quad;
}

let proxyGeo = null;
function proxyGeometry() { return (proxyGeo ||= new THREE.SphereGeometry(1, 18, 12)); }

const VERT_DECL = /* glsl */`
varying vec3 vImpCenter;
varying float vImpRadius;
varying vec3 vImpPos;
`;

const VERT_PROJECT = /* glsl */`
vec4 impCen4 = modelViewMatrix * instanceMatrix * vec4( 0.0, 0.0, 0.0, 1.0 );
vec3 impC = impCen4.xyz;
float impR = length( ( modelViewMatrix * instanceMatrix * vec4( 1.0, 0.0, 0.0, 0.0 ) ).xyz );
bool impPersp = isPerspectiveMatrix( projectionMatrix );
vec3 impZ = impPersp ? normalize( - impC ) : vec3( 0.0, 0.0, 1.0 );
vec3 impUp = abs( impZ.y ) < 0.99 ? vec3( 0.0, 1.0, 0.0 ) : vec3( 1.0, 0.0, 0.0 );
vec3 impX = normalize( cross( impUp, impZ ) );
vec3 impY = cross( impZ, impX );
// A quad of half-size r in the plane touching the sphere's front covers its outline: in perspective the outline
// there has radius r·sqrt((d − r)/(d + r)) < r.
vec4 mvPosition = vec4( impC + ( impX * position.x + impY * position.y ) * ( impR * 1.04 ) + impZ * impR, 1.0 );
vImpCenter = impC;
vImpRadius = impR;
vImpPos = mvPosition.xyz;
gl_Position = projectionMatrix * mvPosition;
`;

const FRAG_DECL = /* glsl */`
varying vec3 vImpCenter;
varying float vImpRadius;
varying vec3 vImpPos;
uniform mat4 projectionMatrix;
vec3 impViewPos;
vec3 impNormal;
`;

const FRAG_MAIN = /* glsl */`
{
	vec3 ro = isOrthographic ? vec3( vImpPos.xy, 0.0 ) : vec3( 0.0 );
	vec3 rd = isOrthographic ? vec3( 0.0, 0.0, - 1.0 ) : normalize( vImpPos );
	vec3 oc = ro - vImpCenter;
	float b = dot( rd, oc );
	float c = dot( oc, oc ) - vImpRadius * vImpRadius;
	float h = b * b - c;
	if ( h < 0.0 ) discard;
	vec3 hit = ro + rd * ( - b - sqrt( h ) );
	impNormal = ( hit - vImpCenter ) / vImpRadius;
	impViewPos = - hit;
	vec4 impClip = projectionMatrix * vec4( hit, 1.0 );
	gl_FragDepth = clamp( 0.5 * impClip.z / impClip.w + 0.5, 0.0, 1.0 );
}
`;

function patch(shader) {
  shader.vertexShader = shader.vertexShader
    .replace('void main() {', VERT_DECL + 'void main() {')
    .replace('#include <project_vertex>', VERT_PROJECT);
  // From here on the lighting (and the clipping plane) reads the sphere's view position instead of the quad's.
  shader.fragmentShader = shader.fragmentShader
    .replace('void main() {', FRAG_DECL + '#define vViewPosition impViewPos\n#define vClipPosition impViewPos\nvoid main() {\n' + FRAG_MAIN)
    .replace('#include <normal_fragment_begin>', '#include <normal_fragment_begin>\n\tnormal = impNormal;\n\tnonPerturbedNormal = impNormal;');
}

/** The impostor twin of a viewport material (kept in step with it: look, preset, flat). */
const twins = new WeakMap(); // viewport material -> its impostor copy
export function impostorMaterial(base) {
  let m = twins.get(base);
  if (!m) {
    m = base.clone();
    m.customProgramCacheKey = () => 'vibeview-impostor';
    m.userData = { baseVersion: -1 };
    twins.set(base, m);
  }
  if (m.userData.baseVersion !== base.version) {
    m.copy(base);
    m.onBeforeCompile = patch;
    m.userData = { baseVersion: base.version };
    m.needsUpdate = true;
  }
  return m;
}

/**
 * Turns the viewport's atom InstancedMesh into impostors (called from rebuild() after the atom mesh is made):
 * swaps its geometry and material and adds the AO proxy. `vp.impostorAO` holds the pair for aoToggle.
 */
export function applyImpostors(vp, baseMaterial) {
  vp.impostorAO = null;
  const mesh = vp.atomMesh;
  if (!mesh || !vp.molecule || !useImpostors(vp.options, vp.molecule.atoms.length)) return false;
  mesh.geometry = impostorGeometry();
  mesh.material = impostorMaterial(baseMaterial);
  // Keep the copy in step when the look changes without a rebuild (theme, material preset).
  mesh.onBeforeRender = () => {
    if (mesh.material.userData.baseVersion !== baseMaterial.version) impostorMaterial(baseMaterial);
  };
  const proxy = new THREE.InstancedMesh(proxyGeometry(), baseMaterial, Math.max(1, mesh.count));
  proxy.instanceMatrix = mesh.instanceMatrix; // shared: follows updateMatrices()
  proxy.count = mesh.count;
  proxy.frustumCulled = false;
  proxy.visible = false;
  proxy.userData.impostorProxy = true;
  vp.molGroup.add(proxy);
  vp.impostorAO = { mesh, proxy };
  return true;
}

/** AO visibility passes: `visible` false = the AO G-buffer is about to be drawn (show the proxy, hide the quads). */
export function aoToggle(vp, visible) {
  const p = vp.impostorAO;
  if (!p) return;
  p.mesh.visible = visible;
  p.proxy.visible = !visible;
}
