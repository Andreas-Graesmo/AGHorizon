'use strict';
/* The TV guide on a Samsung TV: what server-rs/src/epg.rs does for the other apps (/api/epg), here in the app, as
   there is no server beside it. The guide is downloaded and read in a worker (tizen-epg-worker.js), so a big guide
   doesn't hold up the remote; where a worker can't be started, in the page, a piece at a time. Kept half an hour;
   the page gets the channels it has, by guide id or by name, in the same shape as from the server:
   { programmes: { id: [[start, stop, title, desc]] }, byName: { name: id }, totalChannels, parsedAt }. */

const tzEpg = (() => {
  const TTL = 30 * 60e3;
  const done = [];             // [{ url, at, guide }], newest last, at most 3
  const loading = new Map();   // url -> promise

  let worker = null, asked = 0;
  const waiting = new Map();
  function viaWorker(url) {
    if (worker === false) return null;
    if (!worker) {
      try {
        worker = new Worker('tizen/tizen-epg-worker.js');
        worker.onmessage = (e) => { const w = waiting.get(e.data.id); if (!w) return; waiting.delete(e.data.id); if (e.data.error) w.no(new Error(e.data.error)); else w.ok({ chNames: new Map(e.data.chNames), programmes: new Map(e.data.programmes), parsedAt: e.data.parsedAt }); };
        worker.onerror = () => { worker = false; for (const [, w] of waiting) w.retry(); waiting.clear(); };
      } catch { worker = false; return null; }
    }
    const id = ++asked;
    return new Promise((ok, no) => { waiting.set(id, { ok, no, retry: () => tzEpgCore.download(url).then(ok, no) }); worker.postMessage({ id, url }); });
  }
  const download = (url) => viaWorker(url) || tzEpgCore.download(url);

  function load(url, force) {
    const hit = done.find((d) => d.url === url);
    if (!force && hit && Date.now() - hit.at < TTL) return Promise.resolve(hit.guide);
    if (loading.has(url)) return loading.get(url);
    const job = download(url).then((guide) => {
      const i = done.findIndex((d) => d.url === url);
      if (i >= 0) done.splice(i, 1);
      done.push({ url, at: Date.now(), guide });
      while (done.length > 3) done.shift();
      return guide;
    }).finally(() => loading.delete(url));
    loading.set(url, job);
    return job;
  }
  // only the page's channels, by guide id or by name
  function filter(g, ids, names) {
    const idSet = new Set((ids || []).map((s) => String(s).toLowerCase()));
    const nameSet = new Set((names || []).map(String));
    const programmes = {}, byName = {};
    for (const [id, list] of g.programmes) {
      let keep = idSet.has(id.toLowerCase());
      if (!keep) for (const n of g.chNames.get(id) || []) if (nameSet.has(n)) { keep = true; if (!(n in byName)) byName[n] = id; }
      if (keep) programmes[id] = list;
    }
    return { programmes, byName, totalChannels: g.programmes.size, parsedAt: g.parsedAt };
  }
  return async (body) => {
    if (!body || !body.url) { const e = new Error('Missing guide URL'); e.status = 400; throw e; }
    return filter(await load(String(body.url), !!body.force), body.ids, body.names);
  };
})();
