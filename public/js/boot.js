'use strict';
/* AG Horizon – start-up. Everything else is defined in the other files; this wires it together and opens the first page. */

applyTheme();
updateSwitcher();
syncNavState();
updatePlayerChrome();

// Keep the "on now" lines, progress bars and the red "now" marker fresh.
setInterval(() => {
  if (document.hidden || ui.route !== 'ws' || ws.mode !== 'live') return;
  if (ws.lv === 'channels') { renderLiveList(); renderLiveInfo(); } else { renderGuide(); placeNowLine(); }
}, 30000);

/* Drop an .m3u / .m3u8 file anywhere on the window to add it as a playlist. */
let dragDepth = 0;
const isFileDrag = (e) => e.dataTransfer && [...(e.dataTransfer.types || [])].includes('Files');
window.addEventListener('dragenter', (e) => { if (isFileDrag(e)) { dragDepth++; document.body.classList.add('dropping'); } });
window.addEventListener('dragleave', (e) => { if (isFileDrag(e) && --dragDepth <= 0) { dragDepth = 0; document.body.classList.remove('dropping'); } });
window.addEventListener('dragover', (e) => { if (isFileDrag(e)) e.preventDefault(); });
window.addEventListener('drop', async (e) => {
  if (!isFileDrag(e)) return;
  e.preventDefault();
  dragDepth = 0;
  document.body.classList.remove('dropping');
  const files = [...e.dataTransfer.files].filter((f) => /\.(m3u8?|txt)$/i.test(f.name));
  if (!files.length) { toast('Drop an .m3u or .m3u8 playlist file.', 'err'); return; }
  let last = null;
  for (const f of files) {
    const text = await f.text();
    if (!/#EXTM3U|#EXTINF/.test(text.slice(0, 4000))) { toast(`“${f.name}” does not look like an M3U playlist.`, 'err'); continue; }
    const p = { id: uidOf(), name: f.name.replace(/\.[^.]+$/, ''), type: 'file', fileName: f.name, epgUrl: '', ua: '', added: Date.now() };
    await idb.put('file:' + p.id, text);
    state.playlists.push(p);
    last = p;
  }
  if (!last) return;
  savePlaylists();
  uiPlaylistsChanged();
  toast(files.length > 1 ? 'Playlists added' : 'Playlist added');
  openWorkspace(last.id, 'live');
});

go('dashboard', { push: false });
// desktop app: the window is hidden until this first view has been drawn (after the next frame). Not after the
// reload that brings in an interface update (ui.js, uiUpdApplySoon): the window was hidden or minimised on purpose.
const uiReloaded = (() => { try { const v = sessionStorage.getItem('agh.uiReload'); sessionStorage.removeItem('agh.uiReload'); return !!v; } catch { return false; } })();
// the start-up screen (ui.js, updStartup): from the first frame, while the app looks for an update. Only in the apps,
// only when the app starts (not when the page loads again for another profile), and not after a reload that already
// brought an update in, nor after the restart of a full update (updJustInstalled).
if ((window.__TAURI__ || TV) && appFirstLoad && !uiReloaded && !updStartupReloaded() && !updJustInstalled() && LS.get('tuner.autoUpdate', true)) splashShow();
// (with the desktop apps' own start-up window, the app shows when that is done: splashHide)
if (!uiReloaded || TV) requestAnimationFrame(() => setTimeout(() => { if (!bootSplash.native || !bootSplash.el) tunerDesktop.ready(); }));

/* Every playlist when the app starts (last used one first): from the copy kept from last time when there is one,
   which is then checked with the provider in the background (core.js loadList), else from the provider. */
async function startupReload() {
  const heroReady = () => { if (!state.heroWait) return; state.heroWait = false; if (ui.route === 'dashboard') renderDashboard(); startMark('dashboard', null, null); };   // drawn: then ready
  let waiting = false;   // the hero's lists are on their way
  const lastSaved = LS.get('tuner.lastPid', '');
  const last = playlistById(lastSaved) ? lastSaved : (state.playlists[0] && state.playlists[0].id);
  const order = [...state.playlists].sort((x, y) => (y.id === last) - (x.id === last));
  for (const p of order) {
    if (!playlistById(p.id)) continue;
    // the last-used playlist's movies and series (Xtream: lists of their own) start with its live channels, not after
    const early = p.id === last && p.type === 'xtream' ? ['movie', 'series'].map((m) => loadItems(p, m)) : null;
    if (early) early.forEach((x) => x.catch(() => {}));
    try {
      await loadPlaylist(p);
    } catch { if (p.id === last) heroReady(); continue; }   // status is already marked "not responding"
    if (p.id === last) {
      waiting = true;
      if (!state.epgState[p.id]) loadEpg(p);
      const lists = (early || ['movie', 'series'].map((m) => loadItems(p, m))).map((x) => x.then(() => { if (ui.route === 'dashboard') renderDashboardSoon(); }).catch(() => {}));
      Promise.all(lists).then(heroReady);   // loaded or failed: the hero shows, or its placeholder goes
    }
    if (ui.route === 'dashboard') renderDashboardSoon();
  }
  if (!waiting) heroReady();   // no playlists, or the last-used one was removed meanwhile
}
startupReload();
initUpdates();
// these pages started: an interface update that got this far is kept (server-rs/src/ui_update.rs)
fetch('/api/ui/ok', { method: 'POST', headers: { 'content-type': 'application/json' }, body: '{}' }).catch(() => {});
if (TV) tvInit(); else initDownloads();   // a TV has the remote instead (tv.js), and downloads nothing

