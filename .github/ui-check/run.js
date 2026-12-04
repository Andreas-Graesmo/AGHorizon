'use strict';
// One-off: does an installed 3.2.1-beta.0 take 3.2.1-beta.1's interface update on Windows? (removed afterwards)
const { chromium } = require('playwright');
const { spawn, spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const exe = path.join(process.env.LOCALAPPDATA, 'AG Horizon', 'ag-horizon.exe');
const data = path.join(process.env.APPDATA, 'app.aghorizon.desktop');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const api = async (p) => { try { return await (await fetch('http://127.0.0.1:47831' + p)).json(); } catch (e) { return String(e); } };
const show = (label, v) => console.log(`${label}: ${typeof v === 'string' ? v : JSON.stringify(v)}`);
async function launch(n) {
  console.log(`\n===== start ${n} =====`);
  const child = spawn(exe, [], { cwd: path.dirname(exe), env: { ...process.env, AGH_DEVTOOLS_PORT: '9333', AGH_NO_DIALOG: '1' }, stdio: ['ignore', 'pipe', 'pipe'] });
  child.stderr.on('data', (d) => process.stdout.write(`  [stderr] ${d}`));
  child.stdout.on('data', (d) => process.stdout.write(`  [stdout] ${d}`));
  let browser = null, page = null;
  for (let i = 0; i < 60 && !browser; i++) { try { browser = await chromium.connectOverCDP('http://127.0.0.1:9333'); } catch { await sleep(500); } }
  for (let i = 0; i < 60 && browser && !page; i++) { page = browser.contexts().flatMap((c) => c.pages()).find((p) => p.url().startsWith('http://127.0.0.1:47831')) || null; if (!page) await sleep(500); }
  if (page) {
    page.on('console', (m) => console.log(`  [console.${m.type()}] ${m.text()}`));
    page.on('pageerror', (e) => console.log(`  [pageerror] ${e.message}`));
    page.on('request', (r) => { if (/\/api\/ui|github/.test(r.url())) console.log(`  [request] ${r.method()} ${r.url()} ${r.postData() || ''}`); });
    page.on('response', (r) => { if (/\/api\/ui|github/.test(r.url())) console.log(`  [response] ${r.status()} ${r.url()}`); });
  }
  return { child, browser, page };
}
function kill() { spawnSync('taskkill', ['/F', '/T', '/IM', 'ag-horizon.exe']); }
(async () => {
  show('installed', fs.existsSync(exe));
  show('built-in ui.json', fs.readFileSync(path.join(path.dirname(exe), 'public', 'ui.json'), 'utf8'));
  let a = await launch(1);
  show('/api/ui at start', await api('/api/ui'));
  for (let t = 0; t < 12; t++) {
    await sleep(5000);
    const st = await api('/api/ui');
    show(`/api/ui after ${(t + 1) * 5}s`, st);
    if (st && st.ready) break;
  }
  if (a.page) {
    show('page: channel, autoUpdate', await a.page.evaluate(() => [typeof updChannel === 'function' ? updChannel() : '?', localStorage.getItem('tuner.autoUpdate')]).catch((e) => String(e)));
    show('page: uiUpd', await a.page.evaluate(() => typeof uiUpd === 'object' ? uiUpd : 'no uiUpd (old pages?)').catch((e) => String(e)));
    show('page: upd', await a.page.evaluate(() => typeof upd === 'object' ? upd : '?').catch((e) => String(e)));
  }
  show('ui folder', fs.existsSync(path.join(data, 'ui')) ? fs.readdirSync(path.join(data, 'ui')) : 'none');
  if (fs.existsSync(path.join(data, 'ui', 'state.json'))) show('state.json', fs.readFileSync(path.join(data, 'ui', 'state.json'), 'utf8'));
  kill(); await sleep(3000);
  a = await launch(2);
  await sleep(8000);
  show('/api/ui after restart', await api('/api/ui'));
  if (a.page) show('page title/version', await a.page.evaluate(() => [document.title, typeof uiVersion === 'function' ? uiVersion() : '?']).catch((e) => String(e)));
  if (fs.existsSync(path.join(data, 'ui', 'state.json'))) show('state.json', fs.readFileSync(path.join(data, 'ui', 'state.json'), 'utf8'));
  kill();
  process.exit(0);
})().catch((e) => { console.error(e); kill(); process.exit(1); });
