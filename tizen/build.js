'use strict';
/* Builds the Samsung TV app's files into build/www (README.md says how to sign and install them):
     - public/ as it is, with the Samsung shell (src/) in front of the page's own scripts in index.html;
     - every script turned into JavaScript a 2019 Samsung TV runs (Tizen 5.0's browser is Chromium 63);
     - config.xml with the version from package.json (as three numbers: tizenVersion below), and the icon.
   node build.js [--out dir] */
const fs = require('fs');
const path = require('path');
const esbuild = require('esbuild');
const css = require('lightningcss');
const legacyCss = require('./legacy-css.js');

const ROOT = path.resolve(__dirname, '..');
const out = path.resolve(process.argv.includes('--out') ? process.argv[process.argv.indexOf('--out') + 1] : path.join(__dirname, 'build', 'www'));
const TARGET = 'chrome63';

// "3.4.0-beta.10" -> "3.4.0": Tizen takes numbers only
const version = require(path.join(ROOT, 'package.json')).version;
// A TV's version is three numbers only, and each upload to Seller Office needs a higher one than the last: the third
// holds the patch and the beta (3.4.0-beta.10 → 3.4.10, 3.4.0 → 3.4.99, 3.4.1-beta.2 → 3.4.102), so betas count up
// and the stable version comes after its betas.
const tizenVersion = (() => {
  const m = /^(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?/.exec(version);
  if (!m || (m[4] && +m[4] > 98)) throw new Error(`package.json version ${version}: expected x.y.z or x.y.z-beta.n (n up to 98)`);
  return `${m[1]}.${m[2]}.${+m[3] * 100 + (m[4] ? +m[4] : 99)}`;
})();

fs.rmSync(out, { recursive: true, force: true });
fs.mkdirSync(out, { recursive: true });
fs.cpSync(path.join(ROOT, 'public'), out, { recursive: true });
fs.mkdirSync(path.join(out, 'tizen'), { recursive: true });
for (const f of fs.readdirSync(path.join(__dirname, 'src'))) fs.copyFileSync(path.join(__dirname, 'src', f), path.join(out, 'tizen', f));
fs.copyFileSync(path.join(__dirname, 'node_modules', 'fflate', 'umd', 'index.js'), path.join(out, 'tizen', 'fflate.js'));   // .xml.gz guides (tizen-epg.js)
fs.copyFileSync(path.join(__dirname, 'icon.png'), path.join(out, 'icon.png'));
// TMDB's key (Trending, Top rated, cast photos), as the other apps have it: the environment's TMDB_API_KEY (the
// repository secret, on GitHub Actions). Without it those say they aren't available.
const tmdbKey = String(process.env.TMDB_API_KEY || '').trim();
if (tmdbKey && !/^[A-Za-z0-9._-]+$/.test(tmdbKey)) throw new Error('TMDB_API_KEY: unexpected characters');
const api = path.join(out, 'tizen', 'tizen-api.js');
fs.writeFileSync(api, fs.readFileSync(api, 'utf8').replace("'__AGH_TMDB_KEY__'", JSON.stringify(tmdbKey)));
fs.writeFileSync(path.join(out, 'config.xml'), fs.readFileSync(path.join(__dirname, 'config.xml'), 'utf8').replace(/version="0\.0\.0"/, `version="${tizenVersion}"`));

// The shell first: Samsung's API, what an older browser lacks, the page's server calls and the TV bridge, so tv.js
// finds window.AGHorizonTV and turns into the TV app.
const html = path.join(out, 'index.html');
const shell = ['<script src="$WEBAPIS/webapis/webapis.js"></script>', '<link rel="stylesheet" href="tizen/tizen.css">', '<link rel="stylesheet" href="tizen/legacy.css">',
  '<script src="tizen/polyfills.js"></script>', '<script src="tizen/tizen-mixes.js"></script>', '<script src="tizen/tizen-colormix.js"></script>', '<script src="tizen/fflate.js"></script>', '<script src="tizen/tizen-epg-core.js"></script>', '<script src="tizen/tizen-epg.js"></script>',
  '<script src="tizen/tizen-api.js"></script>', '<script src="tizen/tizen-mkv.js"></script>', '<script src="tizen/tizen-player.js"></script>', '<script src="tizen/tizen-shell.js"></script>'].join('\n');
let page = fs.readFileSync(html, 'utf8');
// The logo's tile: a colour of the theme (var()) inside an SVG symbol, which Chromium 76 doesn't resolve there (the
// whole logo came out one colour): the dark theme's own
page = page.replace('<rect width="64" height="64" rx="14" style="fill: var(--panel-2)"/>', '<rect width="64" height="64" rx="14" fill="#1d2539"/>');
// The page is laid out 1120 wide (Settings › Size can change it, tizen-shell.js) and the TV scales it to the screen
page = page.replace(/<meta name="viewport"[^>]*>/, '<meta name="viewport" content="width=1120">');
if (!page.includes('<script src="js/tv.js"></script>')) throw new Error('index.html: js/tv.js not found');
page = page.replace('<script src="js/tv.js"></script>', `${shell}\n<script src="js/tv.js"></script>`);
fs.writeFileSync(html, page);

// \p{L} and \p{N} in a regular expression came with Chromium 64: the letters and digits of the scripts a guide or
// a playlist is likely to be in, instead (also where the pages match channel names with the guide's: the same here)
const LETTERS = '0-9A-Za-z\\u00AA\\u00B2\\u00B3\\u00B5\\u00B9\\u00BA\\u00BC-\\u00BE\\u00C0-\\u00D6\\u00D8-\\u00F6\\u00F8-\\u024F\\u0370-\\u03FF\\u0400-\\u052F\\u0590-\\u06FF\\u0900-\\u0DFF\\u0E00-\\u0E7F\\u1E00-\\u1FFF\\u3040-\\u30FF\\u3400-\\u9FFF\\uAC00-\\uD7AF';
let n = 0;
const walk = (dir) => fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) => (d.isDirectory() ? walk(path.join(dir, d.name)) : [path.join(dir, d.name)]));
for (const file of walk(out)) {
  if (!file.endsWith('.js') || /[\\/](vendor|tizen[\\/]fflate)/.test(file) || /\.min\.js$/.test(file)) continue;
  let code = fs.readFileSync(file, 'utf8').replace(/\\p\{L\}\\p\{N\}/g, LETTERS);
  if (/\\p\{/.test(code)) throw new Error(`${path.relative(out, file)}: a \\p{…} this build doesn't know how to replace`);
  // minified: less for the TV to read and compile at every start (top-level names, which the scripts share, are kept)
  code = esbuild.transformSync(code, { loader: 'js', target: TARGET, charset: 'utf8', legalComments: 'inline', minify: true }).code;
  fs.writeFileSync(file, code);
  n++;
}
// The style sheets for a 2021 TV's browser (Tizen 6.0: Chromium 76): inset, :is(), nesting and the like turned into
// what it knows; then legacy-css.js (:focus-visible, clamp/min/max, a flex row's gap, color-mix); aspect-ratio's fallbacks are in
// src/legacy.css
let sheets = 0;
for (const file of walk(out)) {
  if (!file.endsWith('.css')) continue;
  const r = css.transform({ filename: file, code: fs.readFileSync(file), targets: { chrome: 76 << 16 }, minify: false });
  // and what lightningcss can't (legacy-css.js); then minified, in a second pass
  const lowered = legacyCss(r.code.toString());
  fs.writeFileSync(file, css.transform({ filename: file, code: Buffer.from(lowered), targets: { chrome: 76 << 16 }, minify: true }).code);
  sheets++;
}
// the colour mixes legacy-css.js made into variables, for tizen-colormix.js to work out
fs.writeFileSync(path.join(out, 'tizen', 'tizen-mixes.js'), `window.tzMixes = ${JSON.stringify(legacyCss.mixes())};\n`);

console.log(`AG Horizon ${version} for Samsung TVs (Tizen ${tizenVersion}, TMDB ${tmdbKey ? 'on' : 'off'}): ${n} scripts for ${TARGET}, ${sheets} style sheets for Chromium 76, in ${path.relative(process.cwd(), out) || '.'}`);
