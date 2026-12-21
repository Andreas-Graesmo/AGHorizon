'use strict';
/*
 * Interface updates (server-rs/src/ui_update.rs), from the outside: the release build of the server, a fake releases
 * page on 127.0.0.1 and a signing key of the test's own, in minisign's format as Tauri's signer writes it.
 * Skipped like test/server/http.test.js when the server isn't built.
 */
const test = require('node:test');
const assert = require('node:assert');
const { spawn, execFileSync } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');

const root = path.join(__dirname, '..', '..');
const RUST = path.join(root, 'server-rs', 'target', 'release', `aghorizon-server-rs${process.platform === 'win32' ? '.exe' : ''}`);
// the tests' own release key and fake releases are used only by a build for the tests (server-rs/src/util.rs)
const notBuilt = !fs.existsSync(RUST) ? `the server isn't built (${RUST}: cd server-rs && AGH_TEST_HOOKS=1 cargo build --release)`
  : String(require('child_process').spawnSync(RUST, ['--test-hooks']).stdout).trim() !== 'true'
    ? 'the server is not a build for the tests (cd server-rs && AGH_TEST_HOOKS=1 cargo build --release)' : '';
if (notBuilt) {
  if (process.env.AGH_SERVER_TESTS) throw new Error(notBuilt);
  test('interface updates', { skip: notBuilt }, () => {});
  return;
}

/* ───────────── a minisign key, and signatures as `tauri signer sign` makes them ───────────── */
const b64 = (b) => Buffer.from(b).toString('base64');
function makeKey() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
  const raw = Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url');
  const keynum = crypto.randomBytes(8);
  const file = `untrusted comment: minisign public key: ${keynum.toString('hex').toUpperCase()}\n${b64(Buffer.concat([Buffer.from('Ed'), keynum, raw]))}\n`;
  return { privateKey, keynum, pubkey: b64(file) };
}
// prehashed ("ED", what minisign and Tauri write): the signature is over the file's BLAKE2b-512
function sign(key, data) {
  const sig = crypto.sign(null, crypto.createHash('blake2b512').update(data).digest(), key.privateKey);
  const trusted = `timestamp:${Math.floor(Date.now() / 1000)}\tfile:package.tar.gz`;
  const global = crypto.sign(null, Buffer.concat([sig, Buffer.from(trusted)]), key.privateKey);
  return b64(`untrusted comment: signature from tauri secret key\n${b64(Buffer.concat([Buffer.from('ED'), key.keynum, sig]))}\ntrusted comment: ${trusted}\n${b64(global)}\n`);
}

/* ───────────── pages, packages and the releases that carry them ───────────── */
let tmp, key, releases, relPort;
const files = new Map();   // URL path -> body
const NATIVE = { desktop: 'native-desktop-1', tv: 'native-tv-1' };

function pages(dir, version, native = NATIVE, extra = {}) {
  fs.mkdirSync(path.join(dir, 'js'), { recursive: true });
  fs.writeFileSync(path.join(dir, 'index.html'), `<!doctype html><title>pages ${version}</title>`);
  fs.writeFileSync(path.join(dir, 'js', 'app.js'), `window.v = '${version}';`);
  fs.writeFileSync(path.join(dir, 'ui.json'), JSON.stringify({ version, native }));
  for (const [f, body] of Object.entries(extra)) fs.writeFileSync(path.join(dir, f), body);
}
// publishes a release's interface update: ui.json, the package and its signature
function release(version, { native = NATIVE, inner = native, signWith = key, tamper = false } = {}) {
  const src = path.join(tmp, `src-${version}`);
  pages(src, version, inner);
  const file = `AG-Horizon-UI-${version}.tar.gz`;
  const tgz = path.join(tmp, file);
  execFileSync('tar', ['-czf', tgz, '-C', src, '.']);
  let pkg = fs.readFileSync(tgz);
  const sig = sign(signWith, pkg);
  if (tamper) { pkg = Buffer.from(pkg); pkg[pkg.length - 30] ^= 1; }
  const dir = `/releases/download/v${version}/`;
  files.set(dir + 'ui.json', JSON.stringify({ version, native, file }));
  files.set(dir + file, pkg);
  files.set(dir + file + '.sig', sig);
  return `http://127.0.0.1:${relPort}${dir}ui.json`;
}

function startServer() {
  const child = spawn(RUST, ['0'], {
    env: {
      ...process.env, AGH_NO_STDIN_WATCH: '1', AGH_DATA_DIR: '',
      PUBLIC_DIR: path.join(tmp, 'builtin'), AGH_UI_DIR: path.join(tmp, 'ui'),
      AGH_UI_PUBKEY: key.pubkey, AGH_UI_RELEASES: `http://127.0.0.1:${relPort}/releases/`,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let log = '';
  child.stderr.on('data', (d) => { log += d; });
  return new Promise((resolve, reject) => {
    let out = '';
    child.stdout.on('data', (d) => {
      out += d;
      const m = /READY (\d+)/.exec(out);
      if (m) resolve({ child, port: Number(m[1]), log: () => log });
    });
    child.on('exit', (code) => reject(new Error(`server exited (${code}): ${out}${log}`)));
  });
}
async function stop(s) { s.child.kill(); await new Promise((r) => s.child.once('exit', r)); }
const api = async (s, p, body) => {
  const r = await fetch(`http://127.0.0.1:${s.port}${p}`, body === undefined ? {} : { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) });
  return { status: r.status, json: r.headers.get('content-type')?.includes('json') ? await r.json() : null, text: r.headers.get('content-type')?.includes('json') ? '' : await r.text() };
};
const title = async (s) => /<title>([^<]*)/.exec((await api(s, '/')).text)?.[1];

test.before(async () => {
  tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'agh-ui-'));
  key = makeKey();
  pages(path.join(tmp, 'builtin'), '3.2.0');
  releases = http.createServer((req, res) => {
    const body = files.get(req.url.split('?')[0]);
    if (body === undefined) { res.writeHead(404).end('nope'); return; }
    res.writeHead(200).end(body);
  });
  await new Promise((r) => releases.listen(0, '127.0.0.1', r));
  relPort = releases.address().port;
});
test.after(() => { releases.close(); fs.rmSync(tmp, { recursive: true, force: true }); });

test('a newer interface for the same app is fetched, checked, and used once applied, and after a restart', async () => {
  let s = await startServer();
  try {
    assert.deepStrictEqual((await api(s, '/api/ui')).json, { version: '3.2.0', builtin: '3.2.0', ready: null, native: NATIVE.desktop, kind: 'desktop', available: true });
    assert.strictEqual(await title(s), 'pages 3.2.0');
    // only this repository's releases (here: the fake ones), only a ui.json
    for (const url of ['https://example.com/releases/download/v9.9.9/ui.json', `http://127.0.0.1:${relPort}/releases/download/v3.2.1/other.json`, `http://127.0.0.1:${relPort}/releases/../x/ui.json`]) {
      assert.strictEqual((await api(s, '/api/ui/check', { url })).status, 400, url);
    }
    const url = release('3.2.1');
    assert.deepStrictEqual((await api(s, '/api/ui/check', { url })).json, { state: 'ready', version: '3.2.1' });
    assert.strictEqual(await title(s), 'pages 3.2.0', 'not before it is applied');
    assert.strictEqual((await api(s, '/api/ui')).json.ready, '3.2.1');
    // asked again: nothing new to fetch, it waits to be used
    assert.deepStrictEqual((await api(s, '/api/ui/check', { url })).json, { state: 'ready', version: '3.2.1' });
    assert.deepStrictEqual((await api(s, '/api/ui/apply', {})).json, { state: 'applied', version: '3.2.1' });
    assert.strictEqual(await title(s), 'pages 3.2.1');
    assert.match((await api(s, '/js/app.js')).text, /3\.2\.1/);
    assert.strictEqual((await api(s, '/api/ui')).json.version, '3.2.1');
    assert.deepStrictEqual((await api(s, '/api/ui/check', { url })).json, { state: 'current', version: '3.2.1' });
    await api(s, '/api/ui/ok', {});
  } finally { await stop(s); }
  // confirmed: used from the start, every time
  for (let i = 0; i < 2; i++) {
    s = await startServer();
    try { assert.strictEqual(await title(s), 'pages 3.2.1'); } finally { await stop(s); }
  }
});

test('a package that is tampered with, signed by another key, or for other native parts is not used', async () => {
  const s = await startServer();
  try {
    let r = await api(s, '/api/ui/check', { url: release('3.2.2', { tamper: true }) });
    assert.strictEqual(r.status, 502);
    assert.match(r.json.error, /signature/);
    r = await api(s, '/api/ui/check', { url: release('3.2.3', { signWith: makeKey() }) });
    assert.strictEqual(r.status, 502);
    assert.match(r.json.error, /signature/);
    // the release says it is for another app: a full update is needed
    r = await api(s, '/api/ui/check', { url: release('3.2.4', { native: { desktop: 'other', tv: 'other' } }) });
    assert.deepStrictEqual(r.json, { state: 'incompatible', version: '3.2.4' });
    // its ui.json says it fits, the signed package inside says otherwise: the package wins
    r = await api(s, '/api/ui/check', { url: release('3.2.5', { inner: { desktop: 'other', tv: 'other' } }) });
    assert.strictEqual(r.status, 502);
    assert.match(r.json.error, /another version of the app/);
    assert.strictEqual((await api(s, '/api/ui')).json.ready, '3.2.1', 'still the one it had');
    assert.strictEqual(await title(s), 'pages 3.2.1');
    // nothing half-unpacked is left behind
    assert.deepStrictEqual(fs.readdirSync(path.join(tmp, 'ui')).sort(), ['3.2.1', 'state.json']);
  } finally { await stop(s); }
});

test('applying new pages and quitting before they say they started is not a failed start', async () => {
  let s = await startServer();
  try {
    assert.strictEqual((await api(s, '/api/ui/check', { url: release('3.2.5-1') })).json.state, 'ready');
    assert.strictEqual((await api(s, '/api/ui/apply', {})).json.state, 'applied');
  } finally { await stop(s); }   // closed at once: the reloaded page never said it started
  for (let i = 0; i < 2; i++) {   // the next start tries them, and they start
    s = await startServer();
    try { assert.strictEqual(await title(s), 'pages 3.2.5-1'); await api(s, '/api/ui/ok', {}); } finally { await stop(s); }
  }
});

test('pages that never say they started are dropped at the next start: back to the built-in ones', async () => {
  let s = await startServer();
  try {
    assert.deepStrictEqual((await api(s, '/api/ui/check', { url: release('3.2.6') })).json, { state: 'ready', version: '3.2.6' });
  } finally { await stop(s); }
  s = await startServer();   // tries 3.2.6; the page never calls /api/ui/ok
  try { assert.strictEqual(await title(s), 'pages 3.2.6'); } finally { await stop(s); }
  s = await startServer();
  try {
    assert.strictEqual(await title(s), 'pages 3.2.0');
    assert.match(s.log(), /3\.2\.6 did not start/);
    // and it isn't fetched again
    assert.deepStrictEqual((await api(s, '/api/ui/check', { url: release('3.2.6') })).json, { state: 'incompatible', version: '3.2.6' });
  } finally { await stop(s); }
});

test('a full update with newer built-in pages wins over an older package', async () => {
  const s0 = await startServer();
  try {
    assert.strictEqual((await api(s0, '/api/ui/check', { url: release('3.2.7') })).json.state, 'ready');
    await api(s0, '/api/ui/apply', {});
    await api(s0, '/api/ui/ok', {});
  } finally { await stop(s0); }
  pages(path.join(tmp, 'builtin'), '3.3.0', { desktop: 'native-desktop-2', tv: 'native-tv-2' });
  const s = await startServer();
  try {
    assert.strictEqual(await title(s), 'pages 3.3.0');
    assert.deepStrictEqual(fs.readdirSync(path.join(tmp, 'ui')), ['state.json']);
  } finally { await stop(s); }
});
