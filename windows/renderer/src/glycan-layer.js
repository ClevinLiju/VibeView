// 3D-SNFG glycan symbols on the protein cartoon (macOS 6dae04d MolRender/GlycanLayer.swift).
//
// One shape per monosaccharide at its ring centre, oriented by the ring (local y along the ring normal, x towards C1),
// in its SNFG colour (Symbol Nomenclature for Glycans: blue cube GlcNAc, green sphere Man, yellow sphere Gal, red cone
// Fuc, purple diamond Neu5Ac…), with grey sticks for the glycosidic links. The engine finds the sugars and their rings
// (analysis.secondaryStructure → `glycans`, MolAnalysis/GlycanSymbols.swift); CartoonLayer.build adds the group while
// the cartoon is shown and option `glycanSymbols` (Display ▸ Proteins ▸ Sugar symbols) is on. New displayed positions
// (trajectory frames) move each symbol with its residue's atoms.
import * as THREE from 'three';

const SIZE = 1.7; // Å, about a ring across

const geometryCache = new Map();
function shapeGeometry(shape) {
  if (geometryCache.has(shape)) return geometryCache.get(shape);
  const h = SIZE;
  let g;
  const flat = (outline, depth, bevel) => {
    // Extruded outline laid in the ring plane (local xz), centred, thickness along y (the ring normal).
    const s = new THREE.Shape();
    outline.forEach(([x, y], k) => (k ? s.lineTo(x, y) : s.moveTo(x, y)));
    s.closePath();
    const e = new THREE.ExtrudeGeometry(s, { depth, bevelEnabled: bevel > 0, bevelSize: bevel, bevelThickness: bevel, bevelSegments: 2 });
    e.translate(0, 0, -depth / 2);
    e.rotateX(-Math.PI / 2);
    return e;
  };
  switch (shape) {
    case 'cube': g = new THREE.BoxGeometry(h, h, h); break;
    case 'cone': g = new THREE.ConeGeometry(h * 0.6, h * 1.1, 24); break; // SNFG triangle
    case 'diamond': g = flat([[0, h * 0.7], [h * 0.7, 0], [0, -h * 0.7], [-h * 0.7, 0]], h * 0.55, h * 0.04); break;
    case 'star': {
      const pts = [];
      for (let k = 0; k < 10; k++) {
        const r = k % 2 === 0 ? h * 0.75 : h * 0.32, a = Math.PI / 2 + (k * Math.PI) / 5;
        pts.push([r * Math.cos(a), r * Math.sin(a)]);
      }
      g = flat(pts, h * 0.4, 0);
      break;
    }
    default: g = new THREE.SphereGeometry(h * 0.55, 32, 20);
  }
  g.computeVertexNormals();
  geometryCache.set(shape, g);
  return g;
}

const linkGeometry = new THREE.CylinderGeometry(0.18, 0.18, 1, 16);

function centroid(atoms, P, out) {
  out.set(0, 0, 0);
  let n = 0;
  for (const i of atoms) { const p = P[i]; if (p) { out.add(p); n++; } }
  return n ? out.multiplyScalar(1 / n) : null;
}

/** Builds the symbols. `glycans`: {residues: [{shape, color, center, normal, axis, atoms}], links}; `base`: the atoms' material. */
export class GlycanSymbols {
  constructor(glycans, positions, base, flatMaterial) {
    this.group = new THREE.Group();
    this.group.name = 'glycans';
    this.items = []; // {node, atoms, offset (centre − atom centroid at build time)}
    this.links = []; // {node, a, b}
    this.materials = [];
    const material = (rgb) => {
      const c = new THREE.Color().setRGB(rgb[0], rgb[1], rgb[2], THREE.SRGBColorSpace);
      let m;
      if (flatMaterial) m = new THREE.MeshBasicMaterial({ color: c });
      else { m = base.clone(); m.vertexColors = false; m.color?.set(c); }
      this.materials.push(m);
      return m;
    };
    const tmp = new THREE.Vector3();
    for (const r of glycans.residues || []) {
      const node = new THREE.Mesh(shapeGeometry(r.shape), material(r.color));
      const x = new THREE.Vector3(...r.axis), y = new THREE.Vector3(...r.normal), z = new THREE.Vector3().crossVectors(x, y).normalize();
      const center = new THREE.Vector3(...r.center);
      node.matrixAutoUpdate = false;
      node.matrix.makeBasis(x, y, z).setPosition(center);
      node.userData.glycan = `${r.chain}${r.seq}:${r.name}`;
      this.group.add(node);
      const c = centroid(r.atoms, positions, tmp);
      this.items.push({ node, atoms: r.atoms, offset: c ? center.clone().sub(c) : new THREE.Vector3() });
    }
    const grey = material([0.62, 0.62, 0.64]);
    for (const [a, b] of glycans.links || []) {
      if (!this.items[a] || !this.items[b]) continue;
      const node = new THREE.Mesh(linkGeometry, grey);
      node.matrixAutoUpdate = false;
      this.group.add(node);
      this.links.push({ node, a, b });
    }
    this.placeLinks();
  }

  placeLinks() {
    const up = new THREE.Vector3(0, 1, 0), p = new THREE.Vector3(), q = new THREE.Vector3(), d = new THREE.Vector3(), quat = new THREE.Quaternion();
    for (const l of this.links) {
      p.setFromMatrixPosition(this.items[l.a].node.matrix);
      q.setFromMatrixPosition(this.items[l.b].node.matrix);
      d.subVectors(q, p);
      const len = d.length();
      l.node.visible = len > 1e-3;
      if (!l.node.visible) continue;
      quat.setFromUnitVectors(up, d.multiplyScalar(1 / len));
      l.node.matrix.compose(p.add(q).multiplyScalar(0.5), quat, new THREE.Vector3(1, len, 1));
    }
  }

  /** New displayed positions: each symbol follows its residue's atoms (orientation as built). */
  sync(positions) {
    const c = new THREE.Vector3();
    for (const it of this.items) {
      if (!centroid(it.atoms, positions, c)) continue;
      it.node.matrix.setPosition(c.add(it.offset));
    }
    this.placeLinks();
  }

  dispose() {
    this.group.parent?.remove(this.group);
    for (const m of this.materials) m.dispose();
    this.materials = [];
  }
}
