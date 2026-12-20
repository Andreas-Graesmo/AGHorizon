'use strict';
/* AG Horizon – player: hls.js / mpegts.js / native, ffmpeg compatibility mode, custom seek bar, picture mirroring. */

const video = $('#video');
const overlay = $('#overlay');
let hlsPlayer = null;
let tsPlayer = null;
let playToken = 0;

/* Compatibility mode: the server converts the stream with ffmpeg (H.264 + AAC, fragmented MP4). */
const tcState = { on: false, vod: false, offset: 0, duration: 0, video: 'h264', hdr: false, subs: [], sid: '', audio: null, apid: null };   // audio / apid: which sound track (audio.js)
let checkTimer = 0;
let tcSeeking = false;
// A restart of the same video (another sound track, subtitles read from the stream): go on exactly here, not at the
// saved progress (which skips the first 10 s and isn't saved every second).
let resumeAt = null;
// A film playing repackaged (/api/remux): its id there and its text subtitle tracks, which subtitles.js reads from it.
let remuxNow = null;
// What the stream info panel (streaminfo.js) needs that only the player knows: how this stream plays (kind), the
// codecs hls.js reported, what mpegts.js read from the stream (media), and what /api/remux read from the film (remux).
// Emptied with each new stream.
const pInfo = { kind: '', codecs: null, media: null, remux: null };
const compatMode = () => LS.get('tuner.compat', 'auto'); // 'auto' | 'always' | 'off'
// Each conversion also writes the stream's text subtitles (tcState.subs) under a new id, read by subtitles.js.
function tcUrl(ch, p, start) {
  tcState.sid = Math.random().toString(36).slice(2, 10) + Date.now().toString(36);
  const subs = tcState.subs && tcState.subs.length ? `&subs=${tcState.subs.join(',')}&sid=${tcState.sid}` : '';
  const audio = tcState.apid != null ? `&apid=${tcState.apid}` : tcState.audio != null ? `&audio=${tcState.audio}` : '';
  // kept HEVC through WebKit's MSE comes as fragmented MP4 (it takes no Matroska); HDR converted to H.264 is tone mapped
  const fmt = tcState.video === 'hevc' && tcViaMse ? '&fmt=mp4' : '';
  const hdr = tcState.video === 'h264' && tcState.hdr ? '&hdr=1' : '';
  return `${location.origin}/api/transcode?url=${enc(ch.url)}${uaParam(p)}&video=${tcState.video}${fmt}${hdr}${start > 0 ? `&start=${start.toFixed(3)}` : ''}${audio}${subs}`;
}
/* WebKit's own player on macOS (the Tauri app's WKWebView, and Safari) refuses the conversion as <video src>: it is a
   stream with no length and no byte ranges. There the same fragmented MP4 is fetched and fed
   to MSE instead; everywhere else the element reads the address itself, as before. */
const tcViaMse = (() => {
  const ua = navigator.userAgent;
  if (LS.get('tuner.tcMse', false) && window.MediaSource) return true;   // to try this path in any browser (tests)
  return !TV && /Mac OS X|Macintosh/.test(ua) && /AppleWebKit/.test(ua) && !/Chrome|Chromium|Edg\//.test(ua) && !!(window.ManagedMediaSource || window.MediaSource);
})();
const tcFeeds = new WeakMap();   // <video> -> { ac, url }: the conversion it is being fed
function tcDetach(v) {
  const f = tcFeeds.get(v);
  if (!f) return;
  tcFeeds.delete(v);
  f.ac.abort();   // hangs up on the server, which stops its ffmpeg
  URL.revokeObjectURL(f.url);
}
function tcAttach(v, url) {
  tcDetach(v);
  if (!tcViaMse) { v.src = url; return; }
  const MS = window.ManagedMediaSource || window.MediaSource;
  const ms = new MS();
  if (window.ManagedMediaSource && MS === window.ManagedMediaSource) v.disableRemotePlayback = true;   // ManagedMediaSource needs it
  const f = { ac: new AbortController(), url: URL.createObjectURL(ms) };
  tcFeeds.set(v, f);
  v.src = f.url;
  ms.addEventListener('sourceopen', () => tcFeed(v, ms, url, f.ac.signal), { once: true });
}
async function tcFeed(v, ms, url, signal) {
  const end = (err) => { try { if (ms.readyState === 'open') ms.endOfStream(err); } catch { /* closed meanwhile */ } };   // 'network' / 'decode' reach v.onerror
  try {
    const r = await fetch(url, { signal });
    if (!r.ok || !r.body) return end('network');
    const MS = window.ManagedMediaSource || window.MediaSource;
    let type = /[?&]video=hevc\b/.test(url) ? 'video/mp4; codecs="hvc1.2.4.L153.B0, mp4a.40.2"' : 'video/mp4; codecs="avc1.640028, mp4a.40.2"';
    if (!MS.isTypeSupported(type)) type = 'video/mp4';
    const sb = ms.addSourceBuffer(type);
    // the stream's own times ('segments', the default): in 'sequence' mode WebKit misplaces H.264 with B-frames (the
    // converted picture starts 0.4 s in and never shows a frame) and the player waited forever (#76). ffmpeg's output
    // starts near 0 on its own. The playhead goes to the first frame once it is here, should that be later than 0.
    const done = () => new Promise((res) => sb.addEventListener('updateend', res, { once: true }));
    let started = false;
    const reader = r.body.getReader();
    for (;;) {
      const { value, done: last } = await reader.read();
      if (last) break;
      if (signal.aborted) return;
      // keep about a minute behind the playhead, and no more than two minutes ahead (ffmpeg waits meanwhile)
      const b = sb.buffered;
      if (b.length && v.currentTime - b.start(0) > 60) { sb.remove(b.start(0), v.currentTime - 30); await done(); }
      while (b.length && b.end(b.length - 1) - v.currentTime > 120 && !signal.aborted) await new Promise((res) => setTimeout(res, 500));
      for (let tries = 0; ; tries++) {
        try { sb.appendBuffer(value); await done(); break; } catch (e) {
          if (e.name !== 'QuotaExceededError' || tries > 20 || signal.aborted) throw e;
          const bb = sb.buffered;
          if (bb.length && v.currentTime - bb.start(0) > 5) { sb.remove(bb.start(0), v.currentTime - 2); await done(); } else await new Promise((res) => setTimeout(res, 500));
        }
      }
      if (!started && sb.buffered.length) {
        started = true;
        if (v.currentTime < sb.buffered.start(0)) v.currentTime = sb.buffered.start(0);
      }
    }
    end();
  } catch (e) {
    if (!signal.aborted) end(e && e.name === 'QuotaExceededError' ? 'decode' : 'network');
  }
}
// Catch-up (a programme from the archive) plays as one stream from where it was asked for: its place in the programme
// is where that stream starts (catchup.from) plus how far it has played since its first frame (cuZero).
let cuZero = 0;
const cuOf = () => state.current && state.current.catchup;
const curTime = () => {
  if (castOn()) return castTime();
  if (castLan) return castLan.offset + video.currentTime;
  const cu = cuOf();
  if (cu) return Math.max(0, (cu.from || 0) + video.currentTime - cuZero);
  return tcState.on && tcState.vod ? tcState.offset + video.currentTime : video.currentTime;
};
const durTime = () => {
  if (castOn()) return castDur();
  if (castLan && castLan.offset && castLan.media.duration) return castLan.media.duration;
  const cu = cuOf();
  if (cu) return (cu.end - cu.start) / 1000;
  return tcState.on && tcState.vod ? tcState.duration : video.duration;
};
video.addEventListener('loadedmetadata', () => {
  const cu = cuOf();
  if (!cu) return;
  cuZero = video.buffered.length ? video.buffered.start(0) : video.currentTime;
  if (cu.skip > 1) video.currentTime = cuZero + cu.skip;   // the seconds past the whole minute it was asked from
});
// Seek in a catch-up programme: within what has arrived, at once; else the archive is asked again from there
let cuSeekId = 0;
async function cuSeek(t) {
  const c = state.current, cu = cuOf();
  if (!cu) return;
  const len = (cu.end - cu.start) / 1000;
  t = Math.max(0, Math.min(len - 5, t));
  const v = cuZero + t - (cu.from || 0);
  const b = video.buffered;
  for (let i = 0; i < b.length; i++) if (v >= b.start(i) && v <= b.end(i) - 2) { video.currentTime = v; return; }
  const id = ++cuSeekId;
  showOverlay('loading', 'Seeking…');
  try {
    const next = await catchupItem(liveChannelOf(c), [cu.start, cu.end, cu.title], t);
    if (id !== cuSeekId || state.current !== c) return;
    playChannel(next);
  } catch (e) { toast(`Could not seek: ${e.message}`, 'err'); }
}
// HEVC that the GPU can decode is kept as is: re-encoding 4K HEVC is slower than real time on most PCs (a 2017
// MacBook converted 4K HEVC HDR at half of real time, so those channels stalled). Asked of the MediaSource the player
// is fed through: on a Mac that is WebKit's (ManagedMediaSource), which gets kept HEVC as fragmented MP4.
const hevcOk = (() => { try { const MS = window.ManagedMediaSource || window.MediaSource; return MS.isTypeSupported('video/mp4; codecs="hvc1.2.4.L153.B0"'); } catch { return false; } })();
const tcVideoMode = (codec) => (codec === 'h264' ? 'copy' : codec === 'hevc' && hevcOk && LS.get('tuner.keepHevc', true) ? 'hevc' : 'h264');

// Copied video (and its sound) starts on the keyframe before t, up to a few seconds earlier.
// Ask where that is, so the clock shows where the picture really is.
async function tcStartAt(ch, p, t) {
  if (!(t > 0) || (tcState.video !== 'copy' && tcState.video !== 'hevc')) return t;
  try { const r = await fetch(`/api/keyframe?url=${enc(ch.url)}${uaParam(p)}&t=${t.toFixed(3)}`); if (r.ok) return (await r.json()).t; } catch { /* start at t */ }
  return t;
}

// Codecs per URL, so a video that is checked before playing isn't probed again when it's converted.
// quick: a live channel's sound tracks (audio.js), which a codec check made while playing doesn't have.
const probeCache = new Map();
async function probeOf(ch, p, { quick = false } = {}) {
  const hit = probeCache.get(ch.url);
  if (hit && (!quick || hit.audios)) return hit;
  let info = {};
  try { const r = await fetch(`/api/probe?url=${enc(ch.url)}${uaParam(p)}${quick ? '&quick=1' : ''}`); if (r.ok) info = await r.json(); } catch { /* unknown */ }
  if (info.video) probeCache.set(ch.url, info);
  return info;
}
const NATIVE_VIDEO = ['h264', 'vp8', 'vp9', 'av1'];
const NATIVE_AUDIO = ['aac', 'mp3', 'opus', 'vorbis', 'flac'];
const playsNatively = (info) => (NATIVE_VIDEO.includes(info.video) || (info.video === 'hevc' && hevcOk))
  && (!info.audio || NATIVE_AUDIO.includes(info.audio) || info.audio.startsWith('pcm_'));
// …with the sound track audio.js wants (its codec, not just the first track's)
const playsNativelyWith = (ch, info) => (info.audios && info.audios.length
  ? (NATIVE_VIDEO.includes(info.video) || (info.video === 'hevc' && hevcOk)) && audNativeOk(ch)
  : playsNatively(info));

// Live streams can't be checked before playing without a second connection, but mpegts.js / hls.js know the
// codecs as soon as the first data arrives (codec strings like "ec-3", "hvc1.2.4.L150"). Convert right then
// instead of playing a few seconds without sound, and remember the codecs so the conversion needn't probe.
const BAD_AUDIO = /^(ac-3|ec-3|dts|dt[cehs]|mp4a\.a[56])/i;
const isHevcCodec = (c) => /^(hvc1|hev1)/i.test(c || '');
function earlyCodecCheck(ch, token, videoCodec, audioCodec, soundDropped = false) {
  if (token !== playToken || tcState.on || !state.ffmpeg || compatMode() === 'off') return;
  if (!soundDropped && !BAD_AUDIO.test(audioCodec || '') && !(isHevcCodec(videoCodec) && !hevcOk)) return;
  const vcodec = /^avc/i.test(videoCodec || '') ? 'h264' : isHevcCodec(videoCodec) ? 'hevc' : '';
  if (vcodec) probeCache.set(ch.url, { video: vcodec, audio: audioCodec, duration: 0 });
  setTimeout(() => { if (token === playToken && !tcState.on) startPlayback(ch, ['tc'], token); });   // not from inside the player's own event
}

function playPlan(ch) {
  const base = kindsFor(ch);
  if (!state.ffmpeg || compatMode() === 'off') return base;
  return compatMode() === 'always' ? ['tc'] : [...base, 'tc'];
}

// integrity: the file's SHA-384 (Subresource Integrity), for one from the CDN: anything else in its place isn't run
function loadScript(src, integrity) {
  return new Promise((res, rej) => {
    const s = document.createElement('script');
    if (integrity) { s.integrity = integrity; s.crossOrigin = 'anonymous'; }
    s.src = src; s.onload = res; s.onerror = () => rej(new Error('failed ' + src));
    document.head.appendChild(s);
  });
}
const libPromises = {};
function ensureLib(globalName, sources) {
  if (window[globalName]) return Promise.resolve(true);
  return (libPromises[globalName] ||= (async () => {
    for (const src of sources) {
      try { await loadScript(...[].concat(src)); if (window[globalName]) return true; } catch { /* try next */ }
    }
    return false;
  })());
}
// the app's own copy (scripts/get-vendor.js, checked there), else the same file from the CDN, checked here (the same
// versions and hashes as in get-vendor.js)
const loadHls = () => ensureLib('Hls', ['vendor/hls.min.js',
  ['https://cdn.jsdelivr.net/npm/hls.js@1.7.4/dist/hls.min.js', 'sha384-p9vgU/7IYJWd3I4STrtqxqR/2cAQlhIX7D/HrTnIMEjjcUox165b7se7sxmm3zDg']]);
const loadMpegts = () => ensureLib('mpegts', ['vendor/mpegts.js',
  ['https://cdn.jsdelivr.net/npm/mpegts.js@1.8.2/dist/mpegts.js', 'sha384-sQp+4cJv0jChNCYvgy6W0RSfQZB/w6d3ZTDoIBlY4Uorfw4PLS56T2yM2z47bSkl']]);

function teardown() {
  if (hlsPlayer) { try { hlsPlayer.destroy(); } catch { /* ignore */ } hlsPlayer = null; }
  if (tsPlayer) { try { tsPlayer.pause(); tsPlayer.unload(); tsPlayer.detachMediaElement(); tsPlayer.destroy(); } catch { /* ignore */ } tsPlayer = null; }
  clearTimeout(checkTimer);
  tcState.on = false;
  if (remuxNow) clearTimeout(remuxNow.ladder);
  remuxNow = null;
  remuxDiagStop();
  Object.assign(pInfo, { kind: '', codecs: null, media: null, remux: null });
  liveClock.wall = 0;   // a new stream: live from its first picture (#18)
  $('#tcBadge').hidden = true;
  video.onerror = null;
  castLanReset();   // AirPlay from the network address (cast.js)
  video.pause();
  tcDetach(video);
  video.removeAttribute('src');
  video.load();
}

function showOverlay(kind, title, text) {
  overlay.hidden = false;
  overlay.className = 'overlay' + (kind === 'error' ? ' error' : '');
  overlay.innerHTML = kind === 'loading'
    ? `<div><div class="spinner"></div><p>${esc(title)}</p></div>`
    : `<div><strong>${esc(title)}</strong><p>${setLinks(esc(text || ''))}</p><button class="btn small" data-copy>Copy stream link</button></div>`;
}
const hideOverlay = () => { overlay.hidden = true; };

async function copyLink(item, btn) {
  if (!item) return;
  try { await navigator.clipboard.writeText(item.url); if (btn) { const t = btn.textContent; btn.textContent = 'Copied ✓'; setTimeout(() => { btn.textContent = t; }, 1500); } } catch { prompt('Stream link', item.url); }
}
overlay.addEventListener('click', (e) => { const b = e.target.closest('[data-copy]'); if (b) copyLink(state.current, b); });

// Apple's player can't open Matroska (nor AVI): with no ffmpeg to convert, the app's server repackages such a film as
// HLS (/api/remux), with the same picture and sound, and the player plays that itself.
const remuxOk = (() => {
  const ua = navigator.userAgent;
  return !TV && /AppleWebKit/.test(ua) && !/Chrome|Chromium|Edg\/|Android/.test(ua) && !!video.canPlayType('application/vnd.apple.mpegurl');
})();
function kindsFor(ch) {
  const url = ch.url;
  const path = url.split('?')[0].toLowerCase();
  if (isVod(ch) && !ch.local && !state.ffmpeg && remuxOk && !/\.(mp4|m4v|mov|m3u8?)$/.test(path)) return /\.mkv$/.test(path) ? ['remux'] : ['remux', 'native'];
  if (isVod(ch)) return ['native'];
  if (/\.m3u8?$/.test(path) || /m3u8/.test(url.toLowerCase())) return ['hls'];
  if (/\.(mp4|m4v|webm|mov)$/.test(path)) return ['native'];
  if (/\.mkv$/.test(path)) return ['native', 'ts'];
  if (/\.ts$/.test(path)) return ['ts'];
  return ['ts', 'hls'];
}

async function startPlayback(ch, kinds, token, lastError) {
  if (token !== playToken) return;
  const [kind, ...rest] = kinds;
  const p = playlistById(ch.pid);
  // full address: the player may be in the picture-in-picture window, whose about:blank page can't resolve "/api/…"
  const src = new URL(ch.local ? ch.url : proxied(ch.url, p), location.href).href;
  const fail = (msg) => {
    if (token !== playToken) return;
    if (rest.length) startPlayback(ch, rest, token, msg);
    else {
      const hint = !state.ffmpeg ? ' ffmpeg was not found, so unsupported codecs can’t be converted.'
        : compatMode() === 'off' ? ' Compatibility mode is switched off in Settings › Playback.' : '';
      if (isVod(ch)) showOverlay('error', "Couldn't play this video", `${msg}.${hint} The stream may be offline, or your provider’s connection limit may be used up. You can also copy the link and open it in VLC or mpv.`);
      else showOverlay('error', "Couldn't play this channel", `${msg}.${hint} The stream may be offline, or your subscription may have hit its connection limit.`);
    }
  };
  if (!kind) return fail(lastError || 'No playable format');
  teardown();
  pInfo.kind = kind;
  showOverlay('loading', isVod(ch) ? 'Loading…' : 'Tuning in…');

  if (kind === 'hls') {
    if (!(await loadHls())) {
      if (video.canPlayType('application/vnd.apple.mpegurl')) { video.src = src; video.play().catch(() => {}); return; }
      return fail('The HLS player library could not be loaded');
    }
    if (token !== playToken) return;
    if (!Hls.isSupported()) { video.src = src; video.play().catch(() => {}); return; }
    let netRetries = 0;
    let mediaRetries = 0;
    hlsPlayer = new Hls({ maxBufferLength: 30, liveSyncDurationCount: 3, manifestLoadingMaxRetry: 1, fragLoadingMaxRetry: 3 });
    const h = hlsPlayer;
    h.loadSource(src);
    h.attachMedia(video);
    h.on(Hls.Events.MANIFEST_PARSED, (_e, d) => {
      const lv = (d.levels || [])[0];
      if (lv && lv.audioCodec) earlyCodecCheck(ch, token, lv.videoCodec, lv.audioCodec);   // from the playlist's CODECS, when it lists them
      if (token === playToken && !tcState.on) video.play().catch(() => {});
    });
    h.on(Hls.Events.AUDIO_TRACKS_UPDATED, () => audFromHls(ch, h));   // a playlist per language: the sound button
    h.on(Hls.Events.AUDIO_TRACK_SWITCHED, (_e, d) => { if (state.current === ch && aud.source === 'hls') { aud.cur = d.id; audRender(); } });
    h.on(Hls.Events.BUFFER_CODECS, (_e, d) => {
      // hls.js leaves out sound it can't play (AC-3 / E-AC-3 in MPEG-TS) instead of reporting it: picture but no
      // sound, with no separate audio playlist, means it was dropped. (A truly silent channel just gets its sound converted.)
      const dropped = !!d.video && !d.audio && !h.audioTracks.length;
      const both = d.audiovideo && d.audiovideo.codec ? String(d.audiovideo.codec).split(',') : [];
      if (token === playToken) pInfo.codecs = { video: (d.video && d.video.codec) || both.find((x) => !/^mp4a|^ac-3|^ec-3/i.test(x)) || '', audio: (d.audio && d.audio.codec) || both.find((x) => /^mp4a|^ac-3|^ec-3/i.test(x)) || '' };
      earlyCodecCheck(ch, token, d.video && d.video.codec, d.audio && d.audio.codec, dropped);
    });
    h.on(Hls.Events.ERROR, (_e, d) => {
      if (!d.fatal || token !== playToken) return;
      if (d.type === Hls.ErrorTypes.NETWORK_ERROR && d.details !== 'manifestParsingError' && ++netRetries <= 2) h.startLoad();
      else if (d.type === Hls.ErrorTypes.MEDIA_ERROR && ++mediaRetries <= 2) h.recoverMediaError();
      else fail(`HLS error: ${d.details}`);
    });
  } else if (kind === 'ts') {
    if (!(await loadMpegts()) || !mpegts.isSupported()) return fail('The MPEG-TS player is not available in this browser');
    if (token !== playToken) return;
    // full address: mpegts.js fetches from a worker, which can't resolve "/api/stream…"
    // Catch-up is a recording, not live: the provider sends it faster than it plays, and live's latency chasing then
    // kept jumping ahead in it (it stuttered). It plays as a file, with a buffer, from where it is.
    tsPlayer = ch.catchup
      ? mpegts.createPlayer({ type: 'mpegts', isLive: false, url: new URL(src, location.href).href }, { enableWorker: true, enableStashBuffer: true, stashInitialSize: 1024 * 1024, lazyLoad: true, lazyLoadMaxDuration: 180, lazyLoadRecoverDuration: 60, autoCleanupSourceBuffer: true })
      : mpegts.createPlayer({ type: 'mpegts', isLive: true, url: new URL(src, location.href).href }, { enableWorker: true, liveBufferLatencyChasing: true, lazyLoadMaxDuration: 60 });
    tsPlayer.attachMediaElement(video);
    tsPlayer.on(mpegts.Events.ERROR, (_t, detail) => fail(`Stream error: ${detail}`));
    tsPlayer.on(mpegts.Events.MEDIA_INFO, (mi) => { if (token === playToken) pInfo.media = mi; earlyCodecCheck(ch, token, mi.videoCodec, mi.audioCodec); });
    tsPlayer.load();
    tsPlayer.play().catch(() => {});
  } else if (kind === 'remux') {
    const q = `url=${enc(ch.url)}${uaParam(p)}`;
    let info = null;
    let err = 'This video could not be repackaged for this device';
    try {
      const r = await fetch(`/api/remux/info?${q}`);
      const j = await r.json().catch(() => ({}));
      if (r.ok) info = j; else if (j.error) err = j.error;
    } catch { /* the server didn't answer */ }
    if (token !== playToken) return;
    if (!info) return fail(err);
    pInfo.remux = info;
    const track = audFromRemux(ch, info);
    if (!info.audio.length && info.leftOut.length) {
      toast(`This video’s sound (${[...new Set(info.leftOut.map((t) => audCodecName(t.codec)))].join(', ')}) can’t be played on this device`, 'err');
    }
    remuxNow = { uid: ch.uid, id: info.id, q, track, step: remuxSteps.get(info.id) || 0, tried: [], subs: (info.subs || []).map((s) => ({ index: s.track, lang: s.lang, title: s.name, forced: s.forced, sdh: s.sdh, default: s.default })) };
    await subAutoPlan(ch, { subs: remuxNow.subs });
    if (token !== playToken) return;
    video.onerror = () => fail(video.error && video.error.message ? video.error.message : 'The repackaged video could not be played');
    const resume = progressOf(ch.uid);
    const at = resumeAt != null ? resumeAt : resume && !resume.w && resume.t > 10 ? resume.t : null;
    resumeAt = null;
    remuxLoad(token, at, resume && at === resume.t ? 20 : 1);
    subAfterTc(ch);   // a subtitle track of the film picked automatically: its lines come from the repackaging
    remuxWatch(token);
  } else if (kind === 'tc') {
    showOverlay('loading', 'Converting for playback…');
    const info = await probeOf(ch, p);   // nothing known: a full conversion
    if (token !== playToken) return;
    const vod = isVod(ch);
    const resume = progressOf(ch.uid);
    const dur = vod ? info.duration || 0 : 0;
    const start = vod && resumeAt != null ? resumeAt : vod && resume && !resume.w && resume.t > 10 && (!dur || dur - resume.t > 20) ? resume.t : 0;
    resumeAt = null;
    if (vod) await subAutoPlan(ch, info);   // Settings › Languages › turn on subtitles automatically (once per video)
    if (token !== playToken) return;
    const track = audTcTrack(ch, info);
    Object.assign(tcState, { on: true, vod, offset: start, duration: dur, video: tcVideoMode(info.video), hdr: !!info.hdr, subs: vod ? (info.subs || []).map((s) => s.index) : [], audio: track ? track.n : null, apid: track ? track.pid : null });
    const at = await tcStartAt(ch, p, start);
    if (token !== playToken) return;
    tcState.offset = at;
    $('#tcBadge').hidden = false;
    video.onerror = () => {
      if (token !== playToken) return;
      if (tcState.video !== 'hevc') return fail('The converted stream could not be played');
      tcHevcToH264(ch, p);
    };
    tcAttach(video, tcUrl(ch, p, start));
    video.play().catch(() => {});
    subAfterTc(ch);   // a subtitle track of the stream picked automatically: read it from this conversion
    syncCtl();
  } else {
    // Movies and episodes: check first which sound (and subtitle) tracks they have, and whether they play as they
    // are with the sound wanted. Other links play straight away and are checked while playing.
    if (isVod(ch) && state.ffmpeg) {
      const info = await probeOf(ch, p);
      if (token !== playToken) return;
      audSetTracks(ch, info);
      const subNeedsTc = await subAutoPlan(ch, info);
      if (token !== playToken) return;
      if (rest.includes('tc') && info.video && (!playsNativelyWith(ch, info) || subNeedsTc || sub.stream)) return startPlayback(ch, ['tc'], token);
    } else if (isVod(ch)) {
      await subAutoPlan(ch, {});   // no ffmpeg: subtitles saved with a download can still go on
      if (token !== playToken) return;
    }
    video.src = src;
    video.onerror = () => fail(video.error && video.error.message ? video.error.message : 'The browser could not play this stream');
    const resume = progressOf(ch.uid);
    const at = resumeAt != null ? resumeAt : resume && !resume.w && resume.t > 10 ? resume.t : null;
    resumeAt = null;
    if (isVod(ch) && at != null) {
      video.addEventListener('loadedmetadata', () => { if (token === playToken && video.duration - at > (resume && at === resume.t ? 20 : 1)) video.currentTime = at; }, { once: true });
    }
    video.play().catch(() => {});
  }
}

// The master playlist of a repackaged film, at a level of `simple` (remux.rs): the phone's player turned some films'
// full one down without a word (it asked for nothing after it and waited). Then the next, simpler level is tried after
// a few seconds; the level that worked is kept for the film.
const REMUX_STEPS = ['as it is', 'without the HDR label and channel count', 'picture only', 'picture only, without codecs'];
const remuxSteps = new Map();
async function remuxPlaylists(n) {
  try { const r = await fetch(`/api/remux/${n.id}/log`); if (r.ok) return (await r.json()).playlists || 0; } catch { /* the server didn't answer */ }
  return null;
}
async function remuxLoad(token, at, slack) {
  const n = remuxNow;
  const before = await remuxPlaylists(n);
  if (token !== playToken || remuxNow !== n) return;
  n.tried.push(n.step);
  video.src = `${location.origin}/api/remux/master.m3u8?${n.q}${n.track != null ? `&audio=${n.track}` : ''}${n.step ? `&simple=${n.step}` : ''}`;
  if (at != null) {
    video.addEventListener('loadedmetadata', () => { if (token === playToken && video.duration - at > slack) video.currentTime = at; }, { once: true });
  }
  if (n.step) {
    video.addEventListener('playing', () => {
      if (token === playToken && remuxNow === n) toast(`This film plays with a simpler playlist: ${REMUX_STEPS[n.step]}`);
    }, { once: true });
  }
  video.play().catch(() => {});
  clearTimeout(n.ladder);
  n.ladder = setTimeout(async () => {
    if (token !== playToken || remuxNow !== n || n.step >= REMUX_STEPS.length - 1) return;
    const now = await remuxPlaylists(n);
    if (token !== playToken || remuxNow !== n || now == null || before == null || now > before) return;
    n.step++;
    remuxSteps.set(n.id, n.step);
    remuxLoad(token, video.currentTime > 1 ? video.currentTime : at, slack);
  }, 7000);
}

// A repackaged film that keeps buffering: after 12 s without playing, a short report over the picture (the film's
// make-up, what the server read and how fast, the player's state) to take a screenshot of. Gone once it plays; a tap
// hides it.
let remuxDiagTimer = 0;
const remuxDiagEl = (() => {
  const el = document.createElement('pre');
  el.className = 'remux-diag';
  el.hidden = true;
  el.addEventListener('click', (e) => { e.stopPropagation(); el.hidden = true; el.dataset.dismissed = '1'; });
  video.parentNode.appendChild(el);
  return el;
})();
function remuxDiagStop() { clearInterval(remuxDiagTimer); remuxDiagEl.hidden = true; delete remuxDiagEl.dataset.dismissed; }
function remuxWatch(token) {
  remuxDiagStop();
  let stuckSince = Date.now();
  remuxDiagTimer = setInterval(async () => {
    if (token !== playToken || !remuxNow) { remuxDiagStop(); return; }
    if (video.readyState >= 3 && !video.seeking) { stuckSince = Date.now(); remuxDiagEl.hidden = true; return; }
    if (Date.now() - stuckSince < 12000 || remuxDiagEl.dataset.dismissed) return;
    let j = null;
    try { const r = await fetch(`/api/remux/${remuxNow.id}/log`); if (r.ok) j = await r.json(); } catch { /* the server didn't answer */ }
    if (token !== playToken || !remuxNow) return;
    const b = [];
    for (let k = 0; k < video.buffered.length; k++) b.push(`${video.buffered.start(k).toFixed(1)}-${video.buffered.end(k).toFixed(1)}`);
    const err = video.error ? `error ${video.error.code} ${video.error.message || ''}` : 'no error';
    remuxDiagEl.textContent = [
      `Still loading after ${Math.round((Date.now() - stuckSince) / 1000)} s (tap to hide)`,
      j ? j.about : 'No report from the server',
      `Playlist tried: ${remuxNow.tried.map((k) => REMUX_STEPS[k]).join(' → ')} · playlists asked for: ${j ? j.playlists : '?'}`,
      `Player: at ${video.currentTime.toFixed(1)} s · ready ${video.readyState} · network ${video.networkState} · ${err} · buffered ${b.join(' ') || 'nothing'}`,
      ...(j ? ['Requests:', ...(j.requests || []).slice(-12), 'Reads:', ...j.lines.slice(-8)] : []),
    ].join('\n');
    remuxDiagEl.hidden = false;
  }, 2000);
}

// The HEVC decoder refused the kept HEVC picture after all: convert the picture to H.264 too, from where it is now.
function tcHevcToH264(ch, p) {
  tcState.video = 'h264';
  tcState.offset = tcState.vod ? curTime() : 0;
  tcAttach(video, tcUrl(ch, p, tcState.offset));
  video.play().catch(() => {});
}

// Some streams "play" but show no picture or have no sound (HEVC, DTS, AC-3). Detect that and convert.
function armCodecCheck() {
  clearTimeout(checkTimer);
  if (tcState.on) return armKeptHevcCheck();
  if (!state.ffmpeg || compatMode() === 'off' || !state.current) return;
  const token = playToken;
  const ch = state.current;
  checkTimer = setTimeout(() => {
    if (token !== playToken || tcState.on || video.paused) return;
    const noPicture = video.videoWidth === 0;
    const noSound = typeof video.webkitAudioDecodedByteCount === 'number' && video.webkitAudioDecodedByteCount === 0 && video.currentTime > 2;
    if (noPicture || noSound) startPlayback(ch, ['tc'], token);
  }, 4000);
}
// A conversion that keeps the HEVC picture can fail without an error: Chromium plays the sound of a Matroska stream
// whose HEVC it can't decode and shows no picture. Then convert the picture as well, as video.onerror would.
function armKeptHevcCheck() {
  if (tcState.video !== 'hevc' || !state.current) return;
  const token = playToken;
  const ch = state.current;
  checkTimer = setTimeout(() => {
    if (token !== playToken || !tcState.on || tcState.video !== 'hevc' || video.paused) return;
    if (video.videoWidth === 0) tcHevcToH264(ch, playlistById(ch.pid));
  }, 4000);
}
video.addEventListener('playing', () => { hideOverlay(); armCodecCheck(); });
video.addEventListener('waiting', () => { if (state.current && !video.paused) showOverlay('loading', 'Buffering…'); });
video.addEventListener('canplay', hideOverlay);

// Remember where you stopped in movies / episodes; auto-advance to the next episode.
let lastSave = 0;
video.addEventListener('timeupdate', () => {
  const c = state.current;
  syncCtl();
  const dur = durTime();
  if (!c || (c.kind !== 'movie' && c.kind !== 'episode') || !isFinite(dur) || dur < 60) return;
  const now = Date.now();
  if (now - lastSave < 5000) return;
  lastSave = now;
  const t = curTime(), d = dur;
  state.progress[c.uid] = { t, d, w: d - t < Math.min(90, d * 0.04) ? 1 : 0, ts: now };
  persistProgress();
  if (ui.route === 'downloads') refreshProgressBars('#v-downloads');
});
video.addEventListener('pause', () => { if (state.current && isVod(state.current) && !video.ended) uiPlayback(); });
video.addEventListener('ended', () => {
  const c = state.current;
  if (!c || !isVod(c)) return;
  if (tcState.on && tcState.vod && tcState.duration && curTime() < tcState.duration - 15) {
    showOverlay('error', 'The converted stream stopped early', 'The provider may have dropped the connection. Press play, or drag the seek bar, to continue.');
    return;
  }
  state.progress[c.uid] = { t: 0, d: durTime() || 0, w: 1, ts: Date.now() };
  persistProgress();
  if (c.kind === 'episode' && LS.get('tuner.autonext', true)) {
    const next = nextEpisodeOf(c);
    if (next) { playChannel(next); return; }
  }
  uiPlayback();
});
// The episode after this one: from the series' episodes, or (offline: the series details aren't loaded) the next one
// that is downloaded
function nextEpisodeOf(c) {
  if (!c || c.kind !== 'episode') return null;
  const eps = allEpisodes((state.detail[c.seriesUid] || {}).seasons || {});
  const i = eps.findIndex((e) => e.uid === c.uid);
  if (i >= 0) return eps[i + 1] || null;
  return dlNextEpisode(c) || null;
}
// The credits: the last 5 minutes, or the last tenth of a short episode. "Next episode" shows then, with the controls.
const nearEnd = (t, d) => d > 60 && d - t <= Math.min(300, d * 0.1);
// "Next episode": this one counts as watched, and the next plays
function playNextEpisode() {
  const c = state.current, next = nextEpisodeOf(c);
  if (!next) return;
  state.progress[c.uid] = { t: 0, d: durTime() || 0, w: 1, ts: Date.now() };
  persistProgress();
  playChannel(next);
}
$('#pcNextEp').addEventListener('click', playNextEpisode);
/* ───────────────────────────── custom controls (every kind of playback) ───────────────────────────── */
const fmtClock = (sec) => fmtDur(sec);
const playerEl = $('#player');
const ICON = (id) => `<svg class="ic${id === 'i-pause' || id === 'i-play' ? ' fill' : ''}"><use href="#${id}"/></svg>`;
const setFill = (el, frac) => el.style.setProperty('--fill', Math.max(0, Math.min(100, frac * 100)) + '%');
function syncCtl() {
  const c = state.current;
  if (!c) return;
  const vod = isVod(c);
  const cu = !!c.catchup;   // from the archive: the live look, but it can seek
  playerEl.classList.toggle('is-live', !vod);
  playerEl.classList.toggle('is-cu', cu);
  const paused = castOn() ? castPaused() : video.paused;
  playerEl.classList.toggle('paused', paused);
  const dur = durTime();
  const hasDur = (vod || cu) && isFinite(dur) && dur > 0;
  $('#pcSeekRow').hidden = !vod && !cu;
  const seek = $('#pcSeek');
  seek.disabled = !hasDur;
  if (!tcSeeking) {
    seek.max = hasDur ? dur : 0;
    seek.value = hasDur ? Math.min(curTime(), dur) : 0;
    setFill(seek, hasDur ? curTime() / dur : 0);
    $('#pcCur').textContent = fmtClock(curTime());
  }
  $('#pcDur').textContent = hasDur ? fmtClock(dur) : '--:--';
  if (!vod) liveProgInfo(c);
  const next = hasDur && nearEnd(curTime(), dur) ? nextEpisodeOf(c) : null;
  const nb = $('#pcNextEp');
  nb.hidden = !next;
  if (next) nb.querySelector('small').textContent = `S${String(next.season || 1).padStart(2, '0')}E${String(next.num || 0).padStart(2, '0')}`;
  $('#pcPlay').innerHTML = ICON(paused ? 'i-play' : 'i-pause');
  const volume = castOn() ? cast.vol : video.volume;   // casting: the TV's
  const muted = castOn() ? cast.muted || cast.vol === 0 : video.muted || video.volume === 0;
  $('#pcMute').innerHTML = ICON(muted ? 'i-mute' : 'i-volume');
  const vol = $('#pcVol');
  vol.value = muted ? 0 : volume;
  setFill(vol, muted ? 0 : volume);
  $('#pcSpeed').textContent = (video.playbackRate || 1) + '×';
}
let tcSeekId = 0;
async function seekTc(t) {
  const ch = state.current;
  if (!ch || !tcState.on || !tcState.vod) return;
  const id = ++tcSeekId;
  const token = playToken;
  const p = playlistById(ch.pid);
  tcState.offset = Math.max(0, Math.min(t, (tcState.duration || Infinity) - 2));
  showOverlay('loading', 'Seeking…');
  tcDetach(video);
  video.removeAttribute('src');   // hang up first: many providers allow only one connection
  video.load();
  const target = tcState.offset;
  const at = await tcStartAt(ch, p, target);
  if (id !== tcSeekId || token !== playToken) return;
  tcState.offset = at;
  tcAttach(video, tcUrl(ch, p, target));
  video.play().catch(() => {});
}
function seekTo(t) {
  if (castOn()) castSeek(t);
  else if (castLan && airplaySeek(t)) return;
  else if (cuOf()) cuSeek(t);
  else if (tcState.on && tcState.vod) seekTc(t);
  else if (isFinite(video.duration)) video.currentTime = Math.max(0, Math.min(video.duration - 1, t));
}
$('#pcSeek').addEventListener('input', (e) => { tcSeeking = true; $('#pcCur').textContent = fmtClock(Number(e.target.value)); setFill(e.target, Number(e.target.value) / (Number(e.target.max) || 1)); });
$('#pcSeek').addEventListener('change', (e) => { tcSeeking = false; seekTo(Number(e.target.value)); });
$('#pcPlay').addEventListener('click', () => togglePlay());
$('#pcMute').addEventListener('click', () => { if (castOn()) return castMute(); video.muted = !video.muted; if (!video.muted && video.volume === 0) video.volume = 0.5; syncCtl(); });
$('#pcVol').addEventListener('input', (e) => { if (castOn()) return castVolume(Number(e.target.value)); video.volume = Number(e.target.value); video.muted = false; syncCtl(); });
const SPEEDS = [1, 1.25, 1.5, 2, 0.75];
$('#pcSpeed').addEventListener('click', () => { const i = SPEEDS.indexOf(video.playbackRate || 1); video.playbackRate = SPEEDS[(i + 1) % SPEEDS.length]; syncCtl(); osd('Speed ' + video.playbackRate + '×'); });
// one click toggles play, a double click goes full screen. Not in the PiP window (#32): there a click only shows the
// controls, since moving the window starts with a click on the picture; the button, Space and K still pause.
// On a touch screen a tap shows the controls and the next one hides them; pausing is the button's (a phone has no pointer
// to show them by, and a tap that paused the video was a tap to see the controls).
let clickTimer = 0;
let tapCtlWasOn = null;   // a finger came down on the player: were the controls showing then (the tap's mousemove shows them)
playerEl.addEventListener('pointerdown', (e) => { tapCtlWasOn = e.pointerType === 'touch' ? playerEl.classList.contains('ctl-on') : null; }, true);
// the picture, or the controls' empty room around their buttons
playerEl.addEventListener('click', (e) => {
  const was = tapCtlWasOn;
  tapCtlWasOn = null;
  if (was === null || e.target.closest('button, input, select, a, label, .menu, .p-mini, .si-panel')) return;
  if (was) { clearTimeout(ctlTimer); playerEl.classList.remove('ctl-on'); } else showCtl();
});
video.addEventListener('click', () => {
  clearTimeout(clickTimer);
  if (tapCtlWasOn !== null) return;   // a tap: the player's click below
  if (pipDoc) { showCtl(); return; }
  clickTimer = setTimeout(() => { if (state.current) togglePlay(); }, 230);
});
video.addEventListener('dblclick', () => { clearTimeout(clickTimer); toggleFullscreen(); });
['play', 'pause', 'loadedmetadata', 'volumechange', 'ratechange', 'durationchange'].forEach((ev) => video.addEventListener(ev, syncCtl));
// show the controls while the pointer moves over the player
let ctlTimer = 0;
// They stay while the pointer rests on them: on a tall (portrait) screen they are far below the picture, and they
// faded away under the pointer of someone about to click one.
const showCtl = () => {
  playerEl.classList.add('ctl-on');
  clearTimeout(ctlTimer);
  ctlTimer = setTimeout(() => { if (playerEl.querySelector('.p-ctl:hover, .p-top:hover')) showCtl(); else playerEl.classList.remove('ctl-on'); }, 2600);
};
playerEl.addEventListener('mousemove', showCtl);
playerEl.addEventListener('mouseenter', showCtl);
playerEl.addEventListener('mouseleave', () => { clearTimeout(ctlTimer); playerEl.classList.remove('ctl-on'); });
playerEl.addEventListener('focusin', showCtl);
/* ─────────────────────────── live TV: how far behind live (#18) ─────────────────────────── */
// The delay is the wall-clock time gone by minus the picture time played since the stream was last live. That holds
// for every kind of stream, also those that stop downloading while paused (mpegts.js, compatibility mode), whose
// buffer then can't show how far live has moved on. While the stream plays normally the reference follows it (so
// the stream's clock drifting from the computer's never adds up); a pause or a stall holds it, and when the player
// catches up by itself (hls.js / mpegts.js jumping ahead) the delay comes down again.
const LIVE_BEHIND = 1.5;   // seconds: from here on, and whenever paused, the badge says GO LIVE
const liveClock = { wall: 0, media: 0, held: false, lag: 0 };
let liveShown = '';
function liveAnchor() { Object.assign(liveClock, { wall: performance.now(), media: video.currentTime, held: false, lag: 0 }); }
function liveTick() {
  const c = state.current;
  if (!c || isVod(c) || TV || !liveClock.wall) { liveClock.lag = 0; return; }
  const lag = (performance.now() - liveClock.wall) / 1000 - (video.currentTime - liveClock.media);
  if (!liveClock.held || (!video.paused && lag < 0.5)) liveAnchor();   // live, or caught up again: follow along
  else liveClock.lag = lag;
}
const liveBehind = () => !!state.current && !isVod(state.current) && !!liveClock.wall && (video.paused || liveClock.lag >= LIVE_BEHIND);
// Live TV: the programme on now (its times and how far in), and what comes next, instead of the time since tuning in
let liveProgKey = '', liveProgAt = 0, liveProgUid = '';
function liveProgInfo(c) {
  if (c.uid === liveProgUid && Date.now() - liveProgAt < 5000) return;   // the controls redraw many times a second
  liveProgUid = c.uid; liveProgAt = Date.now();
  const el = $('#pcLiveTime');
  if (c.catchup) {   // a programme from the archive: its own title and times, and GO LIVE back to the channel
    const k = `${c.uid}|cu|${clock24()}`;
    if (k === liveProgKey) return;
    liveProgKey = k;
    el.hidden = false;
    el.innerHTML = `<div class="lp-now"><b>${esc(c.catchup.title)}</b><span>${esc(fmtDay(c.catchup.start))} ${esc(fmtTime(c.catchup.start))} – ${esc(fmtTime(c.catchup.end))}</span></div><div class="lp-next">Catch-up from the archive</div>`;
    return;
  }
  const { now, next } = nowNext(c);
  const t = Date.now();
  const pct = now ? Math.max(0, Math.min(100, ((t - now[0]) / (now[1] - now[0])) * 100)) : 0;
  const key = now ? `${c.uid}|${now[0]}|${Math.round(pct)}|${next ? next[0] : ''}|${clock24()}` : `${c.uid}|-`;
  if (key === liveProgKey) return;
  liveProgKey = key;
  el.hidden = !now;
  if (!now) { el.innerHTML = ''; return; }
  el.innerHTML = `<div class="lp-now"><b>${esc(now[2] || 'On now')}</b><span>${esc(fmtTime(now[0]))} – ${esc(fmtTime(now[1]))}</span>${canCatchup(c, now) ? '<button class="lp-restart" data-startover title="Watch this programme from the start"><svg class="ic"><use href="#i-rewind"/></svg>From start</button>' : ''}</div>
    <div class="lp-bar"><i style="width:${pct.toFixed(1)}%"></i></div>${next ? `<div class="lp-next">Next ${esc(fmtTime(next[0]))} · ${esc(next[2] || '')}</div>` : ''}`;
}
function liveRender() {
  liveTick();
  const behind = liveBehind() || !!(state.current && state.current.catchup);   // catch-up: always behind live
  const text = behind && liveClock.lag >= 1 && !state.current.catchup ? '−' + fmtClock(Math.round(liveClock.lag)) : '';
  const key = `${behind}|${text}`;
  if (key === liveShown) return;
  liveShown = key;
  const b = $('#pcLive');
  b.classList.toggle('behind', behind);
  b.querySelector('span').textContent = behind ? 'GO LIVE' : 'LIVE';
  b.title = behind ? 'Go back to live (behind because of a pause or buffering)' : 'Live';
  b.disabled = !behind;
  $('#pcBehind').textContent = text;
  $('#pcBehind').hidden = !text;
  mirrorCtl();
}
// Back to live: hls.js knows where live is, so jump there; other streams are tuned in again, which is live.
function goLive() {
  const c = state.current;
  if (c && c.catchup) { playLiveOf(c); return; }   // from the archive back to the channel, live
  if (!c || isVod(c) || TV) return;
  if (hlsPlayer && !tcState.on && hlsPlayer.liveSyncPosition != null) {
    video.currentTime = hlsPlayer.liveSyncPosition;
    video.play().catch(() => {});
    liveAnchor();
  } else {
    const token = ++playToken;
    if (tcState.on) startPlayback(c, ['tc'], token); else audStart(c, token);
  }
  liveRender();
}
video.addEventListener('playing', () => { if (!liveClock.wall) liveAnchor(); liveRender(); });   // first picture: live
video.addEventListener('pause', () => { if (liveClock.wall) liveClock.held = true; liveRender(); });
video.addEventListener('waiting', () => { if (liveClock.wall) liveClock.held = true; });   // a stall puts it behind too
setInterval(() => { if (state.current && !isVod(state.current)) liveRender(); }, 500);   // the delay counts on while paused
$('#pcLive').addEventListener('click', goLive);

/* ─────────────────────────── catch-up ─────────────────────────── */
// the live channel a catch-up item came from (from the playlist; the item itself carries the archive address)
function liveChannelOf(c) {
  const base = state.cache[c.pid];
  return (base && base.channels.find((x) => x.uid === c.catchup.chUid)) || { ...c, uid: c.catchup.chUid, url: c.url.replace(/\/timeshift\/([^/]+)\/([^/]+)\/\d+\/[^/]+\/(\d+)\.ts$/, '/live/$1/$2/$3.ts'), catchup: undefined };
}
const playLiveOf = (c) => playChannel(liveChannelOf(c));
// a programme from the channel's archive (the guide, or From start in the player)
async function playCatchup(ch, prog) {
  try { playChannel(await catchupItem(ch, prog)); } catch (e) { toast(`Catch-up could not be started: ${e.message}`, 'err'); }
}
document.addEventListener('click', (e) => {
  if (!e.target.closest('[data-startover]')) return;
  const c = state.current;
  const now = c && nowNext(c).now;
  if (now && canCatchup(c, now)) playCatchup(c, now);
});

/* ─────────────────────────── play / stop / controls ─────────────────────────── */
function playChannel(ch) {
  ch = dlLocal(ch);   // a downloaded copy plays from disk
  subOff();   // subtitles are picked per video
  state.current = ch;
  resumeAt = null;
  audReset(ch);   // and the sound track
  const token = ++playToken;
  if (!ch.catchup) pushRecent(ch);   // catch-up: the channel stays in the history, not each programme
  if (!isVod(ch) && !ch.catchup) loadShortEpg(ch);
  if (TV) tvPlay(ch, token);   // the TV's own player, full screen (tv.js)
  else if (castPlay(ch)) { /* casting: it goes to the TV (cast.js) */ }
  else audStart(ch, token);   // startPlayback, after checking a marked live channel's languages when there's a wish
  mirrorTitle(ch.name);
  uiPlayback();
  dlSyncWatching();
  syncMediaSession();
}

function stopPlayback() {
  playToken++;
  castQuit();   // casting stops on the TV too
  if (TV) tvStop();
  teardown();
  hideOverlay();
  siHide();
  subOff();
  state.current = null;
  audReset(null);
  closePip();   // after state.current is gone, so the closing window doesn't start the video again
  mirrorTitle('');
  uiPlayback();
  dlSyncWatching();
  syncMediaSession();
}

function toggleFullscreen() {
  const el = $('#player');
  if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
  else el.requestFullscreen().catch(() => {});
}
document.addEventListener('fullscreenchange', () => { $('#player').classList.toggle('fs', document.fullscreenElement === $('#player')); layoutPlayer(); });

let osdTimer = 0;
function osd(text) {
  const el = $('#osd');
  el.textContent = text;
  el.hidden = false;
  clearTimeout(osdTimer);
  osdTimer = setTimeout(() => { el.hidden = true; }, 1100);
}
function togglePlay() { if (!state.current) return; if (castOn()) { castToggle(); return; } if (video.paused) video.play().catch(() => {}); else video.pause(); }
function toggleMute() { if (castOn()) { castMute(); osd(cast.muted ? 'Muted' : 'Volume ' + Math.round(cast.vol * 100) + '%'); return; } video.muted = !video.muted; osd(video.muted ? 'Muted' : 'Volume ' + Math.round(video.volume * 100) + '%'); }
function changeVolume(d) { if (castOn()) { castVolume(Math.max(0, Math.min(1, Math.round((cast.vol + d) * 100) / 100))); osd('Volume ' + Math.round(cast.vol * 100) + '%'); return; } video.muted = false; video.volume = Math.max(0, Math.min(1, Math.round((video.volume + d) * 100) / 100)); osd('Volume ' + Math.round(video.volume * 100) + '%'); }
function seekBy(sec) {
  if (!state.current) return;
  if (castOn()) { if (isVod(state.current)) castSeek(castTime() + sec); return; }
  if (cuOf()) cuSeek(curTime() + sec);
  else if (!isVod(state.current)) return;
  else if (tcState.on && tcState.vod) {
    // skipping back usually lands in what the conversion has already delivered: jump there instead of restarting it.
    // Chromium keeps only a few seconds ahead, so forward needs a restart (landing at the buffer's edge stalls).
    const t = video.currentTime + sec;
    const b = video.buffered;
    let inside = false;
    for (let i = 0; i < b.length; i++) if (t >= b.start(i) && t <= b.end(i) - 3) inside = true;
    if (inside) video.currentTime = t; else seekTc(curTime() + sec);
  } else if (isFinite(video.duration)) video.currentTime = Math.max(0, Math.min(video.duration - 1, video.currentTime + sec));
  else return;
  osd((sec > 0 ? '+' : '−') + Math.abs(sec) + ' s');
}
$('#pcBack').addEventListener('click', () => seekBy(-15));
$('#pcFwd').addEventListener('click', () => seekBy(15));

// Media Session: what the picture-in-picture window and media keys can do. Chromium's picture-in-picture window
// has no seek buttons, only previous / next track, so those skip 15 s there. Live TV just plays and pauses.
function syncMediaSession() {
  const ms = navigator.mediaSession;
  if (!ms) return;
  const vod = !!(state.current && isVod(state.current));
  const set = (action, fn) => { try { ms.setActionHandler(action, fn); } catch { /* not supported here */ } };
  set('play', () => video.play().catch(() => {}));
  set('pause', () => video.pause());
  for (const [action, sec] of [['seekbackward', -15], ['seekforward', 15], ['previoustrack', -15], ['nexttrack', 15]]) set(action, vod || (state.current && state.current.catchup) ? () => seekBy(sec) : null);
  ms.metadata = state.current && window.MediaMetadata ? new MediaMetadata({ title: state.current.name || '', artist: state.current.seriesName || '' }) : null;
}
/* ─────────────────────────── picture-in-picture ─────────────────────────── */
/*
 * Our own picture-in-picture window: the whole player (picture, controls, subtitles) moves into an always-on-top
 * window and back when it closes. Small, it looks like the mini player.
 */
let pipWin = null;
const pipHandlers = [];   // document-level handlers the window needs too: [type, fn, capture]
const onPipDoc = (type, fn, capture = false) => { pipHandlers.push([type, fn, capture]); if (pipDoc) pipDoc.addEventListener(type, fn, capture); };

// A frameless always-on-top pop-up (src-tauri/src/main.rs); the web view doesn't create document picture-in-picture windows.
function togglePip() {
  if (pipWin) pipWin.close(); else openPipWindow();
}
async function openPipWindow() {
  if (!state.current) return;
  const w = window.open('about:blank', 'ag-horizon-pip');
  if (!w) { toast('Picture-in-picture is not available.', 'err'); return; }
  const d = w.document;
  // the app's look: stylesheets, icons (<use href="#i-…"> needs the sprite in the same document), theme and accent
  for (const l of document.querySelectorAll('link[rel="stylesheet"]')) { const c = d.createElement('link'); c.rel = 'stylesheet'; c.href = l.href; d.head.appendChild(c); }
  d.body.appendChild(document.querySelector('body > svg').cloneNode(true));
  d.body.className = 'pip-body';
  const syncRoot = () => { d.documentElement.style.cssText = document.documentElement.style.cssText; Object.assign(d.documentElement.dataset, document.documentElement.dataset); };
  syncRoot();
  const rootObserver = new MutationObserver(syncRoot);   // theme, accent and subtitle look changed in the app
  rootObserver.observe(document.documentElement, { attributes: true });
  d.title = state.current.name || 'AG Horizon';

  const el = playerEl;
  const home = { parent: el.parentNode, next: el.nextSibling };
  pipWin = w;
  pipDoc = d;
  el.style.cssText = '';
  el.classList.add('in-pip');
  movePlayer(() => d.body.appendChild(el));
  for (const [type, fn, capture] of pipHandlers) d.addEventListener(type, fn, capture);
  w.addEventListener('resize', layoutPlayer);
  layoutPlayer();

  // closed: by its own ×, "go to this video", stop, or the app. Chromium fires pagehide; WKWebView (the macOS app)
  // doesn't (found on CI), so also notice that the window is closed, whichever comes first
  let done = false;
  const closed = () => {
    if (done) return;
    done = true;
    clearInterval(watch);
    rootObserver.disconnect();
    pipWin = null;
    pipDoc = null;
    el.classList.remove('in-pip');
    movePlayer(() => home.parent.insertBefore(el, home.next), { later: true });
    $('#menu').hidden = true;
    uiPlayback();
  };
  w.addEventListener('pagehide', closed);
  const watch = setInterval(() => { if (w.closed) closed(); }, 250);
}

// Moving the <video> into another window makes Chromium reload its source, which a running conversion or a live
// stream doesn't survive. So let go of the source, move, and carry on where it was.
// later: when the window is closing, it only starts playing again once that window is gone
function movePlayer(move, { later = false } = {}) {
  const ch = state.current;
  if (!ch) { move(); return; }
  const t = curTime();
  const token = playToken;
  let resume;
  if (tcState.on && tcState.vod) {
    video.removeAttribute('src'); video.load();
    resume = () => seekTc(t);   // the conversion starts again where it was, like a seek
  } else if (isVod(ch) && !hlsPlayer && !tsPlayer) {
    const src = video.currentSrc;
    video.removeAttribute('src'); video.load();
    resume = () => {
      video.src = src;
      video.addEventListener('loadedmetadata', () => { video.currentTime = t; }, { once: true });
      video.play().catch(() => {});
    };
  } else {
    resume = () => startPlayback(ch, tcState.on ? ['tc'] : playPlan(ch), token);   // live TV: connect again
  }
  move();
  if (later) setTimeout(() => { if (token === playToken) resume(); }, 50); else resume();
}
const closePip = () => { if (pipWin) pipWin.close(); };

/* ───────────────────────── mirror picture (mirror window) ───────────────────────── */
/*
 * The mirror window shows exactly what this player shows. It doesn't open a second connection to
 * your provider: we hand it a live MediaStream captured from the main <video>, so the picture
 * is identical and in sync, and connection limits aren't affected.
 * Sound can play on this window, on the mirror window, or on both (Settings › Playback › Mirror picture: sound plays on).
 */
let mirrorWin = null;
let mirrorMuteSaved = null;          // our own mute state, restored when "sound on mirror window only" ends
const mirrorOpen = () => !!mirrorWin && !mirrorWin.closed;
// WebKit (the Tauri app on macOS and Linux) has no video.captureStream(): the mirror then gets the picture drawn on a
// canvas (canvas.captureStream), and the sound stays in this window
const mirrorViaCanvas = !HTMLMediaElement.prototype.captureStream && !!HTMLCanvasElement.prototype.captureStream;
const mirrorSound = () => (mirrorViaCanvas ? 'main' : LS.get('tuner.mirrorSound', 'main')); // 'main' | 'mirror' | 'both'

// Apply the sound choice. (The mirror gets its audio from the stream, which is not affected by muting this window.)
function applyMirrorSound() {
  const mode = mirrorOpen() ? mirrorSound() : 'main';
  if (mode === 'mirror') {
    if (mirrorMuteSaved === null) mirrorMuteSaved = video.muted;
    video.muted = true;
  } else if (mirrorMuteSaved !== null) {
    video.muted = mirrorMuteSaved;
    mirrorMuteSaved = null;
  }
  try { if (mirrorOpen() && mirrorWin.setSound) mirrorWin.setSound(mode); } catch { /* window closing */ }
}

// The floating mirror window has the player's controls too (mirror.js). They call togglePlay, seekBy, seekTo and
// the three functions below through window.opener; mirrorCtl tells that window what its controls should show.
function mirrorSetMuted(m) { video.muted = m; if (!m && video.volume === 0) video.volume = 0.5; }
function mirrorSetVolume(vol) { video.volume = Math.max(0, Math.min(1, vol)); video.muted = false; }
function mirrorClock(sec) { return fmtClock(sec); }
function mirrorCtl() {
  try {
    if (!mirrorOpen() || !mirrorWin.setCtl) return;
    const vod = !!(state.current && isVod(state.current));
    const dur = durTime();
    mirrorWin.setCtl({
      on: !!state.current, paused: video.paused, vod, muted: video.muted || video.volume === 0, volume: video.volume,
      cur: curTime() || 0, dur: vod && isFinite(dur) && dur > 0 ? dur : 0,
      behind: !vod && liveBehind(), behindText: $('#pcBehind') ? $('#pcBehind').textContent : '',
    });
  } catch { /* window closing */ }
}
['play', 'pause', 'volumechange', 'loadedmetadata', 'durationchange', 'timeupdate', 'emptied'].forEach((ev) => video.addEventListener(ev, mirrorCtl));

// The canvas picture: one canvas and one stream while the mirror is open, so a new channel or a seek needs nothing new.
// Drawn when the video has a new picture (and, while this window is hidden, from a timer, which the system may slow down).
let mirrorCanvas = null;   // { stream, win, stop }
function mirrorCanvasStream() {
  if (mirrorCanvas) return mirrorCanvas.stream;
  const c = document.createElement('canvas');
  c.width = 1280; c.height = 720;
  const g = c.getContext('2d');
  let on = true, raf = 0, lastT = -1;
  const draw = () => {
    if (!on) return;
    const w = video.videoWidth, h = video.videoHeight;
    if (w && h && (c.width !== w || c.height !== h)) { c.width = w; c.height = h; lastT = -1; }
    // only a new picture is drawn (a paused video keeps its last one in the stream; a seek or a new size redraws)
    if (video.readyState >= 2 && w && video.currentTime !== lastT) {
      try { g.drawImage(video, 0, 0, c.width, c.height); lastT = video.currentTime; } catch { /* no picture yet */ }
    }
  };
  // when a new picture comes (requestVideoFrameCallback), not on every frame of the screen where it can
  const byFrame = typeof video.requestVideoFrameCallback === 'function';
  const frame = () => { draw(); if (on) raf = byFrame ? video.requestVideoFrameCallback(frame) : requestAnimationFrame(frame); };
  raf = byFrame ? video.requestVideoFrameCallback(frame) : requestAnimationFrame(frame);
  const timer = setInterval(() => { if (document.hidden) draw(); }, 40);
  const stream = c.captureStream(30);
  mirrorCanvas = {
    stream, win: null,
    stop() { on = false; if (byFrame) video.cancelVideoFrameCallback(raf); else cancelAnimationFrame(raf); clearInterval(timer); stream.getTracks().forEach((t) => t.stop()); },
  };
  return stream;
}
function stopMirrorCanvas() { if (mirrorCanvas) { mirrorCanvas.stop(); mirrorCanvas = null; } }

function attachMirror() {
  if (!mirrorOpen()) return;
  try {
    if (mirrorViaCanvas) {
      const stream = mirrorCanvasStream();
      // the same stream for the whole time the mirror is open: give it to each mirror window once
      if (mirrorCanvas.win !== mirrorWin && mirrorWin.setStream) { mirrorWin.setStream(stream, 'main'); mirrorCanvas.win = mirrorWin; }
      applyMirrorSound();
      mirrorCtl();
      return;
    }
    // A fresh capture every time: after the source changes (new channel, seek in converted video) the old stream stops updating.
    const stream = video.captureStream ? video.captureStream() : null;
    if (stream && mirrorWin.setStream) mirrorWin.setStream(stream, mirrorSound());
    applyMirrorSound();
    mirrorCtl();
  } catch (e) { console.warn('mirror attach failed', e); }
}
function mirrorTitle(text) { try { if (mirrorOpen() && mirrorWin.setTitleText) mirrorWin.setTitleText(text || ''); } catch { /* window closing */ } }
window.tunerMirrorReady = (w) => { mirrorWin = w; attachMirror(); mirrorTitle(state.current ? state.current.name : ''); uiMirrorChanged(); };
video.addEventListener('loadeddata', attachMirror);
video.addEventListener('emptied', () => { if (mirrorViaCanvas) return; try { if (mirrorOpen() && mirrorWin.clearStream) mirrorWin.clearStream(); } catch { /* ignore */ } });

function openMirror(displayId) {
  if (mirrorOpen()) { try { mirrorWin.focus(); } catch { /* ignore */ } return; }
  const q = displayId != null ? `?d=${encodeURIComponent(displayId)}` : '';
  const w = window.open('/mirror.html' + q, 'tuner-mirror', 'popup=yes,width=960,height=540');
  if (!w) { toast('The pop-up was blocked. Allow pop-ups for this page and try again.', 'err'); return; }
  mirrorWin = w;
}
function mirrorClosed() { mirrorWin = null; stopMirrorCanvas(); applyMirrorSound(); uiMirrorChanged(); }
function closeMirror() { try { if (mirrorOpen()) mirrorWin.close(); } catch { /* ignore */ } mirrorClosed(); }
window.addEventListener('beforeunload', () => { try { if (mirrorOpen()) mirrorWin.close(); } catch { /* ignore */ } });
setInterval(() => { if (mirrorWin && mirrorWin.closed) mirrorClosed(); }, 1000);

// Button → with more than one monitor, offer a choice; otherwise just open the floating window.
async function mirrorButton(anchor) {
  if (mirrorOpen()) { closeMirror(); return; }
  let list = [];
  try { list = await window.tunerDesktop.displays(); } catch { /* fall through to a plain window */ }
  if (list.length > 1) {
    showMenu(anchor, [
      { label: 'Mirror to…', heading: true },
      { label: 'Floating window (stays on top)', run: () => openMirror() },
      ...list.map((d) => ({ label: `${d.label}${d.primary ? ' (main)' : ''} · ${d.width}×${d.height}`, run: () => openMirror(d.id) })),
    ]);
    return;
  }
  openMirror();
}

/* ─────────────────────────────── capabilities ─────────────────────────────── */
// (ui.js, which has uiCaps, may not have loaded yet when a fast server answers)
const capsChanged = () => { if (typeof uiCaps === 'function') uiCaps(); };
fetch('/api/capabilities').then((r) => r.json()).then((j) => { state.ffmpeg = !!j.ffmpeg; state.opensubtitles = !!j.opensubtitles; state.tmdb = !!j.tmdb; capsChanged(); }).catch(capsChanged);
