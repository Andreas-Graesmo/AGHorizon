'use strict';
/* The TV guide on a Samsung TV: what server-rs/src/epg.rs does for the other apps (/api/epg), here in the app, as
   there is no server beside it. The guides are downloaded, read and kept in a worker (tizen-epg-worker.js), which
   sends back only the page's channels, by guide id or by name, in the same shape as from the server:
   { programmes: { id: [[start, stop, title, desc]] }, byName: { name: id }, totalChannels, parsedAt, kept }.
   Where a worker can't be started, the same is done in the page, a piece at a time (tizen-epg-core.js). */

const tzEpg = (() => {
  let worker = null, asked = 0;
  const waiting = new Map();
  function viaWorker(body) {
    if (worker === false) return null;
    if (!worker) {
      try {
        worker = new Worker('tizen/tizen-epg-worker.js');
        worker.onmessage = (e) => {
          const w = waiting.get(e.data.id);
          if (!w) return;
          waiting.delete(e.data.id);
          if (e.data.error) { const err = new Error(e.data.error); if (e.data.status) err.status = e.data.status; w.no(err); } else w.ok(e.data.result);
        };
        worker.onerror = () => { worker = false; for (const [, w] of waiting) w.retry(); waiting.clear(); };
      } catch { worker = false; return null; }
    }
    const id = ++asked;
    return new Promise((ok, no) => { waiting.set(id, { ok, no, retry: () => tzEpgCore.query(body).then(ok, no) }); worker.postMessage({ id, body }); });
  }
  return async (body) => {
    if (!body || !body.url) { const e = new Error('Missing guide URL'); e.status = 400; throw e; }
    return viaWorker(body) || tzEpgCore.query(body);
  };
})();
