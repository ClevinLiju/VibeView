// Refit the 3D view after a side panel opens or closes (port of macOS 0.5.2 39d4db2, refitOnResize): once the
// viewport's width has settled (250 ms after its last change), the structure is framed again for the new shape.
// Only panel toggles trigger it; window resizes and splitter drags keep the camera. A residue focus is left alone.
import { $ } from './dom.js';

export function installViewRefit(app) {
  const vp = app.viewport;
  const key = () => { const p = app.settings.panels || {}; return `${!!p.library}|${!!p.inspector}`; };
  let last = key(), pendingAt = 0, timer = 0, width = 0;
  app.on('panels', () => {
    const k = key();
    if (k !== last) { last = k; pendingAt = performance.now(); }
  });
  const el = $('#viewport');
  if (!el || typeof ResizeObserver === 'undefined') return;
  new ResizeObserver(() => {
    const w = el.clientWidth;
    if (w === width) return;
    width = w;
    if (!pendingAt || performance.now() - pendingAt > 1500) return; // a resize long after the toggle is not its own
    clearTimeout(timer);
    timer = setTimeout(() => {
      pendingAt = 0;
      if (vp.residueFocus?.active() || !app.active?.molecule.atoms.length) return;
      vp.fit();
    }, 250);
  }).observe(el);
}
