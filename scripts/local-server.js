'use strict';
/* The app's local server (server-rs/) for development tools (the website's screenshots, page checks): starts the
   release build on a free port, with the app's pages, and answers { port, origin, close }.
   Build it first: cd server-rs && cargo build --release */
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const BIN = path.join(root, 'server-rs', 'target', 'release', `aghorizon-server-rs${process.platform === 'win32' ? '.exe' : ''}`);

function startLocalServer(env = {}) {
  if (!fs.existsSync(BIN)) throw new Error(`the local server isn't built (${BIN}): cd server-rs && cargo build --release`);
  // AGH_NO_STDIN_WATCH: it exits when its stdin closes, which a tool's own stdin may do at any time
  const child = spawn(BIN, ['0'], { env: { ...process.env, PUBLIC_DIR: path.join(root, 'public'), AGH_NO_STDIN_WATCH: '1', ...env }, stdio: ['ignore', 'pipe', 'inherit'] });
  return new Promise((resolve, reject) => {
    let out = '';
    child.once('error', reject);
    child.once('exit', (code) => reject(new Error(`the local server stopped (${code}): ${out.trim()}`)));
    child.stdout.on('data', (d) => {
      out += d;
      const m = /READY (\d+)/.exec(out);
      if (m) {
        const port = Number(m[1]);
        resolve({ port, origin: `http://127.0.0.1:${port}`, close: () => child.kill() });
      } else if (/ERROR/.test(out)) reject(new Error(out.trim()));
    });
  });
}

module.exports = { startLocalServer };
