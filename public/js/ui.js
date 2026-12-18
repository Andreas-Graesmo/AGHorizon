'use strict';
/* AG Horizon – application shell: navigation, themes, player docking, pages, command palette, shortcuts. */

const ui = { route: null, hist: [] };
const cardIndex = new Map(); // uid -> item or snapshot, filled by cardHtml()
const ago = (ts) => {
  const s = Math.max(1, Math.round((Date.now() - ts) / 1000));
  if (s < 60) return 'just now';
  if (s < 3600) return Math.round(s / 60) + ' min ago';
  if (s < 86400) return Math.round(s / 3600) + ' h ago';
  return Math.round(s / 86400) + ' d ago';
};

/* ───────────────────────────── confirm ───────────────────────────── */
// The app's own "Are you sure?" instead of the browser's confirm(). Resolves true for the OK button, false for
// Cancel, Esc or a click outside. danger: the button is red (something gets deleted).
function askConfirm({ title, text = '', list = [], ok = 'OK', danger = false }) {
  const dlg = $('#confirmDlg');
  $('#confirmTitle').textContent = title;
  $('#confirmText').textContent = text;
  $('#confirmList').replaceChildren(...list.map((s) => Object.assign(document.createElement('li'), { textContent: s })));
  const yes = $('#confirmYes');
  yes.textContent = ok;
  yes.classList.toggle('danger', danger);
  return new Promise((resolve) => {
    const done = (v) => { dlg.removeEventListener('close', onClose); dlg.removeEventListener('click', onClick); if (dlg.open) dlg.close(); resolve(v); };
    const onClose = () => done(false);   // Esc
    const onClick = (e) => { if (e.target === yes) done(true); else if (e.target.id === 'confirmNo' || e.target === dlg) done(false); };   // dlg itself: the backdrop
    dlg.addEventListener('close', onClose);
    dlg.addEventListener('click', onClick);
    dlg.showModal();
    (danger ? $('#confirmNo') : yes).focus();   // Enter doesn't delete by accident
  });
}

/* ───────────────────────────── toasts & menus ───────────────────────────── */
function toast(msg, kind = '') {
  const el = document.createElement('div');
  el.className = 'toast ' + kind;
  el.innerHTML = setLinks(esc(msg));   // "Settings › Playback" in a message opens that page
  $('#toasts').appendChild(el);
  // an error stays longer, to be read; any notice stays while the pointer is on it
  let left = kind === 'err' ? 9000 : 3800, from = Date.now(), timer = 0;
  const go = () => { timer = setTimeout(() => { el.classList.add('out'); setTimeout(() => el.remove(), 500); }, left); };
  el.addEventListener('mouseenter', () => { clearTimeout(timer); left = Math.max(1500, left - (Date.now() - from)); });
  el.addEventListener('mouseleave', () => { from = Date.now(); go(); });
  go();
}

// at: { x, y } opens it at the pointer (a right-click) instead of under the anchor
function showMenu(anchor, items, at) {
  const m = $('#menu');
  // A modal <dialog> sits in the top layer and makes the rest of the page inert, so a menu opened
  // from inside one has to live in that dialog to be visible and clickable.
  // The same goes for a full-screen player: only it is shown, so the menu has to be inside it. And for the
  // player's picture-in-picture window: a menu opened there lives in that window.
  const doc = anchor.ownerDocument;
  const view = doc.defaultView;
  const fs = doc.fullscreenElement;
  const host = anchor.closest('dialog[open]') || (fs && fs.contains(anchor) ? fs : doc.body);
  if (m.parentNode !== host) host.appendChild(m);
  m.innerHTML = items.map((it, i) => it.sep ? '<hr class="menu-sep">' : it.heading ? `<div class="menu-h">${esc(it.label)}</div>`
    : `<button class="menu-i${it.danger ? ' danger' : ''}" data-i="${i}">${it.icon ? `<svg class="ic"><use href="#${it.icon}"/></svg>` : ''}${esc(it.label)}</button>`).join('');
  m.hidden = false;
  const r = at ? { left: at.x, top: at.y, bottom: at.y } : anchor.getBoundingClientRect();
  const w = m.offsetWidth, h = m.offsetHeight;
  m.style.left = Math.max(8, Math.min(view.innerWidth - w - 8, r.left)) + 'px';
  m.style.top = (r.bottom + 6 + h < view.innerHeight ? r.bottom + 6 : Math.max(8, r.top - h - 6)) + 'px';
  m._items = items;
}
$('#menu').addEventListener('click', (e) => {
  const b = e.target.closest('.menu-i');
  if (!b) return;
  const it = $('#menu')._items[+b.dataset.i];
  $('#menu').hidden = true;
  if (it && it.run) it.run();
});
const closeMenuOutside = (e) => {
  if (longPress.held || Date.now() < longPress.until) return;   // the finger that long-pressed it open, letting go
  if (!$('#menu').hidden && !e.target.closest('#menu')) $('#menu').hidden = true;
};
document.addEventListener('mousedown', closeMenuOutside, true);
onPipDoc('mousedown', closeMenuOutside, true);

/* ───────────────────────────────── theme ───────────────────────────────── */
/* accents: [colour, the text on it, the colour on a light palette]. The light palettes take the third, a deeper shade
   with white text on it: the bright colours are made for dark backgrounds and are too pale for text, icons and the
   focus ring on light ones (at least 4.5:1 against every light palette's surfaces). The player keeps the bright one
   (--accent-vivid), since it sits on the picture. */
const ACCENTS = {
  blue: ['#6ea1ff', '#06142b', '#175ad3'], violet: ['#a78bfa', '#150a33', '#6940e2'], green: ['#3ecf8e', '#04170f', '#276e4e'],
  pink: ['#ff6b9d', '#2a0615', '#be154e'], amber: ['#ffb347', '#1a1204', '#89570f'], teal: ['#2dd4bf', '#03201c', '#226d63'],
  coral: ['#ff7a59', '#2a0c04', '#b53414'], slate: ['#94a3b8', '#0f1520', '#566377'],
};
/* palettes per mode: [label, background, panel] – the two colours are only for the preview dot in Settings */
const PALETTES = {
  dark: { midnight: ['Midnight', '#131826', '#283049'], graphite: ['Graphite', '#18191c', '#303137'], oled: ['OLED black', '#000', '#222227'] },
  light: { soft: ['Soft', '#e6e9ef', '#d3d8e1'], paper: ['Paper', '#ebe6de', '#d8d0c3'], bright: ['Bright', '#ffffff', '#e0e5ef'] },
};
const prefersDark = window.matchMedia('(prefers-color-scheme: dark)');
// Settings › Appearance › Dashboard picture, Large and Full screen: the height the dashboard has in view (under the
// top bar, above a phone's tab bar), for style.css to size the picture by (--dash-h)
// Measured only for those two (Standard needs no height), when the setting, the window or the page changes: not each
// time the dashboard is drawn (reading the layout made the browser lay the whole page out again there).
function heroFit() {
  const el = document.getElementById('v-dashboard');
  if (!el || document.documentElement.dataset.hero === 'standard' || el.hidden) return;
  let sc = el;
  while (sc && sc !== document.body && !/(auto|scroll)/.test(getComputedStyle(sc).overflowY)) sc = sc.parentElement;
  const box = (sc && sc !== document.body ? sc : el).getBoundingClientRect();
  const bottom = Math.min(box.bottom, window.innerHeight);
  const h = Math.round(bottom - Math.max(0, box.top));
  if (h > 200) { document.documentElement.style.setProperty('--dash-h', h + 'px'); heroFit.done = true; }
}
window.addEventListener('resize', heroFit);
function applyTheme() {
  const pref = LS.get('tuner.theme', 'dark');
  const dark = pref === 'system' ? prefersDark.matches : pref === 'dark';
  const root = document.documentElement;
  root.dataset.theme = dark ? 'dark' : 'light';
  root.dataset.palette = dark ? LS.get('tuner.darkPalette', 'midnight') : LS.get('tuner.lightPalette', 'soft');
  root.dataset.hero = LS.get('tuner.heroSize', 'standard');   // the dashboard's picture: standard, large or full (heroFit)
  heroFit();
  const [a, ink, deep] = ACCENTS[LS.get('tuner.accent', 'coral')] || ACCENTS.coral;
  root.style.setProperty('--accent', dark ? a : deep);
  root.style.setProperty('--accent-ink', dark ? ink : '#fff');
  root.style.setProperty('--accent-vivid', a);
  root.style.setProperty('--accent-vivid-ink', ink);
  $('#btnTheme use').setAttribute('href', dark ? '#i-sun' : '#i-moon');
  // the system's window buttons sit on the top bar: give them its colours
  const bar = getComputedStyle($('#topbar'));
  if (window.tunerDesktop.titleBar) window.tunerDesktop.titleBar({ color: bar.backgroundColor, symbolColor: bar.color, height: $('#topbar').offsetHeight });
}
prefersDark.addEventListener('change', applyTheme);
$('#btnTheme').addEventListener('click', () => {
  const dark = document.documentElement.dataset.theme === 'dark';
  LS.set('tuner.theme', dark ? 'light' : 'dark');
  applyTheme();
  if (ui.route === 'settings') renderSettings();
});

/* ─────────────────────────────── navigation ─────────────────────────────── */
// Skip to content: the first thing on the page shown now that takes the focus, or the page itself
$('#skipLink').addEventListener('click', (e) => {
  e.preventDefault();
  const view = [...$$('#views .view')].find((v) => !v.hidden) || $('#views');
  const first = [...view.querySelectorAll('button:not([disabled]), a[href], input, select, [tabindex="0"]')].find((el) => el.offsetParent);
  (first || $('#views')).focus();
});
function updateBack() { $('#btnBack').hidden = !(ui.hist.length || (ui.route === 'ws' && ws.detail)); }

// what scrolls on the page shown now: Back puts it where it was
function pageScroller() {
  if (ui.route !== 'ws') return $('#v-' + ui.route);
  if (ws.detail) return $('#wsDetail');
  return ws.mode === 'live' ? (ws.lv === 'channels' ? $('#liveGridScroll') : null) : $('#vodScroll');
}
// a step back to the page as it is now
function pushHist() {
  const sc = pageScroller();
  ui.hist.push({ route: ui.route, ws: ui.route === 'ws' ? { pid: ws.pid, mode: ws.mode, detail: ws.detail ? ws.detail.uid : null } : null, scroll: sc ? sc.scrollTop : 0 });
  if (ui.hist.length > 40) ui.hist.shift();
}
function restoreScroll(y) {
  if (!y) return;
  // the page may still be filling in (rails, a grid drawn in parts): try again until it is long enough
  let n = 0;
  const put = () => { const sc = pageScroller(); if (!sc) return; sc.scrollTop = y; if (Math.abs(sc.scrollTop - y) > 2 && ++n < 12) setTimeout(put, 120); };
  requestAnimationFrame(put);
}

function go(route, { push = true } = {}) {
  if (push && ui.route && (ui.route !== route || route === 'ws')) pushHist();
  if (ui.route === 'multiview' && route !== 'multiview') mvLeave();
  ui.route = route;
  document.documentElement.dataset.route = route;   // for style.css (e.g. notifications away from Multi view's pictures)
  $$('#views > .view').forEach((v) => { v.hidden = v.id !== 'v-' + route; });
  $$('#nav [data-route]').forEach((b) => navOn(b, b.dataset.route === route));
  updateSwitcher();
  if (route === 'ws') renderWsChrome(); else { renderRoute(route); syncTopSearch(); syncNavState(); }
  updateBack();
  try { renderUpdBanner(); } catch { /* before ui.js has set up the updater */ }   // hidden in Settings, which shows the update itself
  layoutPlayer();
  dlSyncWatching();   // multi view streams count as watching too
}

// Back goes to where you were before, the way you came: a title opened from the dashboard (or search, favourites…)
// goes back there, not to the grid of its playlist; one opened from that grid goes back to the grid.
const wsHere = (h) => ui.route === 'ws' && !ws.loading && ws.pid === h.pid && ws.mode === h.mode;
const sameAsNow = (h) => h.route === ui.route && (h.route !== 'ws' || (h.ws && wsHere(h.ws) && (h.ws.detail || null) === (ws.detail ? ws.detail.uid : null)));
async function goBack() {
  let h = ui.hist.pop();
  while (h && sameAsNow(h)) h = ui.hist.pop();   // a page closed some other way (its ×) is not a step back
  if (!h) { if (ui.route === 'ws' && ws.detail) closeDetail(); updateBack(); return; }
  if (h.route === 'ws' && h.ws && playlistById(h.ws.pid)) {
    if (!wsHere(h.ws)) await openWorkspace(h.ws.pid, h.ws.mode, { push: false });
    const it = h.ws.detail && (ws.items.find((i) => i.uid === h.ws.detail) || ws.all.find((i) => i.uid === h.ws.detail));
    if (it) { if (!ws.detail || ws.detail.uid !== it.uid) openDetail(it); }
    else if (ws.detail) closeDetail();
  } else {
    if (ui.route === 'ws' && ws.detail) { ws.detail = null; renderWsChrome(); renderVod(); }   // left behind: the tab opens on its grid
    go(h.route === 'ws' ? 'dashboard' : h.route, { push: false });
  }
  restoreScroll(h.scroll);
  updateBack();
}
$('#btnBack').addEventListener('click', goBack);

function renderRoute(route) {
  const fn = { dashboard: renderDashboard, playlists: renderPlaylists, favorites: renderFavorites, recent: renderRecent, search: renderSearch, football: renderFootball, toprated: renderTopRated, settings: renderSettings, multiview: renderMultiview, downloads: openDownloads }[route];
  if (fn) fn();
}

$('#nav').addEventListener('click', (e) => {
  const b = e.target.closest('button');
  if (!b || b.disabled) return;
  if (b.dataset.route) { go(b.dataset.route); if (b.dataset.route === 'search') setTimeout(() => $('#topInput').focus(), 30); }
  else if (b.dataset.mode) {
    const pid = curPid();
    if (!pid) { go('playlists'); return; }
    const m = b.dataset.mode === 'guide' ? 'live' : b.dataset.mode;
    if (ui.route === 'ws' && ws.pid === pid && ws.mode === m) { ws.cat = '*'; ws.catQ = ''; ws.q = ''; ws.vq = ''; ws.detail = null; }   // the rail icon returns to "All channels" / "All movies" / "All series"
    openWorkspace(pid, b.dataset.mode);
  }
});
$('#btnBrand').addEventListener('click', () => go('dashboard'));
$('#btnKeys').addEventListener('click', openHelp);

function curPid() {
  if (ws.pid && playlistById(ws.pid)) return ws.pid;
  const last = LS.get('tuner.lastPid', '');
  if (last && playlistById(last)) return last;
  return state.playlists[0] ? state.playlists[0].id : null;
}
function updateSwitcher() {
  const p = playlistById(curPid());
  $('#plName').textContent = p ? p.name : 'No playlist';
  $('#plType').textContent = p ? typeLabel(p) : 'Add one to start';
  const dot = $('#plDot');
  if (dot) { dot.className = 'dot ' + (p ? statusOf(p) : 'hidden'); }
}
// the menu's button for the page shown: marked, and said to be the current page (screen readers)
function navOn(b, on) {
  b.classList.toggle('on', on);
  if (on) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current');
}
function syncNavState() {
  const inWs = ui.route === 'ws';
  $$('#nav [data-mode]').forEach((b) => {
    const m = b.dataset.mode;
    const on = inWs && ((m === 'guide' && ws.mode === 'live' && ws.lv === 'guide') || (m === 'live' && ws.mode === 'live' && ws.lv === 'channels') || (m !== 'live' && m !== 'guide' && m === ws.mode));
    navOn(b, on);
    b.disabled = !state.playlists.length;
  });
}
$('#plSwitch').addEventListener('click', openSwitcher);
function uiPlaylistsChanged() {
  updateSwitcher(); syncNavState();
  if (['playlists', 'dashboard'].includes(ui.route)) renderRoute(ui.route);
  if ($('#switchDlg').open) swRender();
}

/* ───────────────────────────── docked / mini player ───────────────────────────── */
function currentSlot() {
  const c = state.current;
  if (ui.route !== 'ws' || !c) return null;
  if (ws.mode === 'live' && ws.lv === 'channels' && !isVod(c) && $('#wsLive').dataset.view === 'list') return $('#liveSlot');
  if (ws.mode !== 'live' && ws.detail && dockedInDetail()) return $('#detailSlot');
  return null;
}

// While the mini player floats over a page, the page gets room at its bottom (html.has-mini, style.css), so whatever
// is under it can be scrolled out from under it.
const setMini = (on, h = 0) => {
  document.documentElement.classList.toggle('has-mini', on);
  if (on) document.documentElement.style.setProperty('--mini-h', h + 'px');
};
// The rail's names: a label beside the icon under the mouse, or the focused one (keyboard, a TV's remote), at once
// rather than after the system tooltip's delay. The rail scrolls, so the label lives outside it.
(() => {
  const tip = document.createElement('div');
  tip.className = 'nav-tip';
  tip.hidden = true;
  document.body.appendChild(tip);
  for (const b of $$('#nav .nav-item[title]')) {
    b.dataset.tip = b.title; b.setAttribute('aria-label', b.title); b.removeAttribute('title');
    // a TV's rail opens with the names beside the icons while the remote is in it (style.css); "Search", not "Search (Ctrl+F)"
    const l = document.createElement('span');
    l.className = 'nav-lbl'; l.setAttribute('aria-hidden', 'true'); l.textContent = b.dataset.tip.replace(/\s*\(.*\)$/, '');
    b.appendChild(l);
  }
  const show = (b) => {
    if (!b || b.hidden || TV) { tip.hidden = true; return; }
    tip.textContent = b.dataset.tip;
    tip.hidden = false;
    const r = b.getBoundingClientRect();
    tip.style.left = Math.round(r.right + 12) + 'px';
    tip.style.top = Math.round(r.top + r.height / 2 - tip.offsetHeight / 2) + 'px';
  };
  const nav = $('#nav');
  nav.addEventListener('mouseover', (e) => show(e.target.closest('.nav-item[data-tip]')));
  nav.addEventListener('mouseleave', () => { if (!nav.contains(document.activeElement) || !document.activeElement.matches(':focus-visible')) tip.hidden = true; });
  nav.addEventListener('focusin', (e) => { const b = e.target.closest('.nav-item[data-tip]'); if (b && b.matches(':focus-visible')) show(b); });
  nav.addEventListener('focusout', () => { tip.hidden = true; });
  nav.addEventListener('click', () => { tip.hidden = true; });
  nav.addEventListener('scroll', () => { tip.hidden = true; });
})();
// Phones: the top bar's search button opens the search page with the keyboard up (focused within the tap, which
// iOS needs to show it)
$('#btnSearch').addEventListener('click', () => { go('search'); $('#topInput').focus(); });
// Phones (style.css): the rail is a tab bar at the bottom with Dashboard, Live TV, Series and Movies; More opens a
// sheet above it with the rail's other pages. Their buttons stay in the rail (hidden there): the sheet's press theirs.
(() => {
  const nav = $('#nav'), more = $('#nav .nav-more');
  if (!more) return;
  const tabs = new Set(['dashboard', 'live', 'series', 'movie']);
  const items = () => $$('#nav .nav-item').filter((b) => b !== more && !b.hidden && !tabs.has(b.dataset.route || b.dataset.mode));
  const sheet = document.createElement('div');
  sheet.className = 'more-sheet';
  sheet.hidden = true;
  sheet.setAttribute('role', 'dialog');
  sheet.setAttribute('aria-label', 'More');
  document.body.appendChild(sheet);
  let shown = [];
  const close = () => { sheet.hidden = true; more.setAttribute('aria-expanded', 'false'); };
  const open = () => {
    shown = items();
    const label = (b) => (b.querySelector('.nav-lbl') || {}).textContent || b.dataset.tip || '';
    sheet.innerHTML = `<div class="ms-back"></div><div class="ms-panel">${shown.map((b, i) =>
      `<button class="ms-item${b.classList.contains('on') ? ' on' : ''}" data-i="${i}"${b.disabled ? ' disabled' : ''}>${b.querySelector('svg').outerHTML}<span>${esc(label(b))}</span></button>`).join('')}</div>`;
    sheet.hidden = false;
    more.setAttribute('aria-expanded', 'true');
  };
  more.addEventListener('click', () => (sheet.hidden ? open() : close()));
  nav.addEventListener('click', (e) => { if (!e.target.closest('.nav-more')) close(); });
  sheet.addEventListener('click', (e) => {
    const it = e.target.closest('.ms-item');
    if (!it) { if (e.target.classList.contains('ms-back')) close(); return; }
    const b = shown[Number(it.dataset.i)];
    close();
    if (b && !b.disabled) b.click();
  });
  document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !sheet.hidden) { close(); e.stopPropagation(); } }, true);
  // More is the selected tab while one of its pages is open
  const mark = () => {
    const on = items().some((b) => b.classList.contains('on'));
    if (more.classList.contains('on') !== on) more.classList.toggle('on', on);
  };
  new MutationObserver((list) => { if (list.some((m) => m.target !== more)) mark(); }).observe(nav, { subtree: true, attributes: true, attributeFilter: ['class', 'hidden'] });
})();

// Touch screens: a swipe in from the left edge goes back, as the back button does (or closes the categories that
// cover a phone's screen). An arrow follows the finger and says when letting go goes back.
(() => {
  if (TV) return;
  const EDGE = 28, GO = 80;
  const arrow = document.createElement('div');
  arrow.className = 'swipe-back';
  arrow.innerHTML = '<svg class="ic"><use href="#i-chev-left"/></svg>';
  document.body.appendChild(arrow);
  const catsCover = () => matchMedia('(max-width: 700px)').matches && ui.route === 'ws' && $('#wsBody').dataset.side === 'on';
  const canGoBack = () => !$('#btnBack').hidden || catsCover();
  let s = null;
  document.addEventListener('touchstart', (e) => {
    s = null;
    const t = e.touches[0];
    if (e.touches.length !== 1 || t.clientX > EDGE + (parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--safe-left')) || 0)) return;
    if (document.querySelector('dialog[open], .more-sheet:not([hidden])') || !$('#menu').hidden || document.fullscreenElement || !canGoBack()) return;
    s = { x: t.clientX, y: t.clientY, dx: 0, on: false };
  }, { passive: true, capture: true });
  document.addEventListener('touchmove', (e) => {
    if (!s) return;
    const t = e.touches[0];
    s.dx = t.clientX - s.x;
    if (!s.on) {
      if (Math.abs(t.clientY - s.y) > 24 && Math.abs(t.clientY - s.y) > s.dx) { s = null; return; }   // scrolling up or down
      if (s.dx < 12) return;
      s.on = true;
    }
    arrow.style.top = `${t.clientY}px`;
    arrow.style.transform = `translateX(${Math.min(s.dx, GO + 30) * 0.7}px)`;
    arrow.classList.add('on');
    arrow.classList.toggle('go', s.dx >= GO);
  }, { passive: true, capture: true });
  const end = () => {
    if (s && s.on && s.dx >= GO) { if (catsCover() && !ws.detail) toggleWsSide(); else goBack(); }
    s = null;
    arrow.classList.remove('on', 'go');
    arrow.style.transform = '';
  };
  document.addEventListener('touchend', end, { capture: true });
  document.addEventListener('touchcancel', end, { capture: true });
})();

// Rolling text: whatever is cut off with "…" inside what the mouse points at (or the remote moved to) slides along to
// show the rest, and back, until it is left. Only text that really doesn't fit; not when the system asks for less motion.
const marquee = (() => {
  const still = matchMedia('(prefers-reduced-motion: reduce)');
  const HOST = 'button, a, [tabindex], [role="button"], .row, .g-chan, .g-prog, .tl-card, .cat, .card, .fb-row, .src-row';
  let host = null, rolling = [];
  const stop = () => {
    for (const { el, inner } of rolling) {
      if (inner.parentNode === el) { while (inner.firstChild) el.insertBefore(inner.firstChild, inner); inner.remove(); }
      el.classList.remove('mq');
    }
    rolling = []; host = null;
  };
  const cut = (el) => el.scrollWidth > el.clientWidth + 1 && getComputedStyle(el).textOverflow === 'ellipsis';
  const start = (h) => {
    if (h === host) return;
    stop();
    if (!h || still.matches) return;
    host = h;
    const found = [h, ...h.querySelectorAll('*')].filter((el) => el.childNodes.length && !el.querySelector('img, svg, input, select, video') && cut(el));
    for (const el of found) {
      if (found.some((o) => o !== el && o.contains(el))) continue;   // the outer one rolls, with what is inside it
      const over = el.scrollWidth - el.clientWidth;
      const inner = document.createElement('span');
      inner.className = 'mq-in';
      while (el.firstChild) inner.appendChild(el.firstChild);
      el.appendChild(inner);
      el.classList.add('mq');
      // about 40 px a second, with a pause at each end (the keyframes hold 15% at each)
      el.style.setProperty('--mq-d', over + 8 + 'px');
      el.style.setProperty('--mq-t', Math.max(3, (over + 8) / 40 / 0.7).toFixed(2) + 's');
      rolling.push({ el, inner });
    }
  };
  document.addEventListener('mouseover', (e) => { const h = e.target.closest && e.target.closest(HOST); if (h) start(h); else if (host && !host.contains(e.target)) stop(); });
  document.addEventListener('mouseout', (e) => { if (host && !(e.relatedTarget && host.contains(e.relatedTarget))) stop(); });
  document.addEventListener('focusin', (e) => { const h = e.target.closest && e.target.closest(HOST); if (h && (TV || e.target.matches(':focus-visible'))) start(h); });
  document.addEventListener('focusout', (e) => { if (host && !(e.relatedTarget && host.contains(e.relatedTarget))) stop(); });
  return { stop };
})();

function layoutPlayer() {
  const el = $('#player');
  if (!state.current) { el.hidden = true; setMini(false); return; }
  el.hidden = false;
  if (document.fullscreenElement === el) { el.classList.remove('mini'); setMini(false); return; }   // full controls, even when it went fullscreen from the mini player
  if (pipWin) { el.classList.toggle('mini', pipWin.innerWidth < 640); setMini(false); return; }   // in its picture-in-picture window: small looks like the mini player
  const slot = currentSlot();
  let docked = false;
  if (slot) {
    const b = slot.getBoundingClientRect();
    const floor = $('#wsBody').getBoundingClientRect().top;
    if (b.width > 60 && b.height > 40 && b.top >= floor - 2 && b.top < innerHeight - 60) {
      docked = true;
      Object.assign(el.style, { left: b.left + 'px', top: b.top + 'px', width: b.width + 'px', height: b.height + 'px' });
    }
  }
  el.classList.toggle('mini', !docked);
  if (!docked) {
    const w = Math.min(390, innerWidth - 24);
    const h = Math.round((w * 9) / 16);
    Object.assign(el.style, { left: innerWidth - w - 18 + 'px', top: innerHeight - h - 18 + 'px', width: w + 'px', height: h + 'px' });
  }
  setMini(!docked, Math.round(innerHeight - el.getBoundingClientRect().top));
}
let layoutFrame = 0;
const schedLayout = () => { cancelAnimationFrame(layoutFrame); layoutFrame = requestAnimationFrame(layoutPlayer); };
window.addEventListener('resize', schedLayout);
document.addEventListener('scroll', schedLayout, true);
const layoutObserver = new ResizeObserver(schedLayout);
['#views', '#liveSlot', '#liveMain', '#wsLive', '#wsDetail'].forEach((s) => layoutObserver.observe($(s)));  // the player follows its slot when it resizes

function playerTitle(c) {
  if (c.catchup) return `${c.name} · ${c.catchup.title}`;
  if (c.kind === 'episode') return `${c.seriesName || ''} · S${String(c.season || 1).padStart(2, '0')}E${String(c.num || 0).padStart(2, '0')}`;
  return c.name;
}
function updatePlayerChrome() {
  const c = state.current;
  const open = mirrorOpen();
  $('#pMirror').classList.toggle('on', open);
  if (!c) { document.title = 'AG Horizon'; return; }
  $('#pMulti').hidden = isVod(c);
  $('#pSubs').hidden = !isVod(c);
  $('#pExpand').classList.toggle('no-open', !!c.catchup);   // a programme from the archive has no page of its own to go to
  $('#pTitle').textContent = playerTitle(c);
  const fav = state.favs.has(c.catchup ? c.catchup.chUid : c.uid) || (c.kind === 'episode' && state.favs.has(c.seriesUid));
  $('#pFav').classList.toggle('on', fav);
  $('#pFav use').setAttribute('href', fav ? '#i-heart-fill' : '#i-heart');
  document.title = playerTitle(c) + ' – AG Horizon';
}
// what the player's heart stands for: an episode's series wherever the app has it, else the episode itself
function playerFavItem(c) {
  if (c.catchup) return liveChannelOf(c);   // the channel, not the programme from its archive
  if (c.kind !== 'episode' || !c.seriesUid) return c;
  if (ws.detail && ws.detail.uid === c.seriesUid) return ws.detail;
  const own = state.cache[`${c.pid}:series`], base = state.cache[c.pid];
  const list = (own && own.channels) || (base && base.series) || [];
  return cardIndex.get(c.seriesUid) || list.find((s) => s.uid === c.seriesUid) || state.favdata[c.seriesUid] || c;
}
function uiMirrorChanged() { updatePlayerChrome(); }
function uiCaps() { if (ui.route === 'settings' || ui.route === 'toprated') renderRoute(ui.route); }

$('#pFav').addEventListener('click', () => { const c = state.current; if (c) toggleFavItem(playerFavItem(c)); });
$('#pMirror').addEventListener('click', (e) => mirrorButton(e.currentTarget));
$('#pPip').addEventListener('click', togglePip);
$('#pFull').addEventListener('click', toggleFullscreen);
$('#pMulti').addEventListener('click', () => { const c = state.current; if (!c || isVod(c)) return; stopPlayback(); mvAdd(c, { open: true }); });
$('#pExpand').addEventListener('click', () => {
  if (!state.current) return;
  if (pipWin) {   // from the picture-in-picture window: back into the app, which comes to the front
    closePip();
    window.tunerDesktop.focusWindow();
  }
  if (!state.current.catchup) openItem(state.current);
});
$('#pClose').addEventListener('click', stopPlayback);

/* ─────────────────────────────── opening items ─────────────────────────────── */
async function openItem(it) {
  if (!it) return;
  if (it.dlCard) return dlOpen(it);   // Downloads page: also works offline
  const mode = modeOf(it);
  const inPlace = ui.route === 'ws' && ws.pid === it.pid && ws.mode === mode && !ws.loading;
  const wanted = it.kind === 'episode' ? it.seriesUid : it.uid;
  if (!inPlace && !playlistById(it.pid)) { toast('That playlist was removed.', 'err'); return; }
  // something of it is downloaded: its saved page opens at once instead of waiting for the catalogue
  let real = !inPlace && mode !== 'live' ? await dlOpen({ uid: wanted }) : null;
  if (!real) {
    if (!inPlace) await openWorkspace(it.pid, mode);
    real = ws.items.find((i) => i.uid === wanted) || ws.all.find((i) => i.uid === wanted);   // history, favourites: also from a hidden category
  }
  if (!real) { toast('That title is not in the playlist any more.', 'err'); return; }

  if (mode === 'live') {
    ws.lv = 'channels';
    ws.q = ''; $('#topInput').value = '';
    // show the channel in a list next to the player: keep the category if it contains the channel, else use its own group
    const inCat = ws.cat === '*fav' ? state.favs.has(real.uid) : ws.cat === real.group;
    if (!inCat) ws.cat = real.group;
    ws.lists = true;
    renderWsChrome();
    renderLive();
    playChannel(real);
    setTimeout(() => scrollLiveTo(real.uid), 60);
  } else if (it.kind === 'episode') {
    openDetail(real, { push: inPlace });
    const d = await detailReady(real);
    const ep = allEpisodes((d && d.seasons) || {}).find((e) => e.uid === it.uid);
    if (ep) { state.season[real.uid] = ep.season; playChannel(ep); }
  } else {
    openDetail(real, { push: inPlace });   // from this page's own grid: back comes back to it; from elsewhere, back goes there
  }
}

// one click handler for every poster / tile in the app
document.addEventListener('click', (e) => {
  // a channel button on a card (a live match's channels on the dashboard)
  const chip = e.target.closest('[data-ch-uid]');
  if (chip && cardIndex.has(chip.dataset.chUid)) { openItem(cardIndex.get(chip.dataset.chUid)); return; }
  const card = e.target.closest('.card[data-uid]');
  if (!card) return;
  const it = cardIndex.get(card.dataset.uid);
  if (!it) return;
  if (e.target.closest('[data-fav]')) { toggleFavItem(it); return; }
  if (e.target.closest('[data-multi]')) { mvAdd(it); return; }
  if (e.target.closest('[data-remove]')) { removeRecent(it.uid, card); return; }
  openItem(it);
});
// Enter or the space bar on a card, a row, an episode or a programme: what a click on it does (they are not buttons:
// there are buttons inside some of them). Not on a TV: the remote's OK is handled in tv.js.
const KEY_CLICKS = '.card, .row.ch, .ep[data-act], .g-prog, .g-chan';
document.addEventListener('keydown', (e) => {
  if (TV || (e.key !== 'Enter' && e.key !== ' ') || e.ctrlKey || e.altKey || e.metaKey || !e.target.matches || !e.target.matches(KEY_CLICKS)) return;
  e.preventDefault();
  e.stopImmediatePropagation();   // the space bar here is not play / pause (onAppKeydown)
  e.target.click();
});

// A card's menu (#27): a right-click on a computer, a long press on OK on the TV (tv.js tvContext). Only what fits
// the card: Remove from history only where it is history (the dashboard's "Recently watched" rails and Recently viewed).
function cardMenuItems(it, host) {
  const kind = kindOf(it);
  const items = [];
  if (kind === 'live') {
    items.push({ label: 'Watch', icon: 'i-play', run: () => openItem(it) });
    if (!TV) items.push({ label: 'Add to Multi view', icon: 'i-multi', run: () => mvAdd(it) });
  } else if (kind === 'movie' || kind === 'episode') {
    const p = progressOf(it.uid);
    items.push({ label: p && !p.w && p.t > 10 ? 'Resume' : 'Play', icon: 'i-play', run: () => playItem(it) });
    items.push({ label: 'Details', icon: 'i-info', run: () => openItem(kind === 'episode' ? { ...it, kind: 'series', uid: it.seriesUid } : it) });
    items.push({ label: p && p.w ? 'Mark as not watched' : 'Mark as watched', icon: 'i-check', run: () => {
      if (p && p.w) delete state.progress[it.uid]; else state.progress[it.uid] = { t: 0, d: (p && p.d) || 0, w: 1, ts: Date.now() };
      persistProgress(); renderRoute(ui.route);
    } });
  } else items.push({ label: 'Open', icon: 'i-info', run: () => openItem(it) });
  // new episodes of a series (an episode's: its series'), followed or not (newepisodes.js)
  const sUid = kind === 'series' ? it.uid : kind === 'episode' ? it.seriesUid : '';
  if (sUid && it.pid && !it.dlCard) {
    const on = neFollowing(sUid);
    items.push({ label: on ? 'Stop following new episodes' : 'Follow new episodes', icon: 'i-bell', run: () => {
      neSetFollow(sUid, !on);
      toast(on ? 'You won’t hear about new episodes of this series.' : 'You’ll hear about new episodes of this series.');
      if (!on) { const p = playlistById(it.pid); if (p) newEpScan(p); }
      renderRoute(ui.route);
    } });
  }
  const favIt = kind === 'episode' ? playerFavItem(it) : it;   // an episode's heart is its series'
  const fav = state.favs.has(favIt.uid);
  items.push({ label: fav ? 'Remove from favorites' : 'Add to favorites', icon: fav ? 'i-heart-fill' : 'i-heart', run: () => toggleFavItem(favIt) });
  if (host && host.closest('#v-recent, [data-history]')) items.push({ sep: true }, { label: 'Remove from history', icon: 'i-x', danger: true, run: () => removeRecent(it.uid, host) });
  return items;
}
// Play a film or an episode from a card: an episode plays when opened; a film opens its page, then plays
async function playItem(it) {
  if (it.kind === 'episode') return openItem(it);
  await openItem(it);
  if (ws.detail && ws.detail.uid === it.uid) { $('#wsDetail').scrollTop = 0; playChannel(withBestUrl(ws.detail)); }   // the picture in view, as the page's Play
}
// On a touch screen the menu is a long press. The finger letting go of it opens nothing and doesn't close the menu,
// and the browser's own long-press menu (where a phone has one, as a contextmenu event) doesn't show a second one.
let longPress = { held: false, until: 0 };
(() => {
  let timer = 0, start = null;
  const cancel = () => { clearTimeout(timer); start = null; };
  document.addEventListener('pointerdown', (e) => {
    cancel();
    if (e.pointerType !== 'touch') return;
    const card = e.target.closest('.card[data-uid]');
    const it = card && cardIndex.get(card.dataset.uid);
    if (!it || it.dlCard) return;
    start = { x: e.clientX, y: e.clientY };
    timer = setTimeout(() => {
      start = null;
      if (!card.isConnected) return;
      longPress.held = true;
      showMenu(card, cardMenuItems(it, card), { x: e.clientX, y: e.clientY });
    }, 480);
  }, true);
  document.addEventListener('pointermove', (e) => { if (start && Math.hypot(e.clientX - start.x, e.clientY - start.y) > 10) cancel(); }, true);
  document.addEventListener('pointerup', () => { clearTimeout(timer); start = null; }, true);
  document.addEventListener('pointercancel', cancel, true);
  document.addEventListener('scroll', cancel, true);
  // no mousedown (it closes the menu) and no click (it opens the card) from the finger letting go. iOS can also take
  // the touch over (text selection): then it ends in a cancel, and what it sends after that is ignored as well.
  const released = () => { longPress = { held: false, until: Date.now() + 600 }; };
  document.addEventListener('touchend', (e) => {
    if (!longPress.held || e.touches.length) return;
    released();
    if (e.cancelable) e.preventDefault();
  }, { capture: true, passive: false });
  document.addEventListener('touchcancel', () => { if (longPress.held) released(); }, true);
  document.addEventListener('pointercancel', () => { if (longPress.held) released(); }, true);
  document.addEventListener('click', (e) => {
    if (Date.now() > longPress.until || e.target.closest('#menu')) return;
    longPress.until = 0;
    e.preventDefault(); e.stopPropagation();
  }, true);
})();
document.addEventListener('contextmenu', (e) => {
  if (longPress.held || Date.now() < longPress.until) { e.preventDefault(); return; }
  const card = e.target.closest('.card[data-uid]');
  const it = card && cardIndex.get(card.dataset.uid);
  if (!it || it.dlCard) return;   // the Downloads page has its own buttons
  e.preventDefault();
  showMenu(card, cardMenuItems(it, card), { x: e.clientX, y: e.clientY });
});
document.addEventListener('error', logoFailed, true);

/* ─────────────────────────────── page building blocks ─────────────────────────────── */
const pageHead = (title, sub, actions = '') => `<div class="page-head"><div><h2>${esc(title)}</h2>${sub ? `<p class="muted">${sub}</p>` : ''}</div><div class="grow"></div>${actions}</div>`;
const emptyState = (icon, title, text, action = '') => `<div class="empty-state"><svg class="ic xl"><use href="#${icon}"/></svg><h3>${esc(title)}</h3><p>${text}</p>${action}</div>`;
const addBtn = '<button class="btn" data-act="add-pl"><svg class="ic"><use href="#i-plus"/></svg>Add playlist</button>';
function rail(title, items, { route, tagFn, subFn } = {}) {
  if (!items.length) return '';
  return `<section class="rail"><div class="rail-head"><h2>${esc(title)}</h2>${route ? `<button class="link" data-act="goto" data-route="${route}">See all</button>` : ''}</div>
    <div class="rail-row">${items.map((it) => cardHtml(it, { tag: tagFn && tagFn(it), sub: subFn && subFn(it) })).join('')}</div></section>`;
}

/* ─────────────────────────────────── dashboard ─────────────────────────────────── */
const hero = { i: 0, items: [], at: 0, timer: 0, settled: false };   // at: when the slide last changed   // settled: the first real hero has been shown
const hasImg = (it) => it.logo && /^https?:\/\//i.test(it.logo);
// A playlist's channel by uid, from an index built once per list (not a search through tens of thousands per card)
const chanIndex = new WeakMap();
function chanByUid(pid, uid) {
  const base = state.cache[pid];
  if (!base) return null;
  let m = chanIndex.get(base.channels);
  if (!m) { m = new Map(); for (const c of base.channels) m.set(c.uid, c); chanIndex.set(base.channels, m); }
  return m.get(uid) || null;
}
function chanCard(it) {
  cardIndex.set(it.uid, it);
  // favourites / history only keep a light snapshot: look up the full channel so the guide can be matched
  const full = chanByUid(it.pid, it.uid) || it;
  const { now } = nowNext(full);
  const pct = now ? Math.max(0, Math.min(100, ((Date.now() - now[0]) / (now[1] - now[0])) * 100)) : 0;
  return `<div class="chan-card card" data-uid="${esc(it.uid)}" tabindex="0" role="button"><div class="logo">${logoHtml(it)}</div>
    <b title="${esc(it.name)}">${esc(it.name)}</b><small>${esc(now ? now[2] || 'On air' : it.group || '')}</small>
    <div class="cc-live"><span class="live-badge"><i></i>LIVE</span><div class="bar"><i style="width:${pct.toFixed(0)}%"></i></div>${now ? `<span>${fmtTime(now[0])} – ${fmtTime(now[1])}</span>` : ''}</div></div>`;
}
const RAIL_MAX = 20;
// list: everything that belongs in the rail; it shows the first RAIL_MAX, and "See all" only when there are more
// sec: the section of that page "See all" scrolls to
// More than RAIL_MAX: the last card in the row is "Show all" (that page), not a link in the heading
function dashRail(title, list, toHtml, route, sec = '') {
  if (!list.length) return '';
  const more = route && list.length > RAIL_MAX;
  const live = list[0] && kindOf(list[0]) === 'live';
  const all = more ? `<button class="card more-card${live ? ' chan-card' : ' poster-card'}" data-act="goto" data-route="${route}"${sec ? ` data-sec="${sec}"` : ''} aria-label="Show all: ${esc(title)}">
    <span class="mc-in"><svg class="ic"><use href="#i-chev-right"/></svg><b>Show all</b></span></button>` : '';
  return `<section class="rail"${sec.startsWith('recent-') ? ' data-history' : ''}><div class="rail-head"><h2>${esc(title)}</h2><span class="pill">${list.length}</span></div><div class="rail-row">${list.slice(0, more ? RAIL_MAX - 1 : RAIL_MAX).map(toHtml).join('')}${all}</div></section>`;
}
// TMDB's trending titles: asked once per session and again when 6 hours old (the server keeps them that long).
// null until they arrive, or when this build has no TMDB key: the dashboard then shows "Recently added".
const trend = { data: null, at: 0, done: false };   // done: the first answer came (or failed)
function trendRefresh() {
  if (Date.now() - trend.at < 6 * 3600e3) return;
  trend.at = Date.now();
  fetch('/api/trending').then((r) => (r.ok ? r.json() : null)).catch(() => null).then((j) => {
    if (j) trend.data = j;
    else if (trend.done) return;   // a later refresh failed: keep what's shown
    trend.done = true;
    if (ui.route === 'dashboard') renderDashboard();
  });
}
// each playlist's movies or series, the one used last first (a title in several playlists opens from that one)
function catalogues(mode) {
  const last = LS.get('tuner.lastPid', '');
  return [...state.playlists].sort((a, b) => (b.id === last) - (a.id === last)).map((p) => {
    const own = state.cache[`${p.id}:${mode}`], base = state.cache[p.id];
    const list = own ? own.channels : base && p.type !== 'xtream' ? base[mode === 'movie' ? 'movies' : 'series'] : null;
    return list && shownOnly(list);
  }).filter(Boolean);
}
// trending movies and series that are in the playlists and whose length checks out (below), alternating, most popular first
function trendingItems() {
  if (!trend.data) return [];
  const m = matchTrending(trend.data.movie, catalogues('movie')), t = matchTrending(trend.data.tv, catalogues('series'));
  const all = [];
  for (let i = 0; i < Math.max(m.length, t.length); i++) all.push(...[m[i], t[i]].filter(Boolean));
  trendVerify(all);
  return all.filter((x) => trendOk[trendKeyOf(x)] === true);
}

// A provider file much shorter or longer than the title on TMDB (a trailer, part of a cinema recording) isn't the real
// thing, so Trending leaves it out. A length that's unknown on either side passes. Movies: the provider gives the length
// only in a title's details (~200 ms each, 3 at a time); series: per episode, in the list. Each title is checked once:
// the verdicts are kept in tuner.trendOk, so Trending shows at once on the next start.
const TREND_OK = 'tuner.trendOk';
const trendOk = LS.get(TREND_OK, {});   // "<uid>|<tmdb id>" -> true (shown) | false (left out)
const trendKeyOf = ({ it, t }) => `${it.uid}|${t.id}`;
const trendTried = new Set();   // asked this session: a title the provider can't answer for isn't asked again until the next start
let trendChecking = false;
function trendVerify(all) {
  const todo = all.filter((x) => !(trendKeyOf(x) in trendOk) && !trendTried.has(trendKeyOf(x)));
  if (trendChecking || !todo.length) return;
  trendChecking = true;
  todo.forEach((x) => trendTried.add(trendKeyOf(x)));
  const one = async ({ it, t }) => {
    const tm = await tmdbGet(it.kind === 'series' ? 'tv' : 'movie', t.id);
    if (!tm || !tm.runtime) return true;
    if (it.kind === 'series') return lengthsMatch(it.runtime, tm.runtime);
    await loadDetail(it);
    const d = state.detail[it.uid];
    return d && !d.loading && !d.error ? lengthsMatch(runtimeSecs(d.info || {}) / 60, tm.runtime) : null;   // null: try again next time
  };
  const worker = async () => { for (let x; (x = todo.shift());) { const ok = await one(x).catch(() => null); if (ok !== null) trendOk[trendKeyOf(x)] = ok; } };
  Promise.all([worker(), worker(), worker()]).then(() => {
    const keep = new Set(all.map(trendKeyOf));   // forget titles that are no longer trending
    LS.set(TREND_OK, Object.fromEntries(Object.entries(trendOk).filter(([k]) => keep.has(k))));
    trendChecking = false;
    if (ui.route === 'dashboard') renderDashboard();
  });
}
// The n newest (by added) of some lists, newest first, in one pass: not by sorting tens of thousands of titles.
// Among those added at the same time, the lists' order (as a stable sort gave).
const newestMemo = new Map();   // the last answer for each n and filter: the dashboard asks again on every redraw
function newestOf(lists, n, ok = null) {
  const mk = `${n}|${ok ? ok.name || ok : ''}`, was = newestMemo.get(mk);
  if (was && was.lists.length === lists.length && was.lists.every((l, i) => l === lists[i]) && was.lens.every((x, i) => x === lists[i].length)) return was.top.slice();
  const top = newestScan(lists, n, ok);
  newestMemo.set(mk, { lists: [...lists], lens: lists.map((l) => l.length), top: top.slice() });
  return top;
}
function newestScan(lists, n, ok) {
  const top = [];
  for (const list of lists) for (const it of list) {
    if (ok && !ok(it)) continue;
    const a = it.added || 0;
    if (top.length === n && a <= (top[n - 1].added || 0)) continue;
    let i = top.length;
    while (i > 0 && (top[i - 1].added || 0) < a) i--;
    top.splice(i, 0, it);
    if (top.length > n) top.pop();
  }
  return top;
}
function heroCandidates(trending) {
  const hot = trending.filter((x) => x.t.backdrop).slice(0, 5).map(({ it, t }) => ({ it, tag: 'Trending', t }));
  if (hot.length) return hot;
  const all = allCachedItems();
  const newest = newestOf([all.movie, all.series], 5, hasImg).map((it) => ({ it, tag: 'Recently added' }));
  if (newest.length) return newest;
  const rec = state.recent.filter((r) => playlistById(r.pid) && r.kind !== 'live' && hasImg(r)).slice(0, 5).map((it) => ({ it, tag: 'Recently watched' }));
  if (rec.length) return rec;
  return Object.values(state.favdata).filter((f) => playlistById(f.pid) && f.kind !== 'live' && hasImg(f)).slice(0, 5).map((it) => ({ it, tag: 'Favorite' }));
}
// The wide backdrop, plot and genre come with a title's details: one request per slide, then cached in state.detail.
function heroInfo(it, t) {
  const d = state.detail[it.uid];
  if (!d && it.xtream) loadDetail(it).then(() => { const c = hero.items[hero.i % hero.items.length]; if (c && c.it.uid === it.uid) renderHero(); });
  const info = (d && d.info) || {};
  return t ? { ...info, backdrop_path: t.backdrop || backdropOf(info), plot: t.overview || info.plot } : info;   // trending: TMDB's picture and plot
}
const cssUrl = (u) => `url("${encodeURI(u)}")`;   // in a style attribute: no quote or bracket can end the url()
function renderHero() {
  const box = $('#heroBox');
  if (!box) return;
  const c = hero.items[hero.i % Math.max(1, hero.items.length)];
  if (!c) { box.innerHTML = ''; return; }
  const { it, tag } = c;
  const pl = playlistById(it.pid);
  const info = heroInfo(it, c.t);
  if (hero.items.length > 1) { const n = hero.items[(hero.i + 1) % hero.items.length]; heroInfo(n.it, n.t); }   // the next slide is ready when it shows
  const bd = backdropOf(info);
  const wide = /^https?:\/\//i.test(bd);
  const poster = info.movie_image || info.cover_big || it.logo;
  const meta = [String(info.releasedate || info.release_date || it.year || '').slice(0, 4), runtimeLabel(info),
    splitNames(info.genre || it.genre).slice(0, 3).join(', '), goodRating(info.rating || it.rating) && '★ ' + goodRating(info.rating || it.rating)].filter(Boolean);
  const plot = info.plot || info.description || it.plot || '';
  // the slide is drawn anew: what had the keyboard's focus in it gets it back (Details, a dot, pause)
  const had = box.contains(document.activeElement) && document.activeElement.dataset;
  const refocus = had ? (had.act === 'hero-go' ? `[data-act="hero-go"][data-k="${had.k}"]` : had.act ? `[data-act="${had.act}"]` : '') : '';
  box.innerHTML = `<div class="hero-img${wide ? '' : ' poster'}" style="background-image:${esc(cssUrl(wide ? bd : poster))}"></div>
    ${wide ? '' : `<div class="hero-poster" style="background-image:${esc(cssUrl(poster))}"></div>`}
    <div class="hero-in"><div class="hero-eyebrow">${esc(KIND_LABEL[kindOf(it)] || 'Movie')} · ${esc(tag)}${pl ? ' · ' + esc(pl.name) : ''}</div>
      <h1>${esc((c.t && c.t.title) || it.name)}</h1>
      ${meta.length ? `<div class="hero-meta">${meta.map((m) => `<span>${esc(m)}</span>`).join('')}</div>` : ''}
      ${plot ? `<p class="hero-plot">${esc(plot)}</p>` : ''}
      <div class="hero-act"><button class="btn white" data-act="hero-open"><svg class="ic"><use href="#i-info"/></svg>Details</button>
        ${hero.items.length > 1 ? `<div class="hero-dots">${TV ? '' : `<button class="hero-pause" data-act="hero-pause" aria-label="${heroStill() ? 'Play the slideshow' : 'Pause the slideshow'}" title="${heroStill() ? 'Play the slideshow' : 'Pause the slideshow'}"><svg class="ic fill"><use href="#${heroStill() ? 'i-play' : 'i-pause'}"/></svg></button>`}${hero.items.map((_, k) => {
          const on = k === hero.i % hero.items.length ? ' class="on"' : '';
          // on a TV only to show where you are: not buttons, so the remote's focus can't land on them
          return TV ? `<span${on}></span>` : `<button data-act="hero-go" data-k="${k}"${on} aria-label="Show ${k + 1} of ${hero.items.length}"${on ? ' aria-current="true"' : ''}></button>`;
        }).join('')}</div>` : ''}</div></div>`;
  if (refocus) { const el = box.querySelector(refocus); if (el) el.focus({ preventScroll: true }); }
}
// The slideshow stands still when paused by hand, or when the system asks for less motion
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const heroStill = () => (hero.paused == null ? reducedMotion.matches : hero.paused);   // paused: true, false, or not chosen
// The dashboard's rows, in the order and with the ones shown that Settings › Dashboard sets: [{ id, on }]. A row this
// version adds (and the list knows nothing of) goes in at its usual place, on.
const DASH_ROWS = [
  ['favorites', 'Live now on your favorites', 'Your favorite channels.'],
  ['fav-vod', 'Your favorite series and movies', ''],
  ['continue', 'Continue watching', 'Movies and episodes you started and haven’t finished, the next episode of the series you watch, and series you follow that got new episodes.'],
  ['football', 'Live football', 'Your teams’ matches while they are on, one card per match with the channels showing it. Only shows during a match.'],
  ['recent-live', 'Recently watched live TV', ''],
  ['recent-series', 'Recently watched series', ''],
  ['recent-movies', 'Recently watched movies', ''],
  ['trending', 'Trending this week', 'Or Recently added, when Trending isn’t available.'],
];
function dashRows() {
  const saved = LS.get('tuner.dashRows', []).filter((r) => DASH_ROWS.some(([id]) => id === r.id));
  const out = [...saved];
  DASH_ROWS.forEach(([id], i) => {
    if (out.some((r) => r.id === id)) return;
    // after the row that comes before it by default
    const prev = i ? out.findIndex((r) => r.id === DASH_ROWS[i - 1][0]) : -1;
    out.splice(prev + 1, 0, { id, on: true });
  });
  return out;
}
const dashOn = (id) => dashRows().some((r) => r.id === id && r.on);
// Auto sort (Settings › Dashboard, on unless switched off): your favorites first (channels, then series and movies),
// live football, then the Recently watched rows with the kind you watched last first, then Trending. Off: the order
// set with the arrows.
const dashAuto = () => LS.get('tuner.dashAuto', true) !== false;
const DASH_RECENT = { live: 'recent-live', episode: 'recent-series', series: 'recent-series', movie: 'recent-movies' };
function dashOrder() {
  const rows = dashRows();
  if (!dashAuto()) return rows;
  const first = ['favorites', 'fav-vod', 'football', 'continue'];
  const last = new Map();   // recent row -> how long ago it was watched (its place in the history, newest first)
  state.recent.forEach((r, i) => { const id = DASH_RECENT[r.kind]; if (id && !last.has(id) && playlistById(r.pid)) last.set(id, i); });
  const rank = (r) => {
    const f = first.indexOf(r.id);
    if (f >= 0) return f;
    if (last.has(r.id)) return 10 + last.get(r.id);
    return r.id === 'trending' ? 1e6 : 1e5 + DASH_ROWS.findIndex(([id]) => id === r.id);
  };
  return [...rows].sort((a, b) => rank(a) - rank(b));
}

// The hero's movies and series come from the playlist used last, loaded when the app starts (boot.js). A playlist
// added since (or one whose lists didn't load then) gets them here, once per session, with the hero's spinner meanwhile.
const heroLists = { asked: new Set(), busy: false };
function heroListsLoad() {
  if (state.heroWait || heroLists.busy) return heroLists.busy;   // at start, boot.js is loading them
  const p = playlistById(LS.get('tuner.lastPid', '')) || state.playlists[0];
  if (!p || heroLists.asked.has(p.id) || (state.cache[`${p.id}:movie`] && state.cache[`${p.id}:series`])) return false;
  heroLists.asked.add(p.id);
  heroLists.busy = true;
  Promise.all(['movie', 'series'].map((m) => loadItems(p, m).catch(() => {}))).then(() => {
    heroLists.busy = false;
    if (ui.route === 'dashboard') renderDashboard();
  });
  return true;
}

let dashDrawn = 0;
// a redraw soon: several lists arriving at once make one redraw, not one each
function renderDashboardSoon() {
  const at = dashDrawn;
  requestAnimationFrame(() => { if (dashDrawn === at && ui.route === 'dashboard') renderDashboard(); });
}
function renderDashboard() {
  dashDrawn++;
  const el = $('#v-dashboard');
  clearInterval(hero.timer);
  if (!state.playlists.length) {
    // already using it elsewhere: sync brings the history, progress and favorites (never playlists or logins)
    const more = '<p class="es-more">Using AG Horizon on another device? <button class="link set-open" data-set-open="Sync">Set up sync</button> to bring your history, progress and favorites here. Playlists and logins aren’t synced: add the same playlist here too.</p>';
    el.innerHTML = `<div class="page">${emptyState('i-logo', 'Welcome to AG Horizon', 'Add an Xtream Codes login or an M3U playlist to start watching live TV, movies and series.', addBtn + more)}</div>`;
    return;
  }
  trendRefresh();
  const trending = trendingItems();
  hero.items = heroCandidates(trending);
  if (hero.i >= hero.items.length) hero.i = 0;
  // At start the hero waits (a placeholder of the same size) until it knows what to show: the movies and series, and
  // Trending with its length check. Otherwise a fallback, like the film watched last, flashes first. Only the first time.
  // At most 6 s: a provider or TMDB that hangs doesn't keep the spinner.
  if (!hero.deadline) { hero.deadline = Date.now() + 6000; setTimeout(() => { if (!hero.settled && ui.route === 'dashboard') renderDashboard(); }, 6100); }
  const listsBusy = heroListsLoad();
  const heroWait = (!hero.settled && Date.now() < hero.deadline && (state.heroWait || !trend.done || trendChecking)) || (listsBusy && !hero.items.length);
  if (!heroWait && !listsBusy) hero.settled = true;
  const mine = (list) => list.filter((r) => playlistById(r.pid));
  const live = (list) => mine(list).filter((r) => r.kind === 'live');
  const favLive = live(Object.values(state.favdata).reverse());
  // favorite series and movies together, the newest favorite first
  const favVod = mine(Object.values(state.favdata)).filter((r) => r.kind === 'series' || r.kind === 'movie').sort((a, b) => (b.ts || 0) - (a.ts || 0));
  const recLive = live(state.recent);
  // one card per show: its latest episode (or the series itself, if only its page was opened)
  const shows = new Set();
  const recSeries = mine(state.recent).filter((r) => (r.kind === 'episode' || r.kind === 'series') && !shows.has(r.seriesUid || r.uid) && shows.add(r.seriesUid || r.uid));
  const recMovies = mine(state.recent).filter((r) => r.kind === 'movie');
  // Continue watching, one card per show, the latest first: a film or an episode started and not finished (with how
  // much is left); the next episode of a show whose last watched one is finished; and a followed series with new
  // episodes, tagged so (newepisodes.js).
  const cont = [];
  const going = new Set();
  const done = (pr) => pr && (pr.w || (pr.d && pr.t / pr.d > 0.95));
  for (const r of mine(state.recent)) {
    const key = r.kind === 'series' ? r.uid : r.seriesUid || r.uid;
    if (going.has(key) || (r.kind !== 'movie' && r.kind !== 'episode' && r.kind !== 'series')) continue;
    const pr = progressOf(r.uid);
    if ((r.kind === 'movie' || r.kind === 'episode') && pr && !pr.w && pr.d && pr.t >= 30 && !done(pr)) {
      going.add(key);
      cont.push({ at: r.ts || 0, it: r, left: Math.max(1, Math.round((pr.d - pr.t) / 60)) });
      continue;
    }
    if (r.kind === 'movie') continue;
    const fresh = newCount(key);
    const next = r.kind === 'episode' && done(pr) ? neNext(r) : null;
    const nextIt = next && { pid: r.pid, uid: `${r.pid}:e${next[0]}`, id: next[0], kind: 'episode', name: next[3] || r.name, logo: '', seriesUid: r.seriesUid,
      seriesName: r.seriesName, seriesLogo: r.seriesLogo, season: next[1], num: next[2] };
    if (nextIt && done(progressOf(nextIt.uid))) continue;   // watched further on another way: its own entry decides
    if (!nextIt && !fresh) continue;
    going.add(key);
    const rec = newEps[key];
    cont.push({ at: Math.max(r.ts || 0, fresh ? rec.at : 0), it: nextIt || rec.s || r, next: !!nextIt, fresh });
  }
  // followed series with new episodes not in the history (a favorite not watched here)
  for (const [uid, rec] of Object.entries(newEps)) {
    if (going.has(uid) || !newCount(uid) || !playlistById(rec.s.pid)) continue;
    going.add(uid);
    cont.push({ at: rec.at, it: rec.s, fresh: newCount(uid) });
  }
  cont.sort((a, b) => b.at - a.at);
  const contCard = (c) => {
    const r = c.it;
    const ep = r.kind === 'episode' ? `S${String(r.season || 1).padStart(2, '0')}E${String(r.num || 0).padStart(2, '0')}` : '';
    const o = { tag: '', fresh: c.fresh || 0 };
    if (c.left) return cardHtml(r, { ...o, sub: `${ep ? `${ep} · ` : ''}${c.left} min left` });
    if (c.next) return cardHtml(r, { ...o, sub: `Next: ${ep}` });
    const f = newEps[r.uid].fresh;
    return cardHtml(r, { ...o, sub: f.length === 1 ? `New: ${epCode(f[0])}` : `${f.length} new episodes` });
  };
  const added = newestOf([allCachedItems().movie], RAIL_MAX);
  const card = (s) => cardHtml(s, { tag: '' });
  const rows = {
    favorites: () => dashRail('Live now on your favorites', favLive, chanCard, 'favorites'),
    'fav-vod': () => dashRail('Your favorite series and movies', favVod, card, 'favorites'),
    continue: () => dashRail('Continue watching', cont, contCard),
    // filled in afterwards, when the guide has been searched (football.js): it never holds the dashboard up
    football: () => `<div id="dashFb">${typeof fbDashHtml === 'function' ? fbDashHtml() : ''}</div>`,
    'recent-live': () => dashRail('Recently watched live TV', recLive, chanCard, 'recent', 'recent-live'),
    'recent-series': () => dashRail('Recently watched series', recSeries, card, 'recent', 'recent-series'),
    'recent-movies': () => dashRail('Recently watched movies', recMovies, card, 'recent', 'recent-movies'),
    trending: () => (trending.length >= 5 ? dashRail('Trending this week', trending.map((x) => x.it), (s) => cardHtml(s))   // too few found: the newest instead
      : dashRail('Recently added', added, (s) => cardHtml(s))),
  };
  const body = dashOrder().filter((r) => r.on).map((r) => rows[r.id]()).join('');
  el.innerHTML = `<div class="dash">
    ${heroWait ? '<div class="hero hero-wait" aria-label="Loading"><div class="spinner"></div></div>'   // same height, so the rails don't jump when it arrives
    : hero.items.length ? '<div class="hero" id="heroBox"></div>'
    : '<div style="height:26px"></div>'}
    ${body.replace(/<div id="dashFb"><\/div>/, '') ? body : '<div id="dashFb"></div><div class="hint-card">Nothing watched yet – open a playlist from the menu above and pick something. Your favorite channels and what you watch appear here.</div>'}
  </div>`;
  if (!heroFit.done) requestAnimationFrame(heroFit);   // the first time it shows (then on a change of size)
  renderHero();
  // the next slide every 8 s: not while the pointer is over the hero (it waits until it leaves), and 8 s after a
  // slide picked by hand
  hero.at = Date.now();
  if (hero.items.length > 1) hero.timer = setInterval(() => {
    if (ui.route !== 'dashboard') { clearInterval(hero.timer); return; }
    const box = $('#heroBox');
    // not while the pointer is over it, nor while the keyboard's focus is in it (on a computer: a TV's remote starts there)
    if (box && (box.matches(':hover') || (!TV && box.contains(document.activeElement)))) { hero.at = Date.now(); return; }
    if (heroStill()) { hero.at = Date.now(); return; }
    if (Date.now() - hero.at < 8000) return;
    hero.i = (hero.i + 1) % hero.items.length;
    hero.at = Date.now();
    renderHero();
  }, 1000);
}

/* ─────────────────────────────────── playlists ─────────────────────────────────── */
const typeLabel = (p) => (p.type === 'xtream' ? 'Xtream' : p.type === 'file' ? 'M3U file' : 'M3U');
/* ── Playlists page (all saved playlists) ── */
const src = { type: 'all', status: 'any', sort: LS.get('tuner.srcSort', 'added-desc'), q: '' };
const SRC_SORTS = [['added-desc', 'Date added (Newest first)'], ['added-asc', 'Date added (Oldest first)'], ['updated', 'Recently updated'], ['name', 'Name (A–Z)']];
const statusOf = (p) => state.status[p.id] || 'unknown';
const srcKind = (p) => (p.type === 'xtream' ? 'xtream' : 'm3u');
const fmtShortDate = (ts) => new Date(ts).toLocaleDateString([], { month: 'short', day: 'numeric' });
const fmtStamp = (ts) => new Date(ts).toLocaleString([], { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: clock24() ? 'h23' : 'h12' });
function srcMeta(p) {
  const parts = [typeLabel(p)];
  if (p.added) parts.push('added ' + fmtShortDate(p.added));
  parts.push(p.updated ? 'updated ' + fmtStamp(p.updated) : 'not updated yet');
  let extra = '';
  if (p.type === 'xtream') extra = ` · <code>${esc(normServer(p.server))}</code> · <code>${esc(p.username)}</code>`;
  else if (p.type === 'm3u') extra = ` · <code>${esc(p.url)}</code>`;
  else extra = ` · <code>${esc(p.fileName || 'local file')}</code>`;
  return esc(parts.join(' · ')) + extra;
}
const srcIcon = (p, cls = '') => `<span class="src-ico ${cls}"><svg class="ic"><use href="#${p.type === 'xtream' ? 'i-cloud' : p.type === 'file' ? 'i-file' : 'i-list'}"/></svg><i class="dot ${statusOf(p)}" title="${{ ok: 'Responding', down: 'Not responding', checking: 'Checking…', unknown: 'Not checked yet' }[statusOf(p)]}"></i></span>`;
function srcVisible() {
  const q = src.q.trim().toLowerCase();
  const list = state.playlists.filter((p) =>
    (src.type === 'all' || srcKind(p) === src.type)
    && (src.status === 'any' || (src.status === 'ok' ? statusOf(p) === 'ok' : statusOf(p) === 'down'))
    && (!q || `${p.name} ${p.server || ''} ${p.url || ''} ${p.username || ''}`.toLowerCase().includes(q)));
  const by = { 'added-desc': (a, b) => (b.added || 0) - (a.added || 0), 'added-asc': (a, b) => (a.added || 0) - (b.added || 0), updated: (a, b) => (b.updated || 0) - (a.updated || 0), name: (a, b) => a.name.localeCompare(b.name) }[src.sort];
  return list.sort(by);
}
function renderPlaylists() {
  const el = $('#v-playlists');
  const all = state.playlists;
  if (!all.length) { el.innerHTML = `<div class="page">${emptyState('i-list', 'No playlists yet', 'Add your Xtream Codes login or an M3U link or file.', addBtn)}</div>`; return; }
  const n = (f) => all.filter(f).length;
  // a few playlists: just the list (filters by type and status help from 4 on; one left on would hide rows here)
  const few = all.length <= 3;
  if (few) { src.type = 'all'; src.status = 'any'; }
  const down = n((p) => statusOf(p) === 'down');
  const filt = (grp, val, label, count, extra = '') => `<button class="src-f${src[grp] === val ? ' on' : ''}" data-act="src-${grp}" data-val="${val}">${extra}<span>${label}</span><em>${count}</em></button>`;
  const dot = (c) => `<i class="dot ${c}"></i>`;
  const list = srcVisible();
  const cur = curPid();
  const sortLabel = (SRC_SORTS.find(([k]) => k === src.sort) || SRC_SORTS[0])[1];
  const title = few ? 'Playlists' : { all: 'All playlists', xtream: 'Xtream playlists', m3u: 'M3U playlists' }[src.type];
  el.innerHTML = `<div class="src-page${few ? ' few' : ''}">
    ${few ? '' : `<aside class="src-side">
      <div class="src-title"><div><h2>Playlists</h2><small>${all.length} playlist${all.length === 1 ? '' : 's'}</small></div><button class="icon-btn" data-act="add-pl" title="Add playlist" aria-label="Add playlist"><svg class="ic"><use href="#i-plus"/></svg></button></div>
      <h4>Type</h4>
      ${filt('type', 'all', 'All', all.length, '<svg class="ic"><use href="#i-layers"/></svg>')}
      ${filt('type', 'm3u', 'M3U (local, url, text)', n((p) => srcKind(p) === 'm3u'), '<svg class="ic"><use href="#i-list"/></svg>')}
      ${filt('type', 'xtream', 'Xtream', n((p) => srcKind(p) === 'xtream'), '<svg class="ic cloud"><use href="#i-cloud"/></svg>')}
      <h4>Status</h4>
      ${filt('status', 'any', 'Any', all.length, dot('unknown'))}
      ${filt('status', 'ok', 'Responding', n((p) => statusOf(p) === 'ok'), dot('ok'))}
      ${filt('status', 'down', 'Not responding', down, dot('down'))}
    </aside>`}
    <section class="src-main">
      <div class="src-head"><h1>${title}<small>${list.length}</small></h1><span class="grow"></span>
        ${few && !down ? '' : `<button class="pill-btn" data-act="src-cleanup"><svg class="ic"><use href="#i-broom"/></svg>Remove playlists that don't respond…</button>`}
        ${few && all.length < 2 ? '' : `<button class="pill-btn" data-act="src-sort"><svg class="ic"><use href="#i-sort"/></svg>${esc(sortLabel)}<svg class="ic chev"><use href="#i-chev-down"/></svg></button>`}
        ${few ? '<button class="btn" data-act="add-pl"><svg class="ic"><use href="#i-plus"/></svg>Add playlist</button>' : ''}
      </div>
      <div class="src-list">${list.length ? list.map((p) => `<div class="src-row${p.id === cur ? ' on' : ''}" data-pid="${esc(p.id)}" tabindex="0" role="group" aria-label="${esc(p.name)}">
        ${srcIcon(p)}
        <div class="src-info"><b>${esc(p.name)}</b><small>${srcMeta(p)}</small></div>
        <div class="src-act">
          <button class="icon-btn" data-act="pl-refresh" title="Reload" aria-label="Reload"><svg class="ic"><use href="#i-refresh"/></svg></button>
          <button class="icon-btn" data-act="pl-edit" title="Edit" aria-label="Edit"><svg class="ic"><use href="#i-edit"/></svg></button>
          <button class="icon-btn" data-act="pl-more" title="More" aria-label="More"><svg class="ic"><use href="#i-more"/></svg></button>
        </div></div>`).join('') : '<div class="empty">No playlists match these filters.</div>'}</div>
    </section></div>`;
}
function playlistMenu(p, anchor) {
  showMenu(anchor, [
    { label: 'Open', run: () => openWorkspace(p.id, 'live') },
    { label: 'Reload', run: () => refreshPlaylist(p.id) },
    { label: 'Edit…', run: () => openPlaylistDialog(p) },
    { label: 'Delete…', run: () => deletePlaylist(p.id) },
  ]);
}
async function cleanupSources() {
  const dead = state.playlists.filter((p) => statusOf(p) === 'down');
  if (!dead.length) { toast(state.playlists.some((p) => statusOf(p) === 'unknown' || statusOf(p) === 'checking') ? 'Still checking the playlists – try again in a moment.' : 'All playlists are responding.'); return; }
  if (!await askConfirm({ title: `Delete ${dead.length} playlist${dead.length === 1 ? '' : 's'} that didn’t respond?`, list: dead.map((p) => p.name), ok: 'Delete', danger: true })) return;
  for (const p of dead) deletePlaylist(p.id, true);
  toast(`Removed ${dead.length} playlist${dead.length === 1 ? '' : 's'}`);
}

/* ── "My playlists" quick switcher ── */
const sw = { hl: 0, items: [] };
function swRender() {
  const q = $('#swInput').value.trim().toLowerCase();
  sw.items = state.playlists.filter((p) => !q || p.name.toLowerCase().includes(q));
  sw.hl = Math.max(0, Math.min(sw.hl, sw.items.length - 1));
  const cur = curPid();
  $('#swCount').textContent = state.playlists.length;
  $('#swList').innerHTML = sw.items.length ? sw.items.map((p, i) => `<div class="sw-row${i === sw.hl ? ' hl' : ''}" data-i="${i}" role="option">
      ${srcIcon(p, 'sm')}<div class="info"><b>${esc(p.name)}</b><small>${esc(typeLabel(p))}${p.updated ? ' · updated ' + esc(fmtStamp(p.updated)) : ''}</small></div>
      ${p.id === cur ? '<svg class="ic ok-check"><use href="#i-check-plain"/></svg>' : ''}<button class="icon-btn sm" data-more aria-label="More"><svg class="ic"><use href="#i-more"/></svg></button></div>`).join('')
    : '<div class="empty">No playlists found</div>';
  const on = $('#swList .hl'); if (on) on.scrollIntoView({ block: 'nearest' });
}
function openSwitcher() {
  const d = $('#switchDlg');
  if (d.open) return;
  $('#swInput').value = '';
  const cur = curPid();
  sw.hl = Math.max(0, state.playlists.findIndex((p) => p.id === cur));
  swRender();
  d.showModal();
  $('#swInput').focus();
}
function swPick(i) {
  const p = sw.items[i];
  $('#switchDlg').close();
  if (p) openWorkspace(p.id, ui.route === 'ws' && ws.pid === p.id ? ws.mode : 'live');
}
$('#swInput').addEventListener('input', () => { sw.hl = 0; swRender(); });
$('#swInput').addEventListener('keydown', (e) => {
  if (e.key === 'ArrowDown') { e.preventDefault(); sw.hl = Math.min(sw.items.length - 1, sw.hl + 1); swRender(); }
  else if (e.key === 'ArrowUp') { e.preventDefault(); sw.hl = Math.max(0, sw.hl - 1); swRender(); }
  else if (e.key === 'Enter') { e.preventDefault(); swPick(sw.hl); }
});
$('#swList').addEventListener('mousemove', (e) => { const r = e.target.closest('.sw-row'); if (r && +r.dataset.i !== sw.hl) { sw.hl = +r.dataset.i; $$('#swList .sw-row').forEach((x, k) => x.classList.toggle('hl', k === sw.hl)); } });
$('#swList').addEventListener('click', (e) => {
  const r = e.target.closest('.sw-row');
  if (!r) return;
  const p = sw.items[+r.dataset.i];
  if (e.target.closest('[data-more]')) {
    // Keep the switcher open; the Edit/Account/Remove dialogs stack on top of it.
    showMenu(e.target.closest('[data-more]'), [
      { label: 'Refresh playlist', icon: 'i-refresh', run: () => refreshPlaylist(p.id) },
      { label: 'Edit playlist', icon: 'i-edit', run: () => openPlaylistDialog(p) },
      ...(p.type === 'xtream' ? [{ label: 'Account info', icon: 'i-user', run: () => openAccountInfo(p) }] : []),
      { sep: true },
      { label: 'Remove playlist', icon: 'i-trash', danger: true, run: () => deletePlaylist(p.id) },
    ]);
    return;
  }
  swPick(+r.dataset.i);
});
$('#swAdd').addEventListener('click', () => { $('#switchDlg').close(); openPlaylistDialog(); });
$('#swManage').addEventListener('click', () => { $('#switchDlg').close(); go('playlists'); });
$('#swAll').addEventListener('click', () => { $('#switchDlg').close(); go('playlists'); });
$('#switchDlg').addEventListener('mousedown', (e) => { if (e.target === $('#switchDlg')) $('#switchDlg').close(); });
// Esc closes an open row menu first, then the switcher on the next press.
$('#switchDlg').addEventListener('cancel', (e) => { if (!$('#menu').hidden) { e.preventDefault(); $('#menu').hidden = true; } });
$('#switchDlg').addEventListener('close', () => { $('#menu').hidden = true; });

// A list shown from the copy kept from last time came again from the provider, changed (core.js fetchListNow): the
// dashboard shows what is new. An open list stays as it is (redrawn it would jump back to the top); it has the new one
// when it opens next.
// On a TV whose remote has moved on from where the dashboard put it, it isn't redrawn under them (the focus would jump
// back to the start): the new lists show the next time the dashboard opens.
function uiListChanged() {
  if (ui.route === 'dashboard' && !(TV && !tv.auto)) renderDashboard();
}
function uiStatusChanged() {
  updateSwitcher();
  if (ui.route === 'playlists') renderPlaylists();
  if ($('#switchDlg') && $('#switchDlg').open) swRender();
}

/* ──────────────────────────── favorites / recently viewed ──────────────────────────── */
function renderFavorites() {
  const all = Object.values(state.favdata);
  const el = $('#v-favorites');
  if (!all.length) { el.innerHTML = `<div class="page">${pageHead('Favorites')}${emptyState('i-star', 'No favorites yet', 'Tap the ♥ on a channel, movie or series and it will be listed here – from all your playlists.')}</div>`; return; }
  const sec = (title, list) => list.length ? `<section class="sec"><h3>${title} <span class="muted">${list.length}</span></h3><div class="grid">${list.map((s) => cardHtml(s)).join('')}</div></section>` : '';
  const live = all.filter((s) => s.kind === 'live');
  const movies = all.filter((s) => s.kind === 'movie');
  const series = all.filter((s) => s.kind === 'series' || s.kind === 'episode');
  el.innerHTML = `<div class="page">${pageHead('Favorites', `${all.length} items from ${new Set(all.map((s) => s.pid)).size} playlist(s)`,
    '<button class="btn ghost" data-act="favs-clear">Clear favorites</button>')}${sec('Live TV', live)}${sec('Movies', movies)}${sec('Series', series)}</div>`;
}

// Recently viewed in three parts, each newest first: live channels, series (one card per show: the episode
// watched last) and movies – like the dashboard's rails.
const showKey = (r) => r.seriesUid || r.uid;
function recentParts() {
  const list = state.recent.filter((r) => playlistById(r.pid));
  const shows = new Set();
  return {
    live: list.filter((r) => kindOf(r) === 'live'),
    series: list.filter((r) => (r.kind === 'episode' || r.kind === 'series') && !shows.has(showKey(r)) && shows.add(showKey(r))),
    movies: list.filter((r) => r.kind === 'movie'),
  };
}
function renderRecent() {
  const el = $('#v-recent');
  const { live, series, movies } = recentParts();
  if (!live.length && !series.length && !movies.length) { el.innerHTML = `<div class="page">${pageHead('Recently viewed')}${emptyState('i-clock', 'Nothing here yet', 'What you watch shows up here, newest first.')}</div>`; return; }
  const count = (n, one, many) => (n ? `${n} ${n === 1 ? one : many}` : '');
  const pad = (n) => String(n || 0).padStart(2, '0');
  const sub = (s) => (s.kind === 'episode' ? `S${pad(s.season || 1)}E${pad(s.num)} · ${ago(s.ts)}` : ago(s.ts));
  const sec = (id, title, list, remove) => (list.length ? `<section class="sec" id="recent-${id}"><div class="rail-head"><h3>${title}</h3><span class="pill">${list.length}</span>
    <button class="link" data-act="recent-more" data-sec="${id}" hidden></button></div>
    <div class="grid">${list.map((s) => cardHtml(s, { sub: sub(s), remove })).join('')}</div></section>` : '');
  el.innerHTML = `<div class="page">${pageHead('Recently viewed', [count(live.length, 'channel', 'channels'), count(series.length, 'series', 'series'), count(movies.length, 'movie', 'movies')].filter(Boolean).join(' · '),
    '<button class="btn ghost" data-act="hist-clear">Clear history</button>')}
    ${sec('live', 'Live TV', live, 'Remove from history')}${sec('series', 'Series', series, 'Remove this series from history')}${sec('movies', 'Movies', movies, 'Remove from history')}</div>`;
  recentClamp();
}
// Two rows per part, with Show all / Show less. How many cards make two rows depends on the window's width.
const recentOpen = new Set();   // parts shown in full
function recentClamp() {
  for (const sec of $$('#v-recent .sec')) {
    const id = sec.id.replace('recent-', '');
    const grid = sec.querySelector('.grid');
    const cols = getComputedStyle(grid).gridTemplateColumns.split(' ').filter(Boolean).length || 1;
    const cards = [...grid.children];
    const open = recentOpen.has(id);
    cards.forEach((c, i) => { c.hidden = !open && i >= cols * 2; });
    const b = sec.querySelector('[data-act="recent-more"]');
    b.hidden = cards.length <= cols * 2;
    b.textContent = open ? 'Show less ‹' : 'Show all ›';   // like the dashboard's "See all ›"
  }
}
new ResizeObserver(() => { if (ui.route === 'recent') recentClamp(); }).observe($('#v-recent'));
// a series card stands for all the episodes of that show
// from: the card it was removed with: the page stays where it was, and on a TV the focus goes to the card next to
// it (else the one before it, else the next row), not back to the top of the page
function removeRecent(uid, from = null) {
  const view = $(`#v-${ui.route}`);
  const top = view ? view.scrollTop : 0;
  const near = from && cardNeighbor(from);
  const r = state.recent.find((x) => x.uid === uid);
  const show = r && (r.kind === 'episode' || r.kind === 'series') ? showKey(r) : null;
  state.recent = state.recent.filter((x) => (show ? showKey(x) !== show : x.uid !== uid));
  LS.set('tuner.recent', state.recent);
  if (view) {
    const back = () => {
      view.scrollTop = top;
      if (!TV || !near) return;
      const row = [...view.querySelectorAll('section')].find((sec) => sec.querySelector('h2, h3')?.firstChild?.textContent === near.row);
      const el = (row && row.querySelector(`.card[data-uid="${CSS.escape(near.uid)}"]`)) || view.querySelector(`.card[data-uid="${CSS.escape(near.uid)}"]`);
      if (el) tvFocus(el);
    };
    requestAnimationFrame(() => { back(); setTimeout(back, 120); });   // (again once the TV's own focus keeping has run)
  }
  // for sync: the show's older episodes, which only the synced records still have, go too (sync.js)
  if (show) LS.set('tuner.recentGone', [...LS.get('tuner.recentGone', []), { uid: show, ts: Date.now() }].slice(-50));
  renderRoute(ui.route);
}

// The card to go to when this one goes: the next in its row, else the one before, else the first of the next row
function cardNeighbor(card) {
  const sib = (el, dir) => { for (let x = el[dir]; x; x = x[dir]) if (x.matches && x.matches('.card[data-uid]')) return x; return null; };
  const sec = card.closest('section');
  const title = (sec) => sec?.querySelector('h2, h3')?.firstChild?.textContent || '';
  const next = sib(card, 'nextElementSibling') || sib(card, 'previousElementSibling');
  if (next) return { uid: next.dataset.uid, row: title(sec) };
  for (let s = sec && sec.nextElementSibling; s; s = s.nextElementSibling) {
    const c = s.querySelector && s.querySelector('.card[data-uid]');
    if (c) return { uid: c.dataset.uid, row: title(s) };
  }
  return null;
}

/* ─────────────────────────────── global search ─────────────────────────────── */
const searchState = { q: '', indexing: false, done: 0, total: 0, open: new Set(), progs: null, progHits: [] };
function renderSearch() {
  const el = $('#v-search');
  el.innerHTML = `<div class="page"><div id="gsStatus" class="muted"></div><div id="gsResults"></div></div>`;
  runSearch();
  indexForSearch();
}
// Every playlist's channels, movies and series, without hidden categories. Kept until a list or the hidden categories
// change: with tens of thousands of channels, putting them together took a good part of drawing the dashboard on a TV.
// (Not to be changed by those who use it.)
let allCached = { refs: [], ver: -1, out: null };
function allCachedItems() {
  const refs = [];
  for (const p of state.playlists) refs.push(state.cache[p.id], state.cache[`${p.id}:movie`], state.cache[`${p.id}:series`]);
  if (allCached.out && allCached.ver === hiddenVer && refs.length === allCached.refs.length && refs.every((r, i) => r === allCached.refs[i])) return allCached.out;
  const out = { live: [], movie: [], series: [] };
  for (const p of state.playlists) {
    const base = state.cache[p.id];
    if (base) out.live.push(...base.channels);
    for (const m of ['movie', 'series']) {
      const own = state.cache[`${p.id}:${m}`];
      if (own) out[m].push(...own.channels);
      else if (base && p.type !== 'xtream') out[m].push(...(m === 'movie' ? base.movies : base.series));
    }
  }
  for (const k of Object.keys(out)) out[k] = shownOnly(out[k]);
  allCached = { refs, ver: hiddenVer, out };
  return out;
}
function runSearch() {
  const box = $('#gsResults');
  if (!box) return;
  const q = searchState.q.trim().toLowerCase();
  $('#gsStatus').textContent = searchState.indexing ? `Indexing your playlists… (${searchState.done} of ${searchState.total})` : '';
  if (q.length < 2) { box.innerHTML = state.playlists.length ? '<div class="hint-card">Type at least two letters. Results come from all your playlists and their TV guides.</div>' : emptyState('i-search', 'No playlists', 'Add a playlist first.'); return; }
  const all = allCachedItems();
  // a row per kind, "Show all" opens it into a grid (up to 48)
  const sec = (key, title, list) => {
    const hits = list.filter((i) => nameLc(i).includes(q));
    if (!hits.length) return '';
    const open = searchState.open.has(key);
    const head = `<div class="rail-head"><h3>${title} <span class="muted">${hits.length.toLocaleString()}</span></h3>${hits.length > 12 ? `<button class="link" data-gs-more="${key}">${open ? 'Fewer' : 'Show all'}</button>` : ''}</div>`;
    return open
      ? `<section class="rail gs-sec">${head}<div class="grid">${hits.slice(0, 48).map((i) => cardHtml(i)).join('')}</div>${hits.length > 48 ? `<p class="muted">Showing the first 48 – type more to narrow it down.</p>` : ''}</section>`
      : `<section class="rail gs-sec">${head}<div class="rail-row">${hits.slice(0, 12).map((i) => cardHtml(i)).join('')}</div></section>`;
  };
  const html = sec('live', 'Live TV', all.live) + gsProgsHtml(q) + sec('movie', 'Movies', all.movie) + sec('series', 'Series', all.series);
  box.innerHTML = html || `<div class="hint-card">${searchState.progs && !searchState.progs.done ? 'Searching the TV guides…' : 'No matches yet.'}</div>`;
}

/* "On TV": programmes in the guides whose title matches, now and over the next day. The titles are gathered once per
   guide, a slice at a time (a TV's big guide in one go held up the remote), then each search runs over that list. */
function gsProgIndex() {
  const key = hiddenVer + '#' + state.playlists.map((p) => `${p.id}:${state.cache[p.id] ? state.cache[p.id].channels.length : 0}:${state.epg[p.id] ? Object.keys(state.epg[p.id].programmes).length + '@' + state.epg[p.id].parsedAt : 0}`).join('|');
  const cur = searchState.progs;
  if (cur && cur.key === key && (cur.done || cur.busy)) return cur.done ? cur.list : null;
  const job = { key, list: [], done: false, busy: true };
  searchState.progs = job;
  const chans = shownOnly(state.playlists.flatMap((p) => (state.cache[p.id] ? state.cache[p.id].channels : [])));
  const now = Date.now(), until = now + 30 * 3600e3;
  let i = 0;
  const step = () => {
    if (searchState.progs !== job) return;
    for (const end = Math.min(chans.length, i + 300); i < end; i++) {
      const ch = chans[i], list = programmesFor(ch);
      if (!list) continue;
      for (const p of list) if (p[1] > now && p[0] < until && p[2]) job.list.push({ ch, p, t: String(p[2]).toLowerCase() });
    }
    if (i < chans.length) { setTimeout(step, 0); return; }
    job.done = true; job.busy = false;
    if (ui.route === 'search') runSearch();
  };
  step();
  return null;
}
function gsProgsHtml(q) {
  const list = gsProgIndex();
  if (!list) return '';
  const now = Date.now();
  const hits = list.filter((x) => x.t.includes(q)).sort((a, b) => a.p[0] - b.p[0] || collator.compare(a.ch.name, b.ch.name));
  searchState.progHits = hits;
  if (!hits.length) return '';
  const open = searchState.open.has('prog');
  const shown = hits.slice(0, open ? 60 : 8);
  const when = (ms) => (new Date(ms).toDateString() === new Date(now).toDateString() ? fmtTime(ms) : `${fmtDay(ms)} ${fmtTime(ms)}`);
  return `<section class="rail gs-sec"><div class="rail-head"><h3>On TV <span class="muted">${hits.length.toLocaleString()}</span></h3>${hits.length > 8 ? `<button class="link" data-gs-more="prog">${open ? 'Fewer' : 'Show all'}</button>` : ''}</div>
    <div class="gs-progs">${shown.map((x, i) => {
      const on = x.p[0] <= now;
      return `<button class="gs-prog${on ? ' on' : ''}" data-gs-prog="${i}" title="${on ? 'Watch now' : 'Show in the TV guide'}">
        <span class="gs-when">${on ? '<span class="live-badge"><i></i>LIVE</span>' : esc(when(x.p[0]))}</span>
        <span class="gs-what"><b>${esc(x.p[2])}</b><small>${esc(x.ch.name)} · ${esc(fmtTime(x.p[0]))} – ${esc(fmtTime(x.p[1]))}</small></span></button>`;
    }).join('')}</div></section>`;
}
$('#v-search').addEventListener('click', (e) => {
  const more = e.target.closest('[data-gs-more]');
  if (more) { const k = more.dataset.gsMore; if (searchState.open.has(k)) searchState.open.delete(k); else searchState.open.add(k); runSearch(); return; }
  const b = e.target.closest('[data-gs-prog]');
  if (!b) return;
  const x = searchState.progHits[Number(b.dataset.gsProg)];
  if (!x) return;
  if (x.p[0] <= Date.now()) { openItem(x.ch); return; }
  // later: the TV guide at that time, all channels
  openWorkspace(x.ch.pid, 'guide').then(() => {
    ws.cat = '*'; guideState.dirty = true;
    guideState.t0 = Math.floor((x.p[0] - 30 * 60e3) / 1800e3) * 1800e3;
    renderGuide();
  });
});
async function indexForSearch() {
  if (searchState.indexing) return;
  const jobs = [];
  for (const p of state.playlists) for (const m of ['live', 'movie', 'series']) {
    const have = m === 'live' ? state.cache[p.id] : state.cache[`${p.id}:${m}`] || (p.type !== 'xtream' && state.cache[p.id]);
    if (!have) jobs.push([p, m]);
  }
  if (!jobs.length) return;
  Object.assign(searchState, { indexing: true, done: 0, total: jobs.length });
  for (const [p, m] of jobs) {
    try { await loadItems(p, m); } catch { /* playlist may not offer this section */ }
    searchState.done++;
    if (ui.route === 'search') runSearch();
  }
  searchState.indexing = false;
  if (ui.route === 'search') runSearch();
}

/* ─────────────────────────────────── settings ─────────────────────────────────── */
/* ───────────────────────────────── updates (desktop app) ───────────────────────────────── */
const upd = { info: null, st: { state: 'idle' } };
// TMDB's terms ask apps that use its API to say so
const whatsNewBtn = '<button class="btn ghost" data-act="whats-new"><svg class="ic"><use href="#i-article"/></svg>What’s new?</button>';   // on the About page and in the update banner
const tmdbCredit = () => (state.tmdb ? '<p class="muted center">This product uses the TMDB API but is not endorsed or certified by TMDB.</p>' : '');
// ffmpeg is GPL v3: say which one this app ships and where its source is. Links open in the
// system browser (the Tauri app sends target=_blank there).
const FFMPEG_SOURCE = 'https://github.com/Andreas-Graesmo/AGHorizon/releases/tag/ffmpeg-n8.1.3-27-g8dca1586f4-btbn-2026-10-31-source';
// macOS: our own build of the same ffmpeg (scripts/ffmpeg-macos.sh), its release carrying its source
const FFMPEG_SOURCE_MAC = 'https://github.com/Andreas-Graesmo/AGHorizon/releases/tag/ffmpeg-n8.1.3-27-g8dca1586f4-macos-universal-3';
const ffmpegCredit = () => {
  const link = (href, text) => `<a href="${href}" target="_blank" rel="noopener">${text}</a>`;
  const gpl = link('https://www.gnu.org/licenses/gpl-3.0.html', 'GPL v3');
  let what;
  if (TV) what = `Sound the TV can't decode is decoded by ${link('https://ffmpeg.org', 'ffmpeg')} (${gpl}), as built by the ${link('https://github.com/jellyfin/jellyfin-media3-ffmpeg-decoder', 'Jellyfin project')}.`;
  else if (window.__TAURI__ && /Mac/.test(navigator.userAgent)) what = `Compatibility mode and downloads use ${link('https://ffmpeg.org', 'ffmpeg')} 8.1 (${gpl}), built for this app with x264, dav1d and OpenSSL. ${link(FFMPEG_SOURCE_MAC, 'Its complete source code')}.`;
  else if (window.__TAURI__) what = `Compatibility mode and downloads use ${link('https://ffmpeg.org', 'ffmpeg')} 8.1 (${gpl}), built by ${link('https://github.com/BtbN/FFmpeg-Builds', 'BtbN/FFmpeg-Builds')}. ${link(FFMPEG_SOURCE, 'Its complete source code')}.`;
  else what = `Compatibility mode and downloads use ${link('https://ffmpeg.org', 'ffmpeg')} (${gpl}).`;
  // the Linux AppImage also bundles libraries from Ubuntu (GStreamer, WebKitGTK…): each release
  // has a file that lists them and says where their source is
  const v = upd.info && upd.info.version;
  if (!TV && window.__TAURI__ && /Linux/.test(navigator.userAgent) && v) {
    what += ` This AppImage also contains open-source libraries from Ubuntu (GStreamer, WebKitGTK and others): ${link(`https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v${v}/AG-Horizon-${v}-AppImage-sources.txt`, 'which, and their source code')}.`;
  }
  return `<p class="muted center">${what}</p>`;
};
/* ── interface updates (server-rs/src/ui_update.rs): a release that changed only these pages is taken as a small
   package, checked and kept by the app's server, and used once nobody is watching (or at the next start). The full
   update for that version is then not offered: the app has it. ── */
const uiUpd = { st: null, timer: 0 };   // st: GET /api/ui
const UI_REPO = 'Andreas-Graesmo/AGHorizon';
const uiApi = (p, body) => fetch(p, body ? { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) } : {}).then((r) => r.json());
// which release's interface: Stable's newest release, or on Test the newest published one, beta or not
async function uiUpdManifest() {
  if (updChannel() !== 'test') return `https://github.com/${UI_REPO}/releases/latest/download/ui.json`;
  const r = await fetch(`https://api.github.com/repos/${UI_REPO}/releases?per_page=30`, { headers: { Accept: 'application/vnd.github+json' } });
  if (!r.ok) return null;
  let best = null;
  for (const rel of await r.json()) {
    const a = !rel.draft && (rel.assets || []).find((x) => x.name === 'ui.json');
    if (a && (!best || tvVersionCompare(rel.tag_name, best.tag) > 0)) best = { tag: rel.tag_name, url: a.browser_download_url };
  }
  return best && best.url;
}
// the version these pages are (an interface update's, or the app's own)
// (the newer of the two: a build without stamped pages reports 0.0.0 for them)
const uiVersion = () => {
  const app = (upd.info && upd.info.version) || '', pages = (uiUpd.st && uiUpd.st.available && uiUpd.st.version) || '';
  return pages && (!app || tvVersionCompare(pages, app) > 0) ? pages : app;
};
// a full update to this version brings nothing the app hasn't got: these pages are that version or newer
const uiCovers = (v) => !!(v && uiUpd.st && [uiUpd.st.version, uiUpd.st.ready].some((x) => x && tvVersionCompare(x, v) >= 0));
async function uiUpdCheck() {
  try {
    uiUpd.st = await uiApi('/api/ui');
    if (!uiUpd.st.available) return;
    const url = await uiUpdManifest();
    if (!url) return;
    const r = await uiApi('/api/ui/check', { url });
    uiUpd.err = r.error || '';
    uiUpd.st = await uiApi('/api/ui');
    if (r.state === 'ready') uiUpdApplySoon();
  } catch { /* offline, or GitHub's limit for the hour: the next check */ }
}
// nothing plays: no picture in the page, in a window of its own or (TV) in the TV's player
const uiUpdIdle = () => !(TV && tv.away) && !pipWin && !mirrorWin && [...document.querySelectorAll('video')].every((v) => v.paused || !v.currentSrc);
// new pages while nobody looks: the window hidden (minimised, closed to the Dock, the TV's Home) and nothing playing,
// for a while. Not at once: closing the window on Windows hides the page first, and the app then quit before the new
// pages could say they started, so the server took them for broken and went back (server-rs/src/ui_update.rs).
const UI_APPLY_AFTER = 20e3;
function uiUpdApplySoon() {
  if (uiUpd.waiting) return;
  uiUpd.waiting = true;
  let t = 0;
  const arm = () => { clearTimeout(t); if (document.hidden) t = setTimeout(tryNow, UI_APPLY_AFTER); };
  const tryNow = async () => {
    if (!document.hidden || !uiUpdIdle()) return;
    const r = await uiApi('/api/ui/apply', {}).catch(() => null);
    if (r && r.state === 'applied') {
      try { sessionStorage.setItem('agh.uiReload', '1'); } catch { /* storage blocked */ }   // boot.js: the window stays as it is
      location.reload();
    }
  };
  document.addEventListener('visibilitychange', arm);
  arm();
}
// the interface first: when it covers the newest version, the full update isn't needed
// manual: Check for updates was pressed (an app that can't install still says whether a newer version exists)
async function updCheckAll(manual = false) {
  await uiUpdCheck();
  const info = upd.info || {};
  if (manual || info.updater || info.platform === 'darwin' || TV) window.tunerDesktop.updater.check();
  else if (ui.route === 'settings') renderSettings();
}

function updatesCard() {
  const info = upd.info || {};
  const st = upd.st || { state: 'idle' };
  let line = 'Not checked yet.';
  let btn = '<button class="btn" data-act="upd-check">Check for updates</button>';
  if (info.updater === false && st.state === 'idle') line = esc(info.updaterReason || 'Automatic updates are not available.') + ' You can still check whether a newer version exists.';
  if (st.state === 'available' && st.manual) { line = `Version <b>${esc(st.version || '')}</b> is available. ${esc(info.updaterReason || '')}`; btn = '<button class="btn" data-act="upd-open"><svg class="ic"><use href="#i-download"/></svg>Download from GitHub</button>'; }
  else if (st.state === 'checking') { line = 'Checking…'; btn = '<button class="btn" disabled>Checking…</button>'; }
  else if (st.state === 'current') { line = `You have the latest version${st.checkedAt ? ' · checked ' + ago(st.checkedAt) : ''}.`; }
  else if (st.state === 'available') { line = `Version <b>${esc(st.version || '')}</b> is available.`; btn = '<button class="btn" data-act="upd-download"><svg class="ic"><use href="#i-download"/></svg>Download update</button>'; }
  else if (st.state === 'downloading') { line = `Downloading version ${esc(st.version || '')}… ${st.percent || 0}%<div class="bar upd-bar"><i style="width:${st.percent || 0}%"></i></div>`; btn = '<button class="btn" disabled>Downloading…</button>'; }
  else if (st.state === 'ready' && st.onLeave) { line = `AG Horizon <b>${esc(st.version || '')}</b> has been downloaded. It will be installed when you close the app.`; btn = ''; }
  else if (st.state === 'ready') { line = `Version <b>${esc(st.version || '')}</b> is ready. ${TV ? 'Android asks before it installs it.' : 'It also installs automatically when you close the app.'}`; btn = `<button class="btn" data-act="upd-install">${TV ? 'Install' : 'Restart and install'}</button>`; }
  else if (st.state === 'error') { line = `Couldn’t update: ${esc(st.message || 'unknown error')}`; btn = '<button class="btn" data-act="upd-check">Try again</button>' + (info.releasesUrl ? ' <button class="btn ghost" data-act="upd-open">Open releases page</button>' : ''); }
  const auto = LS.get('tuner.autoUpdate', true);
  const ch = updChannel();
  const chSeg = `<div class="seg">${[['stable', 'Stable'], ['test', 'Test']].map(([v, l]) => `<button data-act="upd-channel" data-val="${v}" class="${ch === v ? 'on' : ''}" aria-pressed="${ch === v}">${l}</button>`).join('')}</div>`;
  return `<section class="set-card">
    <div class="set-row"><div><b>AG Horizon ${uiVersion() ? 'v' + esc(uiVersion()) : ''}</b><p class="muted">${line}</p>${uiUpd.st && uiUpd.st.ready && uiUpd.st.ready !== uiUpd.st.version ? `<p class="muted">Version ${esc(uiUpd.st.ready)} is downloaded and is used the next time AG Horizon starts.</p>` : ''}${uiUpd.err ? `<p class="muted">The update to the app’s pages didn’t work: ${esc(uiUpd.err)}</p>` : ''}</div><div class="upd-btns">${whatsNewBtn} ${btn}</div></div>
    <div class="set-row"><div><b>Check for updates when the app starts</b></div><label class="switch"><input type="checkbox" data-set="autoUpdate"${auto ? ' checked' : ''}><span></span></label></div>
    <div class="set-row"><div><b>Update channel</b><p class="muted">${ch === 'test'
      ? 'Test: you also get test versions (for example 2.5.0-beta.1) before they are released to everyone. They can have bugs.'
      : 'Stable: only finished releases.'}${ch === 'stable' && /-/.test(info.version || '') ? ' You have a test version: you get the next finished release once it is newer than this one.' : ''}</p></div>${chSeg}</div>
  </section>`;
}
// Settings › About & updates: how long the lists and the guide took at the last starts of the app (core.js startMark)
function startTimesCard() {
  const runs = LS.get(START_TIMES, []);
  if (!runs.length) return '';
  const LABEL = { live: 'Live channels', movie: 'Movies', series: 'Series', guide: 'TV guide', dashboard: 'Dashboard ready' };
  const UNIT = { live: 'channels', movie: 'movies', series: 'series', guide: 'channels with guide data' };
  const sec = (ms) => (ms < 1000 ? `${ms} ms` : `${(ms / 1000).toFixed(1)} s`);
  const when = (ts) => `${new Date(ts).toLocaleDateString([], { day: 'numeric', month: 'short' })} ${fmtTime(ts)}`;
  const run = (r) => `<section class="set-card">${r.marks.slice().sort((a, b) => a.at - b.at).map((m) => {
    const what = esc(LABEL[m.what] || m.what) + (m.name ? ` · ${esc(m.name)}` : '');
    const about = m.what === 'dashboard' ? 'The dashboard’s lists have arrived'
      : !m.ok ? 'Failed' : `${Number(m.n).toLocaleString()} ${UNIT[m.what] || ''}${m.kept ? ' · kept from last time' : ''}`;
    const time = m.took == null ? `after ${sec(m.at)}` : `${sec(m.took)} <span class="muted">· ready after ${sec(m.at)}</span>`;
    return `<div class="set-row"><div><b>${what}</b><p class="muted">${about}</p></div><span>${time}</span></div>`;
  }).join('') || '<div class="set-row"><p class="muted">Nothing loaded yet.</p></div>'}</section>`;
  return `<h3 class="set-sec">Start-up times</h3>
    <p class="muted st-note">How long each list and the TV guide took the first time they loaded after the app started (from the copy kept from last time, or downloaded and read), and how long after the start they were ready. The last ${runs.length} start${runs.length === 1 ? '' : 's'}, newest first.</p>
    ${runs.map((r, i) => `<p class="st-run"><b>${i ? 'Start' : 'This start'}: ${esc(when(r.ts))}</b></p>${run(r)}`).join('')}`;
}
/* banner above the views: shown for a newer version until dismissed (remembered per version and step, so a dismissed "available" doesn't return on every start) */
function renderUpdBanner() {
  const el = $('#updBanner');
  const st = upd.st || { state: 'idle' };
  const v = esc(st.version || '');
  let line = '', btn = '';
  if (st.state === 'available' && st.manual) { line = `AG Horizon <b>${v}</b> is available.`; btn = '<button class="btn" data-act="upd-open"><svg class="ic"><use href="#i-download"/></svg>Download from GitHub</button>'; }
  else if (st.state === 'available') { line = `AG Horizon <b>${v}</b> is available.`; btn = '<button class="btn" data-act="upd-download"><svg class="ic"><use href="#i-download"/></svg>Download update</button>'; }
  else if (st.state === 'downloading') { line = `Downloading AG Horizon ${v}… ${st.percent || 0}%<div class="bar upd-bar"><i style="width:${st.percent || 0}%"></i></div>`; }
  else if (st.state === 'ready' && st.onLeave) { line = `AG Horizon <b>${v}</b> has been downloaded. It will be installed when you close the app.`; btn = ''; }
  else if (st.state === 'ready') { line = `AG Horizon <b>${v}</b> is ready.${TV ? '' : ' It also installs when you close the app.'}`; btn = `<button class="btn" data-act="upd-install">${TV ? 'Install' : 'Restart and install'}</button>`; }
  else if (st.state === 'error' && st.version) { line = `Couldn’t download ${v}: ${esc(st.message || 'unknown error')}`; btn = '<button class="btn" data-act="upd-download">Try again</button>' + (upd.info && upd.info.releasesUrl ? '<button class="btn ghost" data-act="upd-open">Open releases page</button>' : ''); }
  // Settings shows the update itself, with the same buttons: no banner over it as well
  if (!line || ui.route === 'settings' || LS.get('tuner.updDismissed', '') === st.state + ':' + st.version) { el.hidden = true; return; }
  if (st.version) btn = whatsNewBtn + btn;
  // TV: the focus stays in the banner as it changes (Download → the progress → Install), on its main button, or on
  // the banner itself while it has none; drawn again, it fell to the nearest thing left (the Dashboard icon)
  const had = TV && el.contains(document.activeElement);
  el.innerHTML = `<svg class="ic"><use href="#i-download"/></svg><div class="ub-text">${line}</div>${btn}<button class="icon-btn" data-act="upd-dismiss" title="Dismiss" aria-label="Dismiss"><svg class="ic"><use href="#i-x"/></svg></button>`;
  el.hidden = false;
  if (had) {
    el.tabIndex = -1;
    (el.querySelector('.btn:not([data-act="whats-new"])') || el).focus({ preventScroll: true });
  }
}
$('#updBanner').addEventListener('click', (e) => {
  const a = e.target.closest('[data-act]');
  if (!a) return;
  const u = window.tunerDesktop.updater;
  switch (a.dataset.act) {
    case 'upd-download': u.download(); break;
    case 'upd-install': u.install(); break;
    case 'upd-open': u.openReleases(); break;
    case 'upd-dismiss': LS.set('tuner.updDismissed', upd.st.state + ':' + upd.st.version); renderUpdBanner(); break;
    case 'whats-new': whatsNew(); break;
    default: break;
  }
});
// Release notes are simple Markdown: "## heading", "- item", **bold** and *italic*. Anything else shows as written.
function notesHtml(md) {
  const inline = (t) => esc(t).replace(/\*\*(.+?)\*\*/g, '<b>$1</b>').replace(/\*(.+?)\*/g, '<i>$1</i>');
  let html = '';
  let list = false;
  for (const line of String(md).split(/\r?\n/)) {
    const item = /^\s*[-*]\s+(.*)$/.exec(line);
    const head = /^#{1,6}\s+(.*)$/.exec(line);
    if (list && !item) { html += '</ul>'; list = false; }
    if (item) { if (!list) { html += '<ul>'; list = true; } html += `<li>${inline(item[1])}</li>`; }
    else if (head) html += `<h3>${inline(head[1])}</h3>`;
    else if (line.trim()) html += `<p>${inline(line.trim())}</p>`;
  }
  return html + (list ? '</ul>' : '');
}
// What's new: the release notes of the newest version the app knows of (the one on offer, else the one running).
async function whatsNew() {
  const st = upd.st || {};
  const version = (['available', 'downloading', 'ready'].includes(st.state) && st.version) || (uiUpd.st && uiUpd.st.ready) || uiVersion();
  $('#newsTitle').textContent = `What’s new in ${version}`;
  $('#newsBody').innerHTML = '<p class="muted">Fetching the release notes…</p>';
  if (!$('#newsDlg').open) $('#newsDlg').showModal();
  const r = await window.tunerDesktop.updater.notes(version).catch(() => null);
  $('#newsBody').innerHTML = r && r.body ? notesHtml(r.body)
    : `<p class="muted">${esc((r && r.error) || 'No release notes were found for this version.')}</p><p><button class="btn ghost" data-act="upd-open">Open the releases page</button></p>`;
}
$('#newsClose').addEventListener('click', () => $('#newsDlg').close());
$('#newsDlg').addEventListener('mousedown', (e) => { if (e.target === $('#newsDlg')) $('#newsDlg').close(); });
$('#newsDlg').addEventListener('click', (e) => { if (e.target.closest('[data-act="upd-open"]')) window.tunerDesktop.updater.openReleases(); });
// Stable or Test (see RELEASING.md). Someone running a test version starts on Test.
function updChannel() { return LS.get('tuner.updChannel', /-/.test((upd.info && upd.info.version) || '') ? 'test' : 'stable'); }
async function setUpdChannel(ch) {
  LS.set('tuner.updChannel', ch);
  const d = window.tunerDesktop;
  await d.updater.setChannel(ch).catch(() => {});
  renderSettings();
  updCheckAll();   // what this channel offers
}
function updStatus(s) {
  // a version these pages already are, by an interface update: nothing to install
  if (s && s.state === 'available' && uiCovers(s.version)) s = { state: 'current', checkedAt: Date.now() };
  upd.st = s || { state: 'idle' };
  if (s && s.state === 'downloading') splashSay(null, s.percent || 0, { sub: dlSize(s) });   // the start-up screen's bar

  renderUpdBanner();
  if (ui.route === 'settings') renderSettings();
}
// The first start with a newer version (an interface update or a full one) says so: updates come in quietly, so
// this is how you know one did. Not on the very first start.
function updSaySince() {
  const v = uiVersion();
  if (!v) return;
  const last = LS.get('tuner.lastVersion', '');
  LS.set('tuner.lastVersion', v);
  if (!last || tvVersionCompare(v, last) <= 0) return;
  const el = document.createElement('div');
  el.className = 'toast upd-toast';
  el.innerHTML = `<span>AG Horizon was updated to <b>${esc(v)}</b>.</span> <button class="btn ghost" data-act="whats-new">What’s new?</button>`;
  el.querySelector('button').addEventListener('click', () => { el.remove(); whatsNew(); });
  $('#toasts').appendChild(el);
  setTimeout(() => el.classList.add('out'), 9000);
  setTimeout(() => el.remove(), 9500);
}
function initUpdates() {
  const d = window.tunerDesktop;
  d.updater.onStatus(updStatus);
  Promise.all([d.appInfo(), d.updater.status(), uiApi('/api/ui').catch(() => null)]).then(([info, st, pages]) => {
    upd.info = info; upd.st = st || upd.st;
    if (pages) uiUpd.st = pages;
    updSaySince();
    if (upd.st.state === 'available' && uiCovers(upd.st.version)) upd.st = { state: 'idle' };
    if (updChannel() !== info.channel) d.updater.setChannel(updChannel()).catch(() => {});
    renderUpdBanner();
    if (ui.route === 'settings') renderSettings();
    // the start right after a full update installed itself: it is the newest, there is nothing to look for
    const justUpdated = appFirstLoad && updJustInstalled(info.version);
    try { localStorage.removeItem(UPD_INSTALLED); } catch { /* storage blocked */ }
    if (LS.get('tuner.autoUpdate', true)) {
      if (appFirstLoad && !justUpdated) updStartup(info); else splashHide();   // another profile: the app checked when it started
      setInterval(() => { if (LS.get('tuner.autoUpdate', true)) updCheckAll(); }, 6 * 3600e3);   // an app left running (a TV) checks again
    } else splashHide();
  }).catch(() => splashHide());
}

/* ── The start-up screen, like Discord's: while the app starts it looks for an update, and takes it before you begin.
   An update of the pages (a few hundred kB) is in place in a second; a full update downloads with its progress and
   installs (Later lets the app start meanwhile; it then installs when the app closes). A TV only takes the pages here:
   for a new app Android asks, so that stays the banner. Offline or slow, the app starts after a few seconds as it
   would have. ── */
// The desktop apps have a window of their own for it (main.rs open_splash, loading/splash.html), up from the moment
// the app starts, the main window hidden behind it until this is done. A TV draws it over the page.
const bootSplash = { el: null, native: null, last: {} };
// "12.3 of 48.0 MB", while a full update downloads
const dlSize = (s) => (s.total ? `${(s.got / 1048576).toFixed(1)} of ${(s.total / 1048576).toFixed(1)} MB` : '');
function splashShow() {
  if (bootSplash.el) return;
  const nat = !TV && window.tunerDesktop && window.tunerDesktop.splash;
  if (nat) {
    bootSplash.native = nat;
    bootSplash.el = { native: true };
    nat.onLater(() => { if (bootSplash.el) { bootSplash.el = null; } });   // the app is shown; the update goes on in the background
    splashSay('Checking for updates…');
    return;
  }
  const el = document.createElement('div');
  el.id = 'bootSplash';
  el.innerHTML = `<div class="bs-card"><svg class="bs-logo" aria-hidden="true"><use href="#i-logo"/></svg>
    <p class="bs-text">Checking for updates…</p><div class="bs-bar busy"><i></i></div>
    <button class="btn ghost bs-later" hidden>Later</button></div>`;
  el.querySelector('.bs-later').addEventListener('click', splashHide);
  document.body.appendChild(el);
  bootSplash.el = el;
}
// pct: 0–100, or nothing for "working on it"; o.later: offer Later (a full update's download), o.sub: a second line
function splashSay(text, pct, o = {}) {
  const el = bootSplash.el;
  if (!el) return;
  if (bootSplash.native) {
    const s = { ...bootSplash.last, ...(text ? { text } : {}), pct: pct == null ? null : pct, ...o };
    s.accent = (ACCENTS[LS.get('tuner.accent', 'coral')] || ACCENTS.coral)[0];
    bootSplash.last = s;
    bootSplash.native.say(s);
    return;
  }
  if (o.later != null) el.querySelector('.bs-later').hidden = !o.later;
  if (text) el.querySelector('.bs-text').textContent = text;
  const bar = el.querySelector('.bs-bar');
  bar.classList.toggle('busy', pct == null);
  bar.querySelector('i').style.width = pct == null ? '' : `${Math.max(2, Math.min(100, pct))}%`;
}
function splashHide() {
  const el = bootSplash.el;
  if (!el) return;
  bootSplash.el = null;
  if (bootSplash.native) { window.tunerDesktop.ready(); return; }   // the main window shows, that one closes
  el.classList.add('out');
  setTimeout(() => el.remove(), 350);
}
// the reload that brings in pages taken at start (boot.js shows no start-up screen after it)
function updStartupReloaded() {
  try { const v = sessionStorage.getItem('agh.uiStartup'); sessionStorage.removeItem('agh.uiStartup'); return !!v; } catch { return false; }
}
// A full update installed from the app restarts it (on Windows its installer starts it again). That start doesn't
// look for an update: it has just taken the newest. Marked here, read once at the next start (initUpdates; boot.js
// shows no start-up screen for it). Not an update installed as the app closes: it starts again when you start it.
const UPD_INSTALLED = 'agh.updInstalled';
function updInstall() {
  try { localStorage.setItem(UPD_INSTALLED, JSON.stringify({ v: (upd.st && upd.st.version) || '', at: Date.now() })); } catch { /* storage blocked */ }
  return window.tunerDesktop.updater.install().then((st) => {
    if (st && st.state === 'error') { try { localStorage.removeItem(UPD_INSTALLED); } catch { /* storage blocked */ } }
    return st;
  });
}
// installed in the last few minutes, and (given the version this app now is) that version: a failed install that
// left the old version still looks for one
function updJustInstalled(version) {
  let m = null;
  try { m = JSON.parse(localStorage.getItem(UPD_INSTALLED)); } catch { /* none */ }
  return !!m && Date.now() - m.at >= 0 && Date.now() - m.at < 5 * 60e3 && (version == null || m.v === version);
}
const within = (p, ms) => Promise.race([p, new Promise((r) => setTimeout(() => r('timeout'), ms))]);
async function updStartup(info) {
  const d = window.tunerDesktop;
  let checkedFull = false;
  try {
    // the pages: when a newer version's are ready, use them now
    const r = await within(uiUpdCheck(), 5000);
    if (r !== 'timeout' && uiUpd.st && uiUpd.st.ready && uiUpd.st.ready !== uiUpd.st.version && bootSplash.el) {
      splashSay('Installing update…', 100);
      const a = await uiApi('/api/ui/apply', {}).catch(() => null);
      if (a && a.state === 'applied') {
        try { sessionStorage.setItem('agh.uiStartup', '1'); } catch { /* storage blocked */ }
        location.reload();
        return;
      }
    }
    // a whole new version: download it here, with its progress, and install it (not on a TV: Android asks)
    if (r !== 'timeout' && info.updater && !TV && bootSplash.el) {
      checkedFull = true;
      await within(d.updater.check(), 5000);
      const st = upd.st || {};
      if (st.state === 'available' && !st.manual && bootSplash.el) {
        splashSay('Downloading update…', 0, { later: true, sub: '' });
        await d.updater.download();
        if (bootSplash.el && upd.st.state === 'ready') {
          splashSay('Installing update…', 100, { later: false, sub: 'AG Horizon starts again by itself' });
          await updInstall();   // the app restarts with it
          return;
        }
      }
    }
  } catch { /* the app starts as it is */ }
  splashHide();
  // what the start-up screen didn't look at: a Mac that can't install, a TV, or a check that took too long
  if (!checkedFull && (info.updater || info.platform === 'darwin' || TV)) d.updater.check();
}

function renderSettings() {
  const theme = LS.get('tuner.theme', 'dark');
  const accent = LS.get('tuner.accent', 'coral');
  const compat = LS.get('tuner.compat', 'auto');
  const autonext = LS.get('tuner.autonext', true);
  const keepHevc = LS.get('tuner.keepHevc', true);
  const seg = (key, cur, opts) => `<div class="seg">${opts.map(([v, l]) => `<button data-set="${key}" data-val="${v}" class="${cur === v ? 'on' : ''}" aria-pressed="${cur === v}">${l}</button>`).join('')}</div>`;
  const palSeg = (mode) => seg(mode + 'Palette', LS.get(`tuner.${mode}Palette`, mode === 'dark' ? 'midnight' : 'soft'),
    Object.entries(PALETTES[mode]).map(([k, [l, a, b]]) => [k, `<i class="pal-dot" style="--a:${a};--b:${b}"></i>${l}`]));
  // One sub-page of Settings: its name and icon in the menu, the line under its title, and its cards.
  const pane = (title, icon, sub, body) => `<div class="set-pane" data-title="${esc(title)}" data-icon="${icon}" data-sub="${esc(sub)}" hidden>${body}</div>`;
  $('#v-settings').innerHTML = `<div class="page set-page"><nav class="set-index" id="setIndex" aria-label="Settings pages"></nav><div class="set-main"><div id="setHead"></div>
    ${pane('Appearance', 'i-sun', TV ? 'Size, theme, palettes and accent colour.' : 'Theme, palettes and accent colour.', `<section class="set-card">
      ${TV ? `<div class="set-row"><div><b>Size</b><p class="muted">How large everything is on the TV.</p></div>${seg('tvWidth', String(tv.info.width || 1120), [['1280', 'Small'], ['1120', 'Normal'], ['960', 'Large']])}</div>` : ''}
      <div class="set-row"><div><b>Theme</b><p class="muted">Dark, light, or follow your system.</p></div>${seg('theme', theme, [['system', 'System'], ['dark', 'Dark'], ['light', 'Light']])}</div>
      <div class="set-row"><div><b>Dashboard picture</b><p class="muted">How much of the screen the picture at the top of the dashboard fills. Large leaves the first row just peeking up.</p></div>${seg('heroSize', LS.get('tuner.heroSize', 'standard'), [['standard', 'Standard'], ['large', 'Large'], ['full', 'Full screen']])}</div>
      <div class="set-row"><div><b>Time format</b><p class="muted">How times show: in the guide, on the Football page, in the player.</p></div>${seg('clock', clock24() ? '24' : '12', [['24', '24-hour (15:00)'], ['12', '12-hour (3:00 PM)']])}</div>
      <div class="set-row"><div><b>Dark palette</b><p class="muted">Used when the app is dark. OLED black suits OLED screens and dark rooms.</p></div>${palSeg('dark')}</div>
      <div class="set-row"><div><b>Light palette</b><p class="muted">Used when the app is light. Channel logos get a dark backdrop so white logos stay visible.</p></div>${palSeg('light')}</div>
      <div class="set-row"><div><b>Accent colour</b></div><div class="swatches">${Object.entries(ACCENTS).map(([k, [c]]) => `<button class="swatch${accent === k ? ' on' : ''}" aria-pressed="${accent === k}" data-set="accent" data-val="${k}" style="--c:${c}" title="${k}" aria-label="${k}"></button>`).join('')}</div></div>
    </section>`)}
    ${pane('Dashboard', 'i-dashboard', 'What the dashboard shows, and in which order.', `<section class="set-card">
      <div class="set-row"><div><b>Auto sort</b><p class="muted">What you watched last moves up: watch a series, and Recently watched series comes first. Your favorites always stay at the top. Switch off to set the order yourself.</p></div><label class="switch"><input type="checkbox" data-dash-auto${dashAuto() ? ' checked' : ''}><span></span></label></div></section>
      <section class="set-card dash-rows">${dashOrder().map((r, i, all) => {
      const [, name, about] = DASH_ROWS.find(([id]) => id === r.id);
      return `<div class="set-row"><div><b>${esc(name)}</b>${about ? `<p class="muted">${esc(about)}</p>` : ''}</div>
        ${dashAuto() ? '' : `<div class="dash-move"><button class="icon-btn sm up" data-dash-move="${r.id}" data-dir="-1" title="Move up" aria-label="Move ${esc(name)} up"${i ? '' : ' disabled'}><svg class="ic"><use href="#i-chev-down"/></svg></button>
        <button class="icon-btn sm" data-dash-move="${r.id}" data-dir="1" title="Move down" aria-label="Move ${esc(name)} down"${i < all.length - 1 ? '' : ' disabled'}><svg class="ic"><use href="#i-chev-down"/></svg></button></div>`}
        <label class="switch"><input type="checkbox" data-dash-on="${r.id}"${r.on ? ' checked' : ''} aria-label="Show ${esc(name)}"><span></span></label></div>`;
    }).join('')}</section>`)}
    ${pane('Profiles', 'i-user', 'Everyone in the house with their own history, favorites and dashboard.', profilesSettingsCard())}
    ${pane('Football', 'i-football', 'Your teams, your main team, and live football on the dashboard.', fbSettingsHtml())}
    ${TV ? '' : pane('Playback', 'i-play', 'Compatibility mode, the next episode, Multi view and mirroring.', `<section class="set-card">
      ${TV ? '' : `<div class="set-row"><div><b>Compatibility mode</b><p class="muted">${state.ffmpeg ? 'ffmpeg found. Streams the player can’t handle are converted on the fly: DTS / AC-3 / E-AC-3 sound to AAC, and the picture to H.264 when needed.' : 'ffmpeg was not found, so unsupported streams can’t be converted.'}</p></div>
        <select data-set="compat">${[['auto', 'Automatic (recommended)'], ['always', 'Always convert'], ['off', 'Off']].map(([v, l]) => `<option value="${v}"${compat === v ? ' selected' : ''}>${l}</option>`).join('')}</select></div>
      <div class="set-row"><div><b>Keep HEVC video when converting</b><p class="muted">Only the sound is converted and your graphics card plays the HEVC picture. Much faster, so 4K plays without buffering. Switch off to convert the picture to H.264 as well, if HEVC video shows no picture or stutters.</p></div><label class="switch"><input type="checkbox" data-set="keepHevc"${keepHevc ? ' checked' : ''}><span></span></label></div>`}
      <div class="set-row"><div><b>Play next episode automatically</b></div><label class="switch"><input type="checkbox" data-set="autonext"${autonext ? ' checked' : ''}><span></span></label></div>
      ${TV ? '' : `<div class="set-row"><div><b>Share one connection in Multi view (experimental)</b><p class="muted">Pictures from the same Xtream playlist take turns on one provider connection instead of using one each, and play about 20 seconds behind. It needs a provider that sends a burst of video on every new connection. Switch it off if pictures freeze or skip.</p></div><label class="switch"><input type="checkbox" data-set="mvShare"${LS.get('tuner.mvShare', false) ? ' checked' : ''}><span></span></label></div>
      <div class="set-row"><div><b>Mirror picture: sound plays on</b><p class="muted">Only when you mirror the picture to another monitor or TV (the two-screens button on the player). ${mirrorViaCanvas ? 'On this system the mirror shows the picture only; the sound plays in this window.' : 'Use “Mirror window” when the TV or projector has the speakers; this window is then muted.'}</p></div>${mirrorViaCanvas ? '<span class="muted">This window</span>' : seg('mirrorSound', LS.get('tuner.mirrorSound', 'main'), [['main', 'This window'], ['mirror', 'Mirror window'], ['both', 'Both']])}</div>`}
    </section>`)}
    ${pane(TV ? 'Playback & languages' : 'Languages', 'i-audio', TV ? 'The next episode, audio and subtitle languages, and how subtitles look.' : 'Audio and subtitle languages, and how subtitles look.', `${TV ? `<h3 class="set-sec">Playback</h3>
      <section class="set-card"><div class="set-row"><div><b>Play next episode automatically</b></div><label class="switch"><input type="checkbox" data-set="autonext"${autonext ? ' checked' : ''}><span></span></label></div></section>` : ''}
      <h3 class="set-sec">Preferred languages</h3>
      <section class="set-card">${audSettingsRow()}${subAutoRow()}</section>
      <h3 class="set-sec">Subtitles</h3>
      ${TV ? `<section class="set-card">${subLookRows()}</section>` : subSettingsCard()}`)}
    ${TV ? '' : pane('Downloads', 'i-download', 'Where downloads are saved, and when they run.', dlSettingsCard())}
    ${pane('Sync', 'i-cloud', 'The same history, progress and favorites on all your computers.', syncSettingsCard())}
    ${pane('About & updates', 'i-info', 'Your version, and what is new. Updates are checked for each time the app starts.', updatesCard() + startTimesCard() + tmdbCredit() + ffmpegCredit())}
</div></div>`;
  showSettingsPane();
}

// Settings is a menu of sub-pages (panes): the menu has one entry per pane, and only the pane you picked shows.
// Which one is remembered while the app runs, since renderSettings() runs again whenever something on the page
// changes. A pane is hidden as a whole, so a card that redraws itself inside it (Sync does) stays hidden with it.
let settingsTab = '';   // the open pane's title
function showSettingsPane() {
  const panes = $$('#v-settings .set-pane');
  const cur = panes.find((p) => p.dataset.title === settingsTab)
    || panes.find((p) => settingsTab && p.dataset.title.toLowerCase().includes(settingsTab.toLowerCase())) || panes[0];
  settingsTab = cur.dataset.title;
  $('#setIndex').innerHTML = '<p class="set-title">Settings</p>' + panes.map((p) =>
    `<button class="set-link" data-set-go="${esc(p.dataset.title)}"${p === cur ? ' aria-current="page"' : ''}><svg class="ic"><use href="#${p.dataset.icon}"/></svg>${esc(p.dataset.title)}</button>`).join('');
  for (const p of panes) p.hidden = p !== cur;
  $('#setHead').innerHTML = pageHead(cur.dataset.title, esc(cur.dataset.sub));
}
function openSettings(title) {
  settingsTab = title;
  if (ui.route === 'settings') showSettingsPane(); else go('settings');
}
$('#v-settings').addEventListener('click', (e) => {
  const b = e.target.closest('[data-set-go]');
  if (!b) return;
  openSettings(b.dataset.setGo);
  $('#v-settings').scrollTop = 0;
});
// Settings › Dashboard: a row moved up or down, or shown or hidden
$('#v-settings').addEventListener('click', (e) => {
  const b = e.target.closest('[data-dash-move]');
  if (!b || b.disabled) return;
  const rows = dashRows(), i = rows.findIndex((r) => r.id === b.dataset.dashMove), j = i + Number(b.dataset.dir);
  if (j < 0 || j >= rows.length) return;
  [rows[i], rows[j]] = [rows[j], rows[i]];
  LS.set('tuner.dashRows', rows);
  renderSettings();
  // the focus stays on the same arrow of the row it moved (a TV's remote keeps moving it)
  const again = $(`#v-settings [data-dash-move="${b.dataset.dashMove}"][data-dir="${b.dataset.dir}"]`);
  (again && !again.disabled ? again : $(`#v-settings [data-dash-move="${b.dataset.dashMove}"]:not([disabled])`))?.focus();
});
$('#v-settings').addEventListener('change', (e) => {
  if (e.target.matches('[data-dash-auto]')) {
    // switched off: the arrows start from the order auto sort had
    if (!e.target.checked) LS.set('tuner.dashRows', dashOrder());
    LS.set('tuner.dashAuto', e.target.checked);
    renderSettings();
    $('#v-settings [data-dash-auto]')?.focus();
    return;
  }
  const c = e.target.closest('[data-dash-on]');
  if (!c) return;
  LS.set('tuner.dashRows', dashRows().map((r) => (r.id === c.dataset.dashOn ? { ...r, on: c.checked } : r)));
});
// "Settings › Playback" in a message becomes a link that opens that page. For text that is already HTML-safe.
function setLinks(html) {
  return html.replace(/Settings › (Appearance|Dashboard|Profiles|Football|Playback|Languages|Downloads|Sync|About &amp; updates)/g,
    (text, page) => `<button class="link set-open" data-set-open="${page}">${text}</button>`);
}
document.addEventListener('click', (e) => {
  const b = e.target.closest('[data-set-open]');
  if (!b) return;
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {});   // the page is behind a full-screen player
  openSettings(b.dataset.setOpen);
});
$('#v-settings').addEventListener('click', (e) => {
  const b = e.target.closest('button[data-set]');
  if (!b) return;
  if (b.dataset.set === 'tvWidth') { tv.info.width = Number(b.dataset.val); window.AGHorizonTV.setWidth(tv.info.width); renderSettings(); return; }   // the TV shell lays the pages out again
  LS.set('tuner.' + b.dataset.set, b.dataset.val);
  applyTheme();
  if (b.dataset.set === 'mirrorSound') applyMirrorSound();
  renderSettings();
});
$('#v-settings').addEventListener('change', (e) => {
  const t = e.target;
  if (t.dataset.set === 'compat') LS.set('tuner.compat', t.value);
  else if (t.dataset.set === 'autonext') LS.set('tuner.autonext', t.checked);
  else if (t.dataset.set === 'keepHevc') LS.set('tuner.keepHevc', t.checked);
  else if (t.dataset.set === 'mvShare') LS.set('tuner.mvShare', t.checked);
  else if (t.dataset.set === 'autoUpdate') LS.set('tuner.autoUpdate', t.checked);
});

/* actions used by several pages */
$('#views').addEventListener('click', (e) => {
  const a = e.target.closest('[data-act]');
  const card = e.target.closest('.src-row');
  if (!a) { if (card) openWorkspace(card.dataset.pid, 'live'); return; }
  const pid = a.dataset.pid || (card && card.dataset.pid);
  switch (a.dataset.act) {
    case 'add-pl': openPlaylistDialog(); break;
    case 'pl-edit': e.stopPropagation(); openPlaylistDialog(playlistById(pid)); break;
    case 'pl-refresh': e.stopPropagation(); refreshPlaylist(pid); break;
    case 'pl-more': e.stopPropagation(); playlistMenu(playlistById(pid), a); break;
    case 'src-type': src.type = a.dataset.val; renderPlaylists(); break;
    case 'src-status': src.status = a.dataset.val; renderPlaylists(); break;
    case 'src-cleanup': cleanupSources(); break;
    case 'src-sort': showMenu(a, SRC_SORTS.map(([k, l]) => ({ label: (k === src.sort ? '✓  ' : '      ') + l, run: () => { src.sort = k; LS.set('tuner.srcSort', k); renderPlaylists(); } }))); break;
    case 'recent-more': {
      const id = a.dataset.sec;
      if (recentOpen.has(id)) recentOpen.delete(id); else recentOpen.add(id);
      recentClamp();
      if (!recentOpen.has(id)) document.getElementById('recent-' + id).scrollIntoView({ block: 'nearest' });   // back to its heading
      break;
    }
    case 'goto': {
      if (/^recent-/.test(a.dataset.sec || '')) recentOpen.add(a.dataset.sec.slice(7));   // "See all": that part in full
      go(a.dataset.route);
      const to = a.dataset.sec && document.getElementById(a.dataset.sec);
      if (to) to.scrollIntoView({ block: 'start' });
      break;
    }
    case 'hero-open': { const c = hero.items[hero.i % hero.items.length]; if (c) openItem(c.it); break; }
    case 'hero-go': hero.i = Number(a.dataset.k); hero.at = Date.now(); renderHero(); break;
    case 'hero-pause': hero.paused = !heroStill(); hero.at = Date.now(); renderHero(); break;
    case 'hist-clear': state.recent = []; LS.set('tuner.recent', []); syncHistoryCleared(); renderRoute(ui.route); toast('History cleared'); break;
    case 'favs-clear': askConfirm({ title: 'Remove all favorites?', text: 'This can’t be undone.', ok: 'Remove all', danger: true })
      .then((yes) => { if (yes) { state.favs.clear(); state.favdata = {}; persistFavs(); renderRoute(ui.route); toast('Favorites cleared'); } }); break;
    case 'whats-new': whatsNew(); break;
    case 'upd-check': updCheckAll(true); break;
    case 'upd-channel': setUpdChannel(a.dataset.val); break;
    case 'upd-download': window.tunerDesktop.updater.download(); break;
    case 'upd-install': updInstall(); break;
    case 'upd-open': window.tunerDesktop.updater.openReleases(); break;
    default: break;
  }
});
$('#v-playlists').addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.target.classList.contains('src-row')) openWorkspace(e.target.dataset.pid, 'live'); });

/* ───────────────────────────── command palette & help ───────────────────────────── */
const pal = { items: [], sel: 0 };
function paletteCommands() {
  const cmds = [
    ['Go to Dashboard', 'i-home', () => go('dashboard')],
    ['Go to Playlists', 'i-list', () => go('playlists')],
    ['Go to Favorites', 'i-heart', () => go('favorites')],
    ['Go to Recently viewed', 'i-history', () => go('recent')],
    ['Search all playlists', 'i-search', () => { go('search'); setTimeout(() => $('#topInput').focus(), 30); }],
    ['Multi view', 'i-multi', () => go('multiview')],
    ['Open Settings', 'i-gear', () => go('settings')],
    ['Add a playlist', 'i-plus', () => openPlaylistDialog()],
    ['Switch light / dark theme', 'i-sun', () => $('#btnTheme').click()],
    ['Mirror picture', 'i-screens', () => mirrorButton($('#btnPalette'))],
    ['Keyboard shortcuts', 'i-keyboard', openHelp],
    ['Show / hide the categories', 'i-panel', () => { if (ui.route === 'ws') toggleWsSide(); }],
  ];
  for (const p of state.playlists) {
    cmds.push([`Open ${p.name}`, 'i-nav-live', () => openWorkspace(p.id, 'live')]);
    cmds.push([`${p.name} › Movies`, 'i-nav-movie', () => openWorkspace(p.id, 'movie')]);
    cmds.push([`${p.name} › TV guide`, 'i-guide', () => openWorkspace(p.id, 'guide')]);
    cmds.push([`${p.name} › Series`, 'i-nav-series', () => openWorkspace(p.id, 'series')]);
  }
  return cmds;
}
function buildPalette() {
  const q = $('#palInput').value.trim().toLowerCase();
  const toks = q.split(/\s+/).filter(Boolean);
  let items = paletteCommands().filter(([l]) => toks.every((t) => l.toLowerCase().includes(t))).map(([label, icon, run]) => ({ label, icon, run }));
  if (q.length >= 2 && ws.pid && ws.items.length) {
    const hits = ws.items.filter((i) => toks.every((t) => nameLc(i).includes(t))).slice(0, 8);
    items = items.concat(hits.map((i) => ({ label: i.name, sub: `${KIND_LABEL[kindOf(i)]} · ${i.group}`, icon: i.kind === 'movie' ? 'i-nav-movie' : i.kind === 'series' ? 'i-nav-series' : 'i-nav-live', run: () => openItem(i) })));
  }
  pal.items = items.slice(0, 40);
  pal.sel = Math.min(pal.sel, Math.max(0, pal.items.length - 1));
  $('#palList').innerHTML = pal.items.length
    ? pal.items.map((it, i) => `<button class="pal-item${i === pal.sel ? ' on' : ''}" data-i="${i}" role="option"><svg class="ic"><use href="#${it.icon}"/></svg><span class="name">${esc(it.label)}</span>${it.sub ? `<span class="muted">${esc(it.sub)}</span>` : ''}</button>`).join('')
    : '<div class="empty">No results</div>';
  const on = $('#palList .on');
  if (on) on.scrollIntoView({ block: 'nearest' });
}
function openPalette() { const d = $('#paletteDlg'); if (d.open) return; $('#palInput').value = ''; pal.sel = 0; buildPalette(); d.showModal(); $('#palInput').focus(); }
function runPalette(i) { const it = pal.items[i]; $('#paletteDlg').close(); if (it) setTimeout(it.run, 0); }
$('#btnPalette').addEventListener('click', openPalette);
$('#palInput').addEventListener('input', () => { pal.sel = 0; buildPalette(); });
$('#palInput').addEventListener('keydown', (e) => {
  if (e.key === 'ArrowDown') { e.preventDefault(); pal.sel = Math.min(pal.items.length - 1, pal.sel + 1); buildPalette(); }
  else if (e.key === 'ArrowUp') { e.preventDefault(); pal.sel = Math.max(0, pal.sel - 1); buildPalette(); }
  else if (e.key === 'Enter') { e.preventDefault(); runPalette(pal.sel); }
});
$('#palList').addEventListener('click', (e) => { const b = e.target.closest('.pal-item'); if (b) runPalette(+b.dataset.i); });
$('#paletteDlg').addEventListener('mousedown', (e) => { if (e.target === $('#paletteDlg')) $('#paletteDlg').close(); });

const SHORTCUTS = [
  ['Everywhere', [['Ctrl K', 'Command palette'], ['Ctrl F', 'Search all playlists'], ['Ctrl R', 'Recently viewed'], ['Ctrl B', 'Show / hide the side list (or menu)'], ['Alt ←', 'Back'], ['/', 'Focus the search box'], ['?', 'This list']]],
  ['Player', [['Space / K', 'Play / pause'], ['F', 'Full screen'], ['M', 'Mute'], ['D', 'Add / remove favorite'], ['I', 'Stream info'], ['← →', 'Seek 5 seconds (movies, episodes)'], ['↑ ↓', 'Volume'], ['Esc', 'Leave full screen / close details']]],
  ['Multi view', [['1 – 4', 'Choose which picture has sound'], ['F', 'Full screen the picture with sound'], ['M', 'Mute all'], ['Double-click', 'Full screen one picture']]],
  ['Live TV', [['0 – 9', 'Type a channel number'], ['Page ↑ / ↓', 'Previous / next channel'], ['[ / ]', 'Previous / next channel']]],
];
function openHelp() {
  $('#helpBody').innerHTML = SHORTCUTS.map(([t, rows]) => `<h3>${t}</h3><dl>${rows.map(([k, d]) => `<dt>${k.split(' ').map((x) => (/^[/+–]$/.test(x) ? x : `<kbd>${esc(x)}</kbd>`)).join(' ')}</dt><dd>${esc(d)}</dd>`).join('')}</dl>`).join('');
  if (!$('#helpDlg').open) $('#helpDlg').showModal();
}
$('#helpClose').addEventListener('click', () => $('#helpDlg').close());
$('#helpDlg').addEventListener('mousedown', (e) => { if (e.target === $('#helpDlg')) $('#helpDlg').close(); });

/* ─────────────────────────────── keyboard shortcuts ─────────────────────────────── */
let numBuf = '';
let numTimer = 0;
function flash(text) {
  let el = $('#flash');
  if (!el) { el = document.createElement('div'); el.id = 'flash'; el.className = 'flash'; document.body.appendChild(el); }
  el.textContent = text; el.hidden = false;
  clearTimeout(el._t); el._t = setTimeout(() => { el.hidden = true; }, 1300);
}
function focusContextSearch() { const i = $('#topInput'); i.focus(); i.select(); }

function onAppKeydown(e) {
  const mod = e.ctrlKey || e.metaKey;
  const key = e.key;
  const tag = e.target.tagName;
  const typing = ['INPUT', 'TEXTAREA', 'SELECT'].includes(tag) || e.target.isContentEditable;
  const k = key.length === 1 ? key.toLowerCase() : key;

  if (mod && k === 'k') { e.preventDefault(); openPalette(); return; }
  if (mod && k === 'f') { e.preventDefault(); focusContextSearch(); return; }
  if (mod && k === 'r' && !e.shiftKey) { e.preventDefault(); go('recent'); return; }
  if (mod && k === 'b') { e.preventDefault(); if (ui.route === 'ws' && !$('#wsSideToggle').hidden) toggleWsSide(); return; }
  if (e.altKey && key === 'ArrowLeft') { e.preventDefault(); goBack(); return; }
  if (document.querySelector('dialog[open]')) return;
  if (typing) { if (key === 'Escape') e.target.blur(); return; }
  if (mod || e.altKey) return;
  if (!$('#menu').hidden && key === 'Escape') { $('#menu').hidden = true; return; }
  if (key === 'Escape' && siOpen()) { siHide(); return; }

  const onButton = tag === 'BUTTON' || tag === 'A';
  const onVideo = tag === 'VIDEO';
  if (key === '?') { e.preventDefault(); openHelp(); return; }
  if (key === '/') { e.preventDefault(); focusContextSearch(); return; }
  if (ui.route === 'multiview') return;     // Multi view has its own keys (multiview.js)
  if (key === 'Escape') { if (!document.fullscreenElement && ui.route === 'ws' && ws.detail) goBack(); return; }
  if (/^[0-9]$/.test(key) && ui.route === 'ws' && ws.mode === 'live' && ws.items.length) {
    numBuf += key; flash('Channel ' + numBuf);
    clearTimeout(numTimer);
    numTimer = setTimeout(() => {
      const n = Number(numBuf); numBuf = '';
      const ch = ws.items.find((c) => Number(c.num) === n);
      if (ch) { playChannel(ch); scrollLiveTo(ch.uid); } else flash('No channel ' + n);
    }, 1200);
    return;
  }
  if (key === 'PageUp' || key === '[') { e.preventDefault(); zap(-1); return; }
  if (key === 'PageDown' || key === ']') { e.preventDefault(); zap(1); return; }
  if (!state.current) return;
  if ((key === ' ' && !onButton && !onVideo) || k === 'k') { e.preventDefault(); togglePlay(); }
  else if (k === 'f') { e.preventDefault(); toggleFullscreen(); }
  else if (k === 'm') toggleMute();
  else if (k === 'd') toggleFavItem(playerFavItem(state.current));
  else if (k === 'i') siToggle();
  else if (!onVideo && key === 'ArrowLeft') { e.preventDefault(); seekBy(-5); }
  else if (!onVideo && key === 'ArrowRight') { e.preventDefault(); seekBy(5); }
  else if (!onVideo && key === 'ArrowUp') { e.preventDefault(); changeVolume(0.05); }
  else if (!onVideo && key === 'ArrowDown') { e.preventDefault(); changeVolume(-0.05); }
}
document.addEventListener('keydown', onAppKeydown);
onPipDoc('keydown', onAppKeydown);   // the same shortcuts in the picture-in-picture window
