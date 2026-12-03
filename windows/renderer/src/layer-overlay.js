// Overlay layers in 3D (macOS MolRender/OverlayLayers.swift): each layer is a molecule drawn as ball and stick in its
// own group under viewport.layerGroup, with its own opacity and an optional single tint (null: element colours).
// Display only: layers are not picked or edited. Translucent layers draw after the opaque structure.
import * as THREE from 'three';
import { element } from './elements.js';

const tmpM = new THREE.Matrix4();
const tmpQ = new THREE.Quaternion();
const tmpS = new THREE.Vector3();
const tmpP = new THREE.Vector3();
const UP = new THREE.Vector3(0, 1, 0);

export class LayerOverlay {
  constructor(viewport) {
    this.vp = viewport;
    this.group = viewport.layerGroup;
    this.layers = [];
    this.nodes = new Map(); // layerId -> {group, key, mats}
  }

  /** Ball-and-stick radii from the view options (tube/wireframe keep their look; space filling and cartoon fall back
   *  to ball and stick, like macOS). */
  radii() {
    const o = this.vp.options;
    switch (o.style) {
      case 'tube': return { atom: () => o.tubeRadius, bond: o.tubeRadius };
      case 'wireframe': return { atom: () => 0.06, bond: 0.02 * o.wireWidth };
      default: return { atom: (z) => Math.max(o.atomScale * element(z).vdw, o.bondRadius * 1.15), bond: o.bondRadius };
    }
  }

  /** Replace the drawn layers. Each: {layerId, molecule, opacity, tint ('#rrggbb' | null), visible}. */
  setLayers(layers) {
    this.layers = layers || [];
    const keep = new Set();
    this.layers.forEach((l, k) => {
      keep.add(l.layerId);
      const key = this.geometryKey(l);
      let node = this.nodes.get(l.layerId);
      if (!node || !this.sameKey(node.key, key)) {
        if (node) this.dispose(node);
        node = this.build(l, key);
        this.nodes.set(l.layerId, node);
        this.group.add(node.group);
      }
      this.style(node, l, k);
    });
    for (const [id, node] of [...this.nodes]) if (!keep.has(id)) { this.dispose(node); this.nodes.delete(id); }
    this.updateBounds();
    this.vp.dirty = true;
  }

  /** Geometry depends on the coordinates, the tint, the style and hydrogen visibility (opacity/visibility do not). */
  geometryKey(l) {
    const o = this.vp.options;
    return [l.molecule, l.tint || 'element', o.style, o.atomScale, o.bondRadius, o.tubeRadius, o.wireWidth, o.showHydrogens, o.material];
  }

  sameKey(a, b) { return a.length === b.length && a.every((x, i) => x === b[i]); }

  build(l, key) {
    const mol = l.molecule;
    const o = this.vp.options;
    const R = this.radii();
    const show = (i) => o.showHydrogens || mol.atoms[i].z !== 1;
    const colorOf = (i) => (l.tint ? new THREE.Color(l.tint) : new THREE.Color(element(mol.atoms[i].z).color));
    const makeMat = () => {
      const m = o.material === 'flat' ? new THREE.MeshBasicMaterial({ color: 0xffffff }) : this.vp.material.clone();
      m.transparent = true;
      return m;
    };
    const group = new THREE.Group();
    group.userData.layer = true;
    const atomMat = makeMat(), bondMat = makeMat();
    const atoms = mol.atoms.map((a, i) => i).filter(show);
    const pos = mol.atoms.map((a) => new THREE.Vector3(a.pos[0], a.pos[1], a.pos[2]));
    if (atoms.length) {
      const mesh = new THREE.InstancedMesh(this.vp.sphereGeo, atomMat, atoms.length);
      atoms.forEach((i, k) => {
        const r = R.atom(mol.atoms[i].z);
        mesh.setMatrixAt(k, tmpM.compose(pos[i], tmpQ.identity(), tmpS.set(r, r, r)));
        mesh.setColorAt(k, colorOf(i));
      });
      mesh.frustumCulled = false;
      group.add(mesh);
    }
    // Bonds: two half cylinders coloured by their atoms (one colour when tinted).
    const segs = [];
    for (const b of mol.bonds) {
      if (!show(b.a) || !show(b.b) || !pos[b.a] || !pos[b.b]) continue;
      if (l.tint) segs.push([pos[b.a], pos[b.b], b.a]);
      else {
        const mid = pos[b.a].clone().add(pos[b.b]).multiplyScalar(0.5);
        segs.push([pos[b.a], mid, b.a], [mid, pos[b.b], b.b]);
      }
    }
    if (segs.length && R.bond > 0) {
      const mesh = new THREE.InstancedMesh(this.vp.cylGeo, bondMat, segs.length);
      segs.forEach(([p, q, ci], k) => {
        const d = tmpP.subVectors(q, p);
        const len = d.length();
        tmpQ.setFromUnitVectors(UP, d.normalize());
        const mid = p.clone().add(q).multiplyScalar(0.5);
        mesh.setMatrixAt(k, tmpM.compose(mid, tmpQ, tmpS.set(R.bond, len, R.bond)));
        mesh.setColorAt(k, colorOf(ci));
      });
      mesh.frustumCulled = false;
      group.add(mesh);
    }
    const box = new THREE.Box3();
    for (const i of atoms) box.expandByPoint(pos[i]);
    if (!box.isEmpty()) box.expandByScalar(0.6);
    return { group, key, mats: [atomMat, bondMat], box };
  }

  style(node, l, k) {
    const a = Math.max(0.02, Math.min(1, l.opacity ?? 0.55));
    node.group.visible = l.visible !== false;
    for (const m of node.mats) {
      m.opacity = a;
      m.transparent = a < 0.999;
      // Translucent layers don't write depth: near-identical layers (optimisation frames, conformers) would z-fight
      // with each other and speckle. They blend in layer order over the opaque structure, pulled slightly towards the
      // camera so a layer lying on the structure stays in front of it. Opaque layers write depth as usual.
      m.depthWrite = a >= 0.999;
      m.polygonOffset = true;
      m.polygonOffsetFactor = -1;
      m.polygonOffsetUnits = -4 * (k + 1);
      m.needsUpdate = true;
    }
    node.group.renderOrder = 10 + k;
    node.group.traverse((c) => { c.renderOrder = 10 + k; });
  }

  updateBounds() {
    const box = new THREE.Box3();
    for (const l of this.layers) {
      const n = this.nodes.get(l.layerId);
      if (n && l.visible !== false && !n.box.isEmpty()) box.union(n.box);
    }
    this.vp.layerBounds = box.isEmpty() ? null : box;
  }

  /** Rebuild every layer (view options such as style or hydrogens changed). */
  refresh() {
    let changed = false;
    for (const l of this.layers) {
      const n = this.nodes.get(l.layerId);
      if (n && !this.sameKey(n.key, this.geometryKey(l))) changed = true;
    }
    if (changed) this.setLayers(this.layers);
  }

  dispose(node) {
    this.group.remove(node.group);
    node.group.traverse((c) => { if (c.isInstancedMesh) c.dispose(); });
    for (const m of node.mats) m.dispose();
  }

  clear() { this.setLayers([]); }
}
