// Bundles the renderer with esbuild (three.js is bundled locally, no CDN).
const path = require('path');
const fs = require('fs');
const esbuild = require('esbuild');

const root = path.resolve(__dirname, '..');
const watch = process.argv.includes('--watch');

async function main() {
  if (!['icon.ico', 'logo.png'].every((f) => fs.existsSync(path.join(root, 'build', f)))) require(path.join(root, 'build', 'make-icon.js'));
  const opts = {
    entryPoints: [path.join(root, 'renderer', 'src', 'main.js')],
    bundle: true,
    outfile: path.join(root, 'renderer', 'dist', 'bundle.js'),
    format: 'iife',
    platform: 'browser',
    target: ['chrome130'],
    sourcemap: true,
    minify: !watch && !process.argv.includes('--no-minify'),
    legalComments: 'linked',
    logLevel: 'info',
    loader: { '.png': 'dataurl' },   // build/logo.png (About dialog)
  };
  if (watch) {
    const ctx = await esbuild.context(opts);
    await ctx.watch();
  } else {
    await esbuild.build(opts);
  }
}

main().catch((e) => { console.error(e); process.exit(1); });
