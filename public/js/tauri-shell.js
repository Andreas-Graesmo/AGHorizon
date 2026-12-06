'use strict';
/*
 * The desktop bridge (window.tunerDesktop) for the Tauri app.
 * Does nothing on Android TV (tv.js)
 * and in a plain browser (no window.__TAURI__). Defined synchronously: downloads.js reads it as soon as it loads.
 *   downloads.* and sync.*  → the app's `downloads` / `sync` commands (src-tauri/src/main.rs); their engines run in
 *                             the server sidecar (desktop/), the folder dialogs, Explorer and the keychain in Rust
 *   window, displays        → Tauri's window API
 *   updater.*               → the app's `updater` command (src-tauri/src/updater.rs); the Test channel's release is
 *                             found here through the GitHub API, as on Android TV (tv.js)
 */
(() => {
  if (window.tunerDesktop || window.AGHorizonTV || !window.__TAURI__) return;
  const T = window.__TAURI__;
  const invoke = T.core.invoke;
  const win = () => T.window.getCurrentWindow();
  const platform = /Windows/.test(navigator.userAgent) ? 'win32' : /Mac/.test(navigator.userAgent) ? 'darwin' : 'linux';
  // style.css: video on Windows (html.win-shell video)
  if (platform === 'win32') document.documentElement.classList.add('win-shell');
  const dl = (op) => (...args) => invoke('downloads', { op, args });
  const sy = (op) => (...args) => invoke('sync', { op, args });
  const up = (op, ...args) => invoke('updater', { op, args });
  const REPO = 'Andreas-Graesmo/AGHorizon';
  const gh = (p) => fetch(`https://api.github.com/repos/${REPO}/${p}`, { headers: { Accept: 'application/vnd.github+json' } });

  // Test channel (decision 0.6): the newest published release, beta or not, that is a Tauri build (has latest.json).
  // Its latest.json goes to the app, which takes it only from this repository. null: use Stable's.
  async function testManifest() {
    try {
      const [r, current] = await Promise.all([gh('releases?per_page=30'), T.app.getVersion()]);
      if (!r.ok) return null;
      let best = null;
      for (const rel of await r.json()) {
        const asset = !rel.draft && (rel.assets || []).find((a) => a.name === 'latest.json');
        if (asset && tvVersionCompare(rel.tag_name, '0.0.0') > 0 && (!best || tvVersionCompare(rel.tag_name, best.tag) > 0)) best = { tag: rel.tag_name, url: asset.browser_download_url };
      }
      return best && tvVersionCompare(best.tag, current) > 0 ? best.url : null;
    } catch { return null; }   // offline, or GitHub's limit for the hour: Stable's
  }

  // The sync files are bytes; the commands carry JSON, so base64 on the way (a Uint8Array would become {"0": …}).
  const toB64 = (u8) => { let s = ''; const b = new Uint8Array(u8); for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode.apply(null, b.subarray(i, i + 0x8000)); return btoa(s); };
  const fromB64 = (b64) => { const s = atob(b64 || ''); const out = new Uint8Array(s.length); for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i); return out; };

  // Monitors: Tauri has no numeric display id, so "name@x,y" stands in.
  async function displays() {
    const [all, primary] = await Promise.all([T.window.availableMonitors(), T.window.primaryMonitor()]);
    const key = (m) => `${m.name}@${m.position.x},${m.position.y}`;
    return all.map((m, i) => ({
      id: key(m),
      label: ((n) => (n ? `Display ${n[1]}` : m.name))(/DISPLAY(\d+)$/i.exec(m.name || '')) || `Display ${i + 1}`,
      primary: !!primary && key(primary) === key(m),
      width: Math.round(m.size.width / (m.scaleFactor || 1)),
      height: Math.round(m.size.height / (m.scaleFactor || 1)),
    }));
  }

  window.tunerDesktop = {
    displays,
    async focusWindow() { const w = win(); await w.unminimize(); await w.show(); await w.setFocus(); },
    async appInfo() {
      return { version: await T.app.getVersion(), platform, arch: 'x64', ...(await up('info')) };
    },
    // the window starts hidden behind the start-up window (main.rs open_splash): this shows it and closes that
    ready() { invoke('splash', { op: 'done' }).catch(() => win().show().catch(() => {})); },
    // the start-up window: what the page is doing ({ text, sub, pct, later, accent }); Later there starts the app
    splash: {
      say: (state) => invoke('splash', { op: 'say', state }).catch(() => {}),
      onLater(cb) { T.event.listen('splash:later', () => cb()); },
    },
    titleBar() {},                               // the HTML caption buttons are drawn by the page (titleBar below)
    updater: {
      status: () => up('status'),
      async check() { const ch = (await up('info')).channel; return up('check', ch === 'test' ? await testManifest() : null); },
      download: () => up('download'),
      install: () => up('install'),
      openReleases: () => up('open'),
      setChannel: (c) => up('setChannel', c),
      onStatus(cb) { T.event.listen('updater:status', (e) => cb(e.payload)); },
      // "What's new?": the Markdown written on the version's GitHub release (as on Android TV)
      async notes(version) {
        const none = { error: 'No release notes were found for this version.' };
        if (!/^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$/.test(String(version))) return none;
        try {
          const r = await gh(`releases/tags/v${version}`);
          if (r.status === 404) return none;
          if (!r.ok) throw new Error('GitHub answered ' + r.status);
          return { body: String((await r.json()).body || '') };
        } catch (e) { return { error: 'Couldn’t fetch the release notes: ' + String((e && e.message) || e).slice(0, 120) }; }
      },
    },
    downloads: {
      list: dl('list'), add: dl('add'), pause: dl('pause'), resume: dl('resume'), reorder: dl('reorder'),
      remove: (id, deleteFile) => invoke('downloads', { op: 'remove', args: [id, !!deleteFile] }),
      reveal: dl('reveal'), openFolder: dl('openFolder'), chooseFolder: dl('chooseFolder'),
      setOption: dl('setOption'), setWatching: dl('setWatching'), orphans: dl('orphans'), adopt: dl('adopt'),
      onChange(cb) { T.event.listen('downloads:changed', (e) => cb(e.payload)); },
    },
    sync: {
      info: sy('info'), getCode: sy('getCode'), setCode: (code) => invoke('sync', { op: 'setCode', args: [String(code || '')] }),
      chooseFolder: sy('chooseFolder'),
      async folderList(vault) { return (await invoke('sync', { op: 'folderList', args: [vault] })).map((f) => ({ ...f, blob: fromB64(f.blob) })); },
      folderPut: (vault, device, blob) => invoke('sync', { op: 'folderPut', args: [vault, device, toB64(blob)] }),
      folderRemove: (vault, device) => invoke('sync', { op: 'folderRemove', args: [vault, device || null] }),
    },
  };

  /* ───────────── Windows integration ───────────── */
  const cmd = (op, label) => invoke('popups', { op, label }).catch(() => {});

  // 4.2 the title bar: the top bar drags the window (double-click maximises), except its buttons and the search box;
  // the window's own buttons at its right end
  function titleBar() {
    const bar = document.getElementById('topbar');
    if (!bar || bar.querySelector('.win-ctl')) return;
    document.documentElement.classList.add('tauri-shell');
    bar.setAttribute('data-tauri-drag-region', 'deep');
    const search = document.getElementById('topSearch');
    if (search) search.setAttribute('data-tauri-drag-region', 'false');
    const ICON = {
      min: '<svg viewBox="0 0 10 10"><path d="M0 5.5h10"/></svg>',
      max: '<svg viewBox="0 0 10 10"><rect x=".5" y=".5" width="9" height="9"/></svg>',
      restore: '<svg viewBox="0 0 10 10"><rect x=".5" y="2.5" width="7" height="7"/><path d="M2.5 2.5v-2h7v7h-2"/></svg>',
      close: '<svg viewBox="0 0 10 10"><path d="M0 0l10 10M10 0L0 10"/></svg>',
    };
    const box = document.createElement('div');
    box.className = 'win-ctl';
    box.innerHTML = `<button type="button" class="min" aria-label="Minimise" title="Minimise">${ICON.min}</button>`
      + `<button type="button" class="max" aria-label="Maximise" title="Maximise">${ICON.max}</button>`
      + `<button type="button" class="close" aria-label="Close" title="Close">${ICON.close}</button>`;
    // macOS: the system's own traffic lights sit over the top bar's left end (main.rs), so no buttons of our own
    if (platform === 'darwin') {
      const html = document.documentElement;
      html.classList.add('tauri-mac');
      // in macOS fullscreen the traffic lights hide: the top bar then needs no room for them
      const full = async () => html.classList.toggle('win-full', await win().isFullscreen().catch(() => false));
      win().onResized(full);
      full();
      return;
    }
    bar.appendChild(box);
    const max = box.querySelector('.max');
    box.querySelector('.min').addEventListener('click', () => win().minimize());
    max.addEventListener('click', () => win().toggleMaximize());
    box.querySelector('.close').addEventListener('click', () => win().close());
    const sync = async () => {
      const on = await win().isMaximized().catch(() => false);
      max.innerHTML = on ? ICON.restore : ICON.max;
      max.setAttribute('aria-label', on ? 'Restore' : 'Maximise');
      max.title = on ? 'Restore' : 'Maximise';
    };
    win().onResized(sync);
    sync();
  }

  // 4.3 / 4.4 picture-in-picture and the mirror window are Tauri windows handed over on window.open (Rust). Two
  // things the page can't do itself there: a window it closes stays on screen, so remove it once closed;
  // and frameless windows are dragged by asking the app (PiP by its top bar, the mirror anywhere but its controls).
  const popupsOpen = {};
  const nativeOpen = window.open.bind(window);
  window.open = function (url, name, features) {
    const w = nativeOpen(url, name, features);
    const label = name === 'ag-horizon-pip' ? 'pip' : name === 'tuner-mirror' ? 'mirror' : null;
    if (w && label) watchPopup(w, label);
    return w;
  };
  function watchPopup(w, label) {
    popupsOpen[label] = w;
    const drag = (e) => {
      if (e.button !== 0 || e.target.closest('button, input, select, a, .m-volpop, [role="slider"]')) return;
      if (label === 'pip' && !e.target.closest('.p-top')) return;
      cmd('drag', label);
    };
    let doc = null;
    const iv = setInterval(() => {
      if (w.closed) { clearInterval(iv); delete popupsOpen[label]; setTimeout(() => cmd('destroy', label), 150); return; }
      try { if (w.document !== doc && w.document.body) { doc = w.document; doc.addEventListener('mousedown', drag, true); } } catch { /* navigating */ }
    }, 250);
  }

  // 4.5 element fullscreen (player, Multiview tiles) fills only the webview in WebView2: make the window fullscreen too.
  // Not on macOS: WebKit there moves the element into a native fullscreen window of its own, and making the app window
  // fullscreen at the same time makes that transition fail, so the player left fullscreen at once (seen on a Mac).
  if (platform !== 'darwin') {
    // main.rs main_window: on the screen most of the window is on, all of it (a window across two screens went full
    // screen between them), without the minimum size (wider than a portrait screen); back where it was afterwards.
    // An app from before 3.4 has no such command: the window API as then.
    document.addEventListener('fullscreenchange', async () => {
      const on = !!document.fullscreenElement;
      try { await invoke('main_window', { op: on ? 'fullscreen' : 'windowed' }); return; } catch { /* older app */ }
      if (on) await win().setMinSize(null).catch(() => {});
      await win().setFullscreen(on).catch(() => {});
      if (!on) win().setMinSize(new (T.dpi || T.window).LogicalSize(760, 520)).catch(() => {});
    });
  }
  // Escape leaves fullscreen (WebView2 in Tauri doesn't do it by itself: found by e2e)
  document.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && document.fullscreenElement) document.exitFullscreen().catch(() => {});
  }, true);

  // 4.6 the screen stays on while a video plays. WebView2 grants the Wake Lock API;
  // WebKit (macOS, Linux) denies it, so there the app holds it natively (keep_awake in main.rs)
  let wake = null, native = false, busy = false;
  const videos = () => [...document.querySelectorAll('video'), ...Object.values(popupsOpen).flatMap((w) => { try { return [...w.document.querySelectorAll('video')]; } catch { return []; } })];
  async function syncWake() {
    if (busy) return;
    busy = true;
    try {
      const want = document.visibilityState === 'visible' && videos().some((v) => !v.paused && !v.ended && v.readyState > 2);
      if (want && !wake && !native) {
        try {
          if (!navigator.wakeLock) throw new Error('no Wake Lock API');
          wake = await navigator.wakeLock.request('screen');
          wake.addEventListener('release', () => { wake = null; });
        } catch {
          native = await invoke('keep_awake', { on: true }).catch(() => false);
        }
      } else if (!want) {
        if (wake) { const l = wake; wake = null; l.release().catch(() => {}); }
        if (native) { native = false; await invoke('keep_awake', { on: false }).catch(() => {}); }
      }
    } finally { busy = false; }
  }
  for (const t of ['playing', 'pause', 'ended', 'emptied']) document.addEventListener(t, syncWake, true);
  document.addEventListener('visibilitychange', syncWake);
  setInterval(syncWake, 10000);

  // for e2e/tauri-windows.js
  window.__aghShell = { wakeLockHeld: () => !!wake || native };

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', titleBar); else titleBar();
})();
