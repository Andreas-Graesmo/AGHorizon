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

/* ───────────── the app's own player ─────────────
   Films, episodes and live channels play in VLC's player (ios/src-tauri/gen/apple/Sources/ag-horizon-ios/Player.swift),
   as on Android TV (tv.js): it plays what the phone's player can't (mkv, DTS and TrueHD sound, Blu-ray Dolby Vision,
   the subtitles inside the file, AC-3 in live channels), with Picture in Picture. Its picture lies over the page's player box (#player) and
   follows it: on a title's page, the mini player while browsing; full screen is its own. Something of the page's
   over the box (a menu, a dialog) hides it meanwhile. Settings › Playback can turn it off. An app built before the
   player had no aghPlayer: then everything plays in the page as before. */
const iosBridge = () => (IOS && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aghPlayer) || null;
const iosNativeFor = (ch) => !!iosBridge() && !ch.local && LS.get('tuner.iosVlc', true);
let iosNativeOn = false;
let iosPlaced = '';
let iosPlaceTimer = 0;

function iosPlay(ch, token) {
  teardown();   // a channel that played in the page
  hideOverlay();
  const p = playlistById(ch.pid);
  const vod = isVod(ch);
  const resume = vod ? progressOf(ch.uid) : null;
  const start = resume && !resume.w && resume.t > 10 && (!resume.d || resume.d - resume.t > 20) ? resume.t : 0;
  iosNativeOn = true;
  iosPlaced = '';
  const live = !vod && !ch.catchup;   // catch-up: a recording, played as a file
  const ua = (p && p.ua) || '';
  // live TV through the app's own server, which keeps reading the channel while the player is paused: the
  // provider would otherwise close the idle connection, and connecting again ends Picture in Picture (stream.rs)
  const url = live && /^https?:/i.test(ch.url)
    ? `${location.origin}/api/stream?url=${encodeURIComponent(ch.url)}${ua ? `&ua=${encodeURIComponent(ua)}` : ''}&hold=1`
    : ch.url;
  iosBridge().postMessage({
    cmd: 'play', token, url, ua, start, live,
    audioLang: audRemembered(ch) || audPrefLang(), subLang: tvSubLang(ch),
    nextEp: tvNextLabel(ch), accent: getComputedStyle(document.documentElement).getPropertyValue('--accent').trim(),
    ...tvTitles(ch), ...iosBox(),
  });
  clearInterval(iosPlaceTimer);
  iosPlaceTimer = setInterval(iosPlace, 400);   // menus and dialogs open over the box without moving it
  requestAnimationFrame(iosPlace);
}
// The guide moved on: the live channel's lines over the picture
function iosTitles() {
  const c = state.current;
  if (!iosNativeOn || !c || isVod(c)) return;
  const { title, sub } = tvTitles(c);
  try { iosBridge().postMessage({ cmd: 'titles', title, sub }); } catch { /* the app is closing */ }
}
function iosStop() {
  clearInterval(iosPlaceTimer);
  if (!iosNativeOn) return;
  iosNativeOn = false;
  try { iosBridge().postMessage({ cmd: 'stop' }); } catch { /* the app is closing */ }
}

// Where the page's player box is, in the web view's CSS pixels (points on the phone), how it shows (on a title's
// page or as the mini player), and whether something of the page's lies over it.
function iosBox() {
  const el = document.getElementById('player');
  if (!el || el.hidden || !state.current) return { rect: null, mode: 'hidden', covered: false };
  const r = el.getBoundingClientRect();
  if (r.width < 20 || r.height < 20) return { rect: null, mode: 'hidden', covered: false };
  const rect = { x: Math.round(r.left), y: Math.round(r.top), w: Math.round(r.width), h: Math.round(r.height) };
  const covered = [[0.5, 0.5], [0.12, 0.15], [0.88, 0.15], [0.12, 0.85], [0.88, 0.85]].some(([fx, fy]) => {
    const x = r.left + r.width * fx, y = r.top + r.height * fy;
    if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return false;
    const hit = document.elementFromPoint(x, y);
    return !!hit && !el.contains(hit);
  });
  return { rect, mode: el.classList.contains('mini') ? 'mini' : 'docked', covered };
}
function iosPlace() {
  if (!iosNativeOn) return;
  const box = iosBox();
  const key = JSON.stringify(box);
  if (key === iosPlaced) return;
  iosPlaced = key;
  try { iosBridge().postMessage({ cmd: 'place', ...box }); } catch { /* the app is closing */ }
}

// What the player tells the page: where the film is, that it ended, was stopped or couldn't play, a track picked,
// and "open" from the mini player
if (IOS) {
  window.iosNative = (ev) => {
    const c = state.current;
    if (!c || !ev || ev.token !== playToken) return;   // about something that isn't playing any more
    const watched = () => { if (isVod(c)) { state.progress[c.uid] = { t: 0, d: ev.dur || 0, w: 1, ts: Date.now() }; persistProgress(); } };
    switch (ev.type) {
      case 'time': tvSaveProgress(c, ev); break;
      case 'closed': tvSaveProgress(c, ev); stopPlayback(); break;
      case 'ended':
        watched();
        if (!(LS.get('tuner.autonext', true) && tvEpisode(c, 1))) stopPlayback();
        break;
      case 'next': { watched(); const n = nextEpisodeOf(c); if (n) playChannel(n); break; }
      case 'picked': if (ev.audio) audRemember(c, ev.lang); else subRemember(c, ev.lang); break;
      case 'expand': { const b = document.getElementById('pExpand'); if (b) b.click(); break; }
      case 'zap': zap(ev.delta > 0 ? 1 : -1); break;   // a swipe in full screen: the next or previous channel
      case 'error':   // VLC couldn't: the page's own player tries (the repackaging, or the file as it is)
        tvSaveProgress(c, ev);
        iosStop();   // takes the player away
        toast(`${ev.message || (isVod(c) ? 'The app’s player could not play this video' : 'The app’s player could not play this channel')}. Trying the phone’s player…`, 'err');
        audStart(c, playToken);
        break;
      default: break;
    }
  };
}
