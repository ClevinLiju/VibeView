// Defaults for result pictures (Settings ▸ Results; macOS Results/ResultDefaults.swift): orbital isovalue and look,
// density isovalues, the molecular surface and MD playback, including the memory limit for trajectory frames.
//
// Stored in app.settings.resultDefaults (only values the user changed; the rest come from RESULT_FACTORY). The orbital
// look (colours, display mode, opacity, grid quality, isovalue) stays in app.settings.orbitalLook, which the Orbitals
// tab also edits, so `resultDefaults(app)` reads orbital values from there.
//
//   const rd = resultDefaults(app);
//   rd.totalIso, rd.spinIso, rd.espIso, rd.excitedIso, rd.ntoIso   densities (a.u.)
//   rd.orbitalIsovalue, rd.orbitalLook                       orbitals
//   rd.surface = {kind, colouring, mode, opacity, probe}     molecular surface
//   rd.mdWhole, rd.mdAlign, rd.mdSpeed, rd.mdBudgetMB        MD (mdBudgetMB 0 = no limit); mdBudgetBytes(app)
//   rd.mdVSync, rd.mdMaxSpeed                                MD playback timed to the display / as fast as possible
//
// Changes emit app.emit('result-defaults', resultDefaults(app)).

export const ORBITAL_LOOK_FACTORY = Object.freeze({
  occupied: { positive: '#d8343a', negative: '#2f66d6' },
  virtual: { positive: '#3aa860', negative: '#e3b52a' },
  mode: 'transparent', opacity: 0.62, quality: 'normal', isovalue: 0.03,
  // Glass: one hue per kind, drawn as a pale + lobe and a dark − lobe (orbital-look.js).
  glassOccupied: '#4d73d1', glassVirtual: '#945cd1', glassOpacity: 0.6,
  enclosed: null,      // share of the orbital's density the lobes hold (0.3–0.98) instead of the isovalue
});

export const SURFACE_FACTORY = Object.freeze({ kind: 'ses', colouring: 'element', mode: 'solid', opacity: 0.55, probe: 1.4 });

export const RESULT_FACTORY = Object.freeze({
  totalIso: 0.02,      // electron density
  spinIso: 0.004,      // spin density
  espIso: 0.002,       // electron density coloured by the electrostatic potential
  excitedIso: 0.002,   // difference, hole and electron densities
  ntoIso: 0.04,        // natural transition orbitals
  surface: SURFACE_FACTORY,
  mdWhole: true,       // keep molecules whole across periodic boundaries
  mdAlign: false,      // remove drift (superpose on the first frame)
  mdSpeed: 15,         // frames per second (1–MD_MAX_RATE)
  mdVSync: true,       // playback timed to the display refresh (macOS ee0434b)
  mdMaxSpeed: false,   // as fast as possible instead of mdSpeed
  mdBudgetMB: 1024,    // memory for trajectory frames; 0 = no limit (every frame)
});

/** Choices offered on the Settings page (macOS PreferencesView). */
export const MD_SPEEDS = [5, 15, 30, 60, 120, 240];
/** Highest playback rate on the speed slider and for `traj speed` (macOS ResultDefaults.mdMaxRate). */
export const MD_MAX_RATE = 240;
export const MD_BUDGETS = [[512, '512 MB'], [1024, '1 GB'], [2048, '2 GB'], [4096, '4 GB'], [8192, '8 GB'], [0, 'No limit (every frame)']];
export const SURFACE_KINDS = [['vdw', 'Van der Waals'], ['sas', 'Solvent accessible'], ['ses', 'Solvent excluded']];
export const SURFACE_COLOURINGS = [['uniform', 'Single colour'], ['element', 'Element'], ['chain', 'Chain / molecule'], ['hydrophobicity', 'Hydrophobicity'], ['charge', 'Electrostatics (charges)']];
export const SURFACE_MODES = [['solid', 'Solid'], ['transparent', 'Transparent'], ['wireframe', 'Mesh'], ['points', 'Dots']];
export const GRID_QUALITIES = [['draft', 'Draft', 0.25], ['normal', 'Normal', 0.15], ['high', 'High', 0.10], ['ultra', 'Ultra', 0.07]];
export const ORBITAL_MODES = [['solid', 'Solid'], ['transparent', 'Transparent'], ['glass', 'Glass'], ['wireframe', 'Wireframe'], ['points', 'Points']];

const num = (v, fallback) => (Number.isFinite(Number(v)) && Number(v) > 0 ? Number(v) : fallback);

/** Every result default, merged over the factory values. */
export function resultDefaults(app) {
  const s = app?.settings?.resultDefaults || {};
  const f = RESULT_FACTORY;
  const look = app?.settings?.orbitalLook || ORBITAL_LOOK_FACTORY;
  const budget = Number(s.mdBudgetMB);
  return {
    orbitalIsovalue: num(look.isovalue, ORBITAL_LOOK_FACTORY.isovalue),
    orbitalLook: look,
    totalIso: num(s.totalIso, f.totalIso),
    spinIso: num(s.spinIso, f.spinIso),
    espIso: num(s.espIso, f.espIso),
    excitedIso: num(s.excitedIso, f.excitedIso),
    ntoIso: num(s.ntoIso, f.ntoIso),
    surface: { ...SURFACE_FACTORY, ...(s.surface && typeof s.surface === 'object' ? s.surface : {}) },
    mdWhole: typeof s.mdWhole === 'boolean' ? s.mdWhole : f.mdWhole,
    mdAlign: typeof s.mdAlign === 'boolean' ? s.mdAlign : f.mdAlign,
    mdSpeed: num(s.mdSpeed, f.mdSpeed),
    mdVSync: typeof s.mdVSync === 'boolean' ? s.mdVSync : f.mdVSync,
    mdMaxSpeed: typeof s.mdMaxSpeed === 'boolean' ? s.mdMaxSpeed : f.mdMaxSpeed,
    mdBudgetMB: Number.isFinite(budget) && budget >= 0 && s.mdBudgetMB != null ? budget : f.mdBudgetMB,
  };
}

/** Bytes allowed for trajectory frames (above it every n-th frame is kept); null = no limit. */
export function mdBudgetBytes(app) {
  const mb = resultDefaults(app).mdBudgetMB;
  return mb > 0 ? mb * 1024 * 1024 : null;
}

/** Sets one default (a key of RESULT_FACTORY; `surface` takes a partial object) and saves. */
export function setResultDefault(app, key, value) {
  const s = (app.settings.resultDefaults ||= {});
  if (key === 'surface') s.surface = { ...resultDefaults(app).surface, ...value };
  else if (key === 'orbitalIsovalue') app.settings.orbitalLook.isovalue = Number(value);
  else s[key] = value;
  app.saveSettingsSoon?.();
  app.emit?.('result-defaults', resultDefaults(app));
}

/** Everything on Settings ▸ Results back to how VibeView ships (the orbital look too; the "wide" layout stays). */
export function resetResultDefaults(app) {
  app.settings.resultDefaults = {};
  // In place: the Orbitals tab holds on to this object.
  Object.assign((app.settings.orbitalLook ||= {}), structuredClone({ ...ORBITAL_LOOK_FACTORY }));
  app.saveSettingsSoon?.();
  app.emit?.('result-defaults', resultDefaults(app));
}
