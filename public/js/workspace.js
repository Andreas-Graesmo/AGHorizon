'use strict';
/* AG Horizon – playlist workspace: Live TV (categories, channel grid / list, timeline guide, guide grid), Movies / Series (posters, detail pages). */

const ws = {
  pid: null, mode: 'live', all: [], items: [], loading: false, errors: [], token: 0,
  q: '', cat: '*', catQ: '', vq: '', catEdit: false,   // all: everything loaded; items: without the hidden categories
  lv: 'channels', side: LS.get('tuner.side', true), lists: true, tl: LS.get('tuner.tl', true), day: 0, wide: LS.get('tuner.tlWide', false),
  az: LS.get('tuner.liveAz', false), compact: LS.get('tuner.compact', false),
  sort: LS.get('tuner.sort', 'added'), refine: { rating: 0, year: 0, fav: false },
  rows: [], chans: [], vodView: [], shown: 0, liveShown: 0, detail: null,
};
const wsPlaylist = () => playlistById(ws.pid);
const ROW_H = 58;
const PAGE = 72;
const collator = new Intl.Collator(undefined, { sensitivity: 'base', numeric: true });

/* ───────────────────────────── opening & loading ───────────────────────────── */
function resetWsView() {
  Object.assign(ws, { q: '', vq: '', cat: '*', catQ: '', catEdit: false, detail: null, refine: { rating: 0, year: 0, fav: false }, lists: true, day: 0 });
  $('#liveCatSearch').value = ''; $('#catSearch').value = '';
  $('#liveCatSearchBox').hidden = true; $('#vodCatSearchBox').hidden = true;
}
async function openWorkspace(pid, mode, opts = {}) {
  const p = playlistById(pid);
  if (!p) { toast('That playlist no longer exists.', 'err'); return; }
  LS.set('tuner.lastPid', pid);
  ws.offline = false;   // set by dlOpen when only the saved copy of a download can be shown
  if (ws.pid !== pid) { Object.assign(ws, { pid, all: [], items: [], errors: [], mode: 'live', lv: 'channels' }); resetWsView(); }
  if (mode) {
    const m = mode === 'guide' ? 'live' : mode;
    if (m !== ws.mode) resetWsView();
    ws.mode = m;
    ws.lv = mode === 'guide' ? 'guide' : 'channels';
  }
  go('ws', { push: opts.push !== false });
  await loadWs({ force: !!opts.force });
}

async function loadWs({ force = false } = {}) {
  const p = wsPlaylist();
  if (!p) return;
  const token = ++ws.token;
  const mode = ws.mode;
  ws.errors = [];
  ws.loading = true;
  if (force) delete state.epg[p.id];
  ws.all = ws.items = [];
  renderWsChrome();
  renderWsBody();
  let items = [], errors = [];
  try {
    items = await loadItems(p, mode, force);
  } catch (e) {
    errors = [e.message];
  }
  if (token !== ws.token) return;   // superseded: a newer load owns ws.items now
  ws.all = items;
  ws.items = shownOnly(items);
  ws.errors = errors;
  ws.loading = false;
  if (!['*', '*fav'].includes(ws.cat) && !ws.items.some((c) => c.group === ws.cat)) ws.cat = '*';
  renderWsChrome();
  renderWsBody();
  if (mode === 'live' && !ws.errors.length && (force || (!state.epg[p.id] && state.epgState[p.id] !== 'loading'))) loadEpg(p, force);
}

// In a window under 1100 px wide the categories fold away (three columns and the player don't fit); the categories
// button shows them again, for as long as the app runs. Not on a TV: the remote walks through that column.
const narrowWs = matchMedia('(max-width: 1100px)');
const phoneWs = matchMedia('(max-width: 700px)');   // style.css: there the categories cover the screen
const wsSideShown = () => (TV ? true : narrowWs.matches ? !!ws.sideNarrow : ws.side);   // a TV has no button to hide them
narrowWs.addEventListener('change', () => { if (ui.route === 'ws') { renderWsChrome(); if (ws.mode === 'live' && ws.lv === 'channels') renderLiveList(); } });
function renderWsChrome() {
  const live = ws.mode === 'live';
  $('#wsLive').hidden = !(live && ws.lv === 'channels');
  $('#wsGuide').hidden = !(live && ws.lv === 'guide');
  $('#wsVod').hidden = live || !!ws.detail;
  $('#wsDetail').hidden = live || !ws.detail;
  const hasCats = (live && ws.lv === 'channels') || (!live && !ws.detail);
  $('#wsSideToggle').hidden = !hasCats;
  $('#wsSideToggle').classList.toggle('on', wsSideShown() && hasCats);
  $('#wsBody').dataset.side = wsSideShown() ? 'on' : 'off';
  $('#wsBody').dataset.mode = ws.mode;
  $('#wsRefresh').hidden = false;
  syncTopSearch();
  syncNavState();
  layoutPlayer();
}

function renderWsBody() {
  if (ws.mode === 'live') { renderLive(); if (ws.lv === 'guide') { guideState.dirty = true; renderGuide(); } }
  else if (ws.detail) renderDetail();
  else renderVod();
}

function toggleWsSide() {
  if (narrowWs.matches && !TV) ws.sideNarrow = !ws.sideNarrow;
  else { ws.side = !ws.side; LS.set('tuner.side', ws.side); }
  renderWsChrome(); renderLiveList(); layoutPlayer();
}
$('#wsSideToggle').addEventListener('click', toggleWsSide);
document.addEventListener('click', (e) => { if (e.target.closest('[data-act=cats-collapse]')) toggleWsSide(); });
$('#wsRefresh').addEventListener('click', () => {
  if (ui.route !== 'ws') { const pid = curPid(); if (pid) { refreshPlaylist(pid); toast('Reloading…'); } return; }
  const p = wsPlaylist(); if (p) { dropCaches(p.id); loadWs({ force: true }); }
});

/* top search box: filters the current list; elsewhere it opens the global search */
const catLabel = () => (ws.cat === '*' ? (ws.mode === 'live' ? 'All channels' : ws.mode === 'movie' ? 'All movies' : 'All series') : ws.cat === '*fav' ? 'Favorites' : ws.cat);
function syncTopSearch() {
  const inp = $('#topInput');
  const chip = $('#scopeChip');
  if (ui.route === 'ws') {
    const modeName = ws.mode === 'live' ? (ws.lv === 'guide' ? 'TV guide' : 'Live TV') : ws.mode === 'movie' ? 'Movies' : 'Series';
    chip.textContent = ws.detail ? `${modeName} / ${ws.detail.name}` : `${modeName} / ${catLabel()}`;
    inp.placeholder = ws.mode === 'live' && ws.lv === 'guide' ? 'Channels or programmes…' : 'Search…';   // the chip says where
    const v = ws.mode === 'live' ? ws.q : ws.vq;
    if (document.activeElement !== inp) inp.value = v;
  } else if (ui.route === 'multiview') {
    chip.textContent = 'Multi view';
    inp.placeholder = 'Search…';
    if (document.activeElement !== inp) inp.value = '';
  } else if (ui.route === 'playlists') {
    chip.textContent = 'Playlists';
    inp.placeholder = 'Search playlists…';
    if (document.activeElement !== inp) inp.value = src.q;
  } else {
    chip.textContent = 'All playlists';
    inp.placeholder = ui.route === 'search' ? 'Search channels, movies and series…' : 'Search…';
    if (document.activeElement !== inp) inp.value = ui.route === 'search' ? searchState.q : '';
  }
}
let topSearchTimer = 0;
$('#topInput').addEventListener('input', (e) => {
  const v = e.target.value;
  clearTimeout(topSearchTimer);
  topSearchTimer = setTimeout(() => {
    if (ui.route === 'ws') {
      if (ws.mode === 'live') { ws.q = v; if (ws.lv === 'guide') { guideState.dirty = true; if (v.trim()) guideToHit(); else guideReset(); renderGuide(); } else renderLive(); }
      else { ws.vq = v; if (ws.detail) closeDetail(); else renderVod(); }
      syncTopSearch();
    } else if (ui.route === 'playlists') {
      src.q = v; renderPlaylists();
    } else {
      searchState.q = v;
      if (ui.route !== 'search') go('search'); else runSearch();
    }
  }, 130);
});
$('#topInput').addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); e.target.blur(); } });
$('#scopeChip').addEventListener('click', () => { searchState.q = $('#topInput').value; go('search'); });

/* ─────────────────────────────── live: categories ─────────────────────────────── */
function groupCounts(items) {
  const counts = new Map();
  for (const c of items) counts.set(c.group, (counts.get(c.group) || 0) + 1);
  return counts;
}
function catItemHtml(key, label, n) {
  return `<button class="cat${ws.cat === key ? ' on' : ''}" data-cat="${esc(key)}" title="${esc(label)}"><span class="name">${esc(label)}</span><span class="count">${n.toLocaleString()}</span></button>`;
}
// Choosing categories (the sliders button): every category with a tick; one without is hidden, with what's in it
function catPickHtml(key, label, n, shown) {
  return `<button class="cat pick${shown ? ' shown' : ''}" data-pick="${esc(key)}" role="checkbox" aria-checked="${shown}" title="${esc(label)}"><svg class="ic tick"><use href="#i-check"/></svg><span class="name">${esc(label)}</span><span class="count">${n.toLocaleString()}</span></button>`;
}
function catsHtml() {
  const q = ws.catQ.trim().toLowerCase();
  if (ws.catEdit) {
    const hidden = catsHidden(ws.pid, ws.mode);
    let html = `<p class="cat-note">Untick a category to hide it, and what's in it, everywhere in the app.</p>`
      + `<div class="cat-pick-all"><button class="pill-btn" data-pick="*all">Show all</button><button class="pill-btn" data-pick="*none">Hide all</button><button class="pill-btn on" data-pick="*done">Done</button></div>`;
    for (const [g, n] of groupCounts(ws.all)) if (!q || g.toLowerCase().includes(q)) html += catPickHtml(g, g, n, !hidden.has(g));
    return html;
  }
  const counts = groupCounts(ws.items);
  // first, everything and your favorites from it (before, only clicking the chosen category again went back to all)
  let html = '';
  if (!q) {
    const all = ws.mode === 'live' ? 'All channels' : ws.mode === 'movie' ? 'All movies' : 'All series';
    html += catItemHtml('*', all, ws.items.length) + catItemHtml('*fav', 'Favorites', ws.items.filter((c) => state.favs.has(c.uid)).length) + '<div class="cat-sep" aria-hidden="true"></div>';
  }
  for (const [g, n] of counts) if (!q || g.toLowerCase().includes(q)) html += catItemHtml(g, g, n);
  return html;
}
function renderLiveCats() { const el = $('#liveCatList'); el.innerHTML = catsHtml(); el.classList.toggle('compact', ws.compact); el.classList.toggle('editing', ws.catEdit); $('#liveCatReset').classList.toggle('on', ws.catEdit || catsHidden(ws.pid, 'live').size > 0); }
function wireCats(prefix, listId, onPick) {
  const box = $(`#${prefix}CatSearchBox`);
  const inp = prefix === 'live' ? $('#liveCatSearch') : $('#catSearch');
  $(`#${prefix}CatSearchBtn`).addEventListener('click', () => { box.hidden = !box.hidden; $(`#${prefix}CatSearchBtn`).classList.toggle('on', !box.hidden); if (!box.hidden) inp.focus(); else { ws.catQ = ''; inp.value = ''; onPick(true); } });
  $(`#${prefix}CatClear`).addEventListener('click', () => { inp.value = ''; ws.catQ = ''; inp.focus(); onPick(true); });
  inp.addEventListener('input', () => { ws.catQ = inp.value; onPick(true); });
  $(`#${prefix}CatCompact`).addEventListener('click', () => { ws.compact = !ws.compact; LS.set('tuner.compact', ws.compact); $(`#${prefix}CatCompact`).classList.toggle('on', ws.compact); $('#liveCatList').classList.toggle('compact', ws.compact); $('#catList').classList.toggle('compact', ws.compact); });
  const list = $(`#${listId}`);
  // keeps the remote's focus on the same row when the list is drawn again
  const redraw = (key) => { onPick(false); const b = key && [...list.querySelectorAll('[data-pick]')].find((x) => x.dataset.pick === key); if (b && TV) b.focus(); };
  $(`#${prefix}CatReset`).addEventListener('click', () => {
    ws.catEdit = !ws.catEdit;
    ws.catQ = ''; inp.value = ''; box.hidden = true; $(`#${prefix}CatSearchBtn`).classList.remove('on');
    redraw(ws.catEdit ? '*done' : '');
    if (!ws.catEdit && TV) $(`#${prefix}CatReset`).focus();
  });
  list.addEventListener('click', (e) => {
    const p = e.target.closest('[data-pick]');
    if (p) {
      const k = p.dataset.pick;
      if (k === '*done') { ws.catEdit = false; redraw(''); if (TV) $(`#${prefix}CatReset`).focus(); return; }
      const all = [...groupCounts(ws.all).keys()];
      const hidden = new Set(catsHidden(ws.pid, ws.mode));
      if (k === '*all') hidden.clear();
      else if (k === '*none') all.forEach((g) => hidden.add(g));
      else if (hidden.has(k)) hidden.delete(k); else hidden.add(k);
      setCatsHidden(ws.pid, ws.mode, [...hidden]);
      ws.items = shownOnly(ws.all);
      if (hidden.has(ws.cat)) ws.cat = '*';
      redraw(k);
      return;
    }
    const b = e.target.closest('[data-cat]'); if (!b) return; ws.cat = (ws.cat === b.dataset.cat && ws.cat !== '*') ? '*' : b.dataset.cat; ws.lists = true; onPick(false);
    if (phoneWs.matches && ws.sideNarrow && !TV) toggleWsSide();   // on a phone they cover the screen: the choice is made
  });
}
wireCats('live', 'liveCatList', (catsOnly) => { if (catsOnly) renderLiveCats(); else { ws.q = ''; syncTopSearch(); $('#topInput').value = ''; renderLive(); } });

/* ─────────────────────────────── live: channel grid + list ─────────────────────────────── */
function liveBase(byName = true) {
  const q = byName ? ws.q.trim().toLowerCase() : '';
  let list = ws.items;
  if (ws.cat === '*fav') list = list.filter((c) => state.favs.has(c.uid));
  else if (ws.cat !== '*') list = list.filter((c) => c.group === ws.cat);
  if (q) list = list.filter((c) => nameLc(c).includes(q));
  if (ws.az) list = [...list].sort((a, b) => collator.compare(a.name, b.name));
  return list;
}
function buildLiveRows() {
  ws.chans = liveBase();
  ws.rows = ws.chans.map((c) => ({ t: 'c', c }));
}

function liveEmptyHtml() {
  if (ws.loading) return '<div class="spinner"></div><p>Loading channels…</p>';
  if (ws.errors.length) return `<p><b>Couldn’t load this playlist</b></p><p>${esc(ws.errors[0])}</p><button class="btn small" data-act="edit-pl">Edit playlist</button>`;
  if (!ws.items.length) return 'No live channels in this playlist.';
  if (!ws.rows.length) return ws.cat === '*fav' && !ws.q ? 'Tap the ♡ on a channel to add it here.' : 'No channels match.';
  return '';
}

function renderLive() {
  buildLiveRows();
  const grid = ws.cat === '*';
  const view = $('#wsLive');
  view.dataset.view = grid ? 'grid' : 'list';
  view.dataset.lists = ws.lists ? 'on' : 'off';
  $('#liveCatCompact').classList.toggle('on', ws.compact);
  renderLiveCats();
  const msg = liveEmptyHtml();
  $('#liveListTitle').textContent = catLabel();
  $('#liveListTitle').title = catLabel();
  $('#liveListCount').textContent = ws.chans.length.toLocaleString();
  $('#liveSort').classList.toggle('on', ws.az);
  const em = $('#liveEmpty'); em.hidden = !msg; em.innerHTML = msg;
  const gem = $('#liveGridEmpty'); gem.hidden = !msg; gem.innerHTML = msg;
  $('#liveGridTitle').textContent = catLabel();
  $('#liveGridCount').textContent = ws.loading ? '' : `${ws.chans.length.toLocaleString()} channel${ws.chans.length === 1 ? '' : 's'}`;
  renderLiveStatus();
  syncTopSearch();
  // the channel grid isn't drawn while the TV guide shows it is hidden (every way back to the channels draws it)
  if (grid) { if (ws.lv === 'guide') { $('#liveGrid').innerHTML = ''; liveWin.reset(); ws.liveShown = 0; } else renderLiveGrid(); } else { renderLiveList(true); renderLiveInfo(); if (TV) tvLiveCard(); }
  layoutPlayer();
}

function renderLiveStatus() {
  const p = wsPlaylist();
  if (!p) return;
  let t = '';
  if (ws.loading) t = 'Loading…';
  else if (!ws.errors.length) {
    const st = state.epgState[p.id];
    if (st === 'loading') t = 'Loading the programme guide…';
    else if (st && st.startsWith('error')) t = `<span class="err" title="${esc(st)}">Guide unavailable: ${esc(st.slice(7))}</span>`;   // in words: a TV has no hover
    else if (st === 'none') t = 'No guide source for this playlist';
  }
  $('#liveStatus').innerHTML = t;
}

const elLiveList = $('#liveList');
const elLiveRows = $('#liveRows');
let liveFrame = 0;

function liveRowHtml(r) {
  const ch = r.c;
  const { now } = nowNext(ch);
  const active = state.current && state.current.uid === ch.uid;
  const fav = state.favs.has(ch.uid);
  const pct = now ? Math.max(0, Math.min(100, ((Date.now() - now[0]) / (now[1] - now[0])) * 100)) : 0;
  const st = state.epgState[ch.pid];
  const nowText = now ? now[2] || 'On air' : st === 'loading' ? '' : 'No program information available';
  return `<div class="row ch${active ? ' active' : ''}" data-uid="${esc(ch.uid)}" tabindex="0" role="group" aria-label="${esc(ch.name)}">
    <div class="logo">${logoHtml(ch)}</div>
    <div class="meta">
      <div class="name" title="${esc(ch.name)}">${esc(ch.name)}</div>
      <div class="now">${esc(nowText)}</div>${now ? `<div class="tm"><span>${fmtTime(now[0])}</span><div class="bar"><i style="width:${pct.toFixed(0)}%"></i></div><span>${fmtTime(now[1])}</span></div>` : ''}
    </div>
    <button class="multi-btn" data-multi title="Add to Multi view" aria-label="Add to Multi view"><svg class="ic"><use href="#i-multi"/></svg></button>
    <button class="fav${fav ? ' on' : ''}" data-fav title="${fav ? 'Remove from favorites' : 'Add to favorites'}" aria-label="Favorite" aria-pressed="${fav}"><svg class="ic"><use href="#${fav ? 'i-heart-fill' : 'i-heart'}"/></svg></button>
  </div>`;
}

// Lists drawn anew as they scroll (the channel list, the guide): the keyboard's focus stays on what it was on.
// key: an element's attributes that name it again in the new drawing
function keepFocus(box, keys, draw) {
  const was = !TV && box.contains(document.activeElement) ? document.activeElement : null;
  const sel = was && (() => {
    const host = was.closest(keys.map((k) => `[${k}]`).join(', '));
    if (!host) return '';
    const name = '.' + CSS.escape(host.classList[0]) + keys.filter((k) => host.hasAttribute(k)).map((k) => `[${k}="${CSS.escape(host.getAttribute(k))}"]`).join('');
    const inner = was === host ? '' : ['data-fav', 'data-multi'].find((k) => was.hasAttribute(k));
    return name + (inner ? ` [${inner}]` : '');
  })();
  draw();
  if (sel) { const el = box.querySelector(sel); if (el) el.focus({ preventScroll: true }); }
}
function renderLiveList(resetScroll) {
  cancelAnimationFrame(liveFrame);
  liveFrame = requestAnimationFrame(() => {
    if (resetScroll) elLiveList.scrollTop = 0;
    const rows = ws.rows;
    $('#liveSpacer').style.height = rows.length * ROW_H + 'px';
    const top = elLiveList.scrollTop;
    const h = elLiveList.clientHeight || 600;
    const start = Math.max(0, Math.floor(top / ROW_H) - 6);
    const end = Math.min(rows.length, Math.ceil((top + h) / ROW_H) + 6);
    elLiveRows.style.transform = `translateY(${start * ROW_H}px)`;
    keepFocus(elLiveRows, ['data-uid'], () => { elLiveRows.innerHTML = rows.slice(start, end).map(liveRowHtml).join(''); });
  });
}
elLiveList.addEventListener('scroll', () => renderLiveList(), { passive: true });
window.addEventListener('resize', () => { renderLiveList(); renderGuide(); renderLiveInfo(); });

elLiveRows.addEventListener('click', (e) => {
  const row = e.target.closest('[data-uid]');
  if (!row) return;
  const ch = ws.items.find((c) => c.uid === row.dataset.uid);
  if (!ch) return;
  if (e.target.closest('[data-fav]')) { toggleFavItem(ch); return; }
  if (e.target.closest('[data-multi]')) { mvAdd(ch); return; }
  playChannel(ch);
});
$('#wsLive').addEventListener('click', (e) => { if (e.target.closest('[data-act="edit-pl"]')) openPlaylistDialog(wsPlaylist()); });
$('#liveSort').addEventListener('click', () => { ws.az = !ws.az; LS.set('tuner.liveAz', ws.az); renderLive(); });
$('#liveListColl').addEventListener('click', () => { ws.lists = false; renderLive(); });

/* A grid that grows as you scroll (the movies and series, the channel tiles) keeps only the cards near the screen:
   cards far above it are taken out, with a spacer of the same height in their place, and put back when you scroll up;
   cards far below it are taken out too, and come back as you scroll down. Otherwise, after a long scroll through tens
   of thousands of titles, every card and picture stayed in the page and made all of it slower, most of all on a TV. */
const GRID_KEEP = 8;   // rows kept beyond the screen, each way
function gridWindow(scroll, grid, list, getEnd, setEnd) {
  const w = { start: 0, spacer: null, frame: 0 };
  scroll.style.overflowAnchor = 'none';   // the spacer keeps the place: the browser's own anchoring would move it as well
  const top = (el) => el.getBoundingClientRect().top;
  const first = () => grid.children[w.spacer ? 1 : 0];
  const busyNear = (from, to) => { const a = document.activeElement; if (!a || !grid.contains(a)) return false; const i = [...grid.children].indexOf(a.closest('.grid > *')); return i >= from && i < to; };
  // keep `anchor` where it is on screen while the spacer changes
  const hold = (anchor, before) => {
    const d = before - top(anchor);
    if (!d) return;
    if (!w.spacer) { scroll.scrollTop -= d; return; }
    const h = parseFloat(w.spacer.style.height) + d;
    if (h > 0) w.spacer.style.height = h + 'px';
    else { w.spacer.remove(); w.spacer = null; scroll.scrollTop -= top(anchor) - before; }
  };
  w.reset = () => { w.start = 0; w.spacer = null; };
  w.update = () => {
    const off = w.spacer ? 1 : 0, n = grid.children.length - off;
    if (n < 2 || !scroll.clientHeight) return;
    const c0 = grid.children[off], t0 = c0.offsetTop;
    let cols = 1;
    while (cols < n && grid.children[off + cols].offsetTop === t0) cols++;
    if (cols >= n) return;
    const rowH = grid.children[off + cols].offsetTop - t0;
    if (rowH <= 0) return;
    const sr = scroll.getBoundingClientRect();
    // rows of the list, counted from the first card shown, that are on screen
    const above = (sr.top - top(c0)) / rowH, below = (sr.bottom - top(c0)) / rowH;
    const startRow = w.start / cols;
    const want = Math.max(0, Math.floor(startRow + above) - GRID_KEEP);
    if (w.start % cols === 0 && want > startRow + GRID_KEEP && !busyNear(off, off + (want - startRow) * cols)) {
      // take out the rows far above, the spacer grows by what they took
      const k = (want - startRow) * cols, anchor = grid.children[off + k], before = top(anchor);
      const gap = rowH - c0.offsetHeight;
      if (!w.spacer) { w.spacer = document.createElement('div'); w.spacer.className = 'grid-spacer'; w.spacer.style.cssText = `grid-column:1/-1;height:${Math.max(0, -gap)}px`; grid.prepend(w.spacer); }
      // the spacer grows first: taking the cards out first would shorten the page, and the browser would pull the
      // scroll position back with it
      w.spacer.style.height = parseFloat(w.spacer.style.height) + (k / cols) * rowH + 'px';
      for (let i = 0; i < k; i++) grid.children[1].remove();
      w.start += k;
      hold(anchor, before);
    } else if (w.start > 0 && w.start % cols === 0 && w.spacer && want < startRow - 40) {
      // a jump far up (Home, a scrollbar dragged): drawn anew where the screen is, the spacer sized by the rows above
      const gap = rowH - c0.offsetHeight, rows = Math.ceil(below - above) + GRID_KEEP * 2;
      for (let el = w.spacer.nextElementSibling; el; ) { const nx = el.nextElementSibling; el.remove(); el = nx; }
      w.start = want * cols;
      if (w.start) w.spacer.style.height = Math.max(0, want * rowH - gap) + 'px'; else { w.spacer.remove(); w.spacer = null; }
      const to = Math.min(list().length, w.start + rows * cols);
      grid.insertAdjacentHTML('beforeend', list().slice(w.start, to).map((it) => cardHtml(it)).join(''));
      setEnd(to);
      return;
    } else if (w.start > 0 && (want < startRow || w.start % cols)) {
      // put back the rows coming up (all of them after a change of width): the spacer shrinks by what they take
      const from = w.start % cols ? 0 : Math.max(0, want * cols), anchor = first(), before = top(anchor);
      const html = list().slice(from, w.start).map((it) => cardHtml(it)).join('');
      if (w.spacer) w.spacer.insertAdjacentHTML('afterend', html); else grid.insertAdjacentHTML('afterbegin', html);
      w.start = from;
      if (!from && w.spacer) { w.spacer.remove(); w.spacer = null; }
      hold(anchor, before);
    }
    // far below: taken out (the grid grows again as you scroll there)
    const end = getEnd(), keepTo = w.start + Math.max(1, Math.ceil(below + GRID_KEEP)) * cols;
    if (below > 0 && end - keepTo > GRID_KEEP * 2 * cols && !busyNear(off + keepTo - w.start, grid.children.length)) {
      const keep = (w.spacer ? 1 : 0) + keepTo - w.start;
      while (grid.children.length > keep) grid.lastElementChild.remove();
      setEnd(keepTo);
    }
  };
  scroll.addEventListener('scroll', () => { cancelAnimationFrame(w.frame); w.frame = requestAnimationFrame(w.update); }, { passive: true });
  return w;
}

// channel tiles ("All channels")
const liveWin = gridWindow($('#liveGridScroll'), $('#liveGrid'), () => ws.chans, () => ws.liveShown, (n) => { ws.liveShown = n; });
function renderLiveGrid() {
  $('#liveGrid').innerHTML = '';
  liveWin.reset();
  ws.liveShown = 0;
  $('#liveGridScroll').scrollTop = 0;
  appendLiveCards();
}
function appendLiveCards() {
  const next = ws.chans.slice(ws.liveShown, ws.liveShown + PAGE * 2);
  if (!next.length) return;
  $('#liveGrid').insertAdjacentHTML('beforeend', next.map((it) => cardHtml(it)).join(''));
  ws.liveShown += next.length;
  // (not while the grid is hidden, e.g. the guide is showing: then everything measures 0 and this drew every channel,
  // tens of thousands of tiles with a big playlist, which made the whole page slower, most of all on a TV)
  requestAnimationFrame(() => { const r = $('#liveGridMore').getBoundingClientRect(); const vr = $('#liveGridScroll').getBoundingClientRect(); if (vr.height && ws.liveShown < ws.chans.length && r.top < vr.bottom + 400) appendLiveCards(); });
}
new IntersectionObserver((entries) => { if (entries.some((e) => e.isIntersecting) && ws.liveShown < ws.chans.length) appendLiveCards(); }, { root: $('#liveGridScroll'), rootMargin: '600px' }).observe($('#liveGridMore'));

function scrollLiveTo(uid) {
  const i = ws.rows.findIndex((r) => r.c.uid === uid);
  if (i < 0) return;
  const top = i * ROW_H;
  if (top < elLiveList.scrollTop || top > elLiveList.scrollTop + elLiveList.clientHeight - ROW_H) elLiveList.scrollTop = Math.max(0, top - ROW_H * 2);
}

function zap(delta) {
  if (ws.mode !== 'live' || !ws.chans.length) return;
  const list = ws.chans;
  const i = state.current && !isVod(state.current) ? list.findIndex((c) => c.uid === state.current.uid) : -1;
  const next = list[(i + delta + list.length) % list.length];
  playChannel(next);
  scrollLiveTo(next.uid);
}

/* ───────────────────────── live: timeline guide under the player ───────────────────────── */
const dayStart = (offset) => { const d = new Date(); d.setHours(0, 0, 0, 0); return d.getTime() + offset * 864e5; };
// the strip under the player: half an hour is wide enough to read; the zoom button shows more hours, narrower
const tlPx = () => (ws.wide ? 1.4 : 2.8);
let tlKey = '';
function dayLabels() {
  const t = dayStart(ws.day);
  const a = ws.day === 0 ? 'Today' : ws.day === 1 ? 'Tomorrow' : ws.day === -1 ? 'Yesterday' : new Date(t).toLocaleDateString([], { weekday: 'long' });
  const b = new Date(t).toLocaleDateString([], { weekday: 'short', day: 'numeric', month: 'short' });
  return [a, b];
}
function renderLiveInfo() {
  if (ws.mode !== 'live' || ws.lv !== 'channels' || $('#wsLive').dataset.view !== 'list') return;
  const tl = $('#tl');
  tl.classList.toggle('collapsed', !ws.tl);
  const ch = TV ? tvLiveChannel() : state.current && !isVod(state.current) ? state.current : null;   // a TV: the channel the focus is on
  const [la, lb] = dayLabels();
  $('#tlDayA').textContent = la; $('#tlDayB').textContent = lb;
  const t = Date.now();
  const nn = ch ? nowNext(ch, t) : { list: null, now: null };
  $('#tlChan').textContent = ch ? ch.name : 'TV guide';
  $('#tlProg').textContent = ch ? (nn.now ? nn.now[2] || '' : '') : 'Select a channel to see its programme';
  const empty = $('#tlEmpty');
  const inner = $('#tlInner');
  const scroller = $('#tlScroll');
  if (!ws.tl) return;
  const list = ch ? programmesFor(ch) : null;
  if (!ch || !list) {
    const st = ch ? state.epgState[ch.pid] || '' : '';
    empty.textContent = !ch ? 'Select a channel to see its programme guide here.' : st === 'loading' ? 'Loading the programme guide…' : st.startsWith('error') ? 'The guide could not be loaded for this playlist.' : 'No programme information available for this channel.';
    inner.innerHTML = ''; inner.style.width = '0';
    return;
  }
  empty.textContent = '';
  const px = tlPx();
  const d0 = dayStart(ws.day);
  const span = 36 * 3600e3;
  const d1 = d0 + span;
  inner.style.width = (span / 60e3) * px + 'px';
  const step = ws.wide ? 7200e3 : 3600e3;
  let html = '';
  for (let x = d0; x < d1; x += step) {
    const d = new Date(x);
    const midnight = d.getHours() === 0 && x !== d0;
    html += `<div class="tl-tick${midnight ? ' day' : ''}" style="left:${((x - d0) / 60e3) * px}px">${midnight ? esc(d.toLocaleDateString([], { weekday: 'short', day: 'numeric', month: 'short' })) : fmtTime(x)}</div>`;
  }
  let prevEnd = 0;
  for (const p of list) {
    if (p[1] <= d0 || p[0] >= d1) continue;
    if (p[1] <= prevEnd) continue;
    const s = Math.max(p[0], d0, prevEnd), e = Math.min(p[1], d1);
    prevEnd = p[1];
    const left = ((s - d0) / 60e3) * px;
    const w = Math.max(6, ((e - s) / 60e3) * px - 4);
    const live = p[0] <= t && t < p[1];
    // a narrow one shows its title only, over two lines if need be
    html += `<div class="tl-card${live ? ' live' : ''}${p[1] <= t ? ' past' : ''}${w < 76 ? ' narrow' : ''}" style="left:${left}px;width:${w}px" title="${esc(p[2] || '')}${p[3] ? ' – ' + esc(p[3]) : ''}"><div class="tt">${fmtTime(p[0])} – ${fmtTime(p[1])}</div><b>${esc(p[2] || 'Untitled')}</b>${p[3] ? `<div class="td">${esc(p[3])}</div>` : ''}${live ? '<span class="onnow">ON NOW</span>' : ''}</div>`;
  }
  if (t >= d0 && t < d1) html += `<div id="tlNow" style="left:${((t - d0) / 60e3) * px}px"><span>${fmtTime(t)}</span></div>`;
  const keep = scroller.scrollLeft;
  inner.innerHTML = html;
  const key = `${ch.uid}|${ws.day}|${ws.wide}`;
  if (key !== tlKey) { tlKey = key; tlLocate(); } else scroller.scrollLeft = keep;
}
function tlLocate() {
  const scroller = $('#tlScroll');
  const t = Date.now();
  const d0 = dayStart(ws.day);
  const target = t >= d0 && t < d0 + 36 * 3600e3 ? ((t - d0) / 60e3) * tlPx() : ws.day === 0 ? 0 : (8 * 60) * tlPx();
  scroller.scrollLeft = Math.max(0, target - scroller.clientWidth * 0.3);   // now about a third in: more of what comes next
}
$('#tlLocate').addEventListener('click', () => { if (ws.day !== 0) { ws.day = 0; renderLiveInfo(); } tlLocate(); });
const tlZoomLabel = () => { const b = $('#tlZoom'); b.classList.toggle('on', ws.wide); b.title = ws.wide ? 'Show fewer hours, larger' : 'Show more hours'; b.setAttribute('aria-label', b.title); };
tlZoomLabel();
$('#tlZoom').addEventListener('click', () => { ws.wide = !ws.wide; LS.set('tuner.tlWide', ws.wide); tlZoomLabel(); renderLiveInfo(); });
$('#tlPrev').addEventListener('click', () => { ws.day -= 1; renderLiveInfo(); });
$('#tlNext').addEventListener('click', () => { ws.day += 1; renderLiveInfo(); });
$('#tlCollapse').addEventListener('click', () => { ws.tl = !ws.tl; LS.set('tuner.tl', ws.tl); tlKey = ''; renderLiveInfo(); layoutPlayer(); });

/* ─────────────────────────────── live: guide grid ─────────────────────────────── */
const G = { px: 5, left: 180, rowH: 52, headH: 34, hours: 8 }; // px per minute
const guideState = { t0: 0, dirty: true, chans: [], selected: null };
const gScroll = $('#guideScroll');
const gInner = $('#guideInner');
const gRows = $('#guideRows');
const gHead = $('#guideHead');
const gNowLine = $('#guideNow');
let guideFrame = 0;

const floorHalfHour = (t) => Math.floor(t / 1800e3) * 1800e3;
function guideReset() { guideState.t0 = floorHalfHour(Date.now() - 45 * 60e3); }
guideReset();

// Search in the TV guide: a channel shows when its name matches, or one of its programmes still to come does
const guideQ = () => ws.q.trim().toLowerCase();
const guideHit = (p, q) => !!q && String(p[2] || '').toLowerCase().includes(q);
function guideChannels() {
  if (!guideState.dirty) return guideState.chans;
  const only = $('#gOnlyEpg').checked;
  const q = guideQ(), now = Date.now();
  let base = liveBase(false);
  if (q) base = base.filter((c) => nameLc(c).includes(q) || (programmesFor(c) || []).some((p) => p[1] > now && guideHit(p, q)));
  guideState.chans = only ? base.filter((c) => programmesFor(c)) : base;
  guideState.dirty = false;
  return guideState.chans;
}
// After a search: when none of the programmes found are in view, the guide moves to the first of them
function guideToHit() {
  const q = guideQ();
  if (!q) return;
  const now = Date.now(), t0 = guideState.t0, tEnd = t0 + G.hours * 3600e3;
  let first = Infinity, seen = false;
  for (const c of guideChannels()) for (const p of programmesFor(c) || []) {
    if (p[1] <= now || !guideHit(p, q)) continue;
    if (p[0] < tEnd && p[1] > t0) { seen = true; break; }
    first = Math.min(first, p[0]);
  }
  if (!seen && isFinite(first)) guideState.t0 = Math.max(floorHalfHour(now - 45 * 60e3), floorHalfHour(first - 30 * 60e3));
}

function renderGuide() {
  if ($('#wsGuide').hidden || ui.route !== 'ws') return;
  cancelAnimationFrame(guideFrame);
  guideFrame = requestAnimationFrame(drawGuide);
}

// Which channels the guide shows: the same choice as Live TV's categories, picked here too
let gCatKey = '';
function guideCatsFill() {
  const sel = $('#gCat');
  const counts = [...groupCounts(ws.items).keys()];
  const key = `${ws.pid}|${ws.items.length}|${counts.length}|${ws.cat}`;
  if (key === gCatKey) return;
  gCatKey = key;
  const opt = (v, l) => `<option value="${esc(v)}"${ws.cat === v ? ' selected' : ''}>${esc(l)}</option>`;
  sel.innerHTML = opt('*', 'All channels') + opt('*fav', 'Favorites') + counts.map((g) => opt(g, g)).join('');
}
$('#gCat').addEventListener('change', (e) => {
  ws.cat = e.target.value;
  guideState.dirty = true; gScroll.scrollTop = 0;
  syncTopSearch(); renderGuide();
});
function drawGuide() {
  guideCatsFill();
  G.left = window.matchMedia('(max-width: 900px)').matches ? 124 : 180;
  const chans = guideChannels();
  const gq = guideQ();   // programmes matching the search are marked
  const t0 = guideState.t0;
  const tEnd = t0 + G.hours * 3600e3;
  const width = G.left + G.hours * 60 * G.px;
  gInner.style.width = width + 'px';
  gInner.style.height = G.headH + chans.length * G.rowH + 'px';
  $('#guideEmpty').hidden = chans.length > 0;
  if (!chans.length) {
    const st = state.epgState[ws.pid];
    $('#guideEmpty').textContent = !ws.items.length ? 'Load a playlist first.'
      : st === 'loading' ? 'Loading the programme guide…'
      : st && st.startsWith('error') ? `The programme guide could not be loaded: ${st.slice(7)}`
      : 'No channels with guide data here. Untick the filter above to list every channel.';
  }

  let ticks = `<div class="g-corner">${esc(fmtDay(t0))}</div>`;
  for (let t = t0; t < tEnd; t += 1800e3) {
    const x = G.left + ((t - t0) / 60e3) * G.px;
    const d = new Date(t);
    const midnight = d.getHours() === 0 && d.getMinutes() === 0;
    ticks += `<div class="g-tick${midnight ? ' day' : ''}" style="left:${x}px">${midnight ? esc(fmtDay(t)) + ' ' : ''}${fmtTime(t)}</div>`;
  }
  gHead.innerHTML = ticks;
  gHead.style.width = width + 'px';
  $('#gRange').textContent = `${fmtDay(t0)} ${fmtTime(t0)} – ${fmtTime(tEnd)}`;

  const top = gScroll.scrollTop;
  const h = gScroll.clientHeight || 600;
  const first = Math.max(0, Math.floor((top - G.headH) / G.rowH) - 3);
  const last = Math.min(chans.length, Math.ceil((top + h - G.headH) / G.rowH) + 3);
  const now = Date.now();
  let html = '';
  for (let i = first; i < last; i++) {
    const ch = chans[i];
    const list = programmesFor(ch);
    const active = state.current && state.current.uid === ch.uid;
    let cells = '';
    if (!list) cells = `<div class="g-none" style="left:${G.left}px">No guide data</div>`;
    else {
      let prevEnd = 0;   // providers sometimes send overlapping entries: draw each one only after the previous has ended
      for (let j = 0; j < list.length; j++) {
        const p = list[j];
        if (p[1] <= t0 || p[0] >= tEnd) continue;
        if (p[1] <= prevEnd) continue;
        const s = Math.max(p[0], t0, prevEnd);
        prevEnd = p[1];
        const e = Math.min(p[1], tEnd);
        const x = G.left + ((s - t0) / 60e3) * G.px;
        const w = Math.max(4, ((e - s) / 60e3) * G.px - 3);
        const live = p[0] <= now && now < p[1];
        const sel = guideState.selected && guideState.selected.uid === ch.uid && guideState.selected.start === p[0];
        const arch = p[1] <= now && canCatchup(ch, p, now), rem = p[0] > now && hasReminder(remKey(ch.uid, p[0]));
        cells += `<div class="g-prog${live ? ' live' : ''}${sel ? ' sel' : ''}${guideHit(p, gq) ? ' hit' : ''}${arch ? ' arch' : ''}" data-i="${i}" data-j="${j}" tabindex="0" role="button" style="left:${x}px;width:${w}px" title="${esc(p[2])}${arch ? ' · catch-up' : ''}"><b>${rem ? '<svg class="ic g-mark"><use href="#i-bell"/></svg>' : arch && w > 60 ? '<svg class="ic g-mark"><use href="#i-rewind"/></svg>' : ''}${esc(p[2] || 'Untitled')}</b>${w > 90 ? `<small>${fmtTime(p[0])}–${fmtTime(p[1])}</small>` : ''}</div>`;
      }
    }
    html += `<div class="g-row" style="top:${G.headH + i * G.rowH}px;width:${width}px">
      <div class="g-chan${active ? ' active' : ''}" data-i="${i}" tabindex="0" role="button" title="Watch ${esc(ch.name)}">
        <div class="logo">${logoHtml(ch)}</div>
        <span>${esc(ch.name)}</span>
      </div>${cells}</div>`;
  }
  keepFocus(gRows, ['data-i', 'data-j'], () => { gRows.innerHTML = html; });
  placeNowLine();
}

function placeNowLine() {
  const now = Date.now();
  const x = G.left + ((now - guideState.t0) / 60e3) * G.px;
  const visible = now >= guideState.t0 && now <= guideState.t0 + G.hours * 3600e3;
  gNowLine.style.display = visible ? 'block' : 'none';
  gNowLine.style.left = x + 'px';
  gNowLine.style.top = G.headH + 'px';
}

let lastGuideTop = -1;
gScroll.addEventListener('scroll', () => { if (gScroll.scrollTop !== lastGuideTop) { lastGuideTop = gScroll.scrollTop; renderGuide(); } }, { passive: true });
gRows.addEventListener('click', (e) => {
  const chans = guideState.chans;
  const chEl = e.target.closest('.g-chan');
  if (chEl) { const ch = chans[+chEl.dataset.i]; if (ch) playChannel(ch); return; }
  const pEl = e.target.closest('.g-prog');
  if (!pEl) return;
  const ch = chans[+pEl.dataset.i];
  const list = ch && programmesFor(ch);
  const prog = list && list[+pEl.dataset.j];
  if (!prog) return;
  guideState.selected = { uid: ch.uid, start: prog[0] };
  guideDetailDraw(ch, prog);
  renderGuide();
  if (TV) tvGuidePicked(pEl);   // the focus goes to "Watch", and Back returns it to the programme
});
// A programme picked in the guide: watch it (on now), from its start or again (the channel's archive, catch-up), or
// a reminder (not started yet)
function guideDetailDraw(ch, prog) {
  const box = $('#guideDetail');
  const now = Date.now();
  const live = prog[0] <= now && now < prog[1], past = prog[1] <= now, future = prog[0] > now;
  const archive = canCatchup(ch, prog, now);
  const rk = future && progReminder(ch, prog);
  const btns = [];
  if (past && archive) btns.push('<button class="btn" data-g="catchup"><svg class="ic"><use href="#i-play"/></svg>Watch</button>');
  if (live) btns.push('<button class="btn" data-g="live">Watch now</button>');
  if (live && archive) btns.push('<button class="btn ghost" data-g="catchup"><svg class="ic"><use href="#i-rewind"/></svg>From start</button>');
  if (future) btns.push(`<button class="btn${hasReminder(rk.key) ? ' ghost on' : ''}" data-g="remind" aria-pressed="${hasReminder(rk.key)}"><svg class="ic"><use href="#i-bell"/></svg>${hasReminder(rk.key) ? 'Reminder set' : 'Remind me'}</button>`);
  if (!live) btns.push(`<button class="btn${past && archive || future ? ' ghost' : ''}" data-g="live">${past && !archive ? 'Watch channel' : 'Watch channel live'}</button>`);
  box.hidden = false;
  box.innerHTML = `<h4>${esc(prog[2] || 'Untitled')}</h4>
    <div class="g-acts">${btns.join('')}</div>
    <p class="muted">${esc(ch.name)} · ${esc(fmtDay(prog[0]))} ${fmtTime(prog[0])} – ${fmtTime(prog[1])}${past && !archive && ch.archive ? ' · older than the channel’s archive' : ''}</p>
    ${prog[3] ? `<p>${esc(prog[3])}</p>` : ''}`;
  box.querySelectorAll('[data-g]').forEach((b) => { b.onclick = () => {
    if (b.dataset.g === 'live') playChannel(ch);
    else if (b.dataset.g === 'catchup') playCatchup(ch, prog);
    else { toggleReminder(rk); guideDetailDraw(ch, prog); renderGuide(); box.querySelector('[data-g="remind"]')?.focus(); }
  }; });
}

$('#gPrev').onclick = () => { guideState.t0 -= 4 * 3600e3; renderGuide(); };
$('#gNext').onclick = () => { guideState.t0 += 4 * 3600e3; renderGuide(); };
$('#gNow').onclick = () => { guideReset(); renderGuide(); gScroll.scrollLeft = 0; };
$('#gOnlyEpg').onchange = () => { guideState.dirty = true; gScroll.scrollTop = 0; renderGuide(); };

/* ─────────────────────────────── cards (posters / tiles) ─────────────────────────────── */
function imgHtml(it, vod) {
  return it.logo && /^https?:\/\//i.test(it.logo)
    ? `<img loading="lazy" decoding="async" referrerpolicy="no-referrer" src="${esc(it.logo)}" data-i="${esc(vod ? '' : initials(it.name))}" alt="">`
    : vod ? '<svg class="ic ph-film"><use href="#i-film"/></svg>' : `<span class="ph">${esc(initials(it.name))}</span>`;
}

// An episode's series poster: kept with it since 3.1 (seriesLogo); for older history, the series if it is loaded
// (opened, a favourite, or in a loaded playlist). Else the episode's own picture.
function seriesPoster(ep) {
  if (ep.seriesLogo) return ep.seriesLogo;
  const s = cardIndex.get(ep.seriesUid) || state.favdata[ep.seriesUid]
    || (state.cache[`${ep.pid}:series`] && state.cache[`${ep.pid}:series`].channels.find((x) => x.uid === ep.seriesUid));
  return (s && s.logo) || ep.logo;
}

// Works for full items and for snapshots (Favorites, Recently viewed).
function cardHtml(it, o = {}) {
  cardIndex.set(it.uid, it); // the global click handler (ui.js) looks the item up here
  const kind = kindOf(it);
  const vod = kind !== 'live';
  const fav = state.favs.has(it.uid);
  const pr = progressOf(it.uid);
  const pct = pr && pr.d && !pr.w && pr.t > 10 ? Math.round((pr.t / pr.d) * 100) : 0;
  let title = it.name;
  let sub = o.sub || '';
  let pic = it;
  if ((kind === 'movie' || kind === 'series') && typeof posterOf === 'function' && posterOf(it.uid)) pic = { ...it, logo: posterOf(it.uid) };   // found in its details (posters.js)
  if (kind === 'episode') {
    title = it.seriesName || it.name; sub = sub || `S${String(it.season || 1).padStart(2, '0')}E${String(it.num || 0).padStart(2, '0')}`;
    pic = { ...it, logo: seriesPoster(it) };   // the show's poster, not the episode's still (#26)
  }
  // a channel: what is on it now, under its name (unless the page says something else there, e.g. "16 h ago")
  if (!vod && !sub) { const now = nowNext(it).now; if (now && now[2]) sub = now[2]; }
  const rating = vod && it.rating ? `<span class="badge"><svg class="ic"><use href="#i-star"/></svg>${esc(it.rating)}</span>` : '';
  const fresh = kind === 'series' ? newCount(it.uid) : 0;   // new episodes (newepisodes.js)
  // o.fresh: Continue watching's own tag for a show with new episodes (whichever card stands for it there)
  // beside a rating it says "New ep" when the card is narrow (style.css)
  const tag = o.tag ? `<span class="badge kind">${esc(o.tag)}</span>`
    : o.fresh ? `<span class="badge kind new">${rating ? '<span class="ne-long">New episodes</span><span class="ne-short">New ep</span>' : 'New episodes'}</span>`
    : fresh && o.fresh !== 0 ? `<span class="badge kind new">${fresh} new</span>` : '';
  const remove = o.remove ? `<button class="c-remove" data-remove title="${esc(o.remove)}" aria-label="${esc(o.remove)}"><svg class="ic"><use href="#i-x"/></svg></button>` : '';
  return `<div class="card ${vod ? 'poster-card' : 'live-card'}${remove ? ' removable' : ''}" data-uid="${esc(it.uid)}" tabindex="0" role="group" aria-label="${esc(title)}" title="${esc(title)}">
    <div class="c-img">${imgHtml(pic, vod)}${rating}${tag}${remove}${vod ? '' : '<button class="multi-btn" data-multi title="Add to Multi view" aria-label="Add to Multi view"><svg class="ic"><use href="#i-multi"/></svg></button>'}${o.fav === false ? '' : `<button class="fav${fav ? ' on' : ''}" data-fav aria-label="Favorite" aria-pressed="${fav}"><svg class="ic"><use href="#${fav ? 'i-heart-fill' : 'i-heart'}"/></svg></button>`}${pct ? `<div class="bar"><i style="width:${pct}%"></i></div>` : ''}</div>
    <div class="c-title">${esc(title)}</div>${sub ? `<div class="c-sub">${esc(sub)}</div>` : ''}</div>`;
}

/* ─────────────────────────────── movies / series: grid ─────────────────────────────── */
const SORTS = {
  added: (a, b) => b.added - a.added || a.num - b.num,
  az: (a, b) => collator.compare(a.name, b.name),
  rating: (a, b) => (parseFloat(b.rating) || 0) - (parseFloat(a.rating) || 0) || a.num - b.num,
  year: (a, b) => (Number(b.year) || 0) - (Number(a.year) || 0) || a.num - b.num,
};
const SORT_LABELS = { added: 'Newest', az: 'A – Z', rating: 'Top rated', year: 'Release year', '': 'Provider order' };
const refineActive = () => ws.refine.rating > 0 || ws.refine.year > 0 || ws.refine.fav;

// The view (category, refine, search, sort) of a list, kept per list: sorting thousands of titles each time the page
// opened was most of its time on a TV. Not kept for favorites, which change as you go.
const vodViews = new WeakMap();
function buildVodView() {
  const q = ws.vq.trim().toLowerCase();
  const fav = ws.cat === '*fav' || ws.refine.fav;
  const key = JSON.stringify([ws.cat, ws.sort, ws.refine, q]);
  let views = vodViews.get(ws.items);
  if (!fav && views && views.has(key)) { ws.vodView = views.get(key); return; }
  let list = ws.items;
  if (ws.cat === '*fav') list = list.filter((c) => state.favs.has(c.uid));
  else if (ws.cat !== '*') list = list.filter((c) => c.group === ws.cat);
  if (ws.refine.fav) list = list.filter((c) => state.favs.has(c.uid));
  if (ws.refine.rating) list = list.filter((c) => (parseFloat(c.rating) || 0) >= ws.refine.rating);
  if (ws.refine.year) list = list.filter((c) => (Number(c.year) || 0) >= ws.refine.year);
  if (q) list = list.filter((c) => nameLc(c).includes(q));
  if (SORTS[ws.sort]) list = [...list].sort(SORTS[ws.sort]);
  ws.vodView = list;
  if (fav) return;
  if (!views) vodViews.set(ws.items, (views = new Map()));
  if (views.size > 30) views.clear();
  views.set(key, list);
}

function renderCats() {
  const el = $('#catList');
  el.innerHTML = catsHtml();
  el.classList.toggle('compact', ws.compact);
  el.classList.toggle('editing', ws.catEdit);
  $('#vodCatReset').classList.toggle('on', ws.catEdit || catsHidden(ws.pid, ws.mode).size > 0);
  $('#vodCatCompact').classList.toggle('on', ws.compact);
  $('#vodCatsTitle').textContent = 'Categories';
}

function renderVod() {
  renderCats();
  buildVodView();
  const grid = $('#vodGrid');
  grid.innerHTML = '';
  vodWin.reset();
  ws.shown = 0;
  $('#vodTitle').textContent = catLabel();
  $('#vodSortLabel').textContent = SORT_LABELS[ws.sort] || 'Newest';
  $('#vodRefine').classList.toggle('on', refineActive());
  $('#vodStatus').innerHTML = '';
  $('#vodCount').textContent = ws.loading ? '' : `${ws.vodView.length.toLocaleString()} ${ws.mode === 'movie' ? (ws.vodView.length === 1 ? 'movie' : 'movies') : 'series'}`;
  const empty = $('#vodEmpty');
  if (ws.loading) { empty.hidden = false; empty.innerHTML = '<div class="spinner"></div><p>Loading…</p>'; }
  else if (ws.errors.length) { empty.hidden = false; empty.innerHTML = `<p><b>Couldn’t load this list</b></p><p>${esc(ws.errors[0])}</p><button class="btn small" data-act="edit-pl">Edit playlist</button>`; }
  else if (!ws.items.length) { empty.hidden = false; empty.textContent = `No ${ws.mode === 'movie' ? 'movies' : 'series'} in this playlist.`; }
  else if (!ws.vodView.length) { empty.hidden = false; empty.textContent = ws.cat === '*fav' && !ws.vq ? 'Tap the ♡ on a title to add it here.' : 'Nothing matches.'; }
  else empty.hidden = true;
  syncTopSearch();
  appendCards();
  $('#vodScroll').scrollTop = 0;
}

const vodWin = gridWindow($('#vodScroll'), $('#vodGrid'), () => ws.vodView, () => ws.shown, (n) => { ws.shown = n; });
function appendCards() {
  const next = ws.vodView.slice(ws.shown, ws.shown + PAGE);
  if (!next.length) return;
  $('#vodGrid').insertAdjacentHTML('beforeend', next.map((it) => cardHtml(it)).join(''));
  ws.shown += next.length;
  // keep loading while the sentinel is still on screen
  // (not while the grid is hidden: see appendLiveCards)
  requestAnimationFrame(() => { const m = $('#vodMore'); const r = m.getBoundingClientRect(); const vr = $('#vodScroll').getBoundingClientRect(); if (vr.height && ws.shown < ws.vodView.length && r.top < vr.bottom + 400) appendCards(); });
}
new IntersectionObserver((entries) => { if (entries.some((e) => e.isIntersecting) && ws.shown < ws.vodView.length) appendCards(); }, { root: $('#vodScroll'), rootMargin: '600px' }).observe($('#vodMore'));

wireCats('vod', 'catList', (catsOnly) => { if (catsOnly) renderCats(); else { ws.vq = ''; $('#topInput').value = ''; renderVod(); } });
$('#vodSortBtn').addEventListener('click', (e) => {
  showMenu(e.currentTarget, [{ label: 'Sort by', heading: true }, ...Object.entries(SORT_LABELS).map(([k, l]) => ({ label: (ws.sort === k ? '✓  ' : '      ') + l, run: () => { ws.sort = k; LS.set('tuner.sort', k); renderVod(); } }))]);
});
$('#vodRefine').addEventListener('click', (e) => {
  const on = (b) => (b ? '✓  ' : '      ');
  showMenu(e.currentTarget, [
    { label: 'Refine', heading: true },
    { label: on(ws.refine.rating === 6) + 'Rating 6 and up', run: () => { ws.refine.rating = ws.refine.rating === 6 ? 0 : 6; renderVod(); } },
    { label: on(ws.refine.rating === 7.5) + 'Rating 7.5 and up', run: () => { ws.refine.rating = ws.refine.rating === 7.5 ? 0 : 7.5; renderVod(); } },
    { label: on(ws.refine.year === 2020) + 'Released 2020 or later', run: () => { ws.refine.year = ws.refine.year === 2020 ? 0 : 2020; renderVod(); } },
    { label: on(ws.refine.fav) + 'Favorites only', run: () => { ws.refine.fav = !ws.refine.fav; renderVod(); } },
    { label: '      Clear', run: () => { ws.refine = { rating: 0, year: 0, fav: false }; renderVod(); } },
  ]);
});
$('#vodEmpty').addEventListener('click', (e) => { if (e.target.closest('[data-act="edit-pl"]')) openPlaylistDialog(wsPlaylist()); });

function refreshProgressBars(scope = '#vodGrid') {
  $$(`${scope} .card`).forEach((c) => {
    const pr = progressOf(c.dataset.uid);
    const pct = pr && pr.d && !pr.w && pr.t > 10 ? Math.round((pr.t / pr.d) * 100) : 0;
    let bar = c.querySelector('.bar');
    if (pct && !bar) { c.querySelector('.c-img').insertAdjacentHTML('beforeend', '<div class="bar"><i></i></div>'); bar = c.querySelector('.bar'); }
    if (bar) { if (pct) bar.firstElementChild.style.width = pct + '%'; else bar.remove(); }
  });
}

/* ───────────────────────────── movie / series detail ───────────────────────────── */
function dockedInDetail() {
  const c = state.current;
  // TV: the TV's own player plays, full screen, never in the page; the empty box kept for it at the top showed for a
  // moment over the details when the player closed
  if (TV) return false;
  return !pipWin && !!(ws.detail && c && (c.uid === ws.detail.uid || c.seriesUid === ws.detail.uid));   // no empty slot while it's in picture-in-picture
}

function openDetail(it, { push = false } = {}) {
  if (push && ui.route === 'ws') pushHist();   // a step back to this page as it is now (goBack)
  ws.detail = it;
  if (it.kind === 'series') newEpSeen(it.uid);   // its new episodes are seen
  ws.plotOpen = false;
  loadDetail(it);
  dlDetailShown(it);
  renderWsChrome();
  renderDetail();
  $('#wsDetail').scrollTop = 0;
}
// "More" only when the plot is cut off: how much fits in its four lines depends on the screen (a TV's are long)
function dtMoreFit() {
  const p = $('#dtPlot'), b = p && p.nextElementSibling;
  if (!b || !b.classList.contains('dt-more')) return;
  b.hidden = !p.classList.contains('open') && p.scrollHeight <= p.clientHeight + 2;
}
window.addEventListener('resize', dtMoreFit);
function closeDetail() { ws.detail = null; renderWsChrome(); renderVod(); }

function runtimeLabel(info) {
  const sec = runtimeSecs(info);
  if (!sec) return '';
  const h = Math.floor(sec / 3600), m = Math.round((sec % 3600) / 60);
  return h ? `${h} h ${m} min` : `${m} min`;
}
// the provider's length of a title in seconds, from its details (0: not given)
function runtimeSecs(info) {
  let sec = Number(info.duration_secs) || 0;
  if (!sec && info.duration) { const m = String(info.duration).match(/^(\d+):(\d+)(?::(\d+))?$/); if (m) sec = m[3] != null ? +m[1] * 3600 + +m[2] * 60 + +m[3] : +m[1] * 60 + +m[2]; }
  if (!sec && info.episode_run_time) sec = Number(info.episode_run_time) * 60;
  if (!sec && info.runtime) sec = Number(info.runtime) * 60;
  return sec;
}
const splitNames = (s) => String(s || '').split(/\s*[,;/]\s*/).map((x) => x.trim()).filter(Boolean);

// Cast photos (and TMDB's runtime, which Trending compares) from /api/tmdb, by a title's TMDB id: { runtime, cast }, or null
// until it has loaded (the page shows the provider's names meanwhile). Asked once per title and session; onLoad runs when it arrives.
function tmdbFor(type, id, onLoad) {
  if (!state.tmdb || !id) return null;
  const key = `${type}:${id}`;
  if (!(key in state.tmdbInfo)) {
    state.tmdbInfo[key] = 'loading';
    tmdbGet(type, id).then((j) => { state.tmdbInfo[key] = j || {}; if (j) onLoad(); });
  }
  const c = state.tmdbInfo[key];
  return c !== 'loading' ? c : null;
}
const tmdbJobs = {};   // "movie:603" -> promise of { runtime, cast } | null (no TMDB, or it doesn't know the title)
const tmdbGet = (type, id) => (tmdbJobs[`${type}:${id}`] ||= fetch(`/api/tmdb?type=${type}&id=${enc(id)}`).then((r) => (r.ok ? r.json() : null)).catch(() => null));

function renderDetail() {
  const it = ws.detail;
  const box = $('#wsDetail');
  if (!it) { box.innerHTML = ''; return; }
  const keep = box.scrollTop;
  const d = state.detail[it.uid] || (it.seasons ? { info: {}, seasons: it.seasons } : {});
  const info = d.info || {};
  const poster = info.movie_image || info.cover_big || info.cover || it.logo;
  const bd = backdropOf(info);
  const plot = info.plot || info.description || it.plot || '';
  const castNames = splitNames(info.cast || info.actors || it.cast);
  const directors = splitNames(info.director);
  const rating = goodRating(info.rating || it.rating);
  const year = String(info.releasedate || info.release_date || it.year || '').slice(0, 4);
  const genres = splitNames(info.genre || it.genre).slice(0, 4);
  const offline = isOffline();   // only downloaded episodes / movies can be played
  const tm = offline ? null : tmdbFor(it.kind === 'series' ? 'tv' : 'movie', info.tmdb_id || info.tmdb || it.tmdb,
    () => { if (ws.detail && ws.detail.uid === it.uid && ui.route === 'ws') renderDetail(); });
  const runtime = runtimeLabel(info);
  const isFav = state.favs.has(it.uid);
  const playingUid = state.current && state.current.uid;
  const docked = dockedInDetail();
  const watched = (() => { const p = progressOf(it.uid); return !!(p && p.w); })();

  let primary = '', primarySub = '', primaryAct = '', seriesBlock = '';
  if (it.kind === 'movie') {
    if (!offline || dlDone(it.uid)) {
      const pr = progressOf(it.uid);
      const resume = pr && !pr.w && pr.t > 10;
      primary = resume ? 'Resume' : 'Play';
      primarySub = resume ? fmtDur(pr.t) : runtime;
      primaryAct = 'play';
    }
  } else if (d.seasons) {
    const eps = allEpisodes(d.seasons);
    const isDone = (e) => { const p = progressOf(e.uid); return p && p.w; };
    // Downloads: "Downloaded" is a tab like the seasons (state.season = 'dl') that lists just the downloaded episodes,
    // from every season; chosen by itself offline, where only they play. Play / Continue then picks among them too.
    // Seasons that have downloads are marked.
    const hasDl = eps.some((e) => dlDone(e.uid));
    const chosen = state.season[it.uid];
    const dlOnly = hasDl && (chosen === 'dl' || (chosen === undefined && offline));
    const playable = offline || dlOnly ? eps.filter((e) => dlDone(e.uid)) : eps;
    const next = playable.find((e) => !isDone(e)) || playable[0];
    const nums = Object.keys(d.seasons).map(Number).sort((a, b) => a - b);
    const cur = dlOnly ? null : Number(chosen !== undefined && chosen !== 'dl' ? chosen : next ? next.season : nums[0]);
    if (next) {
      const p = progressOf(next.uid);
      primary = p && !p.w && p.t > 10 ? 'Resume' : eps.every((e) => !progressOf(e.uid)) ? 'Play' : 'Continue';
      primarySub = `S${String(next.season).padStart(2, '0')}E${String(next.num).padStart(2, '0')}`;
      primaryAct = `ep" data-uid="${esc(next.uid)}`;
    }
    const epRow = (e) => {
      const p = progressOf(e.uid);
      const pct = p && p.d && !p.w ? Math.round((p.t / p.d) * 100) : 0;
      const off = offline && !dlDone(e.uid);
      // download button (a blue download icon once downloaded), or an empty slot so the rows line up; then ⋮
      const dlb = !off && dlCanDownload(e) ? dlBtnHtml(e, 'icon-btn ep-dl') : '<span class="ep-dl"></span>';
      const watched = !!(p && p.w);
      // #37: the episode's still, with its number and how much is watched on it. No still of its own (Xtream then
      // repeats the series poster, as most M3U lists do): the series poster, blurred.
      const pic = (u) => (u && /^https?:\/\//i.test(u) ? u : '');
      const still = pic(e.logo) && e.logo !== (e.seriesLogo || it.logo) ? pic(e.logo) : '';
      const bg = still || pic(e.seriesLogo) || pic(it.logo);
      return `<div class="ep${e.uid === playingUid ? ' playing' : ''}${off ? ' off' : ''}" data-act="ep" data-uid="${esc(e.uid)}" tabindex="0" role="group" aria-label="${esc(e.title)}"${off ? ' title="Not downloaded"' : ''}>
          <div class="ep-thumb${still ? '' : ' poster'}">${bg ? `<img loading="lazy" decoding="async" referrerpolicy="no-referrer" src="${esc(bg)}" alt="">` : ''}
            <span class="ep-n">${e.num || ''}</span><span class="ep-play"><svg class="ic fill"><use href="#i-play"/></svg></span>${pct || watched ? `<div class="bar"><i style="width:${watched ? 100 : pct}%"></i></div>` : ''}</div>
          <div class="ep-main"><div class="ep-t">${esc(e.title)}</div>${e.plot ? `<div class="ep-p">${esc(e.plot)}</div>` : ''}</div>
          <span class="ep-d">${watched ? '<svg class="ic ep-w" aria-label="Watched"><use href="#i-check"/></svg>' : esc(e.duration || '')}</span>${dlb}
          <button class="icon-btn ep-more" data-act="ep-more" data-uid="${esc(e.uid)}" title="More" aria-label="More"><svg class="ic"><use href="#i-more-v"/></svg></button></div>`;
    };
    const dlInSeason = (n) => (d.seasons[n] || []).some((e) => dlDone(e.uid));
    const dlMark = '<svg class="ic"><use href="#i-download"/></svg>';
    const dlTab = hasDl ? `<button class="chip-btn dl-tab${dlOnly ? ' on' : ''}" data-act="season" data-s="dl" title="The episodes on this computer, from every season">${dlMark}Downloaded</button>` : '';
    const seasonChips = nums.map((n) => `<button class="chip-btn${n === cur ? ' on' : ''}${dlInSeason(n) ? ' has-dl' : ''}" data-act="season" data-s="${n}"${dlInSeason(n) ? ' title="Has downloaded episodes"' : ''}>Season ${n}${dlInSeason(n) ? dlMark : ''}</button>`).join('');
    const list = dlOnly
      ? nums.filter(dlInSeason).map((n) => `<div class="ep-season">Season ${n}</div><div class="ep-list">${d.seasons[n].filter((e) => dlDone(e.uid)).map(epRow).join('')}</div>`).join('')
      : `<div class="ep-list">${(d.seasons[cur] || []).map(epRow).join('')}</div>`;
    const dlCount = eps.filter((e) => dlDone(e.uid)).length;
    seriesBlock = `<h3>Episodes<small>${dlOnly ? `${dlCount} of ${eps.length} downloaded` : eps.length}</small></h3><div class="seasons">${dlTab}${seasonChips}<div class="grow"></div>${offline || dlOnly ? '' : dlSeasonHtml(d.seasons[cur], cur)}</div>
      ${list}`;
  } else if (d.loading) seriesBlock = '<p class="muted">Loading episodes…</p>';
  else if (d.error) seriesBlock = `<p class="err-text">Couldn’t load episodes: ${esc(d.error)}</p>`;

  // the poster: offline, the one saved with the download; else TMDB's (sharp, where a provider's cover is often
  // small and blurry), then the provider's
  const own = poster && /^https?:\/\//i.test(poster) ? poster : '';
  const art = (offline && dlPosterUrl(it.uid)) || (tm && tm.poster) || own;
  const artBackup = art !== own ? own : '';   // if TMDB's doesn't load, the provider's
  const back = !offline && bd && /^https?:\/\//i.test(bd) ? bd : '';
  const chips = [year, runtime, ...genres.slice(0, 3), info.country, rating && '★ ' + rating].filter(Boolean);
  const trailer = offline ? '' : info.youtube_trailer ? (/^https?:/.test(info.youtube_trailer) ? info.youtube_trailer : 'https://www.youtube.com/watch?v=' + info.youtube_trailer) : '';
  const photos = tm && tm.cast && tm.cast.length ? tm.cast : null;
  const crew = [...directors.slice(0, 4).map((n) => [n, 'Director', '']),
    ...(photos ? photos.map((c) => [c.name, c.role || 'Actor', c.photo]) : castNames.slice(0, 12).map((n) => [n, 'Actor', '']))];
  const pl = wsPlaylist();

  box.innerHTML = `<div class="detail-in">
    ${docked ? '<div class="dt-slot-wrap"><div id="detailSlot" class="player-slot detail-slot"></div></div>' : ''}
    <div class="dt-main">
    <div class="dt-bg${back ? '' : ' blur'}" style="${(back || art) ? `--art:url('${esc(back || art)}')` : ''}"></div>
    <div class="dt-hero">
      <div class="dt-in"><div class="dt-top">
        <div class="dt-poster">${art ? `<img referrerpolicy="no-referrer" src="${esc(art)}" alt=""${artBackup ? ` data-backup="${esc(artBackup)}"` : ''}>` : `<span>${esc(initials(it.name))}</span>`}</div>
        <div class="dt-info">
          <div class="dt-eyebrow">${it.kind === 'movie' ? 'Movie' : 'Series'} · ${esc(pl ? pl.name : '')}${offline ? ' · Offline' : ''}</div>
          <h2>${esc(it.name)}</h2>
          ${chips.length ? `<div class="dt-chips">${chips.map((c) => `<span>${esc(c)}</span>`).join('')}</div>` : ''}
          ${plot ? `<p class="dt-plot${ws.plotOpen ? ' open' : ''}" id="dtPlot">${esc(plot)}</p><button class="dt-more" data-act="more" hidden>${ws.plotOpen ? 'Less ⌃' : 'More ⌄'}</button>` : d.loading ? '<p class="muted">Loading details…</p>' : ''}
          <div class="dt-btns">
            ${primary ? `<button class="btn white" data-act="${primaryAct}"><svg class="ic fill"><use href="#i-play"/></svg><span>${esc(primary)}${primarySub ? `<small>${esc(primarySub)}</small>` : ''}</span></button>` : ''}
            ${trailer ? `<button class="btn ghost" data-act="trailer" data-href="${esc(trailer)}"><svg class="ic fill"><use href="#i-youtube"/></svg>Trailer</button>` : ''}
            <button class="btn sq${isFav ? ' on' : ''}" data-act="fav" title="${isFav ? 'Remove from favorites' : 'Add to favorites'}" aria-label="Favorite"><svg class="ic"><use href="#${isFav ? 'i-heart-fill' : 'i-heart'}"/></svg></button>
            ${it.kind === 'movie' ? `<button class="btn sq${watched ? ' on' : ''}" data-act="watched" title="${watched ? 'Mark as not watched' : 'Mark as watched'}" aria-label="Watched"><svg class="ic"><use href="#i-check"/></svg></button>
            ${offline && !dlDone(it.uid) ? '' : dlCanDownload(it) ? dlBtnHtml(it, 'btn sq') : '<button class="btn sq" data-act="copy" title="Copy stream link" aria-label="Copy stream link"><svg class="ic"><use href="#i-link"/></svg></button>'}` : ''}
            ${it.kind === 'movie' ? `<button class="btn sq" data-act="more-menu" title="More" aria-label="More"><svg class="ic"><use href="#i-more"/></svg></button>` : ''}
          </div>
          ${(castNames.length || directors.length) ? `<dl class="dt-facts">${castNames.length ? `<dt>Starring</dt><dd>${esc(castNames.slice(0, 3).join(', '))}${castNames.length > 3 ? ' <span class="muted">and more</span>' : ''}</dd>` : ''}${directors.length ? `<dt>Director</dt><dd>${esc(directors.slice(0, 5).join(', '))}</dd>` : ''}</dl>` : ''}
        </div>
      </div></div>
    </div>
    ${crew.length ? `<div class="dt-sec dt-cast"><h3>Cast &amp; crew<small>${crew.length}</small></h3><div class="cast-row">${crew.map(([n, r, ph]) => `<div class="cast"><div class="av">${esc(initials(n))}${ph ? `<img loading="lazy" decoding="async" referrerpolicy="no-referrer" src="${esc(ph)}" alt="">` : ''}</div><b>${esc(n)}</b><small>${esc(r)}</small></div>`).join('')}</div></div>` : ''}
    </div>
    ${seriesBlock ? `<div class="dt-sec">${seriesBlock}</div>` : '<div class="dt-end"></div>'}</div>`;
  box.scrollTop = keep;
  dtMoreFit();
  layoutPlayer();
}

$('#wsDetail').addEventListener('error', (e) => {
  const img = e.target;
  if (img.tagName !== 'IMG') return;
  if (img.dataset.backup) { img.src = img.dataset.backup; delete img.dataset.backup; return; }   // TMDB's poster failed: the provider's
  img.remove();
}, true);
$('#wsDetail').addEventListener('click', (e) => {
  const b = e.target.closest('[data-act]');
  const it = ws.detail;
  if (!b || !it) return;
  const act = b.dataset.act;
  const toPlayer = () => { $('#wsDetail').scrollTop = 0; };   // bring the picture into view before it starts
  if (act === 'close') goBack();   // as the back button: to where the title was opened from
  else if (act === 'play') { toPlayer(); playChannel(withBestUrl(it)); }
  else if (act === 'restart') { delete state.progress[it.uid]; persistProgress(); toPlayer(); playChannel(withBestUrl(it)); }
  else if (act === 'season') { state.season[it.uid] = b.dataset.s === 'dl' ? 'dl' : Number(b.dataset.s); renderDetail(); }
  else if (act === 'ep-more') {
    const ep = allEpisodes((state.detail[it.uid] || it).seasons).find((x) => x.uid === b.dataset.uid);
    if (ep) showMenu(b, epMenuItems(ep));
  } else if (act === 'ep') {
    if (b.classList.contains('off')) return;   // offline and not downloaded
    const ep = allEpisodes((state.detail[it.uid] || it).seasons).find((x) => x.uid === b.dataset.uid);
    if (ep) { toPlayer(); playChannel(ep); }
  } else if (act === 'dl') {
    const target = b.dataset.dl === it.uid ? it : allEpisodes((state.detail[it.uid] || it).seasons).find((x) => x.uid === b.dataset.dl);
    if (target) dlClick(target);
  } else if (act === 'dl-season') {
    const eps = ((state.detail[it.uid] || it).seasons || {})[b.dataset.s] || [];
    dlStart(eps.filter((x) => !dlOf(x.uid) || dlOf(x.uid).state === 'failed'));
  } else if (act === 'copy') copyLink(withBestUrl(it), b);
  else if (act === 'fav') toggleFavItem(it);
  else if (act === 'more') { ws.plotOpen = $('#dtPlot').classList.toggle('open'); b.textContent = ws.plotOpen ? 'Less ⌃' : 'More ⌄'; }
  else if (act === 'trailer') window.open(b.dataset.href, '_blank', 'noopener');
  else if (act === 'watched') {
    const p = progressOf(it.uid);
    if (p && p.w) delete state.progress[it.uid]; else state.progress[it.uid] = { t: 0, d: (p && p.d) || 0, w: 1, ts: Date.now() };
    persistProgress(); renderDetail();
  } else if (act === 'more-menu') {
    const d = dlOf(it.uid);
    showMenu(b, [
      { label: 'Start over', run: () => { delete state.progress[it.uid]; persistProgress(); toPlayer(); playChannel(withBestUrl(it)); } },
      { label: 'Copy stream link', run: () => copyLink(withBestUrl(it)) },
      ...(d ? [{ heading: true, label: 'Download' }, ...dlMenuItems(d).filter((x) => x.label !== 'Play')] : []),   // the Play / Resume button is right there
    ]);
  }
});

// An episode's ⋮ menu: playing and watched state, then what can be done with its download.
function epMenuItems(ep) {
  const p = progressOf(ep.uid);
  const watched = !!(p && p.w);
  const playable = !(isOffline() && !dlDone(ep.uid));
  const items = [];
  if (playable && p && !p.w && p.t > 10) items.push({ label: 'Play from the start', run: () => { delete state.progress[ep.uid]; persistProgress(); $('#wsDetail').scrollTop = 0; playChannel(ep); } });
  items.push({
    label: watched ? 'Mark as not watched' : 'Mark as watched',
    run: () => {
      if (watched) delete state.progress[ep.uid]; else state.progress[ep.uid] = { t: 0, d: (p && p.d) || 0, w: 1, ts: Date.now() };
      persistProgress(); renderDetail();
    },
  });
  if (ep.url) items.push({ label: 'Copy stream link', run: () => copyLink(ep) });
  const d = dlOf(ep.uid);
  if (d) items.push({ heading: true, label: 'Download' }, ...dlMenuItems(d).filter((x) => x.label !== 'Play'));
  return items;
}

// Wait until the details (episodes) of a series are available, e.g. when opening an episode from "Continue watching".
async function detailReady(it) {
  await loadDetail(it);
  for (let i = 0; i < 100; i++) {
    const d = state.detail[it.uid];
    if (d && !d.loading) return d;
    await new Promise((r) => setTimeout(r, 100));
  }
  return state.detail[it.uid] || {};
}

/* ────────────────────────────────── UI hooks ────────────────────────────────── */
let epgTimer = 0;
function uiEpgUpdated() {
  clearTimeout(epgTimer);
  epgTimer = setTimeout(() => {
    mvRefreshNames();
    if (TV) tvBanner();
    if (ui.route === 'football' && document.activeElement !== $('#fbInput')) renderFootball();
    if (ui.route === 'dashboard') fbDashRefresh();   // the guide may have a match on now
    if (ui.route !== 'ws' || ws.mode !== 'live') return;
    renderLiveStatus();
    if (ws.lv === 'channels') { renderLiveList(); renderLiveInfo(); if (TV) tvLiveCard(); } else { guideState.dirty = true; renderGuide(); }
  }, 60);
}

function uiDetailLoaded(it) { dlDetailShown(it); if (ws.detail && ws.detail.uid === it.uid && ui.route === 'ws') renderDetail(); }

let playbackFrame = 0;
function uiPlayback() {
  cancelAnimationFrame(playbackFrame);
  playbackFrame = requestAnimationFrame(() => {
    layoutPlayer();
    updatePlayerChrome();
    if (ui.route === 'ws') {
      if (ws.mode === 'live') { if (ws.lv === 'channels') { renderLiveList(); renderLiveInfo(); } else renderGuide(); }
      else if (ws.detail) renderDetail();
      else refreshProgressBars();
    } else if (['dashboard', 'recent'].includes(ui.route)) renderRoute(ui.route);
    else if (ui.route === 'downloads') renderDownloads();   // watch progress on the saved copies
  });
}

function uiFavChanged(uid) {
  const on = state.favs.has(uid);
  $$('[data-uid]').forEach((el) => {
    if (el.dataset.uid !== uid) return;
    const f = el.querySelector('[data-fav]');
    if (f) { f.classList.toggle('on', on); f.setAttribute('aria-pressed', on); f.title = on ? 'Remove from favorites' : 'Add to favorites'; f.innerHTML = `<svg class="ic"><use href="#${on ? 'i-heart-fill' : 'i-heart'}"/></svg>`; }
  });
  if (ui.route === 'ws') {
    if (ws.mode === 'live') {
      if (ws.cat === '*fav') renderLive(); else { renderLiveCats(); renderLiveInfo(); }
      if (ws.lv === 'guide') { guideState.dirty = true; renderGuide(); }
    } else if (ws.detail) renderDetail();
    else if (ws.cat === '*fav' || ws.refine.fav) renderVod(); else renderCats();
  } else if (ui.route === 'favorites') renderRoute('favorites');
  updatePlayerChrome();
}
