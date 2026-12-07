'use strict';
/* AG Horizon on iPhone and iPad. The same pages run inside the iOS app (ios/), which shows itself to them as
   window.AGHorizonIOS ({ version }) before they load. It is a web view and nothing more: no downloads, no other
   windows (the mirror, Multi view; picture-in-picture is iOS's own, player.js), no updater of its own. This is what
   the desktop shell would answer (see tauri-shell.js), as tv.js does on Android TV. Nothing in here runs elsewhere.
   The phone layout itself (the tab bar at the bottom) is style.css's, by the screen's width, so a phone's browser
   gets it too. */

const IOS = typeof window !== 'undefined' && !!window.AGHorizonIOS && !window.AGHorizonTV;

if (IOS && !window.tunerDesktop) {
  document.documentElement.classList.add('ios');
  window.tunerDesktop = iosShell();
  // An app doesn't zoom: iOS zoomed into the page when a text box got the focus, and stayed there (too big for the
  // screen). Only in the app: a phone's browser keeps pinch-to-zoom.
  const vp = document.querySelector('meta[name=viewport]');
  if (vp && !/maximum-scale/.test(vp.content)) vp.content += ', maximum-scale=1';
  iosStylesGuard();
}

// Back after a long while in the background, the app came up without its styles: WebKit loaded the page again while
// the app's own server couldn't answer yet (iOS had taken its socket; server-rs listens again). Then the page loads
// once more, a few times at most.
function iosStylesGuard() {
  const KEY = 'agh.iosStyleReload';
  const styled = () => {
    const l = document.querySelector('link[rel="stylesheet"][href*="style.css"]');
    try { return !!(l && l.sheet && l.sheet.cssRules.length); } catch { return false; }
  };
  const check = () => {
    if (styled()) { sessionStorage.removeItem(KEY); return; }
    const n = Number(sessionStorage.getItem(KEY) || 0);
    if (n >= 5) return;
    sessionStorage.setItem(KEY, String(n + 1));
    setTimeout(() => location.reload(), 500 * (n + 1));
  };
  if (document.readyState === 'complete') check(); else window.addEventListener('load', check);
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible') setTimeout(check, 300); });
}

function iosShell() {
  const info = window.AGHorizonIOS || {};
  const nothing = async () => null;
  let status = { state: 'idle' };
  const cbs = [];
  const send = (st) => { status = st; cbs.forEach((cb) => cb(st)); return st; };
  return {
    displays: async () => [],
    focusWindow: async () => {},
    appInfo: async () => ({ version: info.version || '', platform: 'ios', updater: false, updaterReason: 'On iPhone and iPad, new versions are installed from Xcode for now.', releasesUrl: 'https://github.com/Andreas-Graesmo/AGHorizon/releases', channel: 'test' }),
    ready: () => {},
    updater: {
      status: async () => status,
      check: async () => send({ state: 'error', message: 'On iPhone and iPad, new versions are installed from Xcode for now.' }),
      download: async () => status,
      install: async () => status,
      openReleases: async () => {},
      setChannel: async (ch) => ch,
      notes: async () => ({ error: 'No release notes on iPhone and iPad yet.' }),
      onStatus: (cb) => { cbs.push(cb); },
    },
    // nothing is downloaded on iOS (yet): the page asks, and hears that there is nothing
    downloads: {
      list: nothing, add: nothing, pause: nothing, resume: nothing, reorder: nothing, remove: nothing, reveal: nothing, openFolder: nothing,
      chooseFolder: nothing, setOption: nothing, setWatching: nothing, orphans: async () => [], adopt: async () => 0, onChange: () => {},
    },
  };
}
