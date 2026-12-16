'use strict';
/* The TV guide's worker: downloads and reads a guide away from the page, so the remote and the screen stay quick
   while a big guide is read (tizen-epg.js asks; tizen-epg-core.js reads). */
importScripts('fflate.js', 'tizen-epg-core.js');
self.onmessage = async (e) => {
  const { id, url } = e.data;
  try {
    const g = await tzEpgCore.download(url);
    self.postMessage({ id, chNames: [...g.chNames], programmes: [...g.programmes], parsedAt: g.parsedAt });
  } catch (err) { self.postMessage({ id, error: String((err && err.message) || err) }); }
};
