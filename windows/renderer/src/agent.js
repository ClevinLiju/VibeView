// AI agents (MCP): the renderer half of the agent bridge (macOS Agents/AgentServer.swift AgentHandler + AgentPrefs).
//
// main/agent-server.js listens on a named pipe for windows/mcp/vibeview-mcp.js, checks the token and the permission
// level (View & build refuses save/export/xtb/close/draw <file>), and forwards each request here as
// {reqId, method, params, permission}. Requests act on the documents ("windows" in the MCP tools are the document
// tabs: in opening order, with the active one flagged). Every agent action is echoed in the console
// as `agent › …` and in the status bar as `Agent: …`, so the user sees what happened.
//
// Edit ▸ AI Agents… (openAgentSettings) turns the bridge on or off, sets the permission level and shows the MCP
// server path with copy buttons for Claude Code, Claude Desktop, Gemini CLI, Codex CLI, Cursor and LM Studio.
import { h, modal, segmented, toast } from './dom.js';
import { api, request, copyText } from './api.js';
import { supportingEntry } from './supporting-text.js';

const SAFE_TEXT = 'Agents can open files, build structures (SMILES, layers, 2D), change the display, measure and take screenshots, but can\'t save or export files, start calculations, look structures up online or close documents.';
const FULL_TEXT = 'Agents can do everything the command line can, including saving and exporting files (not programs or scripts, nor into the Startup or VibeView folders), starting calculations, looking structures up on PubChem and closing documents.';
const ASK_TEXT = 'Like View & build, but instead of refusing a command, VibeView shows it to you and runs it only if you allow it, each time.';
const FRONTEND_COMMANDS = [
  ['layer list | add <files> | snapshot | frames | align [heavy|all|protein [chain] [chain of the structure]] | opacity <n|all> <0-1> | show <n> | hide <n> | tint <n> <colour|element> | remove <n|all>', 'Overlay structures as layers, superpose them and show RMSDs'],
  ['rmsd [heavy|all|protein] [file]', 'RMSD of every layer, or of one file, against the structure'],
  ['sequence [show|hide|fasta [chain]|find <motif>]', 'Sequences of the chains: show them, print FASTA, or find and select a motif (X: any residue)'],
  ['ramachandran [list | close]', 'Ramachandran plot of a protein; list prints φ, ψ and the region of every residue'],
  ['ligand list | ligand diagram [name] | ligand close', 'Ligands of a protein; the 2D diagram and list of the residues one touches (e.g. ligand diagram HEM 142 A)'],
  ['coords [xyz|zmatrix|table]', 'Show the Coordinates tab (XYZ text by default; zmatrix.js)'],
  ['traj [load <file> | <frame> | first | last | play | stop | speed <fps>|max | vsync on|off | whole on|off | align on|off | use | off]', 'MD trajectories (XTC, TRR, DCD, AMBER mdcrd, multi-frame GRO) on the structure (md.js)'],
];

let agentInfo = null;

const clock = (ms) => new Date(ms).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' });
/** When Full control ends, or '' (never, or another mode). */
const endsText = (info) => (info?.permission !== 'full' ? '' : info.fullEnds === 'hour' ? `at ${clock(info.fullUntil)}` : info.fullEnds === 'close' ? 'when VibeView closes' : '');

function agentError(code, message) { const e = new Error(message); e.code = code; return e; }

export function installAgent(app) {
  const echo = (what, cls = 'cmd') => {
    app.consolePrint?.(`agent › ${what}`, cls);
    app.status(`Agent: ${what.length > 80 ? what.slice(0, 77) + '…' : what}`);
  };
  app.agentEcho = echo;

  async function docFor(p, { activate = false, create = true } = {}) {
    const list = app.docs;   // opening order, so a number keeps its document when the user switches tabs
    if (p.window != null) {
      const w = Number(p.window);
      if (!Number.isInteger(w) || w < 0 || w >= list.length) throw agentError('no_window', `no window ${p.window}; see vibeview_status`);
      if (activate && list[w] !== app.active) app.activate(list[w]);
      return list[w];
    }
    if (!list.length) {
      if (!create) throw agentError('no_window', 'no document is open');
      await app.newDocument();
      if (!app.active) throw agentError('no_window', 'could not create a document');
    }
    return app.active;
  }

  /** Runs console lines as the agent; returns {success, output}. Lines are split at ';' (outside quotes) so the
   *  front-end commands (layer, rmsd…) work inside a multi-command line too. */
  async function runLine(line, permission, job) {
    const parts = splitCommands(line);
    const output = [];
    let success = true;
    const stopIfAsked = () => { if (job?.cancelled) throw agentError('cancelled', output.length ? `cancelled; before that:\n${output.join('\n')}` : 'cancelled'); };
    app.status(`Agent: ${line.length > 80 ? line.slice(0, 77) + '…' : line}`);
    for (const part of parts) {
      stopIfAsked();
      if (job) job.doing = part;
      const prev = app.consoleTap;
      app.consoleTap = (text, cls) => {
        prev?.(text, cls);
        if (cls === 'cmd' || cls === 'dim') return;
        if (cls === 'error') success = false;
        output.push((cls === 'error' ? 'error: ' : cls === 'warning' ? 'warning: ' : '') + text);
      };
      try {
        if (app.consoleRun) await app.consoleRun(part, { prefix: 'agent ›', agent: permission === 'full' ? 'full' : 'safe' });
        else throw agentError('internal', 'the console is not available');
      } finally { app.consoleTap = prev; }
      if (!success) stopIfAsked();   // the command itself was stopped
    }
    return { success, output: output.join('\n') };
  }

  async function summary(d, index) {
    const m = d.molecule; const s = d.summary || {};
    const out = {
      window: index, title: d.name, file: d.path || null, active: d === app.active,
      atoms: m.atoms.length, formula: m.atoms.length ? s.formula || '' : '',
      charge: m.charge ?? 0, multiplicity: s.multiplicity ?? m.multiplicity ?? 1,
      selection: [...(d.selection || [])].sort((a, b) => a - b).map((i) => i + 1),
      style: app.viewport.options?.style,
      frame: d.frame != null ? d.frame + 1 : null,
    };
    const heavy = m.atoms.filter((a) => a.z !== 1).length;
    if (m.atoms.length && heavy <= 300) {
      try { const r = await request('drawing.export', { docId: d.docId, format: 'mol' }); if (r.smiles) out.smiles = r.smiles; } catch { /* no SMILES */ }
    }
    out.layers = (d.layers || []).map((l, k) => {
      const o = { layer: k + 1, name: l.name, atoms: l.molecule?.atoms?.length ?? l.atomCount ?? null, opacity: l.opacity, visible: l.visible };
      if (l.fit) { o.rmsd = l.fit.rmsd; if (l.fit.heavyRMSD != null) o.heavy_rmsd = l.fit.heavyRMSD; if (l.fit.atoms) o.aligned_on = l.fit.atoms; if (l.fit.matched != null) o.matched_atoms = l.fit.matched; }
      if (l.problem) o.problem = l.problem;
      return o;
    });
    if (d.md) out.trajectory = { file: d.md.info.path, frames: d.md.count, frame: d.md.current + 1, stride: d.md.info.stride, whole: d.md.whole, drift_removed: d.md.align }; // md.js
    if (s.hasResult || s.frameCount > 1 || s.modeCount || s.orbitalCount) {
      out.calculation = { program: s.program || null, frames: s.frameCount || 1, normal_modes: s.modeCount || 0, orbitals: s.orbitalCount || 0, excited_states: s.excitedStateCount || 0 };
    }
    return out;
  }

  const handlers = {
    async state(_p, permission) {
      const list = [...app.docs];
      const windows = [];
      for (const [i, d] of list.entries()) windows.push(await summary(d, i));
      return {
        app: 'VibeView', version: (await api.appInfo()).version, platform: 'windows',
        agent_permission: permission === 'full' ? 'full control' : permission === 'ask' ? 'ask me (saving, exports, calculations, online lookups and closing need the user\'s OK each time; the reply waits for it)' : 'view & build (no saving files, exports, calculations or closing documents)',
        windows,
        // Computations still running (activity.js: orbital/density/surface grids…), with progress 0–1 when known.
        ...(app.activity?.busy ? { busy: app.activity.list() } : {}),
      };
    },

    async commands() {
      const d = await docFor({});
      const r = await request('command.execute', { docId: d.docId, line: 'help' });
      const lines = [];
      for (const res of r.results || []) for (const m of res.messages || []) lines.push(...String(m.text).split('\n'));
      // `help` lists names and summaries; `help <name>` gives the usage line.
      const commands = await Promise.all(lines.filter((l) => l.trim()).map(async (l) => {
        const [, name, sum] = l.trim().match(/^(\S+)\s*(.*)$/) || [];
        let usage = name;
        try {
          const u = await request('command.execute', { docId: d.docId, line: `help ${name}` });
          const t = (u.results?.[0]?.messages || []).map((m) => m.text).join('\n').split('\n')[0];
          if (t) usage = t.replace(/^usage:\s*/i, '').trim();
        } catch { /* keep the name */ }
        return { name, usage, summary: sum };
      }));
      for (const [usage, sum] of FRONTEND_COMMANDS) commands.push({ usage, summary: sum });
      return { commands };
    },

    async run(p, permission, job) {
      await docFor(p, { activate: true });
      return runLine(p.command, permission, job);
    },

    async refused(p) {
      if (app.docs.length) await docFor(p, { activate: true }).catch(() => {});
      echo(p.command);
      app.consolePrint?.(p.message, 'warning');
      app.status(`Agent: blocked ${p.command.length > 60 ? p.command.slice(0, 57) + '…' : p.command}`);
      return {};
    },

    async load_smiles(p, permission, job) {
      const smi = String(p.smiles || '').trim();
      if (!smi) throw agentError('bad_request', 'give a SMILES');
      const target = ['replace', 'new', 'layer'].includes(p.target) ? p.target : 'replace';
      if (target === 'new') { await app.newDocument(); } else await docFor(p, { activate: true });
      const d = app.active;
      const before = (d.layers || []).length;
      const quoted = `'${smi.replace(/\\/g, '\\\\').replace(/'/g, "\\'")}'`;
      const r = await runLine(`smiles ${quoted} ${target === 'layer' ? 'layer' : 'replace'}`, permission, job);
      if (/unknown command/i.test(r.output)) throw agentError('unavailable', 'SMILES → 3D is not available in this VibeView engine (no `smiles` command)');
      if (!r.success) throw agentError('bad_smiles', r.output || 'not a valid SMILES');
      const cur = app.active;
      if (target === 'layer') {
        const l = (cur.layers || [])[before];
        return { built: l ? l.formula || null : null, atoms: l?.molecule?.atoms?.length ?? null, where: 'layer', output: r.output };
      }
      app.viewport.fit();
      return { built: cur.summary?.formula || '', atoms: cur.molecule.atoms.length, where: target === 'new' ? 'new window' : 'replace', output: r.output };
    },

    async open(p) {
      const name = p.path.split(/[\\/]/).pop();
      if (p.as_layer === true) {
        const d = await docFor(p, { activate: true });
        echo(`layer add ${p.path}`);
        if (!app.layers) throw agentError('unavailable', 'layers are not available');
        const problems = [], n = await app.layers.addFiles([p.path], d, problems);
        if (problems.length) throw agentError('read_failed', `could not add ${problems[0]}`);
        return { added: n, layers: (app.active.layers || []).length };
      }
      echo(`open ${p.path}`);
      const d = await app.openPath(p.path);
      if (!d) throw agentError('read_failed', `could not open ${name}`);
      return { opened: p.path, window: app.docs.indexOf(d), atoms: d.molecule.atoms.length, formula: d.summary?.formula || '' };
    },

    async screenshot(p) {
      await docFor(p, { activate: true });
      const vp = app.viewport;
      const w = Math.min(Math.max(Math.round(Number(p.width) || 1000), 64), 4096);
      const aspect = vp.width > 0 && vp.height > 0 ? vp.width / vp.height : 4 / 3;
      const hgt = Math.min(Math.max(Math.round(Number(p.height) || w / aspect), 64), 4096);
      echo(`screenshot ${w}×${hgt}`);
      vp.dirty = true;
      await new Promise((r) => { requestAnimationFrame(() => r()); setTimeout(r, 200); });   // no frames while minimised
      const url = vp.exportPNG(w, hgt);
      return { png_base64: url.split(',')[1], width: w, height: hgt };
    },

    async draw(p) {
      const params = { atomNumbers: p.atom_numbers === true, colorByElement: true, bondLength: 30 };
      if (typeof p.smiles === 'string' && p.smiles.trim()) {
        params.smiles = p.smiles.trim();
        echo(`draw '${params.smiles}'`);
      } else {
        const d = await docFor(p);
        if (!d.molecule.atoms.length) throw agentError('empty', 'the window has no structure');
        params.docId = d.docId;
        if (d.frame != null) params.frame = d.frame;
        echo('draw (2D structure)');
      }
      const r = await request('drawing.depict', params);
      if (r.status !== 'ok' || !r.svg) throw agentError(r.status || 'empty', r.message || 'nothing to draw');
      const out = { svg: r.svg, smiles: r.smiles || '' };
      try { out.png_base64 = await svgToPngBase64(r.svg, 2); } catch { /* SVG only */ }
      return out;
    },

    /** A calculation's values (energies in Hartree unless the name says otherwise). What the file lacks is left out. */
    async results(p) {
      const d = await docFor(p);
      const s = d.summary || {};
      if (!(s.hasResult || s.modeCount || s.orbitalCount)) throw agentError('empty', 'the document has no calculation results');
      echo('get results');
      const ask = (method, more) => request(method, { docId: d.docId, ...more }).catch(() => null);
      const num = (v, lo, hi, name) => {
        if (v == null) return null;
        if (!Number.isFinite(v) || v < lo || v > hi) throw agentError('bad_request', `${name} must be a number from ${lo} to ${hi}`);
        return v;
      };
      const conditions = {
        temperature: num(p.temperature, 1, 10000, 'temperature') ?? 298.15, pressure: num(p.pressure, 1e-6, 1e6, 'pressure') ?? 1,
        frequencyScale: num(p.frequency_scale, 0.5, 1.5, 'frequency_scale') ?? 1, quasiRRHO: p.quasi_rrho === true,
      };
      const [result, thermo, modes, levels] = await Promise.all([ask('doc.result'), s.modeCount ? ask('analysis.thermo', conditions) : null,
        s.modeCount ? ask('analysis.modes') : null, s.orbitalCount ? ask('analysis.orbitals') : null]);
      const e = supportingEntry({ name: d.name, summary: s, result, thermo, modes, molecule: d.molecule, edited: !!s.isDirty });
      const out = {
        name: d.name, file: d.path || null, program: e.program, level_of_theory: e.level, solvation: e.solvation,
        formula: e.formula || '', charge: e.charge, multiplicity: e.multiplicity, energy: e.energy,
        normal_termination: result?.normalTermination ?? null, optimization_converged: result?.optimizationConverged ?? null,
        missing: e.missing, notes: e.notes,
      };
      if (result?.energies?.length > 1) out.step_energies = result.energies;
      if (result?.dipole) out.dipole_debye = { vector: result.dipole, magnitude: result.dipoleMagnitude ?? Math.hypot(...result.dipole) };
      if (thermo) {
        out.thermochemistry = {
          temperature: conditions.temperature, pressure_atm: conditions.pressure, frequency_scale: conditions.frequencyScale, quasi_rrho: conditions.quasiRRHO,
          zero_point_energy: e.zpe, enthalpy: e.enthalpy, gibbs_free_energy: e.gibbs, entropy_cal_per_mol_K: thermo.entropy?.total ?? null,
        };
      }
      if (modes?.modes?.length) {
        out.vibrations = modes.modes.map((m, i) => ({ mode: i + 1, wavenumber: m.frequency, ir_intensity: m.irIntensity ?? null, raman_activity: m.ramanActivity ?? null, symmetry: m.symmetry ?? null,
          ...(m.rotationalStrength != null ? { vcd_rotational_strength: m.rotationalStrength } : {}) }));
      }
      if (levels?.columns?.length) {
        out.frontier_orbitals = levels.columns.map((c) => {
          const homo = c.levels.find((l) => l.isHOMO), lumo = c.levels.find((l) => l.isLUMO);
          return { spin: c.spin, homo_eV: homo?.energyEV ?? null, lumo_eV: lumo?.energyEV ?? null, gap_eV: homo && lumo ? lumo.energyEV - homo.energyEV : null };
        });
      }
      if (result?.excitedStates?.length) {
        out.excited_states = result.excitedStates.map((x) => ({ state: x.index + 1, energy_eV: x.energyEV, wavelength_nm: x.wavelengthNM, oscillator_strength: x.oscillatorStrength ?? null, multiplicity: x.multiplicity == null ? null : String(x.multiplicity),
          ...(x.rotatoryLength != null ? { rotatory_strength_length: x.rotatoryLength } : {}), ...(x.rotatoryVelocity != null ? { rotatory_strength_velocity: x.rotatoryVelocity } : {}) }));
      }
      if (result?.charges && Object.keys(result.charges).length) out.atomic_charges = result.charges;
      return out;
    },

    async structure(p) {
      const d = await docFor(p);
      if (!d.molecule.atoms.length) throw agentError('empty', 'the window has no structure');
      const fmt = String(p.format || 'xyz').toLowerCase();
      echo(`get structure (${fmt})`);
      const frame = d.frame != null ? { frame: d.frame } : {};
      switch (fmt) {
        case 'smiles': {
          const r = await request('drawing.export', { docId: d.docId, format: 'mol', ...frame });
          if (r.status !== 'ok') throw agentError(r.status || 'empty', r.message || 'no SMILES for this structure');
          return { format: 'smiles', text: r.smiles || '' };
        }
        case 'cdxml': case 'chemdraw': case 'mol2d': {
          const r = await request('drawing.export', { docId: d.docId, format: fmt === 'mol2d' ? 'mol' : 'cdxml', ...frame });
          if (r.status !== 'ok' || !r.text) throw agentError(r.status || 'empty', r.message || 'nothing to draw');
          return { format: fmt === 'chemdraw' ? 'cdxml' : fmt, text: r.text };
        }
        case 'xyz': case 'mol': case 'sdf': case 'pdb': case 'cml': case 'gjf': case 'com': {
          const r = await request('doc.exportAs', { docId: d.docId, format: fmt, frames: d.frame != null ? [d.frame] : 'current' });
          return { format: fmt, text: r.text };
        }
        default: throw agentError('bad_format', 'formats: xyz, mol, sdf, pdb, cml, gjf, smiles, cdxml, mol2d');
      }
    },

    async compare(p) {
      const d = await docFor(p, { activate: true });
      if (!app.layers) throw agentError('unavailable', 'layers are not available');
      const mode = p.align_on === 'all' ? 'all' : 'heavy';
      echo(`layer add ${p.paths.map((x) => x.split(/[\\/]/).pop()).join(' ')}; layer align ${mode}`);
      const problems = [], n = await app.layers.addFiles(p.paths, d, problems);
      if (!n && problems.length) throw agentError('read_failed', `could not add ${problems.join('; ')}`);
      const cur = app.active;
      cur.layerAtoms = mode;
      if ((cur.layers || []).length) await app.layers.align(null, cur);
      const lines = [`0  structure (${cur.name}) reference`];
      (cur.layers || []).forEach((l, k) => lines.push(`${k + 1}  ${l.name}  ${l.fit ? `RMSD ${l.fit.summary || l.fit.rmsd.toFixed(3) + ' Å'}` : l.problem ? `(${l.problem})` : 'not aligned'}`));
      lines.push(...problems.map((s) => `not added: ${s}`));
      for (const s of lines) app.consolePrint?.(s);
      return { added: n, output: lines.join('\n'), layers: (await summary(cur, app.docs.indexOf(cur))).layers };
    },
  };

  let lastRequest = 0;
  let busy = 0;
  // One request at a time: they activate documents and collect console output, which would mix. Reading the state
  // doesn't wait, so an agent can watch a long command.
  let turn = Promise.resolve();
  const jobs = new Map();   // reqId -> {method, cancelled, running, doing}
  const inTurn = (method, job, run) => {
    if (method === 'state' || method === 'commands') return run();
    const p = turn.then(() => {
      if (job.cancelled) throw agentError('cancelled', 'cancelled before it started');
      job.running = true;
      return run();
    });
    turn = p.catch(() => {});
    return p;
  };
  // What a request is doing, for clients that asked for progress (agent-server.js sends it once a second).
  const note = (reqId, job) => {
    const now = app.activity?.busy ? app.activity.list().map((a) => a.task + (a.progress != null ? ` ${Math.round(a.progress * 100)} %` : '')).join('; ') : '';
    const s = !job.running ? 'waiting for an earlier request' : now || (job.doing ? `running ${job.doing}` : '');
    if (s !== job.noted) { job.noted = s; api.agentNote?.(reqId, s); }
  };
  api.onAgentCancel?.((reqId) => {
    const job = jobs.get(reqId);
    if (!job || job.cancelled) return;
    job.cancelled = true;
    if (job.running) { if (job.method === 'run' || job.method === 'load_smiles') api.agentStopCommands(); } else job.drop();
  });
  api.onAgentRequest(async ({ reqId, method, params, permission }) => {
    lastRequest = Date.now(); busy++;
    let payload;
    const job = { method, cancelled: false, running: method === 'state' || method === 'commands', doing: '' };
    const dropped = new Promise((_r, reject) => { job.drop = () => reject(agentError('cancelled', 'cancelled before it started')); });
    dropped.catch(() => {});
    jobs.set(reqId, job);
    const ticker = setInterval(() => note(reqId, job), 500);
    try {
      const fn = handlers[method];
      if (!fn) throw agentError('unknown_method', `unknown method ${method}`);
      payload = { result: await Promise.race([inTurn(method, job, () => fn(params || {}, permission, job)), dropped]) };
    } catch (e) {
      payload = { error: { code: e.code || 'internal', message: e.message || String(e) } };
    } finally { busy--; lastRequest = Date.now(); clearInterval(ticker); jobs.delete(reqId); }
    api.agentReply(reqId, payload);
  });
  app.agentActivity = () => ({ lastRequest, busy });

  // Status bar: a small "Agents" pill while the bridge listens (click: settings).
  const pill = h('button.agent-pill', { hidden: true, title: 'AI agents can control VibeView (click for settings)', onclick: () => openAgentSettings(app) }, 'Agents');
  document.querySelector('#statusbar')?.append(pill);
  const showStatus = (info) => {
    if (agentInfo?.permission === 'full' && agentInfo.fullEnds === 'hour' && info?.permission === 'safe' && Date.now() >= agentInfo.fullUntil) app.status('Full control for AI agents has ended; they can View & build again');
    agentInfo = info;
    pill.hidden = !info?.running;
    pill.classList.toggle('full', info?.permission === 'full');
    pill.title = `AI agents can control VibeView (click for settings)${endsText(info) ? `. Full control ends ${endsText(info)}` : ''}`;
    pill.textContent = info?.permission === 'full' ? `Agents: full control${info.fullEnds === 'hour' ? ` until ${clock(info.fullUntil)}` : ''}` : info?.permission === 'ask' ? 'Agents: ask me' : 'Agents';
  };
  api.onAgentStatus(showStatus);
  api.agentInfo().then(showStatus).catch(() => {});
}

/** Splits a command line at ';' outside quotes (the engine splits the same way). */
export function splitCommands(line) {
  const parts = []; let cur = ''; let q = null;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (q) { if (c === '\\' && i + 1 < line.length) { cur += c + line[++i]; continue; } if (c === q) q = null; cur += c; continue; }
    if (c === '"' || c === '\'') { q = c; cur += c; continue; }
    if (c === ';' || c === '\n') { if (cur.trim()) parts.push(cur.trim()); cur = ''; continue; }
    cur += c;
  }
  if (cur.trim()) parts.push(cur.trim());
  return parts;
}

function svgToPngBase64(svgText, scale = 2) {
  return new Promise((resolve, reject) => {
    const img = new Image();
    img.onload = () => {
      const c = document.createElement('canvas');
      c.width = Math.max(1, Math.round(img.naturalWidth * scale)); c.height = Math.max(1, Math.round(img.naturalHeight * scale));
      const g = c.getContext('2d');
      g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height);
      g.drawImage(img, 0, 0, c.width, c.height);
      resolve(c.toDataURL('image/png').split(',')[1]);
    };
    img.onerror = () => reject(new Error('the SVG could not be rendered'));
    img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svgText);
  });
}

// ---------- configs for MCP clients ----------
const jsonStr = (s) => JSON.stringify(s);
export function clientConfigs(info) {
  const exe = info.exe; const script = info.script;
  const json = JSON.stringify({ mcpServers: { vibeview: { command: exe, args: [script], env: { ELECTRON_RUN_AS_NODE: '1' } } } }, null, 2);
  return {
    claudeCode: `claude mcp add vibeview -e ELECTRON_RUN_AS_NODE=1 -- "${exe}" "${script}"`,
    json,
    codex: `[mcp_servers.vibeview]\ncommand = ${jsonStr(exe)}\nargs = [${jsonStr(script)}]\nenv = { ELECTRON_RUN_AS_NODE = "1" }`,
  };
}

/** Edit ▸ AI Agents…: the macOS Settings ▸ Agents pane. */
export async function openAgentSettings(app) {
  let info = await api.agentInfo();
  const enabled = h('input', { type: 'checkbox', checked: info.enabled, disabled: info.envForced, onchange: () => apply({ enabled: enabled.checked }) });
  const desc = h('div.agent-note');
  const status = h('span.agent-status');
  const perm = segmented([{ value: 'safe', label: 'View & build' }, { value: 'ask', label: 'Ask me' }, { value: 'full', label: 'Full control' }], info.permission, (v) => apply({ permission: v }));
  // A new choice of Full control ends when VibeView closes, unless the user says otherwise here.
  const ends = segmented([{ value: 'close', label: 'VibeView closes' }, { value: 'hour', label: 'After an hour' }, { value: 'never', label: 'Never' }], info.fullEnds, (v) => apply({ permission: 'full', fullEnds: v }));
  const endsRow = h('div.row', { style: { marginTop: '8px' } }, h('label', { style: { width: '90px' } }, 'Ends'), ends);
  const pathBox = h('pre.preview.selectable.agent-path');
  const copy = (text, what) => { copyText(text).then(() => { app.status(`${what} copied`); toast(`${what} copied`, { kind: 'ok' }); }, (e) => toast(`Copy failed: ${e.message}`, { kind: 'error' })); };
  const render = () => {
    enabled.checked = info.enabled;
    perm.setValue(info.permission);
    perm.classList.toggle('disabled', !info.enabled);
    endsRow.style.display = info.permission === 'full' && info.fullEnds ? '' : 'none';
    ends.setValue(info.fullEnds);
    ends.classList.toggle('disabled', !info.enabled);
    desc.textContent = info.permission === 'full' ? FULL_TEXT + (endsText(info) ? ` Full control ends ${endsText(info)}; then agents can View & build.` : '') : info.permission === 'ask' ? ASK_TEXT : SAFE_TEXT;
    status.textContent = info.running ? `Listening on ${info.pipe}` : info.error ? `Not running: ${info.error}` : 'Off';
    status.className = 'agent-status' + (info.running ? ' on' : info.error ? ' err' : '');
    pathBox.textContent = `${info.launcher}\n\nor run with ELECTRON_RUN_AS_NODE=1:\n"${info.exe}" "${info.script}"`;
  };
  async function apply(s) { info = await api.agentConfigure(s); render(); }
  const c = () => clientConfigs(info);
  const body = h('div.agent-settings', {},
    h('label.check', {}, enabled, h('b', {}, 'Allow AI agents to control VibeView (MCP)')),
    info.envForced ? h('div.agent-note', {}, 'Turned on by the VIBEVIEW_AGENTS=1 environment variable.') : null,
    h('div.row', { style: { marginTop: '8px' } }, h('label', { style: { width: '90px' } }, 'Agents can'), perm),
    endsRow,
    desc,
    h('div.agent-note', {}, 'What agents run shows up in the console as "agent › …" and in the status bar, and is kept in agents.log (Help ▸ Open Logs Folder). Only programs that can read your Windows user\'s files can connect.'),
    h('div.row', { style: { marginTop: '8px' } }, h('label', { style: { width: '90px' } }, 'Status'), status),
    h('div', { style: { fontSize: '12px', color: 'var(--text-2)', margin: '10px 0 3px' } }, 'MCP server'),
    pathBox,
    h('div.agent-copy', {},
      h('button.btn', { title: 'Run this in a terminal', onclick: () => copy(c().claudeCode, 'Claude Code command') }, 'Copy Claude Code Command'),
      h('button.btn', { title: 'Claude Desktop, Gemini CLI, Cursor, LM Studio…', onclick: () => copy(c().json, 'JSON config') }, 'Copy JSON Config'),
      h('button.btn', { title: 'Codex CLI (config.toml)', onclick: () => copy(c().codex, 'Codex config') }, 'Copy Codex Config')),
    h('table.agent-clients', {},
      [['Claude Code', 'run the copied command in a terminal'],
        ['Claude Desktop', '%APPDATA%\\Claude\\claude_desktop_config.json (JSON config)'],
        ['Gemini CLI', '%USERPROFILE%\\.gemini\\settings.json (JSON config)'],
        ['Codex CLI', '%USERPROFILE%\\.codex\\config.toml (Codex config)'],
        ['Cursor', '%USERPROFILE%\\.cursor\\mcp.json (JSON config)'],
        ['LM Studio', 'Program ▸ Install ▸ Edit mcp.json (JSON config)'],
      ].map(([k, v]) => h('tr', {}, h('td', {}, k), h('td.selectable', {}, v)))),
    h('div.agent-note', {}, 'If VibeView is not running, the MCP server starts it and waits up to 10 s. See AGENTS.md for the tools and commands.'));
  const off = api.onAgentStatus((i) => { info = i; render(); });
  render();
  const dlg = modal('AI Agents', body, { width: 640, onClose: () => off(), footer: [h('button.btn.primary', { onclick: () => dlg.close() }, 'Done')] });
  return dlg;
}

/**
 * Smoke-test hook (VIBEVIEW_SMOKE_AGENT): "<seconds>[|settings]" keeps the smoke run alive while an MCP client drives
 * the app (until 4 s after the last agent request, at most <seconds>), then optionally opens the AI Agents dialog
 * for the screenshot.
 */
export async function smokeAgent(app, spec, log) {
  const [secs, ui] = String(spec).split('|');
  const limit = Date.now() + Math.max(1, Number(secs) || 30) * 1000;
  const act = () => app.agentActivity?.() || { lastRequest: 0, busy: 0 };
  while (Date.now() < limit) {
    const a = act();
    if (a.lastRequest && !a.busy && Date.now() - a.lastRequest > 4000) break;
    await new Promise((r) => setTimeout(r, 250));
  }
  log(`agent: last request ${act().lastRequest ? new Date(act().lastRequest).toISOString() : 'none'}`);
  if (ui === 'settings') await openAgentSettings(app);
  return { ok: !!act().lastRequest || ui === 'settings' };
}
