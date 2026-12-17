'use strict';
/* Reads a playlist's lists away from the page (core.js listsRead): the provider's answers come in as bytes, and the
   channels, movies or series go back in pieces, so the page never stalls on a big list: the remote and the screen
   keep moving while it arrives. A list that is the same as last time isn't read or sent at all. */
importScripts('lists-core.js');
const PIECE = 3000;   // items per message: each is a short task for the page to take in
const GUIDE_PIECE = 200;   // channels per message for the TV guide
// the answers, fetched here from the app's own server: { url, optional, init } (core.js fetchBufs), or text
async function fetchBufs(asks) {
  const get = async (a) => {
    const r = await fetch(a.url, a.init);
    if (!r.ok) {
      let msg = `HTTP ${r.status}`;
      try { msg = (await r.json()).error || msg; } catch {}
      throw new Error(msg);
    }
    return r.arrayBuffer();
  };
  return Promise.all(asks.map((a) => (a == null ? null : a.text != null ? a.text : a.optional ? get(a).catch(() => null) : get(a))));
}
self.onmessage = async (e) => {
  const { id, kind, p, asks, prev } = e.data;
  try {
    const bufs = await fetchBufs(asks);
    const dec = new TextDecoder('utf-8');
    if (kind === 'epg') {   // the guide's answer (/api/epg): read here, sent on by a few channels at a time
      const data = JSON.parse(dec.decode(bufs[0]));
      const ids = Object.keys(data.programmes || {});
      for (let i = 0; i < ids.length; i += GUIDE_PIECE) {
        const obj = {};
        for (const k of ids.slice(i, i + GUIDE_PIECE)) obj[k] = data.programmes[k];
        self.postMessage({ id, key: 'programmes', obj });
      }
      delete data.programmes;
      self.postMessage({ id, done: true, extra: data });
      return;
    }
    const texts = bufs.map((b) => (b == null ? null : typeof b === 'string' ? b : dec.decode(b)));
    const print = listsPrint(texts);
    if (prev && print === prev) { self.postMessage({ id, same: true, print }); return; }
    const res = listsBuild(kind, p, texts);
    const extra = {};
    for (const [k, v] of Object.entries(res)) {
      if (!Array.isArray(v)) { extra[k] = v; continue; }
      if (!v.length) self.postMessage({ id, key: k, items: [] });
      for (let i = 0; i < v.length; i += PIECE) self.postMessage({ id, key: k, items: v.slice(i, i + PIECE) });
    }
    self.postMessage({ id, done: true, print, extra });
  } catch (err) {
    self.postMessage({ id, error: String((err && err.message) || err) });
  }
};
