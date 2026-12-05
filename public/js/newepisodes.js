'use strict';
/* New episodes of the series you follow: your favorite series, and those you watched an episode of. When a playlist's
   series list arrives, each followed series whose "last modified" (Xtream's last_modified, kept as `added`) changed
   since last time has its episodes asked for again (one request each, one at a time); episodes not seen before are
   new. They show as a badge on the series' cards, a "New episodes" row on the dashboard, and a notice; opening the
   series clears it. The first time a series is followed its episodes are only noted: what is new comes after that.
   Kept in localStorage (tuner.newEps, per profile); Xtream only (an M3U list has no such date). */

const NE_KEY = 'tuner.newEps';
const NE_RECHECK = 12 * 3600e3;   // a provider that sends no last_modified: looked at again after this long
let newEps = LS.get(NE_KEY, {});   // series uid -> { mod, at, eps: [episode id], fresh: [{ uid, season, num, title }], s: series snapshot }
const neSave = () => LS.set(NE_KEY, newEps);
const newCount = (uid) => (newEps[uid] && newEps[uid].fresh.length) || 0;
const epCode = (e) => `S${String(e.season || 1).padStart(2, '0')}E${String(e.num || 0).padStart(2, '0')}`;

// the series followed in this playlist: favorites, and the shows in the history
function neFollowed(pid) {
  const out = new Set();
  for (const f of Object.values(state.favdata)) if (f.pid === pid && f.kind === 'series') out.add(f.uid);
  for (const r of state.recent) if (r.pid === pid && (r.kind === 'series' || r.kind === 'episode')) out.add(r.kind === 'series' ? r.uid : r.seriesUid);
  out.delete('');
  out.delete(undefined);
  return out;
}

let neBusy = false;
async function newEpScan(p) {
  if (neBusy || !p || p.type !== 'xtream') return;
  const list = state.cache[`${p.id}:series`];
  if (!list) return;
  neBusy = true;
  const found = [];
  try {
    const byUid = new Map(list.channels.map((s) => [s.uid, s]));
    for (const uid of neFollowed(p.id)) {
      const s = byUid.get(uid);
      if (!s) continue;
      const rec = newEps[uid];
      const due = !rec || (s.added ? rec.mod !== s.added : Date.now() - (rec.at || 0) > NE_RECHECK);
      if (!due) continue;
      let seasons;
      try { seasons = buildSeasons(s, p, await apiJson(xt.api(p, 'get_series_info', `&series_id=${s.id}`), p)); } catch { continue; }
      const eps = Object.values(seasons).flat();
      const ids = eps.map((e) => e.id);
      const fresh = rec ? eps.filter((e) => !rec.eps.includes(e.id)).map((e) => ({ uid: e.uid, season: e.season, num: e.num, title: e.title })) : [];
      newEps[uid] = { mod: s.added, at: Date.now(), eps: ids, fresh: [...((rec && rec.fresh) || []), ...fresh].slice(-20), s: snap(s) };
      if (fresh.length) found.push([s, fresh]);
      neSave();
    }
  } finally { neBusy = false; }
  if (!found.length) return;
  for (const [s, fresh] of found.slice(0, 3)) {
    toast(fresh.length === 1 ? `New episode of ${s.name}: ${epCode(fresh[0])}` : `${fresh.length} new episodes of ${s.name}`);
  }
  if (ui.route === 'dashboard') renderDashboard();
}

// seen: the series opened
function newEpSeen(uid) {
  if (!newCount(uid)) return;
  newEps[uid].fresh = [];
  neSave();
}
// the dashboard's row: the series with new episodes, newest find first
function newEpItems() {
  return Object.entries(newEps).filter(([, r]) => r.fresh.length && playlistById(r.s.pid)).sort((a, b) => b[1].at - a[1].at).map(([, r]) => r.s);
}
window.addEventListener('storage', (e) => { if (e.key === lsKey(NE_KEY)) newEps = LS.get(NE_KEY, {}); });
