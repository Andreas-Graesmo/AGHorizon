'use strict';
/* The player on a Samsung TV: Samsung's AVPlay (webapis.avplay), which plays HLS, MPEG-TS, MP4 and MKV with the TV's
   own decoders, behind the page, full screen; the controls are drawn here in HTML and steered with the remote as
   the Android TV app's are (android/…/PlayerController.kt, PlayerControls.kt): on live TV ▲ ▼ change channel and the
   digits pick one, on a film ◀ ▶ skip 15 s, OK shows the controls, Back hides them and then leaves. What happens is
   told to the page as the Android app tells it: window.tvNative({ type, token, pos, dur, … }) (tv.js).
   Without AVPlay (a computer, while testing) a <video> stands in for it. */

const tzPlayer = (() => {
  const SKIP = 15e3, HIDE_MS = 5000, BANNER_MS = 4000, LIVE_RETRIES = 3;
  const av = window.webapis && window.webapis.avplay;
  let req = null;          // what plays: the page's request (tv.js tvPlay)
  let shown = false, picking = null, hideTimer = 0, bannerTimer = 0, tickTimer = 0, lastTime = 0, retries = 0, subTimer = 0;
  let pos = 0, dur = 0, paused = false, failed = false;
  let video = null;        // the stand-in, without AVPlay

  /* ── the elements ── */
  const root = document.createElement('div');
  root.id = 'tzPlayer';
  root.className = 'tzp';
  root.hidden = true;
  root.innerHTML = `${av ? '<object id="tzAv" type="application/avplayer"></object>' : '<video id="tzVideo" playsinline></video>'}
    <div class="tzp-sub" id="tzSub" hidden></div>
    <div class="tzp-msg" id="tzMsg" hidden></div>
    <div class="tzp-spin" id="tzSpin" hidden></div>
    <div class="tzp-top" id="tzTop"><div><b id="tzTitle"></b><span id="tzSubline"></span></div><span class="tzp-clock" id="tzClock"></span></div>
    <div class="tzp-ctl" id="tzCtl">
      <button class="tzp-next" id="tzNext" hidden><svg class="ic fill"><use href="#i-play"/></svg><span>Next episode</span></button>
      <div class="tzp-prog" id="tzProg"><b id="tzProgTitle"></b><div class="tzp-bar"><i id="tzProgBar"></i></div><span id="tzProgNext"></span></div>
      <div class="tzp-seek" id="tzSeekRow"><span id="tzPos">0:00</span><div class="tzp-bar tzp-seekbar" id="tzSeek" tabindex="-1"><i id="tzSeekBar"></i><b id="tzSeekThumb"></b></div><span id="tzDur">–:––</span></div>
      <div class="tzp-row">
        <div class="tzp-left"><button id="tzAudio" title="Audio"><svg class="ic"><use href="#i-audio"/></svg></button><button id="tzSubs" title="Subtitles"><svg class="ic"><use href="#i-cc"/></svg></button></div>
        <div class="tzp-mid"><button id="tzBack" class="tzp-skip" title="Back 15 seconds"><svg class="ic"><use href="#i-back15"/></svg></button><button id="tzPlay" class="tzp-play"><svg class="ic fill"><use href="#i-pause"/></svg></button><button id="tzFwd" class="tzp-skip" title="Forward 15 seconds"><svg class="ic"><use href="#i-fwd15"/></svg></button></div>
        <div class="tzp-right"><span class="tzp-live" id="tzLive" hidden>● LIVE</span></div>
      </div>
    </div>
    <div class="tzp-pick" id="tzPick" hidden></div>`;
  document.addEventListener('DOMContentLoaded', () => document.body.appendChild(root));
  const $p = (id) => root.querySelector('#' + id);

  const fmt = (ms) => {
    const s = Math.max(0, Math.round(ms / 1000)), h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), x = s % 60;
    return h ? `${h}:${String(m).padStart(2, '0')}:${String(x).padStart(2, '0')}` : `${m}:${String(x).padStart(2, '0')}`;
  };
  const clock = (ms) => (typeof fmtTime === 'function' ? fmtTime(ms) : new Date(ms).toTimeString().slice(0, 5));
  const emit = (type, extra = {}) => { if (req && window.tvNative) window.tvNative({ type, token: req.token, pos: pos / 1000, dur: dur / 1000, ...extra }); };

  /* ── AVPlay, or the stand-in ── */
  const engine = av ? {
    open(url, ua) {
      try { av.stop(); av.close(); } catch { /* nothing open */ }
      av.open(url);
      try { av.setStreamingProperty('USER_AGENT', ua || 'VLC/3.0.20 LibVLC/3.0.20'); } catch { /* an older TV */ }
      av.setDisplayRect(0, 0, 1920, 1080);
      try { av.setDisplayMethod('PLAYER_DISPLAY_MODE_LETTER_BOX'); } catch { /* an older TV */ }
      av.setListener({
        onbufferingstart: () => spin(true),
        onbufferingcomplete: () => spin(false),
        oncurrentplaytime: (ms) => { pos = ms; },
        onstreamcompleted: () => ended(),
        onerror: (e) => error(String(e)),
        onsubtitlechange: (duration, text) => subtitle(text, duration),
      });
      return new Promise((ok, no) => av.prepareAsync(ok, (e) => no(new Error(String(e && e.name || e)))));
    },
    play() { av.play(); }, pause() { av.pause(); },
    seek(ms) { av.seekTo(Math.max(0, Math.round(ms))); },
    stop() { try { av.stop(); av.close(); } catch { /* not open */ } },
    duration() { try { return av.getDuration() || 0; } catch { return 0; } },
    tracks() {
      try {
        return av.getTotalTrackInfo().filter((t) => t.type === 'AUDIO' || t.type === 'TEXT').map((t) => {
          let x = {};
          try { x = JSON.parse(t.extra_info || '{}'); } catch { /* none */ }
          const lang = Object.keys(x).filter((k) => /lang/i.test(k)).map((k) => String(x[k] || '').trim()).find(Boolean) || '';
          return { type: t.type, index: t.index, lang: lang.toLowerCase(), channels: +x.channels || 0 };
        });
      } catch { return []; }
    },
    current() {
      const cur = { AUDIO: -1, TEXT: -1 };
      try { for (const s of av.getCurrentStreamInfo()) if (s.type in cur) cur[s.type] = s.index; } catch { /* none */ }
      return cur;
    },
    select(type, index) {
      if (type === 'TEXT') { try { av.setSilentSubtitle(index < 0); } catch { /* an older TV */ } if (index < 0) { subtitle('', 0); return; } }
      av.setSelectTrack(type, index);
    },
  } : {
    async open(url) {
      video = video || $p('tzVideo');
      video.onended = () => ended();
      video.onerror = () => error('The stream could not be played here.');
      video.onwaiting = () => spin(true);
      video.onplaying = () => spin(false);
      video.ontimeupdate = () => { pos = video.currentTime * 1000; };
      if (/m3u8/i.test(url) && typeof loadHls === 'function' && (await loadHls()) && window.Hls && Hls.isSupported()) {
        if (video.hls) video.hls.destroy();
        video.hls = new Hls();
        video.hls.loadSource(url);
        video.hls.attachMedia(video);
      } else video.src = url;
    },
    play() { video.play().catch(() => {}); }, pause() { video.pause(); },
    seek(ms) { video.currentTime = Math.max(0, ms / 1000); },
    stop() { if (!video) return; if (video.hls) { video.hls.destroy(); video.hls = null; } video.removeAttribute('src'); video.load(); },
    duration() { return video && isFinite(video.duration) ? video.duration * 1000 : 0; },
    tracks() { return []; }, current() { return { AUDIO: -1, TEXT: -1 }; }, select() {},
  };

  /* ── open and close ── */
  async function open(r) {
    req = r; failed = false; paused = false; pos = 0; dur = 0; retries = 0; picking = null;
    document.documentElement.classList.add('tz-playing');
    root.hidden = false;
    root.classList.toggle('live', !!r.live);
    $p('tzMsg').hidden = true; $p('tzPick').hidden = true; subtitle('', 0);
    titles(r);
    $p('tzNext').hidden = true;
    start(r.start || 0);
    clearInterval(tickTimer);
    tickTimer = setInterval(tick, 1000);
    if (r.live) banner(true); else show();   // a film: the bar has the focus (◀ ▶ skip, OK pauses)
  }
  async function start(at) {
    const r = req;
    spin(true);
    try {
      // a film's track names from the file, read before AVPlay opens it (a provider that allows one connection
      // would refuse the second one)
      fileTracks = null;
      if (!r.live) { const f = await tzMkv.tracks(r.url); if (req !== r) return; fileTracks = f; }
      await engine.open(r.url, r.ua);
      if (req !== r) return;
      if (at > 0) engine.seek(at * 1000);
      engine.play();
      spin(false);
      dur = engine.duration();
      pickWanted();
    } catch (e) { if (req === r) error(e.message); }
  }
  function close(reason = 'closed') {
    if (!req) return;
    if (reason === 'closed') emit('closed');
    req = null;
    engine.stop();
    clearInterval(tickTimer); clearTimeout(hideTimer); clearTimeout(bannerTimer);
    shown = false; picking = null;
    root.classList.remove('shown', 'banner');
    root.hidden = true;
    document.documentElement.classList.remove('tz-playing');
  }
  function ended() {
    if (!req) return;
    if (req.live) return error('The channel stopped.');
    pos = dur;
    emit('ended');
  }
  function error(msg) {
    if (!req) return;
    if (req.live && retries < LIVE_RETRIES) { retries++; setTimeout(() => req && start(0), 1500); return; }   // a live stream that drops: tuned in again
    failed = true;
    spin(false);
    const m = $p('tzMsg');
    m.innerHTML = `<b>Couldn’t play this</b><span>${esc(msg || 'The stream may be offline, or the provider’s connection limit used up.')}</span><small>Back to leave</small>`;
    m.hidden = false;
  }
  const spin = (on) => { $p('tzSpin').hidden = !on; };
  function subtitle(text, ms) {
    const el = $p('tzSub');
    clearTimeout(subTimer);
    el.textContent = String(text || '').replace(/<[^>]+>/g, '');
    el.hidden = !text;
    if (text && ms > 0) subTimer = setTimeout(() => { el.hidden = true; }, ms);
  }

  /* ── what shows ── */
  function titles(r) {
    $p('tzTitle').textContent = r.title || '';
    $p('tzSubline').textContent = r.sub || '';
  }
  function tick() {
    if (!req) return;
    $p('tzClock').textContent = clock(Date.now());
    if (!dur) dur = engine.duration();
    if (!req.live) {
      const pct = dur ? Math.min(100, (pos / dur) * 100) : 0;
      $p('tzSeekBar').style.width = pct + '%';
      $p('tzSeekThumb').style.left = pct + '%';
      $p('tzPos').textContent = fmt(pos);
      $p('tzDur').textContent = dur ? fmt(dur) : '–:––';
      // the credits: the last 5 minutes, or the last tenth of a short episode (as on a computer)
      const near = !!req.nextEp && dur > 60e3 && dur - pos <= Math.min(300e3, dur / 10);
      if ($p('tzNext').hidden === near) { if (!near && document.activeElement === $p('tzNext')) focus($p('tzPlay')); $p('tzNext').hidden = !near; }
    } else {
      const now = req.now;
      $p('tzProg').hidden = !now;
      if (now) {
        $p('tzProgTitle').textContent = `${clock(now[0])} – ${clock(now[1])}   ${now[2] || ''}`;
        $p('tzProgBar').style.width = Math.max(0, Math.min(100, ((Date.now() - now[0]) / (now[1] - now[0])) * 100)) + '%';
        $p('tzProgNext').textContent = req.next ? `Next ${clock(req.next[0])} · ${req.next[2] || ''}` : '';
      }
    }
    $p('tzPlay').innerHTML = `<svg class="ic fill"><use href="#${paused ? 'i-play' : 'i-pause'}"/></svg>`;
    if (Date.now() - lastTime > 10e3 && !req.live) { lastTime = Date.now(); emit('time'); }
  }
  function show(focusPlay) {
    if (!req || failed) return;
    shown = true;
    root.classList.add('shown');
    root.classList.remove('banner');
    $p('tzSeekRow').hidden = !!req.live;
    $p('tzProg').hidden = !req.live || !req.now;   // the programme on now: live TV only
    $p('tzLive').hidden = !req.live;
    $p('tzBack').hidden = $p('tzFwd').hidden = !!req.live;
    tick();
    if (focusPlay || !root.contains(document.activeElement) || document.activeElement.hidden) focus(req.live || focusPlay ? $p('tzPlay') : $p('tzSeek'));
    hideLater();
  }
  function hide() {
    shown = false; picking = null;
    $p('tzPick').hidden = true;
    root.classList.remove('shown');
    clearTimeout(hideTimer);
  }
  function hideLater() { clearTimeout(hideTimer); hideTimer = setTimeout(() => { if (!paused && !picking) hide(); }, HIDE_MS); }
  function banner(on) {
    clearTimeout(bannerTimer);
    root.classList.toggle('banner', on && !shown);
    if (on) bannerTimer = setTimeout(() => root.classList.remove('banner'), BANNER_MS);
  }
  const focus = (el) => {
    if (!el) return;
    root.querySelectorAll('.focus').forEach((x) => x.classList.remove('focus'));
    el.classList.add('focus');
    if (el.focus) el.focus({ preventScroll: true });
    tz.focused = el;
    // the track list scrolls with the focus (the focus here is a class: the browser doesn't scroll to it)
    const box = el.parentElement;
    if (box && box.id === 'tzPick') {
      const top = el.offsetTop - box.clientTop, bottom = top + el.offsetHeight;
      if (top < box.scrollTop + 40) box.scrollTop = Math.max(0, top - 40);
      else if (bottom > box.scrollTop + box.clientHeight - 8) box.scrollTop = bottom - box.clientHeight + 8;
    }
  };
  const tz = { focused: null };

  /* ── doing things ── */
  function togglePlay() {
    if (failed) return;
    paused = !paused;
    if (paused) engine.pause(); else engine.play();
    tick();
    show(paused);
    if (!paused) hideLater();
  }
  function skip(ms) { if (!req || req.live || failed) return; pos = Math.max(0, Math.min(dur || Infinity, pos + ms)); engine.seek(pos); tick(); show(); }

  // the tracks with names: the language and name from the file (an MKV: tizen-mkv.js) or what AVPlay tells,
  // "Subtitles 2" when neither knows
  const ISO3 = { eng: 'en', nor: 'no', nob: 'nb', nno: 'nn', swe: 'sv', dan: 'da', fin: 'fi', isl: 'is', ice: 'is', deu: 'de', ger: 'de', fra: 'fr', fre: 'fr',
    spa: 'es', ita: 'it', por: 'pt', nld: 'nl', dut: 'nl', pol: 'pl', ces: 'cs', cze: 'cs', slk: 'sk', slo: 'sk', hun: 'hu', ron: 'ro', rum: 'ro', bul: 'bg',
    ell: 'el', gre: 'el', tur: 'tr', rus: 'ru', ukr: 'uk', srp: 'sr', hrv: 'hr', bos: 'bs', slv: 'sl', sqi: 'sq', alb: 'sq', mkd: 'mk', mac: 'mk', est: 'et',
    lav: 'lv', lit: 'lt', ara: 'ar', heb: 'he', fas: 'fa', per: 'fa', urd: 'ur', hin: 'hi', ben: 'bn', pan: 'pa', tam: 'ta', tel: 'te', tha: 'th', vie: 'vi',
    ind: 'id', msa: 'ms', may: 'ms', fil: 'tl', tgl: 'tl', zho: 'zh', chi: 'zh', jpn: 'ja', kor: 'ko', som: 'so', amh: 'am', swa: 'sw', kur: 'ku', kat: 'ka',
    geo: 'ka', hye: 'hy', arm: 'hy', aze: 'az' };
  const iso1 = (code) => { const c = String(code || '').toLowerCase().split(/[-_]/)[0]; return ISO3[c] || (c === 'und' ? '' : c); };
  const langName = (code) => {
    const c = iso1(code);
    if (!c) return '';
    try { const n = new Intl.DisplayNames(['en'], { type: 'language' }).of(c); return n && n.toLowerCase() !== c ? n : c.toUpperCase(); } catch { return c.toUpperCase(); }
  };
  const CH = { 1: 'mono', 2: 'stereo', 6: '5.1', 8: '7.1' };
  let fileTracks = null;   // the file's own list (tizen-mkv.js), for what plays
  function named() {
    const ts = engine.tracks(), seen = { AUDIO: 0, TEXT: 0 };
    return ts.map((t) => {
      const n = seen[t.type]++, f = fileTracks && fileTracks[t.type === 'AUDIO' ? 'audio' : 'text'][n];
      const lang = iso1((f && f.lang) || t.lang);
      const lname = langName(lang), name = f && f.name && f.name.toLowerCase() !== lname.toLowerCase() ? f.name : '';
      const parts = [lname && name && !name.toLowerCase().includes(lname.toLowerCase()) ? `${lname} · ${name}` : name || lname];
      if (f && f.forced && !/forced/i.test(name)) parts.push('forced');
      if (t.type === 'AUDIO' && t.channels) parts.push(CH[t.channels] || `${t.channels} ch`);
      const label = parts.filter(Boolean).join(' · ') || `${t.type === 'AUDIO' ? 'Audio' : 'Subtitles'} ${n + 1}`;
      return { ...t, lang, label };
    });
  }

  // the tracks wanted from the start: the language the page asked for
  function pickWanted() {
    setTimeout(() => {
      if (!req) return;
      const ts = named();
      const a = req.audioLang && ts.find((t) => t.type === 'AUDIO' && t.lang.startsWith(req.audioLang.slice(0, 2)));
      if (a) engine.select('AUDIO', a.index);
      const s = req.subLang && ts.find((t) => t.type === 'TEXT' && t.lang.startsWith(req.subLang.slice(0, 2)));
      if (s) engine.select('TEXT', s.index); else engine.select('TEXT', -1);
    }, 800);
  }
  // the menu of sound or subtitle tracks
  function pick(type) {
    const ts = named().filter((t) => t.type === type);
    const cur = engine.current()[type];
    const items = type === 'TEXT' ? [{ index: -1, label: 'Off', lang: '' }, ...ts] : ts;
    const menu = $p('tzPick');
    if (!ts.length) { menu.innerHTML = `<div class="tzp-pick-t">${type === 'AUDIO' ? 'Audio' : 'Subtitles'}</div><p>None in this stream</p>`; }
    else menu.innerHTML = `<div class="tzp-pick-t">${type === 'AUDIO' ? 'Audio' : 'Subtitles'}</div>` + items.map((t, i) => `<button data-i="${i}" class="${t.index === cur || (t.index === -1 && cur < 0) ? 'on' : ''}">${esc(t.label || `Track ${t.index + 1}`)}</button>`).join('');
    menu.hidden = false;
    picking = { type, items };
    focus(menu.querySelector('button.on') || menu.querySelector('button'));
  }
  function picked(i) {
    const t = picking.items[i];
    engine.select(picking.type, t.index);
    emit('picked', { audio: picking.type === 'AUDIO', lang: t.lang || (t.index < 0 ? 'off' : '') });
    $p('tzPick').hidden = true;
    const from = picking.type === 'AUDIO' ? $p('tzAudio') : $p('tzSubs');
    picking = null;
    focus(from);
    hideLater();
  }

  /* ── the remote, while the player is up (before tv.js gets the key) ── */
  const KEY = { 37: 'left', 38: 'up', 39: 'right', 40: 'down', 13: 'ok', 10009: 'back', 27: 'back', 8: 'back', 415: 'play', 19: 'pause', 10252: 'playpause', 413: 'stop', 417: 'ff', 412: 'rw', 427: 'chup', 428: 'chdown', 33: 'chup', 34: 'chdown' };
  function rowOf(el) {
    if (!el) return '';
    if (el === $p('tzNext')) return 'next';
    if (el === $p('tzSeek')) return 'seek';
    if (el.closest('.tzp-row')) return 'buttons';
    return '';
  }
  const visibleButtons = () => [...root.querySelectorAll('.tzp-row button')].filter((b) => !b.hidden);
  function onKey(e) {
    if (!req) return false;
    const k = e.keyCode >= 48 && e.keyCode <= 57 ? 'digit' : KEY[e.keyCode];
    if (!k) return true;   // nothing else gets keys while the player is up
    const first = !e.repeat;
    if (k === 'back') { if (!first) return true; if (picking) { $p('tzPick').hidden = true; const t = picking.type; picking = null; focus(t === 'AUDIO' ? $p('tzAudio') : $p('tzSubs')); } else if (shown && !failed) hide(); else close(); return true; }
    if (k === 'stop') { if (first) close(); return true; }
    if (k === 'digit') { if (first && req.live) emit('digit', { n: e.keyCode - 48 }); return true; }
    if (k === 'chup' || k === 'chdown') { if (first) emit(req.live ? 'zap' : 'skip', { delta: k === 'chup' ? 1 : -1 }); return true; }
    if (failed) return true;
    if (k === 'playpause' || k === 'play' || k === 'pause') { if (first && (k === 'playpause' || (k === 'play') === paused)) togglePlay(); return true; }
    if (k === 'ff' || k === 'rw') { skip(k === 'ff' ? SKIP : -SKIP); return true; }
    if (picking) {
      const bs = [...$p('tzPick').querySelectorAll('button')], i = bs.indexOf(tz.focused);
      if (k === 'up' || k === 'down') focus(bs[Math.max(0, Math.min(bs.length - 1, i + (k === 'down' ? 1 : -1)))]);
      else if (k === 'ok' && first && i >= 0) picked(+bs[i].dataset.i);
      hideLater();
      return true;
    }
    if (!shown) {
      if (k === 'up' || k === 'down') { if (first) { if (req.live) emit('zap', { delta: k === 'up' ? -1 : 1 }); else show(); } return true; }
      if (k === 'left' || k === 'right') { if (!req.live) skip(k === 'right' ? SKIP : -SKIP); else show(); return true; }
      if (k === 'ok') { if (first) show(); return true; }
      return true;
    }
    hideLater();
    const f = tz.focused, row = rowOf(f);
    if (row === 'seek') {
      if (k === 'left' || k === 'right') skip(k === 'right' ? SKIP : -SKIP);
      else if (k === 'ok' && first) togglePlay();
      else if (k === 'up' && !$p('tzNext').hidden) focus($p('tzNext'));
      else if (k === 'down') focus($p('tzPlay'));
      return true;
    }
    if (row === 'next') {
      if (k === 'ok' && first) emit('next');
      else if (k === 'down') focus($p('tzSeek'));
      return true;
    }
    // the buttons
    const bs = visibleButtons(), i = bs.indexOf(f);
    if (k === 'left' || k === 'right') focus(bs[Math.max(0, Math.min(bs.length - 1, i + (k === 'right' ? 1 : -1)))] || $p('tzPlay'));
    else if (k === 'up') { if (req.live) { if (first) emit('zap', { delta: -1 }); } else focus($p('tzSeek')); }
    else if (k === 'down') { if (req.live && first) emit('zap', { delta: 1 }); }
    else if (k === 'ok' && first && f) f.click();
    return true;
  }
  root.addEventListener('click', (e) => {
    const b = e.target.closest('button');
    if (!b) return;
    if (b.id === 'tzPlay') togglePlay();
    else if (b.id === 'tzBack') skip(-SKIP);
    else if (b.id === 'tzFwd') skip(SKIP);
    else if (b.id === 'tzAudio') pick('AUDIO');
    else if (b.id === 'tzSubs') pick('TEXT');
    else if (b.id === 'tzNext') emit('next');
    else if (b.dataset.i && picking) picked(+b.dataset.i);
  });

  return {
    open, close, onKey,
    banner(j) {
      if (!req || j.token !== req.token) return;
      if (j.now !== undefined) { req.now = j.now; req.next = j.next; }
      req.title = j.title != null ? j.title : req.title; req.sub = j.sub != null ? j.sub : req.sub;
      titles(req);
      tick();
      if (j.show) banner(true);
    },
  };
})();
