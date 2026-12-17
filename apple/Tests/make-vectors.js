// Test vectors for the Swift port, made with the web app's own code. Run from the repository: node apple/Tests/make-vectors.js "$PWD" > apple/Tests/AGHorizonKitTests/Fixtures/sync-vectors.json
const path = require('path');
const root = process.argv[2];
const sc = require(path.join(root, 'public/js/sync-core.js'));
const hashStr = (s) => { let h = 5381; for (let i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) | 0; return (h >>> 0).toString(36); };
const normName = (s) => String(s).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');
// core.js runs in the page: lift out the parts the port mirrors
const fs = require('fs');
const vm = require('vm');
// (the list reading is in lists-core.js, which the page loads before core.js)
const core = ['lists-core.js', 'core.js'].map((f) => fs.readFileSync(path.join(root, 'public/js', f), 'utf8')).join('\n');
const fn = (name) => new RegExp(`^function ${name}\\([\\s\\S]*?^\\}`, 'm').exec(core)[0];
const line = (start) => new RegExp(`^${start}.*$`, 'm').exec(core)[0];
const ctx = { URL };
vm.runInNewContext([fn('hashStr'), line('const yearOf ='), line('const extOf ='), fn('normServer'), fn('parseXtreamLink'),
  fn('groupEpisodes'), fn('parseM3U'), 'this.api = { normServer, parseXtreamLink, parseM3U };'].join('\n'), ctx);
const { api } = ctx;
const plain = (x) => JSON.parse(JSON.stringify(x));
const m3u = fs.readFileSync(path.join(__dirname, 'AGHorizonKitTests/Fixtures/sample.m3u'), 'utf8');
const servers = ['provider.example:8080/player_api.php?username=a&password=b', ' https://Host.Example/ ', 'HTTP://x.y:80/get.php',
  'http://x.y/sub/dir//', 'https://x.y:443/xmltv.php?u=1', 'x.y:8000/portal.php'];
const links = ['http://p.example:8080/get.php?username=me&password=s%C3%A6cret%2B1&type=m3u_plus', 'p.example/player_api.php?username=a+b&password=c',
  'http://p.example/get.php?username=me', 'not a link'];
// records: a device with one playlist (id "k3x9", key "PK1") and another the records know but this device doesn't have
const st = {
  progress: { 'k3x9:m1': { t: 30, d: 100, w: 0, ts: 50 }, 'k3x9:m2': { t: 5, d: 90, ts: 70 }, 'gone:m9': { t: 1, d: 2, w: 0, ts: 1 } },
  recent: [{ uid: 'k3x9:e5', pid: 'k3x9', seriesUid: 'k3x9:s77', name: 'Ep 5', kind: 'episode', ts: 60 },
    { uid: 'k3x9:m1', pid: 'k3x9', seriesUid: '', name: 'Film', kind: 'movie', ts: 40 }],
  favs: ['k3x9:c1', 'k3x9:c2'],
  favdata: { 'k3x9:c1': { uid: 'k3x9:c1', pid: 'k3x9', name: 'NRK1', kind: 'live', ts: 10 }, 'k3x9:c2': { uid: 'k3x9:c2', pid: 'k3x9', name: 'TV2', kind: 'live' } },
  fbTeams: [{ id: 'lyn', ts: 3 }, { id: 'rbk' }],
};
const pkOf = { k3x9: 'PK1' };
const exported = sc.exportLocal(st, pkOf);
const exportedKids = sc.exportLocal(st, pkOf, '~kids');
const db = { recs: { 'r|PK1|e4': { v: { name: 'Ep 4', kind: 'episode', sr: 's77' }, ts: 20 }, 'r|PK2|m3': { v: { name: 'Elsewhere' }, ts: 80 },
  'p|PK1|m5': { v: { t: 9, d: 99, w: 1 }, ts: 90 }, 'f|PK1|c3': { v: { name: 'Sport' }, ts: 95 }, 'p~kids|PK1|m6': { v: { t: 1 }, ts: 5 } }, cleared: 15 };
sc.mergePayload(db, { recs: exported, cleared: 12, clearedBy: { '~kids': 7 } });
const merged = plain(db);
const applied = sc.applyRecs(db, st, { PK1: 'newid' }, { newid: 'PK1' });
const appliedKids = sc.applyRecs(db, { progress: {}, recent: [], favs: [] }, { PK1: 'newid' }, { newid: 'PK1' }, '~kids');
const removed = plain(db);
sc.markRemoved(removed, Object.keys(removed.recs), { 'p|PK1|m1': 1 }, new Set(['PK1']), 1000);
const showGone = plain(db);
sc.markShowsRemoved(showGone, [{ uid: 'k3x9:s77', ts: 70 }], pkOf, 2000);
const pruned = plain(db);
pruned.recs['p|PK1|old'] = { del: 1, ts: 1 };
sc.pruneRecs(pruned, 1 + 91 * 864e5);

(async () => {
  const secret = Uint8Array.from({ length: 16 }, (_, i) => (i * 37 + 11) & 255);
  const code = sc.codeFromSecret(secret);
  const keys = await sc.syncKeys(secret);
  const obj = { recs: { 'p|abc|m42': { v: { t: 61.5, d: 5400, w: 0 }, ts: 1700000000000 }, 'f~kids|abc|s7': { v: { name: 'Æøå “test”', kind: 'series' }, ts: 1700000000001 } }, cleared: 0, name: 'iPhone' };
  const aad = `${keys.vaultId}|dev123`;
  const sealed = await sc.syncSeal(keys.key, obj, aad);
  const out = {
    secretHex: Buffer.from(secret).toString('hex'), code, vaultId: keys.vaultId, token: keys.token,
    aad, sealedB64: sc.bytesToB64(sealed), plain: obj,
    hashes: ['', 'a', 'BBC One HD|http://x/1.ts', 'Æøå 📺 kanal', 'x'.repeat(300)].map((s) => [s, hashStr(s)]),
    m3u: plain(api.parseM3U(m3u, { id: 'pl1', epgUrl: '' })),
    servers: servers.map((x) => [x, api.normServer(x)]),
    links: links.map((x) => [x, plain(api.parseXtreamLink(x))]),
    records: { st, pkOf, exported, exportedKids, merged, applied, appliedKids, removed, showGone, pruned },
    norms: ['BBC One HD', 'TV 2 Sport 1 (NO)', 'Æøå-Kanal_3', 'Ärzte+Ćevapi', '  '].map((s) => [s, normName(s)]),
  };
  process.stdout.write(JSON.stringify(out, null, 1));
})();
