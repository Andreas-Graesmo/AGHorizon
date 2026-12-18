'use strict';
/* The TV guide's worker: downloads, reads and keeps the guides away from the page, and sends the page only its own
   channels, so the remote and the screen stay quick while a big guide is read (tizen-epg.js asks; tizen-epg-core.js
   reads and keeps). */
importScripts('fflate.js', 'tizen-epg-core.js');
self.onmessage = async (e) => {
  const { id, body } = e.data;
  try {
    self.postMessage({ id, result: await tzEpgCore.query(body) });
  } catch (err) { self.postMessage({ id, error: String((err && err.message) || err), status: err && err.status }); }
};
