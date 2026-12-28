// The text and CSV of a supporting-information export, made from plain entries (supporting-info.js collects them). No DOM
// or engine here, so it is tested in Node.
//
// entry: { name, formula, charge, multiplicity, level, program, solvation, energy, zpe, enthalpy, gibbs (Eh or null),
//   frequencies: count of modes, imaginary: [cm⁻¹, negative], atoms: [{symbol, pos}], missing: [str], notes: [str] }
// options: { temperature, pressure, standard: 'gas'|'1M', frequencyScale, quasiRRHO }

const eh = (v) => (v == null ? 'not available' : v.toFixed(6));
const pad = (s, n) => String(s).padEnd(n);

/** The conditions of the thermochemistry in words. */
export function conditions(o) {
  return [`T = ${o.temperature} K`, o.standard === '1M' ? 'standard state 1 mol/L (ideal gas)' : `ideal gas at ${o.pressure} atm`,
    o.frequencyScale === 1 ? 'unscaled frequencies' : `frequencies scaled by ${o.frequencyScale}`,
    o.quasiRRHO ? 'quasi-RRHO vibrational entropies (Grimme)' : 'rigid rotor, harmonic oscillator'].join('; ');
}

export function supportingText(entries, options) {
  const out = ['SUPPORTING INFORMATION: COMPUTED STRUCTURES', ''];
  if (entries.some((e) => e.zpe != null || e.enthalpy != null || e.gibbs != null)) out.push(`Thermochemistry: ${conditions(options)}.`);
  out.push('Energies in Hartree, coordinates in Å, frequencies in cm⁻¹ (imaginary ones unscaled).');
  const levels = new Set(entries.map((e) => e.level).filter(Boolean));
  if (levels.size > 1) out.push('Note: the structures were computed at different levels of theory. Their energies can’t be compared with each other.');
  const incomplete = entries.filter((e) => e.missing.length);
  if (incomplete.length) out.push('', 'Missing values:', ...incomplete.map((e) => `  ${e.name}: ${e.missing.join('; ')}`));
  out.push('');
  entries.forEach((e, i) => {
    const head = `${i + 1}. ${e.name}`;
    const row = (k, v) => out.push(`${pad(k, 26)}${v}`);
    out.push(head, '-'.repeat(Math.min(80, head.length)));
    row('Formula', e.formula || 'not available');
    row('Charge, multiplicity', `${e.charge ?? 'not available'}, ${e.multiplicity ?? 'not available'}`);
    row('Level of theory', e.level || 'not available');
    if (e.solvation) row('Solvation', e.solvation);
    if (e.program) row('Program', e.program);
    row('E (electronic)', eh(e.energy));
    row('ZPE', eh(e.zpe));
    row(`H (${options.temperature} K)`, eh(e.enthalpy));
    row(`G (${options.temperature} K)`, eh(e.gibbs));
    row('Imaginary frequencies', !e.frequencies ? 'not available' : e.imaginary.length ? `${e.imaginary.length} (${e.imaginary.map((v) => `${Math.abs(v).toFixed(1)}i`).join(', ')})` : '0');
    for (const n of e.notes) row('Note', n);
    out.push('', `Cartesian coordinates (${e.atoms.length} atom${e.atoms.length === 1 ? '' : 's'})`);
    for (const a of e.atoms) out.push(`${pad(a.symbol, 3)}${a.pos.map((v) => v.toFixed(6).padStart(14)).join('')}`);
    out.push('');
  });
  return out.join('\r\n');
}

const cell = (v) => { const s = v == null ? '' : String(v); return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
export function supportingCSV(entries, options) {
  const head = ['Name', 'Formula', 'Charge', 'Multiplicity', 'Level of theory', 'Solvation', 'Program', 'E (Eh)', 'ZPE (Eh)', 'H (Eh)', 'G (Eh)',
    'Imaginary frequencies', 'Imaginary (cm-1)', 'T (K)', 'Standard state', 'Frequency scale', 'Entropy', 'Missing', 'Notes'];
  const num = (v) => (v == null ? '' : v.toFixed(8));
  const rows = entries.map((e) => {
    const thermo = e.zpe != null || e.enthalpy != null || e.gibbs != null;
    return [e.name, e.formula, e.charge, e.multiplicity, e.level, e.solvation, e.program, num(e.energy), num(e.zpe), num(e.enthalpy), num(e.gibbs),
      e.frequencies ? e.imaginary.length : '', e.imaginary.map((v) => v.toFixed(1)).join(' '),
      ...(thermo ? [options.temperature, options.standard === '1M' ? '1 mol/L' : `${options.pressure} atm`, options.frequencyScale, options.quasiRRHO ? 'quasi-RRHO' : 'RRHO'] : ['', '', '', '']),
      e.missing.join('; '), e.notes.join('; ')];
  });
  return '\uFEFF' + [head, ...rows].map((r) => r.map(cell).join(',')).join('\r\n') + '\r\n';
}

/**
 * One entry from the engine's answers: summary, `result` (doc.result), `thermo` (analysis.thermo or null), `modes`
 * (analysis.modes or null), `molecule` (the geometry when there are no modes), `edited`: that geometry was changed since.
 */
export function supportingEntry({ name, summary, result, thermo, modes, molecule, edited = false }) {
  const missing = [], notes = [];
  const value = (label) => thermo?.rows?.find((r) => r.label.startsWith(label))?.hartree ?? null;
  const rowOf = (label) => result?.info?.rows?.find((r) => r.label === label)?.value ?? null;
  const list = modes?.modes || [];
  const energies = result?.energies || [];
  const final = result?.finalEnergy ?? (energies.length ? energies[energies.length - 1] : null);
  // E of the frequency calculation, so that E, ZPE, H and G belong together.
  const energy = value('Electronic energy') ?? final;
  const geometry = modes?.geometry || molecule;
  const e = {
    name, formula: summary.formula, charge: geometry?.charge ?? summary.charge ?? null, multiplicity: geometry?.multiplicity ?? summary.multiplicity ?? null,
    level: result?.info?.levelOfTheory || summary.levelOfTheory || null, solvation: rowOf('Solvation'), program: rowOf('Program') || result?.program || null,
    energy, zpe: value('Zero-point energy'), enthalpy: value('Enthalpy'), gibbs: value('Gibbs free energy'),
    frequencies: list.length, imaginary: list.map((m) => m.frequency).filter((f) => f < 0).sort((a, b) => a - b),
    atoms: (geometry?.atoms || []).map((a) => ({ symbol: a.symbol, pos: a.pos })), missing, notes,
  };
  if (!e.level) missing.push('level of theory (not found in the file)');
  if (energy == null) missing.push('electronic energy (not found in the file)');
  if (!list.length) missing.push('ZPE, H, G and imaginary frequencies (no frequency calculation in the file)');
  else {
    const gone = [['ZPE', e.zpe], ['H', e.enthalpy], ['G', e.gibbs]].filter(([, v]) => v == null).map(([k]) => k);
    if (gone.length) missing.push(`${gone.join(', ')} (could not be computed from the frequencies)`);
  }
  if (result?.normalTermination === false) notes.push('the calculation did not end normally');
  if (result?.optimizationConverged === false) notes.push('the geometry optimisation did not converge');
  if (list.length && energy != null && final != null && Math.abs(final - energy) > 1e-5) notes.push(`the last energy in the file, ${final.toFixed(6)} Hartree, is not the one of the frequency calculation`);
  if (energy === final && result?.excitedStates?.length && /orca/i.test(e.program || '')) notes.push('an excited-state calculation: ORCA’s final energy includes the excitation energy of the state it follows, so check that E is the ground state’s');
  const shown = rowOf('Energy shown');
  if (shown && energy === final) notes.push(`E is the ${shown}`);
  if (list.length && geometry?.cell) notes.push('a periodic cell: H and G treat its contents as one ideal-gas molecule, which means nothing for a solid');
  if (!modes?.geometry && edited) notes.push('the structure was edited after the file was read: the coordinates may not belong to the energy');
  if (summary.profilePointCount > 1 && !modes?.geometry) notes.push('a scan or reaction path: energy and coordinates are of its last point');
  return e;
}
