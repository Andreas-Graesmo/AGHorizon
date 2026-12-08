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

/* ───────────── films in the app's own player ─────────────
   Films and episodes play in VLC's player (ios/src-tauri/gen/apple/Sources/ag-horizon-ios/Player.swift), full
   screen over the page, as on Android TV (tv.js): it plays what the phone's player can't (mkv, DTS and TrueHD sound,
   Blu-ray Dolby Vision, the subtitles inside the file). Settings › Playback can turn it off. An app built before
   the player had no aghPlayer: then everything plays in the page as before. */
const iosBridge = () => (IOS && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aghPlayer) || null;
const iosNativeFor = (ch) => !!iosBridge() && isVod(ch) && !ch.local && LS.get('tuner.iosVlc', true);
let iosNativeOn = false;

function iosPlay(ch, token) {
  teardown();   // a channel that played in the page
  const p = playlistById(ch.pid);
  const resume = progressOf(ch.uid);
  const start = resume && !resume.w && resume.t > 10 && (!resume.d || resume.d - resume.t > 20) ? resume.t : 0;
  showOverlay('loading', 'Playing in the full-screen player…');
  iosNativeOn = true;
  iosBridge().postMessage({
    cmd: 'play', token, url: ch.url, ua: (p && p.ua) || '', start,
    audioLang: audRemembered(ch) || audPrefLang(), subLang: tvSubLang(ch), subPicked: !!LS.get(SUB_PICKS, {})[subPickKey(ch)],
    nextEp: tvNextLabel(ch), accent: getComputedStyle(document.documentElement).getPropertyValue('--accent').trim(),
    ...tvTitles(ch),
  });
}
function iosStop() {
  if (!iosNativeOn) return;
  iosNativeOn = false;
  try { iosBridge().postMessage({ cmd: 'stop' }); } catch { /* the app is closing */ }
}

// What the player tells the page: where the film is, that it ended, was closed or couldn't play, a track picked
if (IOS) {
  window.iosNative = (ev) => {
    const c = state.current;
    if (!c || !ev || ev.token !== playToken) return;   // about something that isn't playing any more
    const watched = () => { if (isVod(c)) { state.progress[c.uid] = { t: 0, d: ev.dur || 0, w: 1, ts: Date.now() }; persistProgress(); } };
    switch (ev.type) {
      case 'time': tvSaveProgress(c, ev); break;
      case 'closed': iosNativeOn = false; tvSaveProgress(c, ev); stopPlayback(); break;
      case 'ended':
        watched();
        if (!(LS.get('tuner.autonext', true) && tvEpisode(c, 1))) stopPlayback();
        break;
      case 'next': { watched(); const n = nextEpisodeOf(c); if (n) playChannel(n); break; }
      case 'picked': if (ev.audio) audRemember(c, ev.lang); else subRemember(c, ev.lang); break;
      case 'error':   // VLC couldn't: the page's own player tries (the repackaging, or the file as it is)
        iosStop();   // closes the player
        toast(`${ev.message || 'The full-screen player could not play this video'}. Trying the built-in player…`, 'err');
        audStart(c, playToken);
        break;
      default: break;
    }
  };
}
