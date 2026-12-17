#!/usr/bin/env node
'use strict';
// Optional: download the two player libraries into public/vendor so the app works fully offline.
// (Without this, the app loads them from the jsDelivr CDN the first time you play a channel.)
// Each file is checked against its SHA-256 (the file in the package on npm) and refused if it differs: what lands in
// public/vendor goes into the signed app. A new version needs its new hash here, and in player.js (SHA-384) too.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const FILES = {
  'hls.min.js': { url: 'https://cdn.jsdelivr.net/npm/hls.js@1.7.4/dist/hls.min.js', sha256: 'cfc70cc9e9fc63d071919e087670abc760c8fd1bc889b88588026e4d22193bbe' },
  'mpegts.js': { url: 'https://cdn.jsdelivr.net/npm/mpegts.js@1.8.2/dist/mpegts.js', sha256: 'bda31748736a69cb610c2edf4623e633f1f4f47b5bda83668c8d287e51b0c3a8' },
};
const dir = path.join(__dirname, '..', 'public', 'vendor');

(async () => {
  fs.mkdirSync(dir, { recursive: true });
  for (const [name, { url, sha256 }] of Object.entries(FILES)) {
    process.stdout.write(`Downloading ${name} … `);
    const r = await fetch(url);
    if (!r.ok) throw new Error(`HTTP ${r.status} for ${url}`);
    const buf = Buffer.from(await r.arrayBuffer());
    const got = crypto.createHash('sha256').update(buf).digest('hex');
    if (got !== sha256) throw new Error(`${name}: sha256 ${got}, expected ${sha256}. Refusing it.`);
    fs.writeFileSync(path.join(dir, name), buf);
    console.log('ok');
  }
  console.log('Done – restart the app if it is running.');
})().catch((e) => { console.error('\nFailed:', e.message); process.exit(1); });
