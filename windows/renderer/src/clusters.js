// Calculations on a computing cluster over SSH (engine: ClusterService.swift, Methods+Clusters.swift).
//  - Settings ▸ Clusters: the list, and the dialog for one cluster (host, scheduler, defaults, job scripts, Test connection)
//  - Calculation Setup ▸ Run on: what the job asks the queue for, and the job script as it is sent
//  - following the jobs: one request per cluster every 30 s or more, for all its jobs at once
// Text that comes from a cluster is only ever shown as text (h() makes text nodes).
import { h, clear, modal, field, select, segmented, toast } from './dom.js';
import { request, api, engine } from './api.js';
import { prompt } from './dialogs.js';
import { PROGRAM_TITLES } from './calc-catalog.js';

const SCHEDULERS = [{ value: 'slurm', label: 'Slurm' }, { value: 'pbspro', label: 'PBS Pro / OpenPBS' }, { value: 'torque', label: 'Torque' }];
const PROGRAMS = ['orca', 'gaussian', 'qchem', 'xtb'];
const STATE = { unconfirmed: 'checking', queued: 'queued', running: 'running', finished: 'finished', failed: 'failed', cancelled: 'cancelled', lost: 'lost' };
const STEP = { login: 'Login', scheduler: 'Scheduler', folder: 'Working folder' };
const SECOND = 1000, MINUTE = 60 * SECOND;
const schedulerName = (v) => SCHEDULERS.find((s) => s.value === v)?.label ?? v;
/** Errors that another try in a moment won't cure; repeated logins could even lock the account. */
const NEEDS_USER = new Set(['host_key_unknown', 'host_key_changed', 'host_key_other', 'login_refused', 'ssh_config', 'not_installed', 'never_online']);
export const needsConnectionTest = (e) => /^host_key|^login_refused|^no_scheduler/.test(e?.code ?? '');

/** Milliseconds until the next look at a cluster's jobs. */
export function pollDelay(jobs, failures, now = Date.now()) {
  if (failures) return Math.min(10 * MINUTE, MINUTE * 2 ** (failures - 1));
  const age = (t) => now - (t ?? now);
  const each = jobs.map((j) => {
    if (j.state === 'running') return age(j.started) > 30 * MINUTE ? MINUTE : 30 * SECOND;
    const waited = age(j.sent);
    return waited > 60 * MINUTE ? 5 * MINUTE : waited > 10 * MINUTE ? 2 * MINUTE : 30 * SECOND;
  });
  return Math.max(30 * SECOND, Math.min(5 * MINUTE, ...each));
}

export function installClusters(app) {
  const c = {
    list: [], placeholders: [], keyHint: '', sshInstalled: true, sshMissing: '',
    /** Sent since VibeView started: their results are fetched and opened by themselves. */
    mine: new Set(), polls: new Map(), enabled: !app.noPersist,   // smoke runs follow jobs only when their hook asks for it
  };
  app.clusters = c;
  const poll = (id) => { if (!c.polls.has(id)) c.polls.set(id, { timer: null, failures: 0, error: null, busy: false }); return c.polls.get(id); };
  const jobsOf = (id) => [...app.jobs.values()].filter((j) => j.remote?.clusterId === id).map((j) => j.remote);

  /** Puts a cluster's job among the others (Job log). */
  c.take = (r, extra = {}) => {
    const before = app.jobs.get(r.jobId)?.remote;
    const j = app.ensureJob(r.jobId, { title: `${PROGRAM_TITLES[r.program] ?? r.program} · ${r.title} · ${r.clusterName}`, directory: r.directory, started: r.sent,
      done: !r.active, ok: r.state === 'finished', error: r.reason || null, remote: r, ...extra });
    if (JSON.stringify(before) !== JSON.stringify(r)) app.emit('job', j);
    return j;
  };

  c.load = async () => {
    const r = await request('cluster.list');
    Object.assign(c, { list: r.clusters, placeholders: r.placeholders, keyHint: r.keyHint, sshInstalled: r.sshInstalled, sshMissing: r.sshMissing });
    for (const j of r.jobs) c.take(j);
    app.emit('clusters');
    return c.list;
  };

  c.schedule = (id, delay) => {
    const p = poll(id);
    clearTimeout(p.timer); p.timer = null;
    const active = jobsOf(id).filter((j) => j.active);
    if (!c.enabled || !active.length || p.stopped) return;
    p.timer = setTimeout(() => c.check(id), delay ?? pollDelay(active, p.failures));
  };

  /** Asks a cluster about its jobs. `asked`: by the user, so errors are shown. */
  c.check = async (id, asked = false) => {
    const p = poll(id);
    if (p.busy) return;
    p.busy = true; clearTimeout(p.timer);
    if (asked) p.stopped = false;
    const was = new Map(jobsOf(id).map((j) => [j.jobId, j.active]));
    try {
      const r = await request('cluster.poll', { clusterId: id });
      p.failures = 0; p.error = r.trouble || null;
      for (const j of r.jobs) {
        const job = c.take(j);
        if (was.get(j.jobId) && !j.active) ended(job);
      }
    } catch (e) {
      p.failures++; p.error = e.message;
      if (NEEDS_USER.has(e.code)) p.stopped = true;
      if (asked) app.error('The cluster could not be asked', e);
    } finally {
      p.busy = false; p.checked = Date.now();
      app.emit('jobs');
      c.schedule(id);
    }
  };

  /** After its settings were changed: automatic checks that had been given up start again. */
  c.resume = (id) => { Object.assign(poll(id), { stopped: false, failures: 0, error: null }); c.schedule(id); };

  const showLog = (j) => ({ label: 'Show log', run: () => app.command('calc.jobs', j.jobId) });
  function ended(j) {
    const r = j.remote;
    if (r.state === 'cancelled') { app.status(`${j.title} cancelled`); return; }
    if (app.settings.jobNotifications !== false) api.notifyUser?.(r.state === 'finished' ? 'Calculation finished' : 'Calculation failed', j.title).catch(() => {});
    if (r.state !== 'finished') { toast(`${j.title} ${r.state === 'lost' ? 'was lost' : 'failed'}${r.reason ? `: ${r.reason}` : ''}`, { kind: 'error', timeout: 0, action: showLog(j) }); return; }
    if (c.mine.has(r.jobId)) c.fetch(j).catch(() => {});
    else toast(`${j.title} finished`, { kind: 'ok', timeout: 0, action: { label: 'Fetch results', run: () => c.fetch(j).catch(() => {}) } });
  }

  /** Copies the results to this computer and opens them. */
  c.fetch = async (j) => {
    if (j.fetching) return;
    j.fetching = true; app.emit('job', j);
    try {
      const r = await request('cluster.fetch', { jobId: j.jobId });
      c.take(r.job);
      if (r.docId) {
        const s = r.summary;
        const d = app.makeDoc(s, await engine.molecule(r.docId), s.path);
        d.name = s.path ? s.path.split(/[\\/]/).pop() : j.title;
        app.activate(d, { fit: true });
      }
      const left = r.left?.length ? ` Left on the cluster because of their size: ${r.left.map((f) => f.name).join(', ')}.` : '';
      if (r.ok || (r.job.active && !r.error)) toast(`Results of ${j.title} fetched.${left}`, { kind: left ? 'warn' : 'ok' });
      else toast(`${j.title}: ${r.error}.${left}`, { kind: 'error', timeout: 0, action: showLog(j) });
    } catch (e) {
      app.error('The results could not be fetched', e);
      throw e;
    } finally { j.fetching = false; app.emit('job', j); }
  };

  c.cancel = async (j) => {
    const r = j.remote;
    if (await prompt.ask({ type: 'question', title: 'Stop Job', message: `Stop job ${r.remoteId ?? ''} on ${r.clusterName}?`, detail: 'It is taken out of the queue, or stopped if it is running. What it has written stays on the cluster.',
      buttons: ['Stop Job', 'Cancel'], defaultId: 1, cancelId: 1 }) !== 0) return;
    try { c.take((await request('cluster.cancel', { jobId: j.jobId })).job); c.schedule(r.clusterId, 5 * SECOND); } catch (e) { app.error('Cancel failed', e); }
  };

  c.forget = async (j) => {
    const r = j.remote;
    if (r.active && await prompt.ask({ type: 'warning', title: 'Remove Job', message: `Remove ${j.title} from the list?`, detail: 'The job goes on, but VibeView no longer follows it. Its files stay on the cluster.',
      buttons: ['Remove', 'Cancel'], defaultId: 1, cancelId: 1 }) !== 0) return;
    try { await request('cluster.forget', { jobId: j.jobId }); app.jobs.delete(j.jobId); app.emit('jobs'); } catch (e) { app.error('Couldn’t remove the job', e); }
  };

  c.submitted = (r, extra) => {
    c.mine.add(r.jobId);
    const j = c.take(r, extra);
    app.emit('jobs');
    c.schedule(r.clusterId, r.state === 'unconfirmed' ? 15 * SECOND : undefined);
    return j;
  };

  // At the start and after an engine restart: list the jobs again and ask about the open ones.
  app.on('engine-info', () => {
    if (!c.enabled) return;
    c.load().then(() => { for (const k of c.list) c.schedule(k.id, poll(k.id).timer || poll(k.id).busy ? undefined : 5 * SECOND); }, () => { /* an engine without clusters */ });
  });
}

// ---------- Job log ----------
export const jobBadge = (j) => (j.fetching ? 'fetching…' : STATE[j.remote.state] ?? j.remote.state);

/** The row under the job log's tools for a job on a cluster: how it stands, and what can be done. */
export function clusterJobRow(app, current) {
  const c = app.clusters;
  const text = h('span.cluster-job-text');
  const btn = (label, title, run) => h('button.btn.small', { title, onclick: () => { const j = current(); if (j?.remote) run(j); } }, label);
  const check = btn('Check now', 'Ask the cluster how its jobs stand', (j) => c.check(j.remote.clusterId, true));
  const fetch = btn('Fetch results', 'Copy the results to this computer and open them', (j) => c.fetch(j).catch(() => {}));
  const forget = btn('Remove from list', 'Stop following this job; nothing is deleted', (j) => c.forget(j));
  const row = h('div.tools.cluster-job', { hidden: true }, text, h('span', { style: { flex: 1 } }), check, fetch, forget);
  const time = (t) => new Date(t).toLocaleString([], { dateStyle: 'short', timeStyle: 'short' });
  return { row, update() {
    const j = current(); const r = j?.remote;
    row.hidden = !r;
    if (!r) return;
    const p = c.polls.get(r.clusterId);
    const parts = [`${r.clusterName}${r.remoteId ? `, job ${r.remoteId}` : ''}: ${STATE[r.state]}${r.reason ? `, ${r.reason}` : ''}`, `sent ${time(r.sent)}`];
    if (r.ended) parts.push(`ended ${time(r.ended)}`); else if (r.checked) parts.push(`asked ${time(r.checked)}`);
    clear(text).append(h('div', {}, parts.join(' · ')), h('div.cluster-sub', {}, `Folder on the cluster: ${r.folder.includes('/') ? r.folder : `${c.list.find((k) => k.id === r.clusterId)?.folder ?? '…'}/${r.folder}`}`));
    if (r.active && p?.error) text.append(h('div.warn', {}, `Last try: ${p.error}${p.stopped ? ' VibeView does not ask again by itself: use Check now.' : ''}`));
    if (!r.active && r.state !== 'finished' && r.log) text.append(h('pre.cluster-log', {}, r.log));
    check.hidden = !r.active; check.disabled = !!p?.busy;
    fetch.disabled = !!j.fetching || !r.remoteId; fetch.textContent = r.active ? 'Fetch what is there' : r.fetched ? 'Fetch again' : 'Fetch results';
    forget.disabled = !!j.fetching;
  } };
}

// ---------- Calculation Setup ▸ Run on ----------
/**
 * What a job asks the queue for, and its script. `source()` gives the calc.run parameters. `makeEditor` is the setup's
 * code editor. The script shown is the one that is sent: Submit waits until it matches the input.
 */
export function clusterPanel(app, { source, makeEditor, onChange }) {
  const st = { id: '', edited: false, made: '', touched: {}, seq: 0, pending: false, error: '', folder: '', suggested: '' };   // folder: '' until the user chooses one
  const num = (key, width, title) => { const el = h('input', { type: 'number', min: 1, title, style: { width }, oninput: () => touch(key, el.value ? Math.round(Number(el.value)) : undefined) }); return el; };
  const word = (key, width, placeholder, title = '') => { const el = h('input', { type: 'text', placeholder, title, spellcheck: false, style: { width }, oninput: () => touch(key, el.value.trim()) }); return el; };
  const inputs = { cores: num('cores', '70px', 'Cores the job asks for'), memoryMB: num('memoryMB', '90px', 'Memory of the whole job in MB, somewhat more than the program may use'),
    wallTime: word('wallTime', '100%', '24:00:00', 'hours:minutes:seconds, or days-hours:minutes:seconds'), partition: word('partition', '50%', 'default'),
    account: word('account', '50%', 'none'), modules: word('modules', '100%', 'e.g. orca/6.1 openmpi/4.1') };
  const editor = makeEditor({ label: 'Job script', onInput: () => { st.edited = editor.value !== st.made; show(); refreshSoon(); } });
  const badge = h('span.calc-badge', { hidden: true, title: 'The script is sent exactly as edited; the fields above no longer change it.' }, 'edited (manual)');
  const reset = h('button.btn.small', { hidden: true, title: 'Make the script from the template and the fields above again', onclick: () => { st.edited = false; refresh(); } }, 'Reset to template');
  const notes = h('div.engine-notes');
  // The job's own folder on the cluster: a new one in the cluster's working folder unless another is chosen.
  const earlier = h('datalist', { id: 'cluster-folders' });
  const folder = h('input', { type: 'text', style: { flex: '1 1 auto', width: 'auto', minWidth: 0 }, spellcheck: false, list: 'cluster-folders', 'aria-label': 'Folder on the cluster', title: 'The job runs here. The folder is made if it does not exist; files in it are never overwritten.',
    oninput: () => { st.folder = folder.value.trim(); refreshSoon(); } });
  const browse = h('button.btn.small', { onclick: async () => {
    const own = (folder.value.trim() || st.suggested).replace(/\/+$/, '');
    const p = await openFolderBrowser(app, app.clusters.list.find((c) => c.id === st.id), parentOf(own), (st.suggested || own).split('/').pop());
    if (p) { folder.value = st.folder = p; refresh(); }
  } }, 'Browse…');
  const partitionField = field('', h('div.row', { style: { margin: 0 } }, inputs.partition, inputs.account));
  const root = h('div.cluster-panel', { hidden: true },
    h('div.grid3', {}, field('Job: cores / memory (MB)', h('div.row', { style: { margin: 0 } }, inputs.cores, inputs.memoryMB)), field('Wall time', inputs.wallTime), partitionField),
    field('Modules', inputs.modules),
    field('Folder on the cluster', h('div.row', { style: { margin: 0 } }, folder, browse, earlier)),
    h('div.calc-input-head', {}, h('span', {}, 'Job script'), h('span.hint', {}, 'sent with the input, as shown'), badge, h('span.grow'), reset),
    editor.root, notes);
  let timer = null;
  const refreshSoon = () => { clearTimeout(timer); st.pending = true; onChange(); timer = setTimeout(refresh, 250); };
  const touch = (key, v) => { if (v === undefined) delete st.touched[key]; else st.touched[key] = v; refreshSoon(); };
  const show = () => { badge.hidden = reset.hidden = !st.edited; editor.root.classList.toggle('edited', st.edited); };

  async function refresh() {
    clearTimeout(timer);
    const my = ++st.seq;
    const p = st.id ? source() : null;
    if (!p) { st.pending = false; if (!st.edited) editor.value = ''; onChange(); return; }
    st.pending = true; onChange();
    try {
      const r = await request('cluster.prepare', { ...p, clusterId: st.id, resources: st.touched, folder: st.folder, ...(st.edited ? { script: editor.value } : {}) });
      if (my !== st.seq) return;
      st.resources = r.resources; st.made = r.script; st.error = '';
      if (!st.folder) { st.suggested = r.folder; if (document.activeElement !== folder) folder.value = r.folder; }
      if (!st.edited) editor.value = r.script;
      for (const [k, el] of Object.entries(inputs)) if (!(k in st.touched) && document.activeElement !== el) el.value = r.resources[k] ?? '';
      clear(notes).append(...r.warnings.map((w) => h('div', {}, w)));
    } catch (e) {
      if (my !== st.seq) return;
      st.error = e.message;
      clear(notes).append(h('div.err', {}, e.message));
    }
    st.pending = false; show(); onChange();
  }

  return {
    root, refresh, refreshSoon, inputs, editor, folder, browse,
    get id() { return st.id; },
    get cluster() { return app.clusters.list.find((c) => c.id === st.id) ?? null; },
    get ready() { return !st.pending && !st.error && !!editor.value.trim(); },
    get why() { return st.error || (st.pending ? 'The job script is being made' : 'There is no job script yet'); },
    get edited() { return st.edited; },
    set(id) {
      if (id !== st.id) { st.touched = {}; st.edited = false; st.folder = st.suggested = folder.value = ''; }   // another cluster has other defaults, another script and other disks
      st.id = id; root.hidden = !id; editor.value = '';
      partitionField.querySelector('.field-label').textContent = this.cluster?.scheduler === 'slurm' ? 'Partition / account' : 'Queue / project';
      const names = [...new Set([...app.jobs.values()].filter((j) => j.remote?.clusterId === id && j.remote.folder?.includes('/')).map((j) => parentOf(j.remote.folder)))];
      clear(earlier).append(...names.map((x) => h('option', { value: x + '/' })));
      refresh();
    },
    params: () => ({ clusterId: st.id, resources: st.touched, script: editor.value, folder: folder.value.trim() || st.suggested }),
  };
}

const parentOf = (p) => { const i = p.lastIndexOf('/'); return i > 0 ? p.slice(0, i) : p.startsWith('/') ? '/' : '~'; };
const inFolder = (p, name) => (p === '/' ? '/' : p + '/') + name;

/** Chooses a folder on the cluster. Resolves with its path, or null. `jobName`: the new folder that is suggested in it. */
export function openFolderBrowser(app, cluster, start, jobName) {
  let at = null, result = null, seq = 0;
  const path = h('input', { type: 'text', spellcheck: false, 'aria-label': 'Folder', onkeydown: (e) => { if (e.key === 'Enter') { e.preventDefault(); e.stopPropagation(); go(path.value.trim()); } } });
  const up = h('button.btn.small', { title: 'The folder above', onclick: () => at?.parent && go(at.parent) }, 'Up');
  const places = h('div.cluster-places'), list = h('div.cluster-folders', { tabIndex: -1 }), errors = h('div.errors');
  const name = h('input', { type: 'text', spellcheck: false, value: jobName, 'aria-label': 'Name of the new folder', oninput: () => mark() });
  const fresh = h('input', { type: 'checkbox', checked: true, onchange: () => mark() });
  const target = h('div.cluster-sub');
  const chosen = () => (!at ? '' : fresh.checked ? (name.value.trim() ? inFolder(at.path, name.value.trim()) : '') : at.path);
  const ok = h('button.btn.primary', { disabled: true, onclick: () => { result = chosen(); dlg.close(); } }, 'Choose');
  const mark = () => {
    const p = chosen();
    name.disabled = !fresh.checked;
    ok.disabled = !p || p === '/' || p === '~' || (fresh.checked && name.value.includes('/'));
    target.textContent = !at ? '' : ok.disabled ? 'Choose a folder in here, or a new one for the job.' : `The job runs in ${p}${at.writable ? '' : '. You may not have the right to write here.'}`;
  };
  async function go(p) {
    const my = ++seq;
    errors.textContent = ''; list.classList.add('busy');
    try {
      const r = await request('cluster.browse', { clusterId: cluster.id, path: p || '~' });
      if (my !== seq) return;
      at = r; path.value = r.path; up.disabled = !r.parent;
      clear(places).append(...r.places.map((x) => h('button.btn.small', { onclick: () => go(x) }, x === '~' ? 'Home' : x)));
      clear(list).append(...r.folders.map((f) => h('button.cluster-folder', { onclick: () => go(inFolder(r.path, f)) }, f)),
        ...(r.folders.length ? [] : [h('div.cluster-sub', {}, 'No folders in here.')]));
      if (r.more) list.append(h('div.cluster-sub', {}, 'There are more: type the path above.'));
      if (r.left) list.append(h('div.cluster-sub', {}, `${r.left} not shown: a job can’t run in a folder with spaces or special characters in its name.`));
      list.scrollTop = 0;
    } catch (e) {
      if (my !== seq) return;
      errors.textContent = e.message;
      if (!at && p !== '~' && e.code === 'remote_folder') { list.classList.remove('busy'); return go('~'); }   // the working folder is made by the first job
    }
    list.classList.remove('busy'); mark();
  }
  let done;
  const closed = new Promise((r) => { done = r; });
  const dlg = modal(`Folder on ${cluster.name}`, h('div.cluster-browser', {},
    h('div.row', {}, path, h('button.btn.small', { onclick: () => go(path.value.trim()) }, 'Go'), up), places, list,
    h('div.row', {}, h('label.check', {}, fresh, 'New folder for this job:'), name), target, errors),
  { width: 560, footer: [h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), ok], onClose: () => { seq++; done(result); } });
  closed.ui = { dlg, go, ok, list, path, errors, fresh, name, at: () => at };
  openFolderBrowser.last = closed.ui;   // for the smoke test
  go(start);
  return closed;
}

// ---------- Settings ▸ Clusters ----------
export function clusterSettingsPage(app, { group, caption }, rerender) {
  const c = app.clusters;
  if (!c.asked) { c.asked = true; c.load().then(rerender, () => {}); }
  const rows = c.list.map((k) => h('div.settings-row', {}, h('label', {}, h('div', {}, k.name), h('div.cluster-sub', {}, `${k.user ? k.user + '@' : ''}${k.host} · ${schedulerName(k.scheduler)} · ${k.folder}`)),
    h('div.settings-ctl', {}, h('button.btn', { onclick: () => openClusterDialog(app, k).then((s) => s && rerender()) }, 'Edit…'),
      h('button.btn', { onclick: async () => {
        if (await prompt.ask({ type: 'question', title: 'Remove Cluster', message: `Remove ${k.name}?`, detail: 'Its settings and job scripts are deleted here. Nothing changes on the cluster.', buttons: ['Remove', 'Cancel'], defaultId: 1, cancelId: 1 }) !== 0) return;
        try { await request('cluster.delete', { clusterId: k.id }); await c.load(); rerender(); } catch (e) { app.error('Couldn’t remove the cluster', e); }
      } }, 'Remove'))));
  return [
    c.sshInstalled ? null : group(null, h('div.settings-caption.warn', {}, c.sshMissing)),
    group('Clusters', ...(rows.length ? rows : [caption('No cluster yet. Add one to send calculations to it from Calculation Setup ▸ Run on.')]),
      h('div.settings-row.cluster-add', {}, h('button.btn.primary', { onclick: () => openClusterDialog(app).then((s) => s && rerender()) }, 'Add Cluster…'))),
    group('Login', caption(c.keyHint || 'VibeView logs in with an SSH key and never asks for a password.'),
      caption('To set up a key, in a terminal: ssh-keygen -t ed25519, then add the text of the .pub file it made to ~/.ssh/authorized_keys on the cluster (many institutes have a web page for it).'),
      caption('VibeView uses the ssh program of Windows with your ssh config, keys and known hosts, and changes none of them. AI agents can’t reach your clusters.')),
  ].filter(Boolean);
}

/** Dialog for one cluster. Resolves with the saved cluster, or null. */
export function openClusterDialog(app, cluster = null) {
  const v = { id: '', name: '', host: '', user: '', port: null, scheduler: 'slurm', folder: '~/vibeview', binPath: '', cores: 4, memoryMB: 8000, wallTime: '24:00:00', partition: '', account: '',
    modules: {}, templates: {}, hostKeyNames: [], ...structuredClone(cluster ?? {}) };
  let standard = {}, program = 'orca', accepted = [], saved = null, testing = 0;
  const hosts = h('datalist', { id: 'cluster-hosts' });
  request('cluster.hosts').then((r) => hosts.append(...r.hosts.map((x) => h('option', { value: x }))), () => {});
  const text = (key, attrs = {}) => { const el = h('input', { type: 'text', spellcheck: false, value: v[key] ?? '', ...attrs, oninput: () => { v[key] = el.value.trim(); } }); return el; };
  const number = (key, attrs = {}) => { const el = h('input', { type: 'number', min: 1, value: v[key] ?? '', ...attrs, oninput: () => { v[key] = el.value ? Math.round(Number(el.value)) : null; } }); return el; };
  const scheduler = select(SCHEDULERS, v.scheduler, (s) => { v.scheduler = s; loadStandard(); });
  const modules = h('input', { type: 'text', spellcheck: false, placeholder: 'names separated by spaces, e.g. orca/6.1 openmpi/4.1', oninput: () => { v.modules[program] = modules.value.trim(); } });
  const script = h('textarea.cluster-script', { spellcheck: false, wrap: 'off', rows: 14, 'aria-label': 'Job script', oninput: () => { if (script.value === standard[program]) delete v.templates[program]; else v.templates[program] = script.value; mark(); } });
  const back = h('button.btn.small', { onclick: () => { delete v.templates[program]; showProgram(); } }, 'Default script');
  const mark = () => { back.disabled = !v.templates[program]; };
  const showProgram = () => { modules.value = v.modules[program] ?? ''; script.value = v.templates[program] ?? standard[program] ?? ''; mark(); };
  const loadStandard = async () => { standard = (await request('cluster.templates', { scheduler: v.scheduler })).scripts; showProgram(); };
  const errors = h('div.errors'), result = h('div.cluster-test');
  const value = () => ({ ...v, port: v.port || null, modules: Object.fromEntries(Object.entries(v.modules).filter(([, m]) => m)) });

  async function test() {
    const my = ++testing;
    errors.textContent = ''; testBtn.disabled = true;
    clear(result).append(h('div', {}, `Connecting to ${v.host || '…'}`));
    try {
      const r = await request('cluster.test', { cluster: value() });
      if (my !== testing) return;
      clear(result).append(...r.steps.map((s) => h('div.cluster-step' + (s.ok ? '.ok' : '.bad'), {}, h('span.cluster-mark', {}, s.ok ? '✓' : '✕'), h('span', {}, `${STEP[s.name] ?? s.name}: ${s.text}`))));
      if (r.scheduler && r.scheduler !== v.scheduler) result.append(h('button.btn.small', { onclick: () => { scheduler.value = v.scheduler = r.scheduler; loadStandard(); test(); } }, `Use ${schedulerName(r.scheduler)}`));
      if (r.hostKey) {
        result.append(h('div.cluster-key', {}, h('div', {}, `This is the first connection to ${v.name || v.host} from here. The server shows this ${r.hostKey.type} host key:`), h('code', {}, r.hostKey.fingerprint),
          h('div', {}, 'Compare it with the fingerprint your cluster publishes (in its documentation, or ask its support). If they differ, someone may be intercepting the connection.'),
          h('button.btn.small', { onclick: async () => {
            try { const a = await request('cluster.acceptHostKey', { fingerprint: r.hostKey.fingerprint }); accepted.push(a.name); v.hostKeyNames = [...new Set([...v.hostKeyNames, a.name])]; test(); } catch (e) { errors.textContent = e.message; }
          } }, 'It Matches: Accept This Key')));
      }
      if (r.code === 'host_key_changed' && v.hostKeyNames.length) {
        result.append(h('button.btn.small', { onclick: async () => {
          if (await prompt.ask({ type: 'warning', title: 'Host Key', message: 'Remove the old host key?', detail: 'Do this only if the cluster’s support has confirmed that its host key changed. The next test shows the new key.', buttons: ['Remove Old Key', 'Cancel'], defaultId: 1, cancelId: 1 }) !== 0) return;
          try { await request('cluster.forgetHostKey', { names: v.hostKeyNames }); v.hostKeyNames = []; test(); } catch (e) { errors.textContent = e.message; }
        } }, 'Remove the Old Key…'));
      }
    } catch (e) { if (my === testing) { clear(result); errors.textContent = e.message; } } finally { if (my === testing) testBtn.disabled = false; }
  }
  const testBtn = h('button.btn', { onclick: test }, 'Test Connection');
  const save = async () => {
    errors.textContent = '';
    try { saved = (await request('cluster.save', { cluster: value() })).cluster; await app.clusters.load(); app.clusters.resume(saved.id); dlg.close(); } catch (e) { errors.textContent = e.message; }
  };
  const legend = h('div.calc-note', {}, 'Filled in for each job: ', app.clusters.placeholders.map((p) => `{${p.name}} ${p.meaning}`).join(', '), '. A line whose value is empty is left out.');
  const body = h('div.cluster-dlg', {}, hosts,
    h('div.grid3', {}, field('Name', text('name', { placeholder: 'e.g. Institute cluster', autofocus: true })), field('Host, or alias from your ssh config', text('host', { list: 'cluster-hosts', placeholder: 'login.example.org' })),
      field('User / port (blank: ssh config)', h('div.row', { style: { margin: 0 } }, text('user', { placeholder: 'user', style: { width: '130px' } }), number('port', { placeholder: '22', max: 65535, style: { width: '70px' } }))),
      field('Scheduler', scheduler), field('Working folder on the cluster', text('folder', { placeholder: '~/vibeview' })), field('Folder of sbatch / qsub', text('binPath', { placeholder: 'found by itself' }))),
    h('div.row', {}, testBtn, h('span.hint', {}, 'Logs in with your SSH key. A password is never asked for.')), result,
    h('div.calc-input-head', {}, h('span', {}, 'Defaults for new jobs')),
    h('div.grid3', {}, field('Cores / memory (MB)', h('div.row', { style: { margin: 0 } }, number('cores', { style: { width: '70px' } }), number('memoryMB', { style: { width: '90px' } }))), field('Wall time', text('wallTime', { placeholder: '24:00:00' })),
      field('Partition or queue / account', h('div.row', { style: { margin: 0 } }, text('partition', { placeholder: 'default', style: { width: '110px' } }), text('account', { placeholder: 'none', style: { width: '110px' } })))),
    h('div.calc-input-head', {}, h('span', {}, 'Job script'), segmented(PROGRAMS.map((p) => ({ value: p, label: PROGRAM_TITLES[p] })), program, (p) => { program = p; showProgram(); }), h('span.grow'), back),
    field('Modules to load', modules), script, legend, errors);
  let done;
  const promise = new Promise((resolve) => { done = resolve; });
  const dlg = modal(cluster ? `Cluster: ${cluster.name}` : 'Add Cluster', body, { width: 820, footer: [h('span.grow'), h('button.btn', { onclick: () => dlg.close() }, 'Cancel'), h('button.btn.primary', { onclick: save }, 'Save')],
    onClose: () => {
      testing++;
      // A key accepted for a cluster that was not saved after all is not kept.
      if (!saved && accepted.length) request('cluster.forgetHostKey', { names: accepted.filter((n) => !app.clusters.list.some((k) => k.hostKeyNames?.includes(n))) }).catch(() => {});
      done(saved);
    } });
  loadStandard().catch((e) => { errors.textContent = e.message; });
  return Object.assign(promise, { dialog: dlg, test, save, value: v, result, errors });
}

/**
 * Smoke hook, VIBEVIEW_SMOKE_DIALOG=cluster:{json}, against the made-up server of a development engine (VIBEVIEW_SSH, VIBEVIEW_FAKE_SSH):
 * cluster (fields), stop: "settings" | "key" | "tested" | "offline" | "setup" | "queued" | "running" | "fetched" | "jobs": where the screenshot is taken.
 */
export async function smokeClusters(app, arg, log, openCalcSetup) {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const until = async (f, ms = 20000) => { for (let t = 0; t < ms; t += 100) { if (f()) return true; await wait(100); } return false; };
  const o = JSON.parse(arg.slice('cluster:'.length) || '{}');
  const c = app.clusters;
  const fail = (m) => { log(`clusters: ${m}`); return { ok: false }; };
  prompt.ask = async (q) => { log(`clusters asked: ${q.message}`); return 0; };
  await c.load();
  if (o.stop === 'jobs') {   // a second start: the jobs of the first are listed again
    for (const k of c.list) await c.check(k.id, true);
    app.command('calc.jobs'); await wait(500);
    log(`clusters: ${[...app.jobs.values()].filter((j) => j.remote).map((j) => `${j.remote.remoteId} ${j.remote.state}`).join(', ')}`);
    return { ok: c.list.length > 0 && [...app.jobs.values()].some((j) => j.remote) };
  }
  const d = openClusterDialog(app, { ...o.cluster, id: '' });
  await wait(400);
  d.test();
  if (!await until(() => d.result.querySelector('.cluster-key'))) return fail(`no host key shown: ${d.result.textContent} ${d.errors.textContent}`);
  log(`clusters key: ${d.result.querySelector('code').textContent}`);
  if (o.stop === 'key') return { ok: true };
  d.result.querySelector('.cluster-key button').click();
  if (!await until(() => d.result.querySelectorAll('.cluster-step').length >= 3)) return fail(`test: ${d.result.textContent} ${d.errors.textContent}`);
  log(`clusters test: ${[...d.result.querySelectorAll('.cluster-step')].map((s) => s.textContent).join(' | ')}`);
  if (o.stop === 'tested') return { ok: true };
  if (o.stop === 'offline') {   // "Never go online" (a smoke run does not write the settings)
    await api.saveSettings({ ...app.settings, neverOnline: true });
    const codes = [];
    for (const m of ['test', 'browse', 'submit', 'poll', 'cancel', 'fetch']) codes.push(await request(`cluster.${m}`, {}).then(() => 'ran', (e) => e.code));
    await d.test();
    log(`clusters offline: ${codes.join(' ')}; ${d.errors.textContent}`);
    return { ok: codes.every((x) => x === 'never_online') };
  }
  d.save();
  if (!await until(() => c.list.length)) return fail(`not saved: ${d.errors.textContent}`);
  if (o.stop === 'settings') { app.command('settings.open', 'clusters'); await wait(400); return { ok: true }; }
  const hd = openCalcSetup(app, 'orca', {});
  hd.choose({ program: 'orca', task: 'optimizeAndFrequencies', methodId: 'B3LYP', basisId: 'def2-SVP', nprocs: 4, memoryMB: 8000 });
  await wait(700);
  hd.runOn(c.list[0].id);
  if (!await until(() => hd.panel.ready && hd.buttons().run)) return fail(`script not ready: ${hd.panel.why}`);
  log(`clusters script:\n${hd.panel.editor.value}`);
  if (o.folder) {   // chosen in the browser: a new folder for the job within o.folder
    const all = [];
    hd.panel.browse.click();
    const b = openFolderBrowser.last;
    if (!await until(() => b.at())) return fail(`folders: ${b.errors.textContent}`);
    all.push(b.at().path);
    await b.go(o.folder); await wait(200);
    log(`clusters folders: ${all[0]} → ${b.at().path}: ${[...b.list.querySelectorAll('.cluster-folder')].map((x) => x.textContent).join(', ')}; ${b.errors.textContent}`);
    if (o.stop === 'browse') return { ok: b.at().path === o.folder };
    b.ok.click();
    if (!await until(() => hd.panel.ready && hd.panel.folder.value.startsWith(o.folder + '/'))) return fail(`folder: ${hd.panel.folder.value} ${hd.panel.why}`);
    log(`clusters folder: ${hd.panel.folder.value}`);
  }
  if (o.stop === 'setup') { hd.dialog.root.querySelector('.modal-body').scrollTop = 1e6; return { ok: true }; }
  hd.run();
  if (!await until(() => [...app.jobs.values()].some((j) => j.remote))) return fail(`not submitted: ${hd.dialog.root.querySelector('.errors')?.textContent}`);
  const job = [...app.jobs.values()].find((j) => j.remote);
  log(`clusters job: ${job.remote.remoteId} ${job.remote.state} in ${job.remote.folder}`);
  for (const want of ['queued', 'running', 'finished']) {   // the made-up queue moves on with every question
    for (let i = 0; i < 3 && job.remote.state !== want; i++) await c.check(job.remote.clusterId, true);
    log(`clusters ${want}: ${job.remote.state} ${job.remote.reason} ${job.lines.length} lines`);
    if (job.remote.state !== want) return fail(`expected ${want}`);
    if (o.stop === want) { if (!o.view) app.command('calc.jobs', job.jobId); await wait(700); return { ok: true }; }
    if (want === 'queued') await c.check(job.remote.clusterId, true);
  }
  if (!await until(() => job.remote.fetched && !job.fetching)) return fail('not fetched');
  await wait(800);
  log(`clusters fetched: ${app.active?.name} ${app.active?.summary?.modeCount} modes`);
  if (o.stop === 'jobs-after') { app.command('calc.jobs', job.jobId); await wait(500); }
  return { ok: (app.active?.summary?.modeCount ?? 0) > 0 };
}
