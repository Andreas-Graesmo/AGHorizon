'use strict';
/* The Samsung TV shell: what the Android TV app's MainActivity gives the pages as window.AGHorizonTV (tv.js), here
   for Tizen. With it the pages turn into the TV app – the remote moves a focus ring, and what plays goes to the TV's
   own player (tizen-player.js) instead of the page's. Loaded right before tv.js (build.js puts it there). */

(() => {
  const tz = window.tizen;
  const version = (() => {
    try { return tz.application.getCurrentApplication().appInfo.version; } catch { return '0.0.0'; }
  })();

  // the remote's keys that aren't sent to a page unless asked for: the media keys, channel up/down, the digits, Tools
  try {
    tz.tvinputdevice.registerKeyBatch(['MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaStop', 'MediaFastForward', 'MediaRewind',
      'ChannelUp', 'ChannelDown', 'Tools', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9']);
  } catch { /* not on a TV */ }

  // the TV's size of everything (Settings › Appearance › Size): the page is laid out as wide as asked (its viewport) and
  // the TV scales it to the screen; kept on the TV, as the Android app keeps it. Normal is 1120 wide.
  let width = Number(localStorage.getItem('tizen.width')) || 1120;
  const applyWidth = () => {
    const m = document.querySelector('meta[name="viewport"]');
    if (m) m.setAttribute('content', `width=${width}`);
  };
  applyWidth();

  // Errors on the screen for the first minute and a half: there is no console to look at on a TV. Timed from here, not
  // from the page's start (performance.now): the TV may start the app in the background long before it is opened.
  const errors = [], t0 = Date.now();
  const showError = (text) => {
    if (Date.now() - t0 > 90e3 || errors.length > 8) return;
    errors.push(String(text).slice(0, 600));
    let box = document.getElementById('tzErrors');
    if (!box) {
      box = document.createElement('pre');
      box.id = 'tzErrors';
      box.style.cssText = 'position:fixed;right:8px;top:8px;z-index:99999;max-width:70%;margin:0;padding:8px 10px;background:rgba(160,20,30,.92);color:#fff;font:12px/1.35 monospace;white-space:pre-wrap;border-radius:6px;pointer-events:none';
      (document.body || document.documentElement).appendChild(box);
      setTimeout(() => box.remove(), 90e3);
    }
    box.textContent = errors.join('\n');
  };
  window.addEventListener('error', (e) => showError(`${e.message} (${String(e.filename || '').split('/').pop()}:${e.lineno})`));
  // An icon followed by words in the same element (a button's icon and its label): marked .tz-ict, so that
  // legacy-css.js's stand-in for a row's gap spaces them, and not an icon alone in its button
  const markIcon = (ic) => {
    let n = ic.nextSibling;
    while (n && n.nodeType === 3 && !n.nodeValue.trim()) n = n.nextSibling;
    const text = !!(n && n.nodeType === 3);
    if (text !== ic.classList.contains('tz-ict')) ic.classList.toggle('tz-ict', text);
  };
  const markIn = (node) => {
    if (node.nodeType === 3) { const p = node.previousElementSibling; if (p && p.classList.contains('ic')) markIcon(p); return; }
    if (node.nodeType !== 1) return;
    if (node.classList.contains('ic')) markIcon(node);
    const ics = node.getElementsByClassName('ic');
    for (let i = 0; i < ics.length; i++) markIcon(ics[i]);
  };

  // The dashboard's big picture is a CSS background (style="background-image: url(…)"), the one picture in the app
  // that isn't an <img referrerpolicy="no-referrer">: drawn as such an <img> here, as the others are.
  const asImg = (el) => {
    const m = /url\((['"]?)(.*?)\1\)/.exec(el.style.backgroundImage || '');
    if (!m || el.querySelector(':scope > img.tz-bg')) return;
    const img = document.createElement('img');
    img.className = 'tz-bg';
    img.alt = '';
    img.referrerPolicy = 'no-referrer';
    img.style.objectPosition = getComputedStyle(el).backgroundPosition || '50% 50%';
    img.onerror = () => showError(`A picture didn’t load: ${m[2]}`);
    img.src = m[2];
    el.style.backgroundImage = 'none';
    el.appendChild(img);
  };
  const picturesIn = (n) => {
    if (n.nodeType !== 1) return;
    if (n.classList.contains('hero-img') || n.classList.contains('hero-poster')) asImg(n);
    else if (n.id === 'heroBox' || n.classList.contains('dash') || n.id === 'v-dashboard') n.querySelectorAll('.hero-img, .hero-poster').forEach(asImg);
  };
  // one watcher for both, over what the page adds (it draws whole lists at a time: kept cheap)
  new MutationObserver((list) => {
    for (const r of list) for (let i = 0; i < r.addedNodes.length; i++) { const n = r.addedNodes[i]; markIn(n); picturesIn(n); }
  }).observe(document.documentElement, { childList: true, subtree: true });
  document.addEventListener('DOMContentLoaded', () => { markIn(document.body); document.querySelectorAll('.hero-img, .hero-poster').forEach(asImg); });
  // the page itself stays where it is: only its parts scroll
  window.addEventListener('scroll', () => { if (scrollX || scrollY) scrollTo(0, 0); });
  window.addEventListener('resize', applyWidth);
  // sync encrypts with the browser's crypto.subtle: say so if this TV's browser hasn't got it
  if (!(window.crypto && crypto.subtle)) setTimeout(() => showError('This TV’s browser has no crypto.subtle: sync can’t work here'), 3000);
  window.addEventListener('unhandledrejection', (e) => showError(`Promise: ${(e.reason && e.reason.message) || e.reason}`));

  // the TV's model (UE55AU7105…), for Sync's list of devices: Samsung's product info, else Tizen's own
  const model = (() => {
    try { const m = window.webapis && webapis.productinfo && (webapis.productinfo.getRealModel() || webapis.productinfo.getModel()); if (m) return String(m).trim(); } catch { /* no privilege, or an older TV */ }
    try { const m = tz && tz.systeminfo && tz.systeminfo.getCapability('http://tizen.org/system/model_name'); if (m) return String(m).trim(); } catch { /* not on a TV */ }
    return '';
  })();
  window.AGHorizonTV = {
    info: () => JSON.stringify({ version, android: '', sdk: 0, device: model ? `Samsung ${model}` : 'Samsung TV', platform: 'tizen', width }),
    ready: () => {},
    exit: () => { try { tz.application.getCurrentApplication().exit(); } catch { window.close(); } },
    setWidth: (w) => { width = Number(w) || 1120; try { localStorage.setItem('tizen.width', String(width)); } catch { /* full */ } applyWidth(); },
    play: (json) => { try { tzPlayer.open(JSON.parse(json)); } catch (e) { console.error(e); } },
    stop: () => tzPlayer.close('stopped'),
    banner: (json) => { try { tzPlayer.banner(JSON.parse(json)); } catch { /* bad JSON */ } },
    // no updateDownload: tv.js then says that new versions are installed by hand (README)
  };

  // The remote. While the player is up it has every key; otherwise Back and Tools go to the pages (tv.js reads the
  // arrows and OK itself), and Back on the first page leaves the app, as on Android.
  window.addEventListener('keydown', (e) => {
    if (document.documentElement.classList.contains('tz-playing')) {
      if (tzPlayer.onKey(e)) { e.preventDefault(); e.stopImmediatePropagation(); }
      return;
    }
    if (e.keyCode === 10009) {   // Back
      e.preventDefault(); e.stopImmediatePropagation();
      if (!e.repeat && window.tvBack) window.tvBack();
    } else if (e.keyCode === 10135) {   // Tools: what a right-hand button does on a computer
      e.preventDefault(); e.stopImmediatePropagation();
      if (!e.repeat && window.tvMenu) window.tvMenu();
    }
  }, true);
  window.addEventListener('keyup', (e) => {
    if (document.documentElement.classList.contains('tz-playing')) { e.preventDefault(); e.stopImmediatePropagation(); }
  }, true);
})();
