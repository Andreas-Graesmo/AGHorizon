'use strict';
/* AG Horizon – making the lists: a provider's Xtream answers or an M3U playlist into channels, movies and series.
   No page in here: the page uses it (core.js), and so does the worker that reads big lists away from the page
   (lists-worker.js), so the remote and the screen don't stall while a list arrives. */

function hashStr(s) {
  let h = 5381;
  for (let i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) | 0;
  return (h >>> 0).toString(36);
}

function normServer(s) {
  s = String(s || '').trim();
  if (!s) return '';
  if (!/^https?:\/\//i.test(s)) s = 'http://' + s;
  try {
    const u = new URL(s);
    const path = u.pathname.replace(/\/(player_api|get|xmltv|panel_api|portal)\.php.*$/i, '').replace(/\/+$/, '');
    return u.origin + path;
  } catch { return s.replace(/\/+$/, ''); }
}

const yearOf = (s) => { const m = /\b((?:19|20)\d{2})\b/.exec(String(s || '')); return m ? m[1] : ''; };
const tmdbOf = (s) => { const v = String(s.tmdb || s.tmdb_id || ''); return /^\d{1,10}$/.test(v) ? v : ''; };   // newer panels send it: matches Trending exactly
const goodRating = (r) => { const n = parseFloat(r); return n > 0 ? String(Math.round(n * 10) / 10) : ''; };
const catNames = (cats) => { const o = {}; (Array.isArray(cats) ? cats : []).forEach((c) => { o[c.category_id] = c.category_name; }); return o; };

/* ─────────────────────────────── Xtream ─────────────────────────────── */
// The provider's answer as JSON (a byte order mark first, as some panels send, is dropped)
function listsJson(text) {
  try { return JSON.parse(String(text || '').replace(/^﻿/, '')); } catch { throw new Error('The server did not return JSON – check the address and login'); }
}
const xtEnc = encodeURIComponent;
// get_live_categories + get_live_streams -> { channels, epgUrl }
function xtLive(p, cats, streams) {
  if (!Array.isArray(streams)) throw new Error('Unexpected reply – check the username/password and that the subscription is active');
  const base = normServer(p.server);
  const names = catNames(cats);
  const fmt = p.format || 'm3u8';
  const channels = streams.map((s, i) => ({
    uid: `${p.id}:${s.stream_id}`,
    pid: p.id,
    id: String(s.stream_id),
    num: s.num || i + 1,
    name: s.name || `Channel ${s.stream_id}`,
    logo: s.stream_icon || '',
    group: names[s.category_id] || 'Uncategorized',
    epgId: s.epg_channel_id || '',
    url: `${base}/live/${xtEnc(p.username)}/${xtEnc(p.password)}/${s.stream_id}.${fmt}`,
    xtream: true,
    archive: Number(s.tv_archive) === 1 ? Math.max(1, Number(s.tv_archive_duration) || 1) : 0,   // catch-up: days kept
  }));
  return { channels, epgUrl: p.epgUrl || `${base}/xmltv.php?username=${xtEnc(p.username)}&password=${xtEnc(p.password)}` };
}
// get_vod_categories + get_vod_streams -> { channels }
function xtMovies(p, cats, streams) {
  if (!Array.isArray(streams)) throw new Error('Unexpected reply – this account may not include movies');
  const base = normServer(p.server);
  const names = catNames(cats);
  return {
    channels: streams.map((s, i) => {
      const ext = s.container_extension || 'mp4';
      return {
        uid: `${p.id}:m${s.stream_id}`, pid: p.id, id: String(s.stream_id), kind: 'movie', num: i + 1,
        name: s.name || `Movie ${s.stream_id}`, logo: s.stream_icon || '', group: names[s.category_id] || 'Uncategorized',
        year: yearOf(s.year || s.releasedate) || yearOf(s.name), rating: goodRating(s.rating), added: Number(s.added) || 0, tmdb: tmdbOf(s),
        ext, url: `${base}/movie/${xtEnc(p.username)}/${xtEnc(p.password)}/${s.stream_id}.${ext}`, xtream: true,
      };
    }),
  };
}
// get_series_categories + get_series -> { channels }
function xtSeries(p, cats, list) {
  if (!Array.isArray(list)) throw new Error('Unexpected reply – this account may not include series');
  const names = catNames(cats);
  return {
    channels: list.map((s, i) => ({
      uid: `${p.id}:s${s.series_id}`, pid: p.id, id: String(s.series_id), kind: 'series', num: i + 1,
      name: s.name || `Series ${s.series_id}`, logo: s.cover || '', group: names[s.category_id] || 'Uncategorized',
      year: yearOf(s.releaseDate || s.release_date) || yearOf(s.name), rating: goodRating(s.rating), added: Number(s.last_modified) || 0, tmdb: tmdbOf(s),
      runtime: Number(s.episode_run_time) || 0,   // minutes per episode, when the provider says (Trending compares it)
      plot: s.plot || '', cast: s.cast || '', genre: s.genre || '', xtream: true,
    })),
  };
}

/* ──────────────────────────────── M3U ──────────────────────────────── */
function parseM3U(text, p) {
  const attrRe = /([\w-]+)="([^"]*)"/g;
  const attrs = (s) => { const o = {}; let m; attrRe.lastIndex = 0; while ((m = attrRe.exec(s))) o[m[1].toLowerCase()] = m[2]; return o; };
  const channels = [];
  const movies = [];
  const episodes = [];
  const seen = new Map();
  let epgUrls = [];
  let cur = null;
  let grp = '';
  for (const raw of text.replace(/^﻿/, '').split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    if (line.startsWith('#EXTM3U')) {
      const a = attrs(line);
      const u = a['url-tvg'] || a['x-tvg-url'] || a['tvg-url'];
      if (u) epgUrls = u.split(',').map((s) => s.trim()).filter(Boolean);
    } else if (line.startsWith('#EXTINF')) {
      const info = line.slice(line.indexOf(':') + 1);
      const stripped = info.replace(attrRe, '');
      cur = { a: attrs(info), name: stripped.slice(stripped.indexOf(',') + 1).trim() };
    } else if (line.startsWith('#EXTGRP:')) {
      grp = line.slice(8).trim();
    } else if (line[0] !== '#') {
      if (!/^[a-z][a-z0-9+.-]*:\/\//i.test(line)) { cur = null; continue; }
      const a = cur ? cur.a : {};
      const name = (cur && cur.name) || a['tvg-name'] || line;
      let key = hashStr(name + '|' + line);
      const n = seen.get(key) || 0;
      seen.set(key, n + 1);
      if (n) key += '-' + n;
      const item = {
        uid: `${p.id}:${key}`,
        pid: p.id,
        id: key,
        num: channels.length + movies.length + episodes.length + 1,
        name,
        logo: a['tvg-logo'] || '',
        group: a['group-title'] || grp || 'Uncategorized',
        epgId: a['tvg-id'] || '',
        url: line,
      };
      if (/\/movie\//i.test(line)) movies.push({ ...item, kind: 'movie', ext: extOf(line) || 'mp4', year: yearOf(name), rating: '', added: 0 });
      else if (/\/series\//i.test(line)) episodes.push({ ...item, kind: 'episode', ext: extOf(line) || 'mkv' });
      else channels.push(item);
      cur = null;
    }
  }
  return { channels, movies, series: groupEpisodes(episodes, p), epgUrl: p.epgUrl || epgUrls[0] || '' };
}

const extOf = (u) => { const m = /\.([a-z0-9]{2,5})$/i.exec(u.split('?')[0]); return m ? m[1].toLowerCase() : ''; };

// Flat "…/series/…" entries become series → seasons → episodes, using S01E02 / 1x02 patterns in the title.
function groupEpisodes(episodes, p) {
  const epRe = /^(.*?)[\s._-]*(?:[Ss](\d{1,3})[\s._-]*[Ee](\d{1,4})|\b(\d{1,2})x(\d{2,3})\b)/;
  const pad = (n) => String(n).padStart(2, '0');
  const map = new Map();
  for (const e of episodes) {
    const m = epRe.exec(e.name);
    const sname = (m && m[1].trim()) || e.name;
    let s = map.get(sname);
    if (!s) {
      s = { uid: `${p.id}:s${hashStr(sname)}`, pid: p.id, id: hashStr(sname), kind: 'series', num: map.size + 1, name: sname, logo: e.logo, group: e.group, year: '', rating: '', added: 0, seasons: {} };
      map.set(sname, s);
    }
    const season = m ? Number(m[2] || m[4]) : 1;
    const list = (s.seasons[season] ||= []);
    const num = m ? Number(m[3] || m[5]) : list.length + 1;
    list.push({ ...e, kind: 'episode', season, num, title: e.name, name: m ? `S${pad(season)}E${pad(num)} · ${e.name}` : e.name, seriesUid: s.uid, seriesName: sname, seriesLogo: s.logo || '' });
  }
  for (const s of map.values()) for (const k in s.seasons) s.seasons[k].sort((a, b) => a.num - b.num);
  return [...map.values()];
}

/* ─────────────────────────────── one list, from its texts ─────────────────────────────── */
// kind: 'live' | 'movie' | 'series' (Xtream: texts = [categories or null, the list]) | 'm3u' (texts = [the playlist])
function listsBuild(kind, p, texts) {
  if (kind === 'm3u') {
    const text = texts[0];
    if (!text) throw new Error(p.type === 'file' ? 'The stored file is missing – edit the playlist and choose it again' : 'The playlist is empty');
    if (!/#EXTM3U|#EXTINF/.test(text.slice(0, 4000))) throw new Error('That does not look like an M3U playlist');
    const res = parseM3U(text, p);
    if (!res.channels.length && !res.movies.length && !res.series.length) throw new Error('No channels found in this playlist');
    return res;
  }
  let cats = [];
  if (texts[0] != null) { try { cats = listsJson(texts[0]); } catch { /* no categories: "Uncategorized" */ } }
  const list = listsJson(texts[1]);
  return kind === 'live' ? xtLive(p, cats, list) : kind === 'movie' ? xtMovies(p, cats, list) : xtSeries(p, cats, list);
}
// What the texts were, in a few characters: the same texts give the same answer, so a list that didn't change since
// last time needn't be read again (FNV-1a over the characters, two ways round, for fewer clashes)
function listsPrint(texts) {
  let a = 0x811c9dc5, b = 0x01000193, n = 0;
  for (const t of texts) {
    const s = t == null ? '\u0000' : String(t);
    n += s.length;
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      a = Math.imul(a ^ c, 0x01000193);
      b = Math.imul(b + c, 0x5bd1e995) ^ (b >>> 15);
    }
    a = Math.imul(a ^ 0xff, 0x01000193);
  }
  return `${n.toString(36)}.${(a >>> 0).toString(36)}.${(b >>> 0).toString(36)}`;
}

if (typeof module !== 'undefined') module.exports = { listsBuild, listsPrint, parseM3U, normServer };
