'use strict';
/* New episodes of the series you follow: your favorite series, and those you watched an episode of. When a playlist's
   series list arrives, each followed series whose "last modified" (Xtream's last_modified, kept as `added`) changed
   since last time has its episodes asked for again (one request each, one at a time); episodes not seen before are
   new. They show as a badge on the series' cards, in Continue watching on the dashboard, and as a notice; opening the
   series clears it. A card's menu follows a series or stops following it (Follow new episodes). The episode list kept
   for each also tells Continue watching which episode comes next. The first time a series is followed its episodes are only noted: what is new comes after that.
   Kept in localStorage (tuner.newEps, per profile); Xtream only (an M3U list has no such date). */

const NE_KEY = 'tuner.newEps';
const NE_FOLLOW = 'tuner.neFollow';   // series uid -> 1 followed / 0 not, set in a card's menu (per profile)
const NE_RECHECK = 12 * 3600e3;   // a provider that sends no last_modified: looked at again after this long
// series uid -> { mod, at, eps: [episode id], list: [[episode id, season, num, title]] in order, fresh: [{ uid, season, num, title }], s: series snapshot }
let newEps = LS.get(NE_KEY, {});
let neFollow = LS.get(NE_FOLLOW, {});
const neSave = () => LS.set(NE_KEY, newEps);
const epCode = (e) => `S${String(e.season || 1).padStart(2, '0')}E${String(e.num || 0).padStart(2, '0')}`;

// Followed for new episodes: as set in a card's menu; else your favorite series and the shows in your history
function neFollowing(uid) {
  if (uid in neFollow) return !!neFollow[uid];
  return state.favs.has(uid) || state.recent.some((r) => (r.kind === 'series' ? r.uid : r.seriesUid) === uid);
}
function neSetFollow(uid, on) {
  neFollow[uid] = on ? 1 : 0;
  LS.set(NE_FOLLOW, neFollow);
  if (!on && newEps[uid]) { newEps[uid].fresh = []; neSave(); }
}
const newCount = (uid) => (newEps[uid] && neFollowing(uid) && newEps[uid].fresh.length) || 0;

// The series of this playlist whose episodes are kept track of: those followed, and the shows in the history even when
// not followed (Continue watching needs their next episode)
function neFollowed(pid) {
  const out = new Set();
  for (const f of Object.values(state.favdata)) if (f.pid === pid && f.kind === 'series') out.add(f.uid);
  for (const r of state.recent) if (r.pid === pid && (r.kind === 'series' || r.kind === 'episode')) out.add(r.kind === 'series' ? r.uid : r.seriesUid);
  for (const [uid, on] of Object.entries(neFollow)) if (on && uid.startsWith(`${pid}:`)) out.add(uid);
  out.delete('');
  out.delete(undefined);
  return out;
}

// the episode after this one (an episode of a show kept track of), as [id, season, num, title], or null
function neNext(ep) {
  const list = newEps[ep.seriesUid] && newEps[ep.seriesUid].list;
  if (!list) return null;
  const i = list.findIndex((e) => e[0] === String(ep.id));
  return i >= 0 && i + 1 < list.length ? list[i + 1] : null;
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
      // (and once more for a record from before the episode list was kept)
      const due = !rec || !rec.list || (s.added ? rec.mod !== s.added : Date.now() - (rec.at || 0) > NE_RECHECK);
      if (!due) continue;
      let seasons;
      try { seasons = buildSeasons(s, p, await apiJson(xt.api(p, 'get_series_info', `&series_id=${s.id}`), p)); } catch { continue; }
      const fresh = neStore(s, seasons, true);
      if (fresh.length) found.push([s, fresh]);
    }
  } finally { neBusy = false; }
  if (!found.length) return;
  for (const [s, fresh] of found.slice(0, 3)) {
    toast(fresh.length === 1 ? `New episode of ${s.name}: ${epCode(fresh[0])}` : `${fresh.length} new episodes of ${s.name}`);
  }
  if (ui.route === 'dashboard') renderDashboard();
}

// Keep a series' episodes (its seasons as buildSeasons makes them). Those not there last time are new, for a series
// followed and when `notify` (a scan; a series opened has them in view). Returns the new ones.
function neStore(s, seasons, notify) {
  const rec = newEps[s.uid];
  const eps = Object.values(seasons).flat().sort((a, b) => a.season - b.season || a.num - b.num);
  if (!eps.length) return [];
  // new: only for a series followed (one only kept track of for Continue watching gets no notices)
  const follow = neFollowing(s.uid);
  const fresh = rec && follow && notify ? eps.filter((e) => !rec.eps.includes(e.id)).map((e) => ({ uid: e.uid, season: e.season, num: e.num, title: e.title })) : [];
  const at = fresh.length || !rec ? Date.now() : rec.at;
  newEps[s.uid] = { mod: s.added, at, eps: eps.map((e) => e.id), list: eps.map((e) => [String(e.id), e.season, e.num, e.title || '']),
    fresh: follow ? [...((rec && rec.fresh) || []), ...fresh].slice(-20) : [], s: snap(s) };
  neSave();
  return fresh;
}
// A series' page loaded its episodes: kept, when it is one kept track of (so the next episode is known at once)
function neDetailLoaded(s, seasons) {
  if (!s || s.kind !== 'series' || !(newEps[s.uid] || neFollowed(s.pid).has(s.uid))) return;
  if (newEps[s.uid] && newEps[s.uid].list && newEps[s.uid].mod === s.added && newEps[s.uid].mod) return;
  const p = playlistById(s.pid);
  if (p && p.type === 'xtream') neStore(s, seasons, false);
}

// seen: the series opened
function newEpSeen(uid) {
  if (!newCount(uid)) return;
  newEps[uid].fresh = [];
  neSave();
}
window.addEventListener('storage', (e) => {
  if (e.key === lsKey(NE_KEY)) newEps = LS.get(NE_KEY, {});
  if (e.key === lsKey(NE_FOLLOW)) neFollow = LS.get(NE_FOLLOW, {});
});
