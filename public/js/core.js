'use strict';
/* AG Horizon – core: helpers, storage, state, Xtream / M3U loading, EPG lookups. */

/* ───────────────────────────── tiny helpers ───────────────────────────── */
// While the player is in its picture-in-picture window (player.js) it lives in that window's document, so lookups
// without a root also search there.
let pipDoc = null;
const $ = (s, r) => (r || document).querySelector(s) || (!r && pipDoc ? pipDoc.querySelector(s) : null);
const $$ = (s, r) => (r ? [...r.querySelectorAll(s)] : [...document.querySelectorAll(s), ...(pipDoc ? pipDoc.querySelectorAll(s) : [])]);
const enc = encodeURIComponent;
const ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ESC[c]);
// keep identical to norm_name in server-rs/src/epg.rs: the guide matches channels by these names
const normName = (s) => String(s).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');
const uidOf = () => Math.random().toString(36).slice(2, 10);
// Settings › Appearance › Time format: 24-hour (15:00, the default) or 12-hour (3:00 PM), whatever the device's language
const clock24 = () => LS.get('tuner.clock', '24') !== '12';
// One formatter each, made once (and again when the time format changes): toLocaleTimeString() builds a new one on
// every call, and the TV guide formats hundreds of times; on a TV that alone held up opening the guide.
let fmtT = null, fmtT24 = null;
const fmtTime = (ms) => {
  const c = clock24();
  if (!fmtT || fmtT24 !== c) { fmtT = new Intl.DateTimeFormat([], { hour: '2-digit', minute: '2-digit', hourCycle: c ? 'h23' : 'h12' }); fmtT24 = c; }
  return fmtT.format(ms);
};
const fmtD = new Intl.DateTimeFormat([], { weekday: 'short', day: 'numeric' });
const fmtDay = (ms) => fmtD.format(ms);
const initials = (name) => (String(name).match(/[\p{L}\p{N}]/gu) || ['?']).slice(0, 2).join('').toUpperCase();

/* Profiles: one person's history, favorites, where they stopped, reminders, teams, dashboard and languages are kept
   apart from the others'. The first profile ("main") keeps the plain keys, as before profiles; another one's keys end
   in @<its id>. Everything else (playlists, the app's settings) is the same for everyone on this device. */
const PROFILE_KEYS = new Set(['tuner.recent', 'tuner.favs', 'tuner.favdata', 'tuner.progress', 'tuner.recentGone', 'tuner.reminders',
  'tuner.newEps', 'tuner.neFollow', 'tuner.fbTeams', 'tuner.fbTeamsAt', 'tuner.fbMain', 'tuner.fbTeam', 'tuner.fbTeamLast', 'tuner.fbDash',
  'tuner.dashRows', 'tuner.dashAuto', 'tuner.hiddenCats', 'tuner.audioLang', 'tuner.subLang']);
// Which profile: the one picked last – unless this device starts as a set one (Settings › Profiles › Start as), which
// it does once per start of the app (not when the page loads again after switching profile).
const PROFILE_OK = /^[a-z0-9]{1,16}$/;
let appFirstLoad = true;   // the first page of this start of the app; false when it loads again (a profile switched)
const profileId = (() => {
  const read = (k) => { try { const v = JSON.parse(localStorage.getItem(k)); return typeof v === 'string' && PROFILE_OK.test(v) ? v : ''; } catch { return ''; } };
  let fresh = false;
  try { fresh = !sessionStorage.getItem('tuner.started'); sessionStorage.setItem('tuner.started', '1'); } catch { /* no session storage */ }
  appFirstLoad = fresh;
  const dflt = read('tuner.profileDefault');
  let known = [];
  try { known = (JSON.parse(localStorage.getItem('tuner.profiles')) || []).map((p) => p && p.id); } catch { /* none */ }
  if (fresh && dflt && (dflt === 'main' || known.includes(dflt))) { try { localStorage.setItem('tuner.profile', JSON.stringify(dflt)); } catch { /* blocked */ } return dflt; }
  return read('tuner.profile') || 'main';
})();
// a new start of the app, not a reload: profiles.js then asks who is watching (when there are several, and no "Start as")
const appFreshStart = (() => { try { return sessionStorage.getItem('tuner.asked') !== '1'; } catch { return false; } })();
const lsKey = (k) => (profileId !== 'main' && PROFILE_KEYS.has(k) ? `${k}@${profileId}` : k);
const LS = {
  get(k, d) { try { const v = localStorage.getItem(lsKey(k)); return v == null ? d : JSON.parse(v); } catch { return d; } },
  set(k, v) { try { localStorage.setItem(lsKey(k), JSON.stringify(v)); } catch { /* storage full or blocked */ } },
};

/* IndexedDB – used for playlists loaded from a local file (too big for localStorage) */
const idb = {
  db: null,
  // one connection, opened once (not a new one for every read and write)
  open() {
    if (!this.db) {
      this.db = new Promise((res, rej) => {
        const r = indexedDB.open('tuner', 1);
        r.onupgradeneeded = () => r.result.createObjectStore('files');
        r.onsuccess = () => { const db = r.result; db.onclose = db.onversionchange = () => { db.close(); this.db = null; }; res(db); };
        r.onerror = () => rej(r.error);
      });
      this.db.catch(() => { this.db = null; });
    }
    return this.db;
  },
  async run(mode, fn) {
    const db = await this.open();
    return new Promise((res, rej) => {
      const tx = db.transaction('files', mode);
      const req = fn(tx.objectStore('files'));
      tx.oncomplete = () => res(req && req.result);
      tx.onerror = () => rej(tx.error);
    });
  },
  put: (k, v) => idb.run('readwrite', (s) => s.put(v, k)),
  get: (k) => idb.run('readonly', (s) => s.get(k)),
  del: (k) => idb.run('readwrite', (s) => s.delete(k)),
};

/* ──────────────────────────────── state ──────────────────────────────── */
const state = {
  playlists: LS.get('tuner.playlists', []),
  favs: new Set(LS.get('tuner.favs', [])),
  favdata: LS.get('tuner.favdata', {}),   // uid -> small snapshot, so Favorites can be listed without loading every playlist
  recent: LS.get('tuner.recent', []),     // newest first: snapshot + ts
  cache: {},        // playlist id -> { channels, movies, series, epgUrl }  /  `${id}:movie` -> { channels }
  epg: {},          // playlist id -> { programmes, lower, byName }
  epgState: {},     // playlist id -> 'loading' | 'ready' | 'none' | 'error: …'
  heroWait: true,   // at start: the movies and series the dashboard's hero needs are still loading (boot.js clears it)
  short: {},        // channel uid -> { t, list }   (Xtream short EPG)
  current: null,    // what is playing: channel | movie | episode
  detail: {},       // item uid -> { info, seasons, loading, error }
  season: {},       // series uid -> chosen season number
  progress: LS.get('tuner.progress', {}), // uid -> { t, d, w, ts }
  status: {},       // playlist id -> 'checking' | 'ok' | 'down'   (runtime only)
  ffmpeg: false,
  tmdbInfo: {},     // "movie:603" -> 'loading' | { runtime, cast: [{ name, role, photo }] } from TMDB (workspace.js)
};

for (const p of state.playlists) if (!p.added) p.added = Date.now();   // playlists saved by older versions
const playlistById = (id) => state.playlists.find((p) => p.id === id);
// A title in lower case, for searching: worked out once per title, not on every key press for every title
const lcNames = new WeakMap();
function nameLc(it) {
  let v = lcNames.get(it);
  if (v === undefined) { v = String(it.name || '').toLowerCase(); lcNames.set(it, v); }
  return v;
}
const savePlaylists = () => LS.set('tuner.playlists', state.playlists);
function dropCaches(id) {
  for (const k of Object.keys(state.cache)) if (k === id || k.startsWith(id + ':')) { delete state.cache[k]; delete listPrints[k]; listFresh.delete(k); }
  listStore.drop(id);   // the copies kept from last time (an edited playlist is fetched anew)
  delete state.epg[id]; delete state.epgState[id]; delete listPrints[id + ':guide'];
}
function persistProgress() {
  const keys = Object.keys(state.progress);
  if (keys.length > 500) keys.sort((a, b) => state.progress[a].ts - state.progress[b].ts).slice(0, keys.length - 500).forEach((k) => delete state.progress[k]);
  LS.set('tuner.progress', state.progress);
}
const progressOf = (uid) => state.progress[uid] || null;
const fmtDur = (sec) => {
  sec = Math.max(0, Math.round(sec));
  const h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), x = sec % 60;
  return h ? `${h}:${String(m).padStart(2, '0')}:${String(x).padStart(2, '0')}` : `${m}:${String(x).padStart(2, '0')}`;
};
/* ─────────────────────────── start-up timings ─────────────────────────── */
// How long each list and the guide took the first time they loaded after the app started, kept for the last 5 starts
// (tuner.startTimes), to compare starts before and after a change: Settings › About & updates.
//   took: the load itself (download and reading), ms;  at: ms from the page starting until it was ready
const START_TIMES = 'tuner.startTimes';
const startRun = appFirstLoad ? { ts: Date.now(), marks: [] } : null;
function startMark(what, p, t0, n, ok = true, kept = false) {
  if (!startRun) return;   // the page loaded again (another profile): not a start of the app
  const key = `${what}|${p ? p.id : ''}`;
  if (startRun.marks.some((m) => m.key === key)) return;   // the first load only; later reloads aren't the start
  const now = performance.now();
  startRun.marks.push({ key, what, name: p ? p.name || '' : '', took: t0 == null ? null : Math.round(now - t0), at: Math.round(now), n: n || 0, ok, kept });
  const runs = LS.get(START_TIMES, []).filter((r) => r.ts !== startRun.ts);
  LS.set(START_TIMES, [startRun, ...runs].slice(0, 5));
}

/* ───────────────────────────── network layer ───────────────────────────── */
const uaParam = (p) => (p && p.ua ? `&ua=${enc(p.ua)}` : '');

async function errorText(r) {
  try { const j = await r.json(); return j.error || `HTTP ${r.status}`; } catch { return `HTTP ${r.status}`; }
}
async function apiText(url, p) {
  const r = await fetch(`/api/fetch?url=${enc(url)}${uaParam(p)}`);
  if (!r.ok) throw new Error(await errorText(r));
  return r.text();
}
async function apiJson(url, p) {
  const t = await apiText(url, p);
  try { return JSON.parse(t.replace(/^﻿/, '')); } catch { throw new Error('The server did not return JSON – check the address and login'); }
}
const proxied = (url, p) => `/api/stream?url=${enc(url)}${uaParam(p)}`;

/* ─────────────────────────────── Xtream ─────────────────────────────── */
// Accepts a pasted get.php / player_api.php link and extracts server, username, password.
function parseXtreamLink(text) {
  try {
    const u = new URL(/^https?:\/\//i.test(text) ? text : 'http://' + text);
    const username = u.searchParams.get('username');
    const password = u.searchParams.get('password');
    if (username && password) return { server: normServer(u.href), username, password };
  } catch { /* not a URL */ }
  return null;
}

const xt = {
  api: (p, action, extra = '') =>
    `${normServer(p.server)}/player_api.php?username=${enc(p.username)}&password=${enc(p.password)}${action ? `&action=${action}` : ''}${extra}`,
};

/* Catch-up: a channel with an archive (tv_archive) keeps what it showed for some days. A programme that has started
   plays from its start through the provider's timeshift address, whose start time is in the provider's own time zone
   (server_info.timezone, asked once per playlist). */
const xtZones = {};
function xtTimezone(p) {
  return (xtZones[p.id] ||= apiJson(xt.api(p, ''), p).then((j) => (j && j.server_info && j.server_info.timezone) || 'UTC').catch(() => { delete xtZones[p.id]; return 'UTC'; }));
}
const canCatchup = (ch, prog, now = Date.now()) => !!(ch && ch.archive && ch.xtream && prog && prog[0] < now && prog[0] > now - ch.archive * 86400e3);
function tzStamp(ms, tz) {
  let parts;
  try { parts = new Intl.DateTimeFormat('en-GB', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).formatToParts(ms); }
  catch { parts = new Intl.DateTimeFormat('en-GB', { timeZone: 'UTC', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).formatToParts(ms); }
  const g = (t) => parts.find((x) => x.type === t).value;
  return `${g('year')}-${g('month')}-${g('day')}:${g('hour')}-${g('minute')}`;
}
// The programme as something to play: the channel, from the programme's start, as long as the programme lasts
// `from`: seconds into the programme to start at (seeking). The archive is asked for by the minute, so it starts at
// the whole minute before; `skip` is the rest, skipped once it plays.
async function catchupItem(ch, prog, from = 0) {
  const p = playlistById(ch.pid);
  const tz = await xtTimezone(p);
  const len = (prog[1] - prog[0]) / 1000;
  const whole = Math.max(0, Math.min(Math.floor(from / 60) * 60, Math.floor((len - 60) / 60) * 60));
  const at = prog[0] + whole * 1000;
  const mins = Math.max(1, Math.ceil((prog[1] - at) / 60e3));
  return {
    ...ch, uid: `${ch.uid}@${prog[0]}`,
    url: `${normServer(p.server)}/timeshift/${enc(p.username)}/${enc(p.password)}/${mins}/${tzStamp(at, tz)}/${ch.id}.ts`,
    catchup: { title: prog[2] || 'Untitled', start: prog[0], end: prog[1], chUid: ch.uid, from: whole, skip: Math.max(0, from - whole) },
  };
}

async function loadShortEpg(ch) {
  const p = playlistById(ch.pid);
  if (!p || !ch.xtream) return;
  const hit = state.short[ch.uid];
  if (hit && Date.now() - hit.t < 5 * 60e3) return;
  state.short[ch.uid] = { t: Date.now(), list: [] };
  try {
    const j = await apiJson(xt.api(p, 'get_short_epg', `&stream_id=${ch.id}&limit=8`), p);
    const b64 = (s) => { try { return new TextDecoder().decode(Uint8Array.from(atob(s), (c) => c.charCodeAt(0))); } catch { return s || ''; } };
    const list = (j.epg_listings || [])
      .map((e) => [Number(e.start_timestamp) * 1000, Number(e.stop_timestamp) * 1000, b64(e.title), b64(e.description)])
      .filter((e) => e[0] && e[1])
      .sort((a, b) => a[0] - b[0]);
    state.short[ch.uid] = { t: Date.now(), list };
    uiEpgUpdated();
  } catch { /* leave empty */ }
}

/* ───────────────────────── Xtream: movies & series ───────────────────────── */
function buildSeasons(item, p, j) {
  const base = normServer(p.server);
  const raw = j.episodes || {};
  const flat = [];
  if (Array.isArray(raw)) raw.forEach((arr, i) => (Array.isArray(arr) ? arr : [arr]).forEach((e) => flat.push([i + 1, e])));
  else for (const [k, arr] of Object.entries(raw)) (Array.isArray(arr) ? arr : []).forEach((e) => flat.push([k, e]));
  const seasons = {};
  for (const [key, e] of flat) {
    const season = Number(e.season ?? key) || 1;
    const num = Number(e.episode_num) || 0;
    const ext = e.container_extension || 'mkv';
    const inf = e.info || {};
    (seasons[season] ||= []).push({
      uid: `${p.id}:e${e.id}`, pid: p.id, id: String(e.id), kind: 'episode', season, num,
      name: e.title || `Episode ${num}`, title: e.title || `Episode ${num}`, logo: inf.movie_image || item.logo,
      plot: inf.plot || '', duration: inf.duration || '', durationSecs: Number(inf.duration_secs) || 0, ext,
      group: item.name, seriesUid: item.uid, seriesName: item.name, seriesLogo: item.logo || '',
      url: `${base}/series/${enc(p.username)}/${enc(p.password)}/${e.id}.${ext}`, xtream: true,
    });
  }
  for (const k in seasons) seasons[k].sort((a, b) => a.num - b.num);
  return seasons;
}

async function loadDetail(it) {
  const p = playlistById(it.pid);
  if (it.seasons) { state.detail[it.uid] = { info: {}, seasons: it.seasons }; return; }
  const had = state.detail[it.uid];
  if (!p || !it.xtream || (had && !had.saved)) return;
  if (had) had.saved = false;   // a saved copy (downloads.js) stays on screen while the fresh details load
  else state.detail[it.uid] = { loading: true, info: {} };
  try {
    if (it.kind === 'movie') {
      const j = await apiJson(xt.api(p, 'get_vod_info', `&vod_id=${it.id}`), p);
      state.detail[it.uid] = { info: j.info || {}, data: j.movie_data || {} };
    } else {
      const j = await apiJson(xt.api(p, 'get_series_info', `&series_id=${it.id}`), p);
      state.detail[it.uid] = { info: j.info || {}, seasons: buildSeasons(it, p, j) };
      if (typeof neDetailLoaded === 'function') neDetailLoaded(it, state.detail[it.uid].seasons);   // newepisodes.js
    }
  } catch (e) {
    if (!had) state.detail[it.uid] = { info: {}, error: e.message };
  }
  uiDetailLoaded(it);
}

/* ─────────────────────────── playlist loading ─────────────────────────── */
/* A playlist's lists (its live channels; Xtream's movies and series) come from the quickest place that has them:
   memory (this run of the app), the copy kept from last time (listStore), the provider. A list shown from the kept
   copy is fetched again in the background, once per start of the app, one list at a time; it replaces what is shown
   only when it changed. The provider's answers are read in a worker (lists-worker.js) and come back in pieces, so a
   big list arriving never holds up the remote or the screen. */
const LIST_MAX_AGE = 7 * 864e5;   // a kept copy older than this isn't shown: the provider's answer is waited for
const LIST_PIECE = 3000;          // items per stored piece: each a short task to write or read
// what the lists are made from: an edited playlist (another server, login, address, format…) doesn't use the old copy
const listSig = (p) => hashStr(JSON.stringify([p.type, p.url || '', p.server || '', p.username || '', p.password || '', p.format || '', p.epgUrl || '']));
const cacheKey = (p, mode) => (mode === 'live' ? p.id : `${p.id}:${mode}`);
const listIdle = () => new Promise((r) => (window.requestIdleCallback ? requestIdleCallback(() => r(), { timeout: 1000 }) : setTimeout(r, 30)));

// The kept copies, in IndexedDB ("tuner-lists"): per list a record { v, at, print, sig, gen, parts, extra } under
// its cache key, and its items in pieces under "<key>#<gen>#<field>#<n>"
const listStore = {
  db: null,
  open() {
    if (!this.db) {
      this.db = new Promise((res, rej) => {
        const r = indexedDB.open('tuner-lists', 1);
        r.onupgradeneeded = () => r.result.createObjectStore('lists');
        r.onsuccess = () => res(r.result);
        r.onerror = () => rej(r.error);
      });
      this.db.catch(() => { this.db = null; });
    }
    return this.db;
  },
  async run(mode, fn) {
    const db = await this.open();
    return new Promise((res, rej) => {
      const tx = db.transaction('lists', mode);
      const req = fn(tx.objectStore('lists'));
      tx.oncomplete = () => res(req && req.result);
      tx.onerror = () => rej(tx.error);
      tx.onabort = () => rej(tx.error);
    });
  },
  get(k) { return this.run('readonly', (s) => s.get(k)); },
  put(k, v) { return this.run('readwrite', (s) => s.put(v, k)); },
  // the pieces of a list, all of them or all but one generation's
  dropPieces(key, keep = '') {
    return this.run('readwrite', (s) => {
      if (!keep) return s.delete(IDBKeyRange.bound(`${key}#`, `${key}#￿`));
      s.delete(IDBKeyRange.bound(`${key}#`, `${key}#${keep}#`, false, true));
      return s.delete(IDBKeyRange.bound(`${key}#${keep}$`, `${key}#￿`));
    });
  },
  async load(key, sig) {
    const m = await this.get(key);
    if (!m || m.v !== 1 || m.sig !== sig || !(Date.now() - m.at < LIST_MAX_AGE)) return null;
    // every piece in one go (one transaction): on a TV each round trip to the database costs
    const want = Object.entries(m.parts).flatMap(([field, n]) => Array.from({ length: n }, (_, i) => [field, `${key}#${m.gen}#${field}#${i}`]));
    // each piece is taken in as it arrives (its own short task), not all at the end in one long one
    const res = { ...m.extra };
    for (const field of Object.keys(m.parts)) res[field] = [];
    let whole = true;
    await this.run('readonly', (s) => {
      for (const [field, k] of want) {
        const r = s.get(k);
        r.onsuccess = () => { const piece = r.result; if (!Array.isArray(piece)) { whole = false; return; } const all = res[field]; for (const it of piece) all.push(it); };
      }
    });
    return whole ? { res, print: m.print } : null;
  },
  // written a piece at a time when the page is idle, one list after another
  chain: Promise.resolve(),
  save(key, res, print, sig, piece = LIST_PIECE, prep = null) {
    const job = async () => {
      if (listPrints[key] !== print) return;   // replaced, or the playlist edited or removed, before its turn
      const gen = Date.now().toString(36), parts = {}, extra = {};
      for (const [field, v] of Object.entries(res)) {
        if (!Array.isArray(v)) { extra[field] = v; continue; }
        parts[field] = Math.ceil(v.length / piece);
        for (let i = 0; i * piece < v.length; i++) {
          await listIdle();
          const part = v.slice(i * piece, (i + 1) * piece);
          await this.put(`${key}#${gen}#${field}#${i}`, prep ? part.map(prep) : part);
        }
      }
      if (listPrints[key] !== print) { await this.dropPieces(key, gen); return; }   // replaced meanwhile
      await this.put(key, { v: 1, at: Date.now(), print, sig, gen, parts, extra });
      await this.dropPieces(key, gen);
    };
    return (this.chain = this.chain.then(job).catch(() => {}));
  },
  // the provider confirmed the kept copy: it counts as new
  touch(key) {
    return (this.chain = this.chain.then(async () => { const m = await this.get(key); if (m) await this.put(key, { ...m, at: Date.now() }); }).catch(() => {}));
  },
  drop(pid) {
    for (const key of [pid, `${pid}:movie`, `${pid}:series`, `${pid}:guide`]) {
      this.chain = this.chain.then(async () => { await this.run('readwrite', (s) => s.delete(key)); await this.dropPieces(key); }).catch(() => {});
    }
  },
};

// Reading the provider's answers: in the worker, or here where there is none
let listsW = null, listsAsked = 0;
const listsWaiting = new Map();   // id -> { res, ok, no, here }
function listsWorker() {
  if (listsW === false || typeof Worker === 'undefined') return null;
  if (!listsW) {
    try {
      listsW = new Worker('js/lists-worker.js');
      listsW.onmessage = (e) => {
        const d = e.data, w = listsWaiting.get(d.id);
        if (!w) return;
        if (d.obj) { Object.assign((w.res[d.key] ||= {}), d.obj); return; }
        if (d.key) { const all = (w.res[d.key] ||= []); for (const it of d.items) all.push(it); return; }
        listsWaiting.delete(d.id);
        if (d.error) w.no(new Error(d.error));
        else if (d.same) w.ok({ same: true, print: d.print });
        else w.ok({ print: d.print, res: { ...w.res, ...d.extra } });
      };
      listsW.onerror = () => { listsW = false; for (const w of listsWaiting.values()) w.here(); listsWaiting.clear(); };
    } catch { listsW = false; return null; }
  }
  return listsW;
}
// The worker fetches from the app's own server itself, so the answers never pass through the page – except where
// the page answers /api itself (Samsung: tizen-api.js replaces fetch).
const workerFetches = () => /\[native code\]/.test(Function.prototype.toString.call(window.fetch));
async function apiBuf(url, p, init) {
  const r = await fetch(url, init);
  if (!r.ok) throw new Error(await errorText(r));
  return r.arrayBuffer();
}
// what each answer is: { url } on the app's server (/api/…), optional: may fail (then null), init: fetch's options
const fetchBufs = (asks) => Promise.all(asks.map((a) => (a == null ? null : a.text != null ? a.text : a.optional ? apiBuf(a.url, null, a.init).catch(() => null) : apiBuf(a.url, null, a.init))));
// kind: 'live' | 'movie' | 'series' | 'm3u' | 'epg'; asks: the answers to fetch (see fetchBufs); prev: the print of the
// list shown now -> { same: true } when the answers are what that list was made from, else { print, res }
function listsRead(kind, p, asks, prev) {
  const here = async () => {
    const bufs = await fetchBufs(asks);
    const dec = new TextDecoder('utf-8');
    const texts = bufs.map((b) => (b == null ? null : typeof b === 'string' ? b : dec.decode(b)));
    if (kind === 'epg') return { res: JSON.parse(texts[0]) };
    const print = listsPrint(texts);
    return prev && print === prev ? { same: true, print } : { print, res: listsBuild(kind, p, texts) };
  };
  const w = listsWorker();
  if (!w || !workerFetches()) return new Promise((ok) => setTimeout(ok)).then(here);
  return new Promise((ok, no) => {
    const id = ++listsAsked;
    listsWaiting.set(id, { res: {}, ok, no, here: () => here().then(ok, no) });   // the worker failed: here instead
    w.postMessage({ id, kind, p: p ? { ...p } : null, asks, prev: prev || '' });
  });
}
const fetchAsk = (url, p, optional = false) => ({ url: `/api/fetch?url=${enc(url)}${uaParam(p)}`, optional });
// The guide's answer (/api/epg) read away from the page: a big guide would hold the screen up for a moment while it
// was read, and this runs while the app is in use.
const epgRead = (body) => listsRead('epg', null, [{ url: '/api/epg', init: { method: 'POST', headers: { 'Content-Type': 'application/json' }, body } }], '').then((r) => ({ programmes: {}, ...r.res }));
const XT_ACTIONS = { live: ['get_live_categories', 'get_live_streams'], movie: ['get_vod_categories', 'get_vod_streams'], series: ['get_series_categories', 'get_series'] };
async function fetchList(p, mode, prev) {
  if (p.type === 'xtream') {
    if (mode === 'live' && (!normServer(p.server) || !p.username)) throw new Error('Server URL and username are required');
    const [c, l] = XT_ACTIONS[mode];
    return listsRead(mode, p, [fetchAsk(xt.api(p, c), p, true), fetchAsk(xt.api(p, l), p)], prev);
  }
  if (p.type === 'file') return listsRead('m3u', p, [{ text: (await idb.get('file:' + p.id)) || null }], prev);
  return listsRead('m3u', p, [fetchAsk(p.url, p)], prev);
}

const listPrints = {};        // cache key -> what the list in state.cache was made from (listsPrint)
const listFresh = new Set();  // cache keys fetched from the provider during this start of the app
const listLoads = {};         // cache key -> the load running: a second caller waits for it instead of fetching again
// From the provider now. background: a list already shown is checked; it changes only when the provider's changed.
async function fetchListNow(p, mode, { background = false } = {}) {
  const key = cacheKey(p, mode), live = mode === 'live';
  if (live) state.status[p.id] = 'checking';
  const t0 = performance.now();
  try {
    const r = await fetchList(p, mode, background && state.cache[key] ? listPrints[key] : '');
    listFresh.add(key);
    if (!playlistById(p.id)) throw new Error('That playlist no longer exists');
    const changed = !r.same || !state.cache[key];
    if (!r.same) {
      state.cache[key] = r.res;
      listPrints[key] = r.print;
      // an M3U's movies and series are made from its one list (loadItems)
      if (live && p.type !== 'xtream') { delete state.cache[`${p.id}:movie`]; delete state.cache[`${p.id}:series`]; }
      listStore.save(key, r.res, r.print, listSig(p));
    } else listStore.touch(key);
    startMark(mode, p, t0, state.cache[key].channels.length);
    if (live) { state.status[p.id] = 'ok'; p.updated = Date.now(); savePlaylists(); uiStatusChanged(); }
    if (background && changed && typeof uiListChanged === 'function') uiListChanged(p, mode);
    return state.cache[key];
  } catch (e) {
    startMark(mode, p, t0, 0, false);
    if (live) { state.status[p.id] = 'down'; uiStatusChanged(); }
    throw e;
  }
}
// the lists shown from the kept copy, fetched again: one at a time, after the first screen has been drawn
const listQueue = [];
let listQueueOn = false;
function listRefreshSoon(p, mode) {
  const key = cacheKey(p, mode);
  if (listFresh.has(key) || listQueue.some((x) => x.key === key)) return;
  listQueue.push({ key, pid: p.id, mode });
  if (!listQueueOn) { listQueueOn = true; setTimeout(listRefreshNext, 1500); }
}
async function listRefreshNext() {
  const job = listQueue.shift();
  if (!job) { listQueueOn = false; return; }
  const p = playlistById(job.pid);
  if (p && state.cache[job.key] && !listFresh.has(job.key) && !listLoads[job.key]) {
    const run = fetchListNow(p, job.mode, { background: true });
    listLoads[job.key] = run;
    try { await run; } catch { /* "not responding": the kept lists stay */ } finally { if (listLoads[job.key] === run) delete listLoads[job.key]; }
  }
  setTimeout(listRefreshNext, 0);
}
// one list: from memory, the kept copy (then checked in the background) or the provider
function loadList(p, mode, force) {
  const key = cacheKey(p, mode);
  if (!force && state.cache[key]) return Promise.resolve(state.cache[key]);
  if (!force && listLoads[key]) return listLoads[key];
  const job = (async () => {
    if (!force) {
      const t0 = performance.now();
      const kept = await listStore.load(key, listSig(p)).catch(() => null);
      if (kept && playlistById(p.id) && !state.cache[key]) {
        state.cache[key] = kept.res;
        listPrints[key] = kept.print;
        if (mode === 'live' && !state.status[p.id]) state.status[p.id] = 'checking';
        startMark(mode, p, t0, kept.res.channels.length, true, true);
        listRefreshSoon(p, mode);
      }
      if (state.cache[key]) return state.cache[key];
    }
    return fetchListNow(p, mode);
  })().finally(() => { if (listLoads[key] === job) delete listLoads[key]; });
  return (listLoads[key] = job);
}
const loadPlaylist = (p, force) => loadList(p, 'live', force);

// Items for one playlist in the given mode ('live' | 'movie' | 'series'); each loads once and is cached.
async function loadItems(p, mode, force) {
  if (mode === 'live') return (await loadPlaylist(p, force)).channels;
  const key = `${p.id}:${mode}`;
  if (!force && state.cache[key]) return state.cache[key].channels;
  let res;
  if (p.type === 'xtream') res = await loadList(p, mode, force);
  else {
    const base = await loadPlaylist(p, force);
    res = { channels: mode === 'movie' ? base.movies : base.series };
    state.cache[key] = res;
    startMark(mode, p, null, res.channels.length);   // they came with the live channels
  }
  // new episodes of the series followed (newepisodes.js), a little later: the page that asked comes first
  if (mode === 'series' && typeof newEpScan === 'function') setTimeout(() => newEpScan(p), 3000);
  return res.channels;
}


// The guide: the one shown last time is kept here too (at most 6 hours old) and shown at once, before the server is
// asked; the server keeps its own (in memory, or on disk on a computer or Android TV). When the one shown is older than
// 30 minutes a new one is fetched behind it and takes its place quietly. background: such a fetch, which leaves the
// guide shown alone if it fails or brings nothing new.
const EPG_FRESH = 30 * 60e3, EPG_KEPT = 6 * 3600e3, EPG_PIECE = 150;
const epgBehind = {};   // playlist id -> a background fetch is waiting or running
const epgSig = (p, url) => listSig(p) + '|' + hashStr(url);
function epgShow(p, data) {
  const lower = {};   // guide id in lower case -> the id
  for (const k of Object.keys(data.programmes)) lower[k.toLowerCase()] = k;
  state.epg[p.id] = { ...data, lower };
}
// A kept guide's channels are kept as text, and each is read only when it is first looked at: reading thousands of
// channels' programmes at start held a TV up for seconds.
function epgLazy(entries) {
  const out = {};
  for (const [id, text] of entries) {
    Object.defineProperty(out, id, {
      enumerable: true, configurable: true,
      get() { let v; try { v = typeof text === 'string' ? JSON.parse(text) : text; } catch { v = []; } Object.defineProperty(out, id, { value: v, enumerable: true, writable: true, configurable: true }); return v; },
    });
  }
  return out;
}
async function loadEpg(p, force, { background = false } = {}) {
  const info = state.cache[p.id];
  const url = info && info.epgUrl;
  if (!url) { if (!background) { state.epgState[p.id] = 'none'; uiEpgUpdated(); } return; }
  const gkey = `${p.id}:guide`;
  if (!force && !background) {
    const t0 = performance.now();
    const kept = await listStore.load(gkey, epgSig(p, url)).catch(() => null);
    const g = kept && kept.res;
    if (g && g.v === 2 && Date.now() - g.parsedAt < EPG_KEPT && state.cache[p.id] === info && !state.epg[p.id]) {
      epgShow(p, { programmes: epgLazy(g.entries), byName: g.byName, totalChannels: g.totalChannels, parsedAt: g.parsedAt });
      listPrints[gkey] = kept.print;
      state.epgState[p.id] = 'ready';
      startMark('guide', p, t0, g.entries.length, true, true);
      uiEpgUpdated();
      if (Date.now() - g.parsedAt > EPG_FRESH) epgRefreshBehind(p);   // a new one, behind it
      return;
    }
  }
  if (!background) { state.epgState[p.id] = 'loading'; uiEpgUpdated(); }
  const ids = [];
  const names = [];
  for (const c of info.channels) { if (c.epgId) ids.push(c.epgId); names.push(normName(c.name)); }
  const t0 = performance.now();
  try {
    const data = await epgRead(JSON.stringify({ url, ua: p.ua || '', force: !!force, kept: !force, ids: [...new Set(ids)], names: [...new Set(names)] }));
    const n = Object.keys(data.programmes).length;
    const shown = state.epg[p.id];
    if (background && (!n || state.cache[p.id] !== info || (shown && shown.parsedAt === data.parsedAt))) {
      return;   // keep the guide shown: nothing new, or the list changed under it
    }
    const kept = data.kept;
    delete data.kept;
    epgShow(p, data);
    state.epgState[p.id] = n ? 'ready' : 'error: the guide loaded but matched none of your channels';
    if (!background) startMark('guide', p, t0, n, true, !!kept);
    if (n) {   // kept for the next start, a little at a time when the page is idle
      const print = `${data.parsedAt}|${n}`;
      listPrints[gkey] = print;
      listStore.save(gkey, { entries: Object.keys(data.programmes), byName: data.byName, totalChannels: data.totalChannels, parsedAt: data.parsedAt, v: 2 }, print, epgSig(p, url), EPG_PIECE,
        (id) => [id, JSON.stringify(data.programmes[id])]);
    }
    if (!force && data.parsedAt && Date.now() - data.parsedAt > EPG_FRESH) epgRefreshBehind(p);
  } catch (e) {
    if (background) return;
    state.epgState[p.id] = 'error: ' + e.message;
    startMark('guide', p, t0, 0, false);
  }
  uiEpgUpdated();
}
// a new guide from the provider, behind the one shown
function epgRefreshBehind(p) {
  if (epgBehind[p.id]) return;
  epgBehind[p.id] = true;
  setTimeout(() => {
    const cur = playlistById(p.id);
    (cur ? loadEpg(cur, true, { background: true }) : Promise.resolve()).finally(() => { delete epgBehind[p.id]; });
  }, 4000);
}

/* ───────────────────────────── EPG lookups ───────────────────────────── */
function programmesFor(ch) {
  const e = state.epg[ch.pid];
  if (e) {
    let list = ch.epgId && (e.programmes[ch.epgId] || e.programmes[e.lower[ch.epgId.toLowerCase()]]);
    if (!list) {
      const id = e.byName[normName(ch.name)];
      if (id) list = e.programmes[id];
    }
    if (list && list.length) return list;
  }
  const s = state.short[ch.uid];
  return s && s.list.length ? s.list : null;
}

function nowNext(ch, t = Date.now()) {
  const list = programmesFor(ch);
  if (!list) return { list: null, now: null, next: null };
  let now = null;
  let next = null;
  for (const p of list) {
    if (p[0] <= t && t < p[1]) now = p;
    else if (p[0] >= t) { next = p; break; }
  }
  return { list, now, next };
}

/* ───────────────────────── shared item helpers ───────────────────────── */
const isVod = (ch) => ch.kind === 'movie' || ch.kind === 'series' || ch.kind === 'episode';
const modeOf = (it) => (it.kind === 'movie' ? 'movie' : it.kind === 'series' || it.kind === 'episode' ? 'series' : 'live');
const KIND_LABEL = { live: 'Live TV', movie: 'Movie', series: 'Series', episode: 'Episode' };
const kindOf = (it) => it.kind || 'live';

/* Categories hidden with the sliders button by the categories: per playlist and section, on this device. What's in
   them is left out everywhere – All channels / movies / series, search, the dashboard, Multi view, Football. */
const HIDDEN_CATS = 'tuner.hiddenCats';
let hiddenCats = LS.get(HIDDEN_CATS, {});   // "pid:mode" -> [group]
let hiddenSets = new Map();
let hiddenVer = 0;   // changes with every change: lists built from them are built again
const catsHidden = (pid, mode) => {
  const k = `${pid}:${mode}`;
  if (!hiddenSets.has(k)) hiddenSets.set(k, new Set(hiddenCats[k] || []));
  return hiddenSets.get(k);
};
function setCatsHidden(pid, mode, groups) {
  const k = `${pid}:${mode}`;
  if (groups.length) hiddenCats[k] = [...groups]; else delete hiddenCats[k];
  hiddenSets = new Map(); hiddenVer++;
  LS.set(HIDDEN_CATS, hiddenCats);
}
// an episode belongs to its series, whose category the episode doesn't carry: it stays
const isHiddenItem = (it) => it.kind !== 'episode' && !!it.pid && catsHidden(it.pid, modeOf(it)).has(it.group);
const shownOnly = (list) => (Object.keys(hiddenCats).length ? list.filter((it) => !isHiddenItem(it)) : list);
const logoHtml = (ch) =>
  ch.logo && /^https?:\/\//i.test(ch.logo)
    ? `<img loading="lazy" decoding="async" referrerpolicy="no-referrer" src="${esc(ch.logo)}" data-i="${esc(initials(ch.name))}" alt="">`
    : `<span>${esc(initials(ch.name))}</span>`;
function logoFailed(e) {
  if (e.target.tagName !== 'IMG' || !e.target.dataset.i) return;
  const span = document.createElement('span');
  span.textContent = e.target.dataset.i;
  e.target.replaceWith(span);
}
function allEpisodes(seasons) {
  return Object.keys(seasons || {}).map(Number).sort((a, b) => a - b).flatMap((k) => seasons[k]);
}
const withBestUrl = (it) => {
  const ext = state.detail[it.uid] && state.detail[it.uid].data && state.detail[it.uid].data.container_extension;
  return ext && ext !== it.ext ? { ...it, ext, url: it.url.replace(/\.[^./]+$/, '.' + ext) } : it;
};


// the wide background picture in a title's details (Xtream sends one URL or a list)
const backdropOf = (info) => (Array.isArray(info.backdrop_path) ? info.backdrop_path[0] : info.backdrop_path || info.backdrop || '') || '';

/* snapshots: just enough to list an item later (Favorites, Recently viewed, Dashboard) */
const snap = (it) => ({
  uid: it.uid, pid: it.pid, id: it.id, kind: kindOf(it), name: it.name, logo: it.logo || '', group: it.group || '',
  year: it.year || '', rating: it.rating || '', seriesUid: it.seriesUid || '', seriesName: it.seriesName || '',
  season: it.season || 0, num: it.num || 0, ...(it.seriesLogo ? { seriesLogo: it.seriesLogo } : {}),
});
function persistFavs() { LS.set('tuner.favs', [...state.favs]); LS.set('tuner.favdata', state.favdata); }
function toggleFavItem(it) {
  if (state.favs.has(it.uid)) { state.favs.delete(it.uid); delete state.favdata[it.uid]; }
  else { state.favs.add(it.uid); state.favdata[it.uid] = { ...snap(it), ts: Date.now() }; }   // ts: sync puts the newest change first
  persistFavs();
  uiFavChanged(it.uid);
}
function pushRecent(it) {
  const s = { ...snap(it), ts: Date.now() };
  state.recent = [s, ...state.recent.filter((r) => r.uid !== s.uid)].slice(0, 60);
  LS.set('tuner.recent', state.recent);
}
