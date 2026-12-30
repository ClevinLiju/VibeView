// ⋯ Display popover (macOS fd5a9b1 / 930de47, Window/DisplayPopover.swift), opened from the display pill's ⋯ button
// (viewport-pills.js calls app.openDisplayPopover; menu command 'view.display'). Look: scene, background, material,
// labels, atom colours, atom size, bond thickness, bond orders, aromatic bonds, two-colour bonds; Proteins (cartoon only); Effects: each effect as a switch with its sliders below while
// it is on (ambient occlusion strength and radius, shadows, depth cueing strength and start, depth blur strength,
// outline width and colour), orthographic, Reset Look; Guides: axes, scale bar, hydrogen bonds.
//
// Every control edits the viewport options live; the app saves them (settings.view) as the defaults for new windows
// and sessions carry them (renderOptions). This module owns the popover's contents; the pill owns where it sits.
import { h, clear, select, segmented, liveInput } from './dom.js';
import { LOOK_DEFAULTS, LOOK_RANGES, isDefaultLook } from './look-settings.js';
import { CARTOON_COLORS, CARTOON_ASSEMBLY, cartoonColourMode, residueBFactors } from './cartoon.js';
import { PLDDT_BANDS, bFactorColour } from './colour-palette.js';
import { sliderValueField } from './slider-value.js';

/** What may be typed beside a slider that allows more than it spans (macOS DisplayPopover). */
const TYPED_RANGES = { atomScale: [0.05, 1], bondRadius: [0.02, 0.6] };

/** Reset Look: sizes, effect strengths, shadows, outline and depth blur back to their defaults (AO and fog switches keep theirs). */
export function resetLook(app) { app.viewport.setOptions({ ...LOOK_DEFAULTS }); }

/** The popover body; `refresh()` re-reads the options (the popover calls it on every 'options' event). */
export function buildDisplayControls(app) {
  const vp = app.viewport;
  const o = () => vp.options;
  const set = (patch) => vp.setOptions(patch);
  const refreshers = [];

  // A grouped row: label at the left, the control at the right (macOS Form .grouped).
  const row = (label, controls, { sub = false, title = '', cls = '' } = {}) =>
    h('div.dp-row' + (sub ? '.sub' : '') + cls, { title }, h('label.dp-label', {}, label), h('div.dp-ctl', {}, ...[].concat(controls)));
  const slider = (label, key, { digits = 2, unit = '', title = '', sub = false } = {}) => {
    const [min, max] = LOOK_RANGES[key];
    // One update per frame while dragging (atom size and bond thickness rebuild the scene).
    const input = liveInput(h('input', { type: 'range', min, max, step: (max - min) / 200, value: o()[key] ?? LOOK_DEFAULTS[key] }),
      (v) => set({ [key]: Number(v) }), { preview: () => tip() });
    // The number beside the slider can be typed; atom size and bond thickness accept more than the slider spans (macOS).
    const [lo, hi] = TYPED_RANGES[key] || [min, max];
    const field = sliderValueField({ value: o()[key] ?? LOOK_DEFAULTS[key], min: lo, max: hi, digits, label, commit: (v) => set({ [key]: v }) });
    const tip = () => { input.title = `${Number(input.value).toFixed(digits)}${unit}`; };
    input.addEventListener('input', () => field.show(Number(input.value)));
    input.dataset.lookKey = key;
    refreshers.push(() => {
      const v = o()[key] ?? LOOK_DEFAULTS[key];
      if (document.activeElement !== input) input.value = v;
      field.show(v); tip();
    });
    return row(label, [input, field], { sub, title, cls: '.slider' });
  };
  const toggle = (label, key, title, subRows = [], { invert = false } = {}) => {
    const get = () => (invert ? !o()[key] : !!o()[key]);
    const box = h('input.vv-switch', { type: 'checkbox', checked: get(), 'aria-label': label, onchange: () => set({ [key]: invert ? !box.checked : box.checked }) });
    box.dataset.key = key;
    const sync = () => { box.checked = get(); for (const r of subRows) r.hidden = !get(); };
    refreshers.push(sync); sync();
    return [row(label, box, { title }), ...subRows];
  };
  const picker = (label, options, key, fallback, { title = '', onPick } = {}) => {
    const s = select(options, o()[key] ?? fallback, (v) => (onPick ? onPick(v) : set({ [key]: v })));
    s.classList.add('dp-pop');
    refreshers.push(() => { s.value = o()[key] ?? fallback; });
    return row(label, s, { title });
  };
  const opts = (pairs) => pairs.map(([value, label]) => ({ value, label }));
  const section = (title, ...rows) => h('div.dp-section', {}, h('h4', {}, title), h('div.dp-group', {}, ...rows));

  // Look
  // Dragging in the colour picker only repaints the view's CSS background (what the scene is drawn over); the option,
  // which also re-tints fog and outlines and is saved, follows when the drag pauses or the picker closes.
  const bg = liveInput(h('input.dp-well', { type: 'color', title: 'Viewer background colour (kept for new windows)' }),
    (v) => set({ background: v }), { preview: (v) => { if (vp.container) vp.container.style.background = v; }, settle: 150 });
  const bgTheme = h('button.btn.small', { title: 'Use the scene colour again', onclick: () => set({ background: null }) }, 'Reset');
  refreshers.push(() => { if (document.activeElement !== bg) bg.value = o().background || vp.backgroundHex?.() || '#eef0f4'; bgTheme.hidden = !o().background; });
  const aromaticRow = picker('Aromatic bonds', opts([['kekule', 'Kekulé'], ['dashed', 'Dashed'], ['circle', 'Ring'], ['circleDashed', 'Ring + dashes']]), 'aromaticStyle', 'kekule');
  refreshers.push(() => { aromaticRow.hidden = !o().showBondOrders; });
  const uniform = liveInput(h('input.dp-well', { type: 'color', title: 'Colour of every atom' }), (v) => set({ uniformColor: v }), { settle: 120 });   // rebuilds the atoms
  const uniformRow = row('Colour', uniform, { sub: true });
  refreshers.push(() => { if (document.activeElement !== uniform) uniform.value = o().uniformColor || '#909090'; uniformRow.hidden = o().colorScheme !== 'uniform'; });
  const look = section('Look',
    picker('Scene', opts([['auto', 'Auto'], ['light', 'Light'], ['dark', 'Dark'], ['black', 'Black'], ['white', 'White']]), 'theme', 'light',
      { title: 'Viewer colours (Auto follows the interface theme)', onPick: (v) => set({ theme: v, background: null }) }),
    row('Background', [bgTheme, bg]),
    picker('Material', opts([['glossy', 'Glossy'], ['satin', 'Satin'], ['matte', 'Matte'], ['metallic', 'Metallic'], ['flat', 'Flat']]), 'material', 'glossy'),
    picker('Labels', opts([['none', 'None'], ['element', 'Element'], ['index', 'Index'], ['elementIndex', 'Element + index'], ['charge', 'Partial charge'], ['custom', 'Atom label']]), 'labelMode', 'none'),
    picker('Atom colours', opts([['element', 'By element'], ['charge', 'By charge'], ['uniform', 'Single colour']]), 'colorScheme', 'element'),
    uniformRow,
    slider('Atom size', 'atomScale'),
    slider('Bond thickness', 'bondRadius', { unit: ' Å' }),
    ...toggle('Bond orders', 'showBondOrders', 'Draw double, triple and aromatic bonds'),
    aromaticRow,
    ...toggle('Two-colour bonds', 'splitBondColors', 'Each half of a bond in its atom\'s colour'));

  // Proteins (cartoon only)
  // What the B-factor and confidence colours mean, or that the file has no such values.
  const key = h('div.dp-row.dp-key');
  refreshers.push(() => {
    const data = vp.cartoon?.data, wanted = o().cartoonColoring;
    const values = residueBFactors(data), mode = data ? cartoonColourMode(data, o(), vp.cartoon.drawn) : null;
    clear(key);
    if (data && !values && (wanted === 'bfactor' || wanted === 'plddt')) key.append('This file has no B-factors: the automatic colours are shown.');
    else if (mode === 'plddt') key.append(...PLDDT_BANDS.map((b) => h('span.dp-band', {}, h('i', { style: { background: '#' + b.colour.toString(16).padStart(6, '0') } }), b.label)));
    else if (mode === 'bfactor') {
      const stops = [0, 0.5, 1].map((t) => '#' + bFactorColour(t, o()).getHexString());
      key.append(values.lo.toFixed(0), h('i.dp-ramp', { style: { background: `linear-gradient(to right, ${stops.join(', ')})` } }), `${values.hi.toFixed(0)} Å²`);
    }
    key.hidden = !key.childNodes.length;
  });
  const proteins = section('Proteins, DNA and RNA',
    picker('Cartoon colours', CARTOON_COLORS, 'cartoonColoring', 'auto', { title: 'Auto: one colour per chain, a rainbow for a single chain, the confidence for predicted models' }), key,
    picker('Show', CARTOON_ASSEMBLY, 'cartoonAssembly', 'assembly', {
      title: 'PDB files: the biological assembly (REMARK 350, as on rcsb.org) or every chain of the file (asymmetric unit)',
      onPick: (v) => { set({ cartoonAssembly: v }); vp.fit(); },
    }),
    ...toggle('Show water', 'cartoonHidesWater', 'Cartoon: water oxygens as small blue spheres', [], { invert: true }),
    ...toggle('Sugar symbols', 'glycanSymbols', 'Cartoon: sugars as 3D-SNFG symbols (blue cube GlcNAc, green sphere Man, yellow sphere Gal, red cone Fuc, purple diamond Neu5Ac…) at their ring centres'));
  refreshers.push(() => { proteins.hidden = o().style !== 'cartoon'; });

  // Effects
  const colour = liveInput(h('input.dp-well', { type: 'color', value: o().outlineColor || '#111111', title: 'Outline colour' }), (v) => set({ outlineColor: v }));
  const auto = h('button.btn.small', { title: 'Near black, matched to the background', onclick: () => set({ outlineColor: null }) }, 'Auto');
  const colourRow = row('Colour', [auto, colour], { sub: true });
  refreshers.push(() => { if (document.activeElement !== colour && o().outlineColor) colour.value = o().outlineColor; auto.hidden = !o().outlineColor; });
  const ortho = h('input.vv-switch', { type: 'checkbox', 'aria-label': 'Orthographic', onchange: () => set({ projection: ortho.checked ? 'orthographic' : 'perspective' }) });
  refreshers.push(() => { ortho.checked = o().projection === 'orthographic'; });
  const reset = h('button.btn.small', { title: 'Atom size, bond thickness, effect strengths, shadows, outline and depth blur back to their defaults', onclick: () => resetLook(app) }, 'Reset Look');
  refreshers.push(() => { reset.disabled = isDefaultLook(o()); });
  const effects = section('Effects',
    ...toggle('Ambient occlusion', 'ambientOcclusion', 'Darken crevices (screen-space)', [
      slider('Strength', 'ambientOcclusionIntensity', { sub: true }),
      slider('Radius', 'ambientOcclusionRadius', { sub: true, unit: ' Å', title: 'How far (Å) crevices reach' }),
    ]),
    ...toggle('Shadows', 'shadows', 'Atoms shadow each other (key light)'),
    ...toggle('Depth cueing (fog)', 'depthCueing', 'Fade the back of the structure into the background', [
      slider('Strength', 'fogStrength', { sub: true, title: 'How fully the back of the molecule fades' }),
      slider('Start', 'fogPosition', { sub: true, title: 'Where the fog begins: front of the molecule … back' }),
    ]),
    ...toggle('Depth blur', 'depthOfField', 'Blur what is in front of and behind the rotation centre', [
      slider('Strength', 'depthBlurStrength', { sub: true, title: 'Atoms in front of and behind the rotation centre blur' }),
    ]),
    ...toggle('Outline', 'outline', 'Dark silhouette lines around atoms and bonds', [
      slider('Width', 'outlineWidth', { sub: true, digits: 1, unit: ' pt' }),
      colourRow,
    ]),
    row('Orthographic', ortho, { title: 'Orthographic projection (Ctrl+Shift+O)' }),
    h('div.dp-row.dp-end', {}, reset));

  // Clipping plane (clip-plane.js): belongs to the view, not to the saved options.
  const clip = vp.clip;
  const clipOn = h('input.vv-switch', { type: 'checkbox', 'aria-label': 'Clipping plane', onchange: () => { clip.set({ on: clipOn.checked }); root.refresh(); } });
  const clipAxis = segmented([{ value: 'view', label: 'View', title: 'The plane faces you and turns with the view' }, ...['x', 'y', 'z'].map((a) => ({ value: a, label: a.toUpperCase(), title: `Across the ${a.toUpperCase()} axis` }))], clip.axis, (v) => clip.set({ axis: v }), 'dp-seg');
  const clipAt = liveInput(h('input', { type: 'range', min: -1, max: 1, step: 0.05, value: 0, 'aria-label': 'Position of the clipping plane' }), (v) => clip.set({ position: Number(v) }));
  const clipField = sliderValueField({ value: 0, min: -1000, max: 1000, digits: 1, suffix: 'Å', label: 'Position', width: 62, commit: (v) => { clip.set({ position: v }); root.refresh(); } });
  clipAt.addEventListener('input', () => clipField.show(Number(clipAt.value)));
  const clipFlip = h('button.btn.small', { title: 'Cut away the other side', onclick: () => clip.set({ flip: !clip.flip }) }, 'Flip');
  const clipRows = [row('Direction', [clipAxis, clipFlip], { sub: true }), row('Position', [clipAt, clipField], { sub: true, title: 'Å from the middle of the structure', cls: '.slider' })];
  refreshers.push(() => {
    clip.measure();
    clipOn.checked = clip.on; clipAxis.setValue(clip.axis);
    clipAt.min = -clip.reach; clipAt.max = clip.reach;
    if (document.activeElement !== clipAt) clipAt.value = clip.position;
    clipField.show(clip.position);
    for (const r of clipRows) r.hidden = !clip.on;
  });
  const clipping = section('Clipping', row('Clipping plane', clipOn, { title: 'Cut away one side of the structure and its surfaces to look inside. Pictures show it too' }), ...clipRows);

  // Guides
  const unit = segmented(['Å', 'nm', 'pm', 'bohr'].map((u) => ({ value: u, label: u })), o().scaleBarUnit || 'Å', (v) => set({ scaleBarUnit: v }), 'dp-seg');
  const unitRow = row('Unit', unit, { sub: true });
  refreshers.push(() => { unit.setValue(o().scaleBarUnit || 'Å'); });
  const guides = section('Guides',
    ...toggle('Axes', 'showAxes'),
    ...toggle('Scale bar', 'showScaleBar', 'Length bar at the bottom right of the view', [unitRow]),
    ...toggle('Hydrogen bonds', 'showHydrogenBonds', 'Dashed lines for X–H···Y contacts (H···Y up to 2.5 Å)'));

  const root = h('div.dp-body', {}, look, proteins, effects, clipping, guides);
  root.refresh = () => { for (const f of refreshers) f(); };
  root.refresh();
  return root;
}

/** Installs app.openDisplayPopover(anchor) for the display pill's ⋯ button (toggles the popover below the pill). */
export function installDisplayPopover(app) {
  let pop = null;
  const close = () => {
    if (!pop) return;
    pop.remove(); pop = null;
    document.removeEventListener('mousedown', outside, true);
    document.removeEventListener('keydown', onKey, true);
    anchorBtn?.classList.remove('on');
  };
  let anchorBtn = null;
  const outside = (e) => { if (pop && !pop.contains(e.target) && !anchorBtn?.contains(e.target)) close(); };
  const onKey = (e) => { if (e.key === 'Escape') { e.stopPropagation(); close(); } };
  app.on('options', () => pop?.body.refresh());
  app.viewport.on('clip', () => pop?.body.refresh());
  app.openDisplayPopover = (anchor) => {
    if (pop) { close(); return; }
    anchor ||= document.querySelector('.display-pill .pill-btn[title="Every display setting"]');
    anchorBtn = anchor;
    const body = buildDisplayControls(app);
    pop = h('div.display-pop', { role: 'dialog', 'aria-label': 'Display' }, h('div.dp-title', {}, 'Display'), body);
    pop.body = body;
    const pill = anchor?.closest('.vp-pill') || document.querySelector('.display-pill');
    const host = pill?.offsetParent || document.querySelector('#viewport-wrap') || document.body;
    host.append(pop);
    // Below the pill, at its left edge (the pill decides where it sits).
    const hr = host.getBoundingClientRect(), pr = pill?.offsetParent ? pill.getBoundingClientRect() : null;
    const top = pr ? pr.bottom - hr.top + 6 : 48;
    const left = pr ? pr.left - hr.left : 10;
    Object.assign(pop.style, { top: top + 'px', left: left + 'px', maxHeight: `${Math.max(160, hr.height - top - 10)}px` });
    anchor?.classList.add('on');
    document.addEventListener('mousedown', outside, true);
    document.addEventListener('keydown', onKey, true);
  };
  app.closeDisplayPopover = close;
  // Menu command 'view.display' (View ▸ Display Settings…) opens or closes the popover; everything else goes on as before.
  const command = app.command.bind(app);
  app.command = (id, arg) => (id === 'view.display' ? app.openDisplayPopover() : command(id, arg));
}
