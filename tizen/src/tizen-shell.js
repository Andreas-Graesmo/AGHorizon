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
  window.tzShowError = showError;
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
    if (node.nodeType === 3) { const p = node.previousElementSibling || (node.previousSibling && node.previousSibling.previousElementSibling); if (p && p.classList && p.classList.contains('ic')) markIcon(p); return; }
    if (node.nodeType !== 1) return;
    if (node.classList.contains('ic')) markIcon(node);
    node.querySelectorAll('.ic').forEach(markIcon);
  };
  new MutationObserver((list) => { for (const r of list) r.addedNodes.forEach(markIn); }).observe(document.documentElement, { childList: true, subtree: true });
  document.addEventListener('DOMContentLoaded', () => markIn(document.body));

  // The dashboard's big picture is a CSS background (style="background-image: url(…)"), the one picture in the app
  // that isn't an <img referrerpolicy="no-referrer">: on the TV it didn't show. It is drawn as such an <img> here.
  const asImg = (el) => {
    const m = /url\((['"]?)(.*?)\1\)/.exec(el.style.backgroundImage || '');
    if (!m || el.querySelector(':scope > img.tz-bg')) return;
    const img = document.createElement('img');
    img.className = 'tz-bg';
    img.alt = '';
    img.referrerPolicy = 'no-referrer';
    img.style.objectPosition = getComputedStyle(el).backgroundPosition || '50% 50%';
    img.onerror = () => showError(`A picture didn’t load: ${m[2]}`);
    // for now: what became of the first one (the TV showed the hero without its picture)
    if (!asImg.told) {
      asImg.told = true;
      img.onload = () => setTimeout(() => {
        const R = (x) => { const b = x.getBoundingClientRect(); return `${Math.round(b.width)}×${Math.round(b.height)} at ${Math.round(b.left)},${Math.round(b.top)}`; };
        // the hero is drawn again now and then: the one on the screen now
        const el = document.querySelector('.hero-img'), img = el && el.querySelector('img.tz-bg');
        if (!el || !img) { showError(`Hero picture: none on the screen (${el ? 'no <img> in it' : 'no hero'})`); return; }
        const cs = getComputedStyle(el), hero = el.parentElement, hb = hero.getBoundingClientRect();
        const top = document.elementFromPoint(Math.round(hb.right - 60), Math.round(hb.top + 60));
        showError(`Hero picture ${img.naturalWidth}×${img.naturalHeight} ${img.complete ? 'loaded' : 'loading'}: img ${R(img)} · box ${R(el)} ${cs.display} ${cs.position} op ${cs.opacity} vis ${cs.visibility} z ${cs.zIndex}`
          + ` · hero ${R(hero)} · on top: ${top ? `${top.tagName.toLowerCase()}.${String(top.className && top.className.baseVal != null ? top.className.baseVal : top.className).replace(/ /g, '.')}` : '–'}`
          + ` · veil: ${getComputedStyle(hero, '::after').backgroundImage.slice(0, 90)}`);
      }, 1500);
    }
    img.src = m[2];
    el.style.backgroundImage = 'none';
    el.appendChild(img);
  };
  new MutationObserver((list) => {
    for (const r of list) for (const n of r.addedNodes) {
      if (n.nodeType !== 1) continue;
      if (n.matches('.hero-img, .hero-poster')) asImg(n);
      n.querySelectorAll('.hero-img, .hero-poster').forEach(asImg);
    }
  }).observe(document.documentElement, { childList: true, subtree: true });
  document.querySelectorAll('.hero-img, .hero-poster').forEach(asImg);
  // For now: the page's size and where it lies, on the screen (a band above the top bar pushed the page down on the
  // TV, and Settings below the screen; it doesn't happen elsewhere)
  const layoutNote = (when) => {
    const r = (sel) => { const el = document.querySelector(sel); if (!el) return '–'; const b = el.getBoundingClientRect(); return `${Math.round(b.top)}–${Math.round(b.bottom)}`; };
    const vv = window.visualViewport;
    showError(`Layout ${when}: window ${innerWidth}×${innerHeight} · html ${document.documentElement.clientWidth}×${document.documentElement.clientHeight} · screen ${screen.width}×${screen.height} (${screen.availWidth}×${screen.availHeight}) · dpr ${Math.round(devicePixelRatio * 100) / 100}`
      + `${vv ? ` · view ${Math.round(vv.width)}×${Math.round(vv.height)} at ${Math.round(vv.offsetTop)} ×${Math.round(vv.scale * 100) / 100}` : ''} · scroll ${scrollY}/${document.documentElement.scrollTop}/${document.body.scrollTop}`
      + ` · app ${r('#app')} · top bar ${r('#topbar')} · rail ${r('#nav')}`
      // what lies before the app in the page, and its height (something there pushed the app 21 px down)
      + ` · before it: ${[...document.body.childNodes].slice(0, [...document.body.childNodes].indexOf(document.getElementById('app'))).map((n) => {
        if (n.nodeType === 3) return n.nodeValue.trim() ? `text "${n.nodeValue.trim().slice(0, 20)}"` : '';
        if (n.nodeType !== 1) return '';
        const b = n.getBoundingClientRect();
        return `${n.tagName.toLowerCase()}${n.id ? `#${n.id}` : ''} ${Math.round(b.width)}×${Math.round(b.height)} ${getComputedStyle(n).display}`;
      }).filter(Boolean).join(', ') || 'nothing'}`);
  };
  // the page itself stays where it is: only its parts scroll
  window.addEventListener('scroll', () => { if (scrollX || scrollY) scrollTo(0, 0); });
  // for now: whether style="…" in the page is applied (Tizen's default security policy dropped it: config.xml), and
  // whether Samsung's webapis.js (AVPlay) loaded under the app's own policy
  setTimeout(() => {
    const t = document.createElement('div');
    t.innerHTML = '<i style="position:absolute;width:7px"></i>';
    document.body.appendChild(t);
    const ok = getComputedStyle(t.firstChild).width === '7px';
    t.remove();
    showError(`Styles in the page: ${ok ? 'applied' : 'blocked'} · Samsung webapis: ${window.webapis ? 'loaded' : 'missing'}${window.webapis && webapis.avplay ? ' (AVPlay)' : ''}`);
  }, 2500);
  setTimeout(() => layoutNote('2 s'), 2000);
  setTimeout(() => layoutNote('10 s'), 10000);
  window.addEventListener('resize', () => { layoutNote('resized'); applyWidth(); });
  // sync encrypts with the browser's crypto.subtle: say so if this TV's browser hasn't got it
  if (!(window.crypto && crypto.subtle)) setTimeout(() => showError('This TV’s browser has no crypto.subtle: sync can’t work here'), 3000);
  window.addEventListener('unhandledrejection', (e) => showError(`Promise: ${(e.reason && e.reason.message) || e.reason}`));

  window.AGHorizonTV = {
    info: () => JSON.stringify({ version, android: '', sdk: 0, device: 'Samsung TV', platform: 'tizen', width }),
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
