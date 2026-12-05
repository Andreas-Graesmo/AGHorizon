#!/usr/bin/env node
'use strict';
/*
 * Interface updates (server-rs/src/ui_update.rs): the pages, published on their own with each release, so an app
 * whose native parts haven't changed takes only them (a few hundred kB) instead of a whole new installer.
 *
 * The native id says which native parts a set of pages was made for: a hash of the sources the pages talk to, on
 * each kind of app. A release that changes any of them gets new ids, and older apps then need the full update.
 *   desktop  server-rs (but its Android part), src-tauri (but the icons), scripts/tauri-prep.js (the pinned ffmpeg)
 *   tv       server-rs, android (but its emulator test)
 * Tracked files only, line endings as LF (a Windows checkout has CRLF), so every build of a commit gets the same ids.
 *
 *   node scripts/ui-package.js --print          the ids
 *   node scripts/ui-package.js --stamp          public/ui.json: {version, native}, for the pages built into an app
 *   node scripts/ui-package.js --pack <dir>     stamps, then <dir>/AG-Horizon-UI-<version>.tar.gz and <dir>/ui.json
 *                                              (the release workflow signs the package: <file>.sig)
 */
const { execFileSync } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const KINDS = {
  desktop: { paths: ['server-rs', 'src-tauri', 'scripts/tauri-prep.js'], skip: [/^server-rs\/jni\//, /^src-tauri\/icons\//] },
  tv: { paths: ['server-rs', 'android'], skip: [/^android\/ci\//] },
};

function nativeIds() {
  const out = {};
  for (const [kind, { paths, skip }] of Object.entries(KINDS)) {
    const files = execFileSync('git', ['ls-files', '-z', '--', ...paths], { cwd: root, encoding: 'utf8' })
      .split('\0').filter(Boolean)
      .filter((f) => !/\.md$/i.test(f) && !skip.some((re) => re.test(f)))
      .sort();
    if (!files.length) throw new Error(`no files for ${kind}: not a checkout of the repository?`);
    const h = crypto.createHash('sha256');
    for (const f of files) {
      let data;
      try { data = fs.readFileSync(path.join(root, f)); } catch { continue; }   // deleted, not yet committed
      h.update(f).update('\0').update(Buffer.from(data.toString('latin1').replace(/\r\n/g, '\n'), 'latin1')).update('\0');
    }
    out[kind] = h.digest('hex').slice(0, 24);
  }
  return out;
}

const version = () => require(path.join(root, 'package.json')).version;

function stamp() {
  const j = { version: version(), native: nativeIds() };
  fs.writeFileSync(path.join(root, 'public', 'ui.json'), JSON.stringify(j, null, 2) + '\n');
  return j;
}

function pack(dir) {
  const j = stamp();
  fs.mkdirSync(dir, { recursive: true });
  const vendor = fs.readdirSync(path.join(root, 'public', 'vendor')).filter((f) => f !== '.gitkeep');
  if (!vendor.length) console.warn('public/vendor is empty (npm run setup): the package then loads the player libraries from the CDN');
  const file = `AG-Horizon-UI-${j.version}.tar.gz`;
  execFileSync('tar', ['-czf', path.join(path.resolve(dir), file), '--exclude=.gitkeep', '-C', path.join(root, 'public'), '.'], { stdio: 'inherit' });
  fs.writeFileSync(path.join(dir, 'ui.json'), JSON.stringify({ ...j, file }, null, 2) + '\n');
  console.log(`${file}: ${(fs.statSync(path.join(dir, file)).size / 1024).toFixed(0)} kB; native ${JSON.stringify(j.native)}`);
}

if (require.main === module) {
  const [op, arg] = process.argv.slice(2);
  if (op === '--print') console.log(JSON.stringify(nativeIds()));
  else if (op === '--stamp') console.log(JSON.stringify(stamp()));
  else if (op === '--pack' && arg) pack(arg);
  else { console.error('usage: node scripts/ui-package.js --print | --stamp | --pack <dir>'); process.exit(2); }
}

module.exports = { nativeIds, stamp, pack };
