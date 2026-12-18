'use strict';
/* AG Horizon – stream info: the "i" next to the ♥ in the player (and the I key) opens a panel over the picture about
   what plays: how it plays (directly, hls.js, mpegts.js, repackaged, compatibility mode), the picture and the sound
   (codec, resolution, frame rate, channels), the bitrate, the buffer and dropped frames, and where it comes from.
   Read again every second while it is open. Inside the player, so it also works full screen and in the
   picture-in-picture window. Not on a TV: there the TV's own player plays (tv.js). */

const siPanel = document.createElement('div');
siPanel.className = 'si-panel';
siPanel.hidden = true;
siPanel.setAttribute('role', 'dialog');
siPanel.setAttribute('aria-label', 'Stream info');
siPanel.innerHTML = `<div class="sp-head"><b>Stream info</b><span class="grow"></span>
  <button class="p-btn si-copy" data-act="si-copy" title="Copy this information" aria-label="Copy this information"><svg class="ic"><use href="#i-copy"/></svg></button>
  <button class="p-btn" data-act="si-close" title="Close (I)" aria-label="Close"><svg class="ic"><use href="#i-x"/></svg></button></div>
  <div class="si-body"></div>`;
$('#player').appendChild(siPanel);
const siBody = siPanel.querySelector('.si-body');
const siOpen = () => !siPanel.hidden;
let siTimer = 0;
// the last few readings of the counters, for what is measured over time (bitrate, frame rate)
let siSamples = [];
let siUid = '';

/* ── names ── */
function siVideoCodec(c) {
  const s = String(c || '').toLowerCase();
  if (!s) return '';
  const name = /^(avc|h264)/.test(s) ? 'H.264' : /^(hvc1|hev1|hevc|h265)/.test(s) ? 'HEVC (H.265)' : /^(av01|av1)/.test(s) ? 'AV1'
    : /^(vp09|vp9)/.test(s) ? 'VP9' : /^vp8/.test(s) ? 'VP8' : /mpeg2/.test(s) ? 'MPEG-2' : /^(mp4v|mpeg4)/.test(s) ? 'MPEG-4 Part 2'
      : /^(vc1|wvc1)/.test(s) ? 'VC-1' : s.toUpperCase();
  return s.includes('.') ? `${name} · ${c}` : name;   // the full codec string (profile, level) for those who want it
}
function siAudioCodec(c) {
  if (!c) return '';
  const name = audCodecName(c);
  return String(c).includes('.') ? `${name} · ${c}` : name;
}
function siResName(w, h) {
  if (!w || !h) return '';
  const tag = w >= 3800 || h >= 2100 ? '4K' : w >= 2500 || h >= 1400 ? '1440p' : w >= 1900 || h >= 1000 ? '1080p'
    : w >= 1260 || h >= 700 ? '720p' : `${h}p`;
  return `${w} × ${h} (${tag})`;
}
const siMbit = (bitsPerSec) => (bitsPerSec >= 1e6 ? `${(bitsPerSec / 1e6).toFixed(1)} Mbit/s` : `${Math.round(bitsPerSec / 1e3)} kbit/s`);
const SI_FORMATS = { m3u8: 'HLS playlist', m3u: 'HLS playlist', ts: 'MPEG-TS', mkv: 'Matroska (MKV)', mp4: 'MP4', m4v: 'MP4', mov: 'QuickTime (MOV)', avi: 'AVI', webm: 'WebM', flv: 'Flash video (FLV)' };
function siFormatOf(url) {
  const path = String(url || '').split(/[?#]/)[0].toLowerCase();
  const ext = (path.match(/\.([a-z0-9]{2,4})$/) || [])[1];
  if (ext && SI_FORMATS[ext]) return SI_FORMATS[ext];
  return /m3u8/.test(String(url).toLowerCase()) ? 'HLS playlist' : 'Not in the link (live stream)';
}
// only the server's name: the link itself holds the login of Xtream playlists
function siHost(c) {
  if (c.local) return 'This computer (downloaded)';
  try { return new URL(c.url).host; } catch { return ''; }
}

/* ── what is known ── */
function siHowItPlays(c) {
  switch (pInfo.kind) {
    case 'hls': return hlsPlayer ? 'HLS, with hls.js' : 'HLS, with the system’s own player';
    case 'ts': return 'MPEG-TS, with mpegts.js';
    case 'remux': return remuxNow && remuxNow.step ? `Repackaged as HLS for this device (${REMUX_STEPS[remuxNow.step]})` : 'Repackaged as HLS for this device';
    case 'tc': return 'Compatibility mode: converted with ffmpeg';
    case 'native': return c.local ? 'Directly, from the downloaded file' : 'Directly, with the system’s own player';
    default: return 'Starting…';
  }
}
function siHlsLevel() {
  if (!hlsPlayer || !hlsPlayer.levels || !hlsPlayer.levels.length) return null;
  const i = hlsPlayer.currentLevel >= 0 ? hlsPlayer.currentLevel : hlsPlayer.loadLevel;
  return i >= 0 ? { i, n: hlsPlayer.levels.length, lv: hlsPlayer.levels[i] } : null;
}
function siSample() {
  const q = video.getVideoPlaybackQuality ? video.getVideoPlaybackQuality() : null;
  const s = { at: performance.now(), frames: q ? q.totalVideoFrames : null, bytes: typeof video.webkitVideoDecodedByteCount === 'number' ? video.webkitVideoDecodedByteCount + (video.webkitAudioDecodedByteCount || 0) : null, playing: !video.paused && video.readyState >= 3 };
  siSamples.push(s);
  if (siSamples.length > 6) siSamples.shift();
}
// over the last few seconds, only while it kept playing
function siRate(key) {
  const run = [];
  for (let k = siSamples.length - 1; k >= 0 && siSamples[k].playing && siSamples[k][key] != null; k--) run.unshift(siSamples[k]);
  if (run.length < 2) return null;
  const a = run[0], b = run[run.length - 1];
  const d = b[key] - a[key], t = (b.at - a.at) / 1000;
  return d > 0 && t > 0.5 ? d / t : null;
}
function siBufferAhead() {
  const b = video.buffered, t = video.currentTime;
  for (let k = 0; k < b.length; k++) if (t >= b.start(k) - 0.3 && t <= b.end(k)) return Math.max(0, b.end(k) - t);
  return 0;
}

// [[section, [[label, value], …]], …], empty values left out
function siSections() {
  const c = state.current;
  if (!c) return [];
  const p = playlistById(c.pid);
  const probe = probeCache.get(c.url) || null;
  const media = pInfo.media, remux = pInfo.remux, hl = siHlsLevel();
  const tc = pInfo.kind === 'tc';

  // picture
  const srcVideo = (pInfo.codecs && pInfo.codecs.video) || (media && media.videoCodec) || (remux && remux.video && remux.video.codec) || (probe && probe.video) || '';
  let vCodec = siVideoCodec(srcVideo);
  if (tc) {
    const out = tcState.video === 'copy' ? 'copied as it is' : tcState.video === 'hevc' ? 'kept as HEVC' : `converted to H.264${tcState.hdr ? ', HDR tone mapped' : ''}`;
    vCodec = vCodec ? `${vCodec}, ${out}` : out;
  }
  const w = video.videoWidth, h = video.videoHeight;
  const sw = (media && media.width) || (remux && remux.video && remux.video.width) || (hl && hl.lv.width) || 0;
  const sh = (media && media.height) || (remux && remux.video && remux.video.height) || (hl && hl.lv.height) || 0;
  const declaredFps = (media && media.fps) || (hl && hl.lv.frameRate) || 0;
  const fps = siRate('frames');
  const fpsText = declaredFps ? `${Math.round(declaredFps * 100) / 100} fps` : fps ? `≈ ${Math.round(fps)} fps (measured)` : '';
  const hdr = probe ? (probe.hdr ? 'HDR' : 'SDR') : '';

  // sound
  const track = aud.tracks.length ? audTrack(aud.cur != null ? aud.cur : audDefault()) : null;
  const srcAudio = (track && track.codec) || (pInfo.codecs && pInfo.codecs.audio) || (media && media.audioCodec) || (probe && probe.audio) || '';
  let aCodec = siAudioCodec(srcAudio);
  if (tc) aCodec = aCodec ? `${aCodec}, converted to AAC stereo` : 'Converted to AAC stereo';
  const ch = media && media.audioChannelCount ? (media.audioChannelCount === 2 ? 'Stereo' : media.audioChannelCount === 1 ? 'Mono' : `${media.audioChannelCount} channels`) : (track && track.channels) || '';
  const rate = media && media.audioSampleRate ? `${(media.audioSampleRate / 1000).toFixed(1).replace(/\.0$/, '')} kHz` : '';
  const trackText = track && aud.tracks.length > 1 ? `${audName(track)} (${aud.tracks.indexOf(track) + 1} of ${aud.tracks.length})` : '';

  // bitrate and network
  const bytesPerSec = siRate('bytes');
  const stats = tsPlayer && tsPlayer.statisticsInfo;
  const quality = hl ? `${hl.i + 1} of ${hl.n}${hlsPlayer.autoLevelEnabled ? ', chosen automatically' : ''}` : '';
  const vq = video.getVideoPlaybackQuality ? video.getVideoPlaybackQuality() : null;
  const dropped = vq && vq.totalVideoFrames ? `${vq.droppedVideoFrames} of ${vq.totalVideoFrames}` : '';

  const kindName = c.catchup ? 'Catch-up (from the archive)' : KIND_LABEL[c.kind] || c.kind;
  const dur = isVod(c) && durTime() > 0 && isFinite(durTime()) ? fmtDur(durTime()) : '';

  const sections = [
    ['Playback', [
      ['Plays', siHowItPlays(c)],
      ['Quality level', quality],
      ['Buffered ahead', video.readyState ? `${siBufferAhead().toFixed(1)} s` : ''],
      ['Dropped frames', dropped],
    ]],
    ['Picture', [
      ['Codec', vCodec],
      ['Resolution', siResName(w, h)],
      ['Source resolution', sw && sh && (sw !== w || sh !== h) ? siResName(sw, sh) : ''],
      ['Frame rate', fpsText],
      ['Dynamic range', hdr],
    ]],
    ['Sound', [
      ['Codec', aCodec],
      ['Channels', ch],
      ['Sample rate', rate],
      ['Track', trackText],
    ]],
    ['Bitrate', [
      ['Stream', hl && hl.lv.bitrate ? `${siMbit(hl.lv.bitrate)} (as the playlist says)` : ''],
      ['Measured', bytesPerSec ? siMbit(bytesPerSec * 8) : ''],
      ['Download speed', stats && stats.speed ? siMbit(stats.speed * 1024 * 8) : ''],
      ['Connection', hlsPlayer && hlsPlayer.bandwidthEstimate ? `≈ ${siMbit(hlsPlayer.bandwidthEstimate)}` : ''],
    ]],
    ['Source', [
      ['Type', kindName],
      ['Length', dur],
      ['Format', siFormatOf(c.url)],
      ['Server', siHost(c)],
      ['Playlist', p ? p.name : ''],
    ]],
  ];
  return sections.map(([t, rows]) => [t, rows.filter(([, v]) => v)]).filter(([, rows]) => rows.length);
}

function siRender() {
  const c = state.current;
  if (!c) { siHide(); return; }
  if (c.uid !== siUid) { siUid = c.uid; siSamples = []; }   // another stream: measure afresh
  siSample();
  siBody.innerHTML = siSections().map(([t, rows]) => `<div class="si-sec"><h4>${esc(t)}</h4>${rows.map(([k, v]) => `<div class="sp-row"><span>${esc(k)}</span><b>${esc(v)}</b></div>`).join('')}</div>`).join('');
}
function siShow() {
  if (!state.current || TV) return;
  siSamples = [];
  siPanel.hidden = false;
  $('#pInfo').classList.add('on');
  siRender();
  clearInterval(siTimer);
  siTimer = setInterval(siRender, 1000);
}
function siHide() {
  if (siPanel.hidden) return;
  siPanel.hidden = true;
  $('#pInfo').classList.remove('on');
  clearInterval(siTimer);
}
const siToggle = () => (siOpen() ? siHide() : siShow());
function siText() {
  const c = state.current;
  return [c ? playerTitle(c) : '', ...siSections().map(([t, rows]) => `\n${t}\n${rows.map(([k, v]) => `  ${k}: ${v}`).join('\n')}`)].join('\n').trim();
}

$('#pInfo').addEventListener('click', siToggle);
siPanel.addEventListener('click', async (e) => {
  const b = e.target.closest('button');
  if (!b) return;
  b.blur();   // so Space / arrows go back to the player
  if (b.dataset.act === 'si-close') siHide();
  else if (b.dataset.act === 'si-copy') {
    try { await navigator.clipboard.writeText(siText()); toast('Stream info copied'); } catch { toast('Could not copy', 'err'); }
  }
});
const siOutside = (e) => { if (siOpen() && !e.target.closest('.si-panel, #pInfo')) siHide(); };
document.addEventListener('mousedown', siOutside, true);
onPipDoc('mousedown', siOutside, true);   // and in the picture-in-picture window
