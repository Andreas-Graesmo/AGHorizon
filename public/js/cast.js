'use strict';
/* AG Horizon – casting to a TV (#84), in the desktop app.
 *
 * Chromecast and other Google Cast devices: the app's server finds them on the network and talks to them (cast.rs).
 * The TV fetches the stream from this computer: as it is when it plays there (an MP4 film with H.264 and AAC, which
 * the TV then seeks in itself), otherwise converted by ffmpeg to HLS (H.264 and stereo AAC). The player here stays
 * as the remote: play / pause, seek, volume, and Stop casting, which goes on playing here from the same point.
 *
 * AirPlay (macOS): WebKit sends what its own <video> plays to an Apple TV. The stream is played here from this
 * computer's network address (the same server), natively, and the Apple TV is picked in the system's AirPlay menu.
 */

// Casting to a Cast device: { dev, name, ch, mode, live, time, dur, state, vol, muted, polling, seeking }
let cast = null;
// AirPlay: the network address playing here and what it plays from: { ch, mode, offset, media }
let castLan = null;
const castOn = () => !!cast;
const castPaused = () => !!cast && cast.state === 'PAUSED';
const castTime = () => (cast ? cast.time : 0);
const castDur = () => (cast ? cast.dur : 0);
const airplayOk = !TV && !!window.WebKitPlaybackTargetAvailabilityEvent && typeof video.webkitShowPlaybackTargetPicker === 'function';

async function castApi(path, body) {
  const r = await fetch(`/api/cast/${path}`, body ? { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) } : {});
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || `HTTP ${r.status}`);
  return j;
}

// What the TV gets for this channel or film, and from where in it
async function castMedia(ch, start) {
  const p = playlistById(ch.pid);
  const vod = isVod(ch);
  const live = !vod && !ch.catchup;
  const path = ch.url.split('?')[0].toLowerCase();
  let info = {};
  if (state.ffmpeg && !ch.local) info = await probeOf(ch, p, { quick: !vod });
  const track = state.ffmpeg && info.audios ? audTcTrack(ch, info) : null;
  const aacOnly = !info.audios || info.audios.every((a) => /^aac$/i.test(a.codec || ''));
  // a film the TV plays as it is: MP4 with H.264 and AAC (without ffmpeg there is nothing else to send)
  const asIs = vod && !ch.local && /\.(mp4|m4v|mov)$/.test(path) && (state.ffmpeg ? info.video === 'h264' && aacOnly && (!track || track.n === 0) : true);
  if (!asIs && !state.ffmpeg) throw new Error('This stream needs converting for the TV, and ffmpeg was not found');
  const dur = vod ? info.duration || (cast && cast.ch === ch ? cast.dur : 0) || (progressOf(ch.uid) || {}).d || 0 : 0;
  return {
    url: ch.url, ua: (p && p.ua) || '',
    mode: asIs ? 'file' : 'hls',
    live, start: vod ? start || 0 : 0,
    video: info.video === 'h264' ? 'copy' : 'h264',
    audio: track ? track.n : null, apid: track ? track.pid : null,
    title: playerTitle(ch), subtitle: ch.kind === 'episode' ? ch.name : ch.group || '',
    image: ch.logo || ch.seriesLogo || '', duration: dur,
  };
}

/* ─────────────────────────── Google Cast ─────────────────────────── */

async function castButton(anchor) {
  if (cast) {
    showMenu(anchor, [
      { label: `Casting to ${cast.name}`, heading: true },
      { label: 'Stop casting and play here', icon: 'i-play', run: () => castStop(true) },
      { label: 'Stop casting', icon: 'i-x', run: () => castStop(false) },
    ]);
    return;
  }
  if (!state.current) return;
  showMenu(anchor, [{ label: 'Looking for TVs…', heading: true }]);
  let list = [];
  let err = '';
  try { list = (await castApi('devices')).devices || []; } catch (e) { err = e.message; }
  if ($('#menu').hidden && !list.length) return;   // closed meanwhile
  const items = [{ label: list.length ? 'Cast to…' : err ? `Couldn't search the network: ${err}` : 'No Chromecast or Google TV found on this network', heading: true }];
  list.forEach((d) => items.push({ label: d.model ? `${d.name} · ${d.model}` : d.name, icon: 'i-cast', run: () => castStart(d) }));
  if (airplayOk) items.push({ sep: true }, { label: 'AirPlay…', icon: 'i-screens', run: () => airplayStart() });
  showMenu(anchor, items);
}

async function castStart(dev, { ch = state.current, at = null } = {}) {
  if (!ch) return;
  const start = at != null ? at : isVod(ch) ? curTime() : 0;
  const before = cast;
  // the provider often allows one connection: this computer stops before the TV starts
  playToken++;
  castLanReset({ release: false });   // the cast takes the place of what the network address served
  teardown();
  cast = { dev: dev.id, name: dev.name, ch, mode: '', live: !isVod(ch), time: start, dur: (before && before.ch === ch && before.dur) || 0, state: 'BUFFERING', vol: before ? before.vol : 1, muted: false, polling: 0, seeking: false, lastSave: 0 };
  castCover(`Connecting to ${dev.name}…`);
  syncCtl();
  try {
    const m = await castMedia(ch, start);
    if (!cast || cast.ch !== ch) return;
    Object.assign(cast, { mode: m.mode, live: m.live, dur: m.duration || cast.dur });
    castCover(`Starting on ${dev.name}…`);
    await castApi('start', { device: dev.id, ...m });
    if (!cast || cast.ch !== ch) return;
    castCover(`Playing on ${dev.name}`);
    castPoll();
  } catch (e) {
    if (!cast || cast.ch !== ch) return;
    toast(`Couldn't cast to ${dev.name}: ${e.message}`, 'err');
    castEnd(start);
  }
}

// a new channel or episode while casting goes to the TV too
function castPlay(ch) {
  if (!cast) return false;
  const dev = { id: cast.dev, name: cast.name };
  const p = progressOf(ch.uid);
  castStart(dev, { ch, at: isVod(ch) && p && !p.w && p.t > 10 ? p.t : 0 });
  return true;
}

function castPoll() {
  clearTimeout(cast.polling);
  const c = cast;
  c.polling = setTimeout(async () => {
    if (cast !== c) return;
    let s = null;
    try { s = await castApi('status'); } catch { /* try again */ }
    if (cast !== c) return;
    if (s && !s.active) {
      toast(s.error ? `Casting stopped: ${s.error}` : `${c.name} stopped casting`, s.error ? 'err' : '');
      return castEnd(c.time);
    }
    if (s && s.state && !c.seeking) {
      c.state = s.state;
      if (s.state !== 'IDLE' && !(s.state === 'BUFFERING' && s.time === 0 && c.time > 1 && c.mode === 'file')) c.time = s.time;
      if (s.duration > 0) c.dur = s.duration;
      c.vol = s.volume; c.muted = s.muted;
      if (s.state === 'IDLE' && s.idleReason) return castIdle(c, s.idleReason);
      castSave(c);
      castCover(s.state === 'BUFFERING' ? `Loading on ${c.name}…` : `Playing on ${c.name}`);
      syncCtl();
    }
    castPoll();
  }, 1000);
}

// the TV finished, or the stream stopped there
function castIdle(c, reason) {
  if (reason === 'FINISHED' && isVod(c.ch)) {
    state.progress[c.ch.uid] = { t: 0, d: c.dur || 0, w: 1, ts: Date.now() };
    persistProgress();
    const next = c.ch.kind === 'episode' ? nextEpisodeOf(c.ch) : null;
    if (next) { state.current = next; uiPlayback(); return castStart({ id: c.dev, name: c.name }, { ch: next, at: 0 }); }
    toast(`Finished on ${c.name}`);
    castApi('control', { action: 'stop' }).catch(() => {});
    cast = null;
    castCover(null);
    stopPlayback();
    return;
  }
  if (reason === 'ERROR') toast(`${c.name} couldn't play this stream`, 'err');
  else if (reason === 'CANCELLED' || reason === 'INTERRUPTED') toast(`Casting to ${c.name} was stopped on the TV`);
  castEnd(c.time);
}

// Remember where it is (films and episodes), as playing here does
function castSave(c) {
  if (!isVod(c.ch) || !(c.dur >= 60)) return;
  const now = Date.now();
  if (now - c.lastSave < 5000) return;
  c.lastSave = now;
  state.progress[c.ch.uid] = { t: c.time, d: c.dur, w: c.dur - c.time < Math.min(90, c.dur * 0.04) ? 1 : 0, ts: now };
  persistProgress();
}

// Casting is over: the cover goes, and the stream plays here again from where the TV was (unless asked not to)
function castEnd(at, { here = true } = {}) {
  const c = cast;
  if (!c) return;
  clearTimeout(c.polling);
  cast = null;
  castCover(null);
  castApi('control', { action: 'release' }).catch(() => {});
  if (state.current !== c.ch) return;
  if (!here) { stopPlayback(); return; }
  resumeAt = isVod(c.ch) && at > 1 ? at : null;
  const token = ++playToken;
  audStart(c.ch, token);
  uiPlayback();
}

async function castStop(here) {
  const c = cast;
  if (!c) return;
  clearTimeout(c.polling);
  try { await castApi('control', { action: 'stop' }); } catch { /* the TV is gone already */ }
  if (cast === c) castEnd(c.time, { here });
}

function castToggle() {
  if (!cast) return;
  const pause = cast.state === 'PLAYING' || cast.state === 'BUFFERING';
  cast.state = pause ? 'PAUSED' : 'PLAYING';
  castApi('control', { action: pause ? 'pause' : 'play' }).catch((e) => toast(e.message, 'err'));
  syncCtl();
}

async function castSeek(t) {
  const c = cast;
  if (!c || !isVod(c.ch)) return;
  t = Math.max(0, c.dur ? Math.min(t, c.dur - 2) : t);
  c.time = t;
  syncCtl();
  if (c.mode === 'file') { castApi('control', { action: 'seek', value: t }).catch((e) => toast(e.message, 'err')); return; }
  // converted: the conversion starts again from there
  c.seeking = true;
  castCover(`Seeking on ${c.name}…`);
  try {
    const m = await castMedia(c.ch, t);
    if (cast !== c) return;
    await castApi('start', { device: c.dev, ...m });
  } catch (e) {
    if (cast === c) toast(`Couldn't seek on ${c.name}: ${e.message}`, 'err');
  }
  if (cast === c) { c.seeking = false; c.time = t; castCover(`Playing on ${c.name}`); }
}

function castVolume(v) { if (!cast) return; cast.vol = v; cast.muted = false; castApi('control', { action: 'volume', value: v }).catch(() => {}); syncCtl(); }
function castMute() { if (!cast) return; cast.muted = !cast.muted; castApi('control', { action: 'mute', value: cast.muted ? 1 : 0 }).catch(() => {}); syncCtl(); }

/* ─────────────────────────── AirPlay (macOS) ─────────────────────────── */

async function airplayStart({ ch = state.current, at = null } = {}) {
  if (!ch) return;
  const start = at != null ? at : isVod(ch) ? curTime() : 0;
  if (cast) await castStop(false);
  const token = ++playToken;
  castLanReset({ release: false });   // the new stream takes its place
  teardown();
  showOverlay('loading', 'Getting ready for AirPlay…');
  try {
    const m = await castMedia(ch, start);
    const { url } = await castApi('lan', m);
    if (token !== playToken) return;
    castLan = { ch, mode: m.mode, offset: m.mode === 'hls' ? m.start : 0, media: m };
    video.disableRemotePlayback = false;
    video.setAttribute('x-webkit-airplay', 'allow');
    video.onerror = () => { if (token === playToken) showOverlay('error', "Couldn't play this for AirPlay", video.error && video.error.message ? video.error.message : 'The stream could not be played'); };
    video.src = url;
    if (m.mode === 'file' && start > 1) video.addEventListener('loadedmetadata', () => { if (token === playToken) video.currentTime = start; }, { once: true });
    video.play().catch(() => {});
    castCover('Ready for AirPlay', { pick: true });
  } catch (e) {
    if (token !== playToken) return;
    hideOverlay();
    toast(`Couldn't get ready for AirPlay: ${e.message}`, 'err');
    resumeAt = isVod(ch) && start > 1 ? start : null;
    audStart(ch, ++playToken);
  }
}

// the stream plays from the network address no more (another channel, stopped)
function castLanReset({ release = true } = {}) {
  if (!castLan) return;
  castLan = null;
  castCover(null);
  if (release) castApi('control', { action: 'release' }).catch(() => {});
}

// The player was closed: the TV stops too
function castQuit() {
  castLanReset();
  const c = cast;
  if (!c) return;
  clearTimeout(c.polling);
  cast = null;
  castCover(null);
  castApi('control', { action: 'stop' }).catch(() => {});
}

// a converted film on AirPlay: the stream starts where it was asked for, so a seek outside it starts it again there
function airplaySeek(t) {
  const l = castLan;
  if (!l || !isVod(l.ch)) return false;
  const rel = t - l.offset;
  const ok = l.mode === 'file' || (rel >= 0 && video.seekable.length && rel <= video.seekable.end(video.seekable.length - 1));
  if (ok) { video.currentTime = Math.max(0, rel); return true; }
  airplayStart({ ch: l.ch, at: t });
  return true;
}

video.addEventListener('webkitcurrentplaybacktargetiswirelesschanged', () => {
  if (!castLan) return;
  const on = !!video.webkitCurrentPlaybackTargetIsWireless;
  castCover(on ? 'Playing on AirPlay' : 'Ready for AirPlay', { pick: !on });
});

/* ─────────────────────────── the cover over the picture ─────────────────────────── */

function castCover(where, { pick = false } = {}) {
  const el = $('#castCover');
  if (!where) { el.hidden = true; $('#pCast').classList.remove('on'); return; }
  const c = cast || castLan;
  $('#castWhere').textContent = where;
  $('#castWhat').textContent = c && c.ch ? playerTitle(c.ch) : '';
  $('#castPick').hidden = !pick;
  el.hidden = false;
  $('#pCast').classList.add('on');
  hideOverlay();
}

$('#castStop').addEventListener('click', () => {
  if (cast) { castStop(true); return; }
  if (castLan) {
    const l = castLan;
    const at = isVod(l.ch) ? curTime() : 0;
    teardown();   // releases the network address too
    resumeAt = at > 1 ? at : null;
    audStart(l.ch, ++playToken);
  }
});
// WebKit opens its AirPlay menu only from a click
$('#castPick').addEventListener('click', () => { try { video.webkitShowPlaybackTargetPicker(); } catch (e) { toast(`AirPlay isn't available: ${e.message}`, 'err'); } });
$('#pCast').addEventListener('click', (e) => castButton(e.currentTarget));

// the button: the desktop app's server can cast (not on the TV, not in a browser on a phone)
function castCaps() {
  $('#pCast').hidden = TV || !state.cast;
}
fetch('/api/capabilities').then((r) => r.json()).then((j) => { state.cast = !!j.cast; castCaps(); }).catch(castCaps);
