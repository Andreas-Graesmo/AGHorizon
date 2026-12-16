//! /api/remux/…: a Matroska film or episode (.mkv) as HLS with fragmented MP4 segments, repackaged while it plays and
//! nothing re-encoded. For players that can't open Matroska but play HLS: iOS's WebKit (the iOS app has no ffmpeg).
//!
//! The file stays at the provider and is read with range requests: its head (the tracks), its index (Cues: where
//! the keyframes are) and, for each segment, the clusters from one keyframe to the next. Each segment starts on a
//! keyframe, so seeking goes straight to the right one.
//! Picture: H.264, HEVC. Sound: AAC, AC-3, E-AC-3, MP3, each sound track a rendition of its own (EXT-X-MEDIA), which
//! the player lists under its sound button. DTS, TrueHD, Opus, FLAC… are left out (iOS can't play them in HLS).
//!
//!   /api/remux/master.m3u8?url=…&ua=…   the film: its picture and sound tracks
//!   /api/remux/info?url=…&ua=…          the same as JSON: tracks, which sound tracks were left out and why
//!   /api/remux/<id>/v.m3u8, a<n>.m3u8    the picture's and sound track n's segments
//!   /api/remux/<id>/v.mp4, a<n>.mp4      their initialisation segments
//!   /api/remux/<id>/v<i>.m4s, a<n>_<i>.m4s

use crate::util::*;
use bytes::Bytes;
use futures_util::StreamExt;
use serde_json::{json, Value};
use std::collections::{HashMap, VecDeque};
use std::pin::Pin;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

/* ───────────── Matroska (EBML) ───────────── */

const EBML: u32 = 0x1A45_DFA3;
const DOCTYPE: u32 = 0x4282;
const SEGMENT: u32 = 0x1853_8067;
const SEEKHEAD: u32 = 0x114D_9B74;
const SEEK: u32 = 0x4DBB;
const SEEK_ID: u32 = 0x53AB;
const SEEK_POS: u32 = 0x53AC;
const INFO: u32 = 0x1549_A966;
const TIMESCALE: u32 = 0x2AD7B1;
const DURATION: u32 = 0x4489;
const TRACKS: u32 = 0x1654_AE6B;
const TRACK_ENTRY: u32 = 0xAE;
const TRACK_NUMBER: u32 = 0xD7;
const TRACK_TYPE: u32 = 0x83;
const CODEC_ID: u32 = 0x86;
const CODEC_PRIVATE: u32 = 0x63A2;
const LANGUAGE: u32 = 0x22B59C;
const LANGUAGE_BCP47: u32 = 0x22B59D;
const NAME: u32 = 0x536E;
const FLAG_DEFAULT: u32 = 0x88;
const FLAG_ENABLED: u32 = 0xB9;
const FLAG_FORCED: u32 = 0x55AA;
const FLAG_HEARING_IMPAIRED: u32 = 0x55AB;
const BLOCK_DURATION: u32 = 0x9B;
const CODEC_DELAY: u32 = 0x56AA;
const DEFAULT_DURATION: u32 = 0x23E383;
const VIDEO: u32 = 0xE0;
const PIXEL_WIDTH: u32 = 0xB0;
const PIXEL_HEIGHT: u32 = 0xBA;
const AUDIO: u32 = 0xE1;
const SAMPLING_FREQ: u32 = 0xB5;
const CHANNELS: u32 = 0x9F;
const CONTENT_ENCODINGS: u32 = 0x6D80;
const COLOUR: u32 = 0x55B0;
const TRANSFER: u32 = 0x55BA;
const BLOCK_ADDITION_MAPPING: u32 = 0x41E4;
const BLOCK_ADD_ID_TYPE: u32 = 0x41E7;
const BLOCK_ADD_ID_EXTRA_DATA: u32 = 0x41ED;
const DVCC: u64 = 0x6476_6343; // "dvcC"
const DVVC: u64 = 0x6476_7643; // "dvvC"
const CONTENT_ENCODING: u32 = 0x6240;
const CONTENT_ENCODING_TYPE: u32 = 0x5033;
const CONTENT_COMPRESSION: u32 = 0x5034;
const CONTENT_COMP_ALGO: u32 = 0x4254;
const CONTENT_COMP_SETTINGS: u32 = 0x4255;
const CUES: u32 = 0x1C53_BB6B;
const CUE_POINT: u32 = 0xBB;
const CUE_TIME: u32 = 0xB3;
const CUE_TRACK_POSITIONS: u32 = 0xB7;
const CUE_TRACK: u32 = 0xF7;
const CUE_CLUSTER_POS: u32 = 0xF1;
const CLUSTER: u32 = 0x1F43_B675;
const CLUSTER_TS: u32 = 0xE7;
const SIMPLE_BLOCK: u32 = 0xA3;
const BLOCK_GROUP: u32 = 0xA0;
const BLOCK: u32 = 0xA1;
const REFERENCE_BLOCK: u32 = 0xFB;
// top-level elements after the clusters: the picture and sound end there
const AFTER_CLUSTERS: [u32; 6] = [CUES, 0x1254_C367, 0x1941_A469, 0x1043_A770, SEEKHEAD, INFO];

/// An element's ID (with its length marker, as the IDs above are written) and how many bytes it takes.
fn read_id(b: &[u8]) -> Option<(u32, usize)> {
    let first = *b.first()?;
    let len = first.leading_zeros() as usize + 1;
    if len > 4 || b.len() < len {
        return None;
    }
    Some((b[..len].iter().fold(0u32, |v, &x| (v << 8) | x as u32), len))
}
/// A size: its value (None: unknown, all ones) and its length.
fn read_size(b: &[u8]) -> Option<(Option<u64>, usize)> {
    let first = *b.first()?;
    let len = first.leading_zeros() as usize + 1;
    if len > 8 || b.len() < len {
        return None;
    }
    let mut v = (first as u64) & (0xFF >> len);
    for &x in &b[1..len] {
        v = (v << 8) | x as u64;
    }
    let all_ones = v == (1u64 << (7 * len)) - 1;
    Some((if all_ones { None } else { Some(v) }, len))
}
fn uint(b: &[u8]) -> u64 {
    b.iter().take(8).fold(0u64, |v, &x| (v << 8) | x as u64)
}
fn float(b: &[u8]) -> f64 {
    match b.len() {
        4 => f32::from_be_bytes(b.try_into().unwrap()) as f64,
        8 => f64::from_be_bytes(b.try_into().unwrap()),
        _ => 0.0,
    }
}
fn text(b: &[u8]) -> String {
    String::from_utf8_lossy(b).trim_end_matches('\0').to_string()
}

/// The children of an element held whole in memory: (id, data, offset of the element in `b`).
fn children(b: &[u8]) -> Vec<(u32, &[u8], usize)> {
    let mut out = Vec::new();
    let mut p = 0;
    while p < b.len() {
        let Some((id, il)) = read_id(&b[p..]) else { break };
        let Some((size, sl)) = read_size(&b[p + il..]) else { break };
        let start = p + il + sl;
        let end = size.map(|s| start.saturating_add(s as usize)).unwrap_or(b.len()).min(b.len());
        out.push((id, &b[start..end], p));
        p = end;
        if size.is_none() {
            break;
        }
    }
    out
}

/* ───────────── what the file holds ───────────── */

#[derive(Clone, Debug, Default)]
struct Track {
    num: u64,
    kind: u64, // 1 picture, 2 sound, 17 subtitles
    codec: String,
    private: Vec<u8>,
    lang: String,
    name: String,
    default: bool,
    width: u32,
    height: u32,
    rate: f64,
    channels: u32,
    default_dur_ns: u64,
    forced: bool,
    sdh: bool,
    transfer: u64, // colour transfer (16 PQ, 18 HLG), 0 when the file doesn't say
    dovi: Vec<u8>, // Dolby Vision's configuration record, when the picture is Dolby Vision
    codec_delay_ns: u64, // the decoder's warm-up at the start (AAC's priming): played, it comes before the time 0
    strip: Vec<u8>, // header stripping: these bytes go back in front of each frame
    zlib: bool,
    encrypted: bool,
}

fn parse_track(b: &[u8]) -> Track {
    let mut t = Track { lang: "eng".into(), default: true, ..Default::default() };
    let mut enabled = true;
    for (id, d, _) in children(b) {
        match id {
            TRACK_NUMBER => t.num = uint(d),
            TRACK_TYPE => t.kind = uint(d),
            CODEC_ID => t.codec = text(d),
            CODEC_PRIVATE => t.private = d.to_vec(),
            LANGUAGE => t.lang = text(d),
            LANGUAGE_BCP47 => t.lang = text(d),
            NAME => t.name = text(d),
            FLAG_DEFAULT => t.default = uint(d) != 0,
            FLAG_ENABLED => enabled = uint(d) != 0,
            FLAG_FORCED => t.forced = uint(d) != 0,
            FLAG_HEARING_IMPAIRED => t.sdh = uint(d) != 0,
            DEFAULT_DURATION => t.default_dur_ns = uint(d),
            CODEC_DELAY => t.codec_delay_ns = uint(d),
            BLOCK_ADDITION_MAPPING => {
                let (mut kind, mut extra) = (0, Vec::new());
                for (id, d, _) in children(d) {
                    match id {
                        BLOCK_ADD_ID_TYPE => kind = uint(d),
                        BLOCK_ADD_ID_EXTRA_DATA => extra = d.to_vec(),
                        _ => {}
                    }
                }
                if (kind == DVCC || kind == DVVC) && extra.len() >= 5 {
                    t.dovi = extra;
                }
            }
            VIDEO => {
                for (id, d, _) in children(d) {
                    match id {
                        PIXEL_WIDTH => t.width = uint(d) as u32,
                        PIXEL_HEIGHT => t.height = uint(d) as u32,
                        COLOUR => {
                            for (id, d, _) in children(d) {
                                if id == TRANSFER {
                                    t.transfer = uint(d);
                                }
                            }
                        }
                        _ => {}
                    }
                }
            }
            AUDIO => {
                t.channels = 2;
                for (id, d, _) in children(d) {
                    match id {
                        SAMPLING_FREQ => t.rate = float(d),
                        CHANNELS => t.channels = uint(d) as u32,
                        _ => {}
                    }
                }
            }
            CONTENT_ENCODINGS => {
                for (_, enc, _) in children(d).into_iter().filter(|c| c.0 == CONTENT_ENCODING) {
                    let mut kind = 0;
                    let mut algo = 0;
                    let mut settings = Vec::new();
                    for (id, d, _) in children(enc) {
                        match id {
                            CONTENT_ENCODING_TYPE => kind = uint(d),
                            CONTENT_COMPRESSION => {
                                for (id, d, _) in children(d) {
                                    match id {
                                        CONTENT_COMP_ALGO => algo = uint(d),
                                        CONTENT_COMP_SETTINGS => settings = d.to_vec(),
                                        _ => {}
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                    if kind == 1 {
                        t.encrypted = true;
                    } else if algo == 3 {
                        t.strip = settings;
                    } else if algo == 0 {
                        t.zlib = true;
                    } else {
                        t.encrypted = true; // bzlib, lzo: not here
                    }
                }
            }
            _ => {}
        }
    }
    if !enabled {
        t.kind = 0;
    }
    if t.rate <= 0.0 {
        t.rate = 48000.0;
    }
    t
}

#[derive(Clone, Debug)]
enum Sound {
    Aac { asc: Vec<u8>, aot: u8 },
    Ac3 { dac3: [u8; 3] },
    Eac3 { dec3: Vec<u8> },
    Mp3 { mpeg1: bool },
}

#[derive(Clone, Debug)]
struct Audio {
    t: Track,
    sound: Sound,
    rate: u32,      // the track's timescale: samples per second
    frame: u32,     // samples in a frame
    origin_ns: i64, // the first frame's time, less the codec delay: frames are laid out from there, a frame after the other
}

#[derive(Clone, Copy, Debug)]
struct Cut {
    ts: i64,  // in the file's ticks
    pos: u64, // the cluster's offset from the start of the segment's data
}

#[derive(Debug)]
struct Media {
    id: String,
    url: url::Url,
    ua: String,
    size: u64,
    data_start: u64, // where the Segment's data starts: positions in the file are counted from there
    tick_ns: u64,
    duration_ns: u64,
    video: Track,
    audio: Vec<Audio>,
    left_out: Vec<Value>, // sound tracks that can't be played here, for the page
    subs: Vec<Track>,     // text subtitles, read along with the segments
    /// One read of the file at a time, as a player would: many providers allow one connection per subscription
    /// (a second is refused or held, and the film buffers on and on)
    reading: tokio::sync::Mutex<()>,
    /// the segments being read (in tasks of their own), to stop one the player has jumped away from
    reads: Mutex<HashMap<usize, tokio::task::AbortHandle>>,
    /// what happened, for the player's diagnostics when a film keeps buffering (/api/remux/<id>/log)
    log: Mutex<VecDeque<String>>,
    /// how often the player asked for a picture or sound playlist: none after the master playlist means the player
    /// turned it down (the page then tries a simpler one)
    playlists: AtomicUsize,
    cuts: Vec<Cut>,
    // MP4 times can't be below 0, Matroska's can (AAC's priming frame, just before the picture): then everything,
    // picture and sound, starts this much later, so they stay together
    shift_ns: i64,
}

impl Media {
    fn note(&self, line: String) {
        let mut l = self.log.lock().unwrap();
        l.push_back(format!("{:6.1}s {line}", SINCE.elapsed().as_secs_f64()));
        while l.len() > 60 {
            l.pop_front();
        }
    }
    fn ticks_ns(&self, t: i64) -> i64 {
        t.saturating_mul(self.tick_ns as i64)
    }
    fn seg_start_ns(&self, i: usize) -> i64 {
        self.ticks_ns(self.cuts[i].ts)
    }
    fn seg_end_ns(&self, i: usize) -> i64 {
        if i + 1 < self.cuts.len() { self.ticks_ns(self.cuts[i + 1].ts) } else { (self.duration_ns as i64).max(self.seg_start_ns(i) + 1_000_000) }
    }
}

/* ───────────── reading from the provider ───────────── */

async fn get_range(url: &url::Url, ua: &str, start: u64, end: Option<u64>) -> ApiResult<reqwest::Response> {
    let range = match end {
        Some(e) => format!("bytes={start}-{e}"),
        None => format!("bytes={start}-"),
    };
    let r = send_req(upstream(url, Some(ua), Some(&range)), Duration::from_secs(20)).await?;
    let status = r.status().as_u16();
    if status == 200 && start > 0 {
        return Err(ApiError::new(502, "The provider can't send part of this file, so it can't be converted for this player"));
    }
    if status != 206 && status != 200 {
        return Err(ApiError::new(if status == 404 { 404 } else { 502 }, format!("The provider answered HTTP {status}")));
    }
    Ok(r)
}

/// A part of the file, whole: (bytes, the file's size when the provider says it).
async fn fetch(url: &url::Url, ua: &str, start: u64, len: u64) -> ApiResult<(Bytes, Option<u64>)> {
    let r = get_range(url, ua, start, Some(start + len.max(1) - 1)).await?;
    let total = r
        .headers()
        .get("content-range")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.rsplit('/').next())
        .and_then(|v| v.trim().parse::<u64>().ok())
        .or_else(|| if r.status().as_u16() == 200 { r.content_length() } else { None });
    let mut out = Vec::with_capacity(len.min(64 << 20) as usize);
    let mut s = r.bytes_stream();
    while (out.len() as u64) < len {
        match tokio::time::timeout(Duration::from_secs(30), s.next()).await {
            Err(_) => return Err(ApiError::new(504, "The provider took too long to respond")),
            Ok(None) => break,
            Ok(Some(Err(e))) => return Err(friendly(&e)),
            Ok(Some(Ok(b))) => out.extend_from_slice(&b),
        }
    }
    out.truncate(len as usize);
    Ok((Bytes::from(out), total))
}

/// One element whole, from its position in the file.
async fn fetch_element(m_url: &url::Url, ua: &str, pos: u64) -> ApiResult<(u32, Bytes)> {
    let (head, _) = fetch(m_url, ua, pos, 12).await?;
    let (id, il) = read_id(&head).ok_or_else(|| ApiError::new(415, "Not a Matroska file"))?;
    let (size, sl) = read_size(&head[il..]).ok_or_else(|| ApiError::new(415, "Not a Matroska file"))?;
    let size = size.ok_or_else(|| ApiError::new(415, "An element of unknown size"))?;
    if size > 64 << 20 {
        return Err(ApiError::new(415, "An index too large"));
    }
    let (data, _) = fetch(m_url, ua, pos + (il + sl) as u64, size).await?;
    Ok((id, data))
}

/// Reads the clusters from a place in the file onwards, block after block, as they arrive.
struct Blocks {
    stream: Pin<Box<dyn futures_util::Stream<Item = reqwest::Result<Bytes>> + Send>>,
    buf: Vec<u8>,
    off: usize,
    eof: bool,
    read: u64,
    cluster_ts: i64,
}

struct Block {
    track: u64,
    ts: i64, // ticks
    key: bool,
    frames: Vec<Bytes>,
    dur: Option<i64>, // ticks, from a BlockGroup (subtitles have it)
}

impl Blocks {
    /// From `pos` to `end` (both from the start of the segment's data), or to the end of the file.
    async fn open(m: &Media, pos: u64, end: Option<u64>) -> ApiResult<Blocks> {
        let r = get_range(&m.url, &m.ua, m.data_start + pos, end.filter(|&e| e > pos).map(|e| m.data_start + e - 1)).await?;
        Ok(Blocks { stream: Box::pin(r.bytes_stream()), buf: Vec::new(), off: 0, eof: false, read: 0, cluster_ts: 0 })
    }
    fn avail(&self) -> usize {
        self.buf.len() - self.off
    }
    async fn fill(&mut self, n: usize) -> ApiResult<bool> {
        while self.avail() < n {
            if self.eof {
                return Ok(false);
            }
            match tokio::time::timeout(Duration::from_secs(30), self.stream.next()).await {
                Err(_) => return Err(ApiError::new(504, "The provider took too long to respond")),
                Ok(None) => self.eof = true,
                Ok(Some(Err(e))) => return Err(friendly(&e)),
                Ok(Some(Ok(b))) => {
                    if self.off > 0 && self.off >= self.buf.len() / 2 {
                        self.buf.drain(..self.off);
                        self.off = 0;
                    }
                    self.buf.extend_from_slice(&b);
                }
            }
        }
        Ok(true)
    }
    fn consume(&mut self, n: usize) {
        self.off += n;
        self.read += n as u64;
    }
    async fn skip(&mut self, mut n: u64) -> ApiResult<bool> {
        while n > 0 {
            if self.avail() == 0 && !self.fill(1).await? {
                return Ok(false);
            }
            let k = (self.avail() as u64).min(n) as usize;
            self.consume(k);
            n -= k as u64;
        }
        Ok(true)
    }
    /// The next element's header: (id, size, header length), None at the end.
    async fn header(&mut self) -> ApiResult<Option<(u32, Option<u64>, usize)>> {
        if !self.fill(1).await? {
            return Ok(None);
        }
        let il = self.buf[self.off].leading_zeros() as usize + 1;
        if il > 4 || !self.fill(il + 1).await? {
            return Ok(None);
        }
        let sl = self.buf[self.off + il].leading_zeros() as usize + 1;
        if sl > 8 || !self.fill(il + sl).await? {
            return Ok(None);
        }
        let (id, _) = read_id(&self.buf[self.off..]).unwrap_or((0, il));
        let (size, _) = read_size(&self.buf[self.off + il..]).unwrap_or((None, sl));
        Ok(Some((id, size, il + sl)))
    }
    /// The next block (SimpleBlock or BlockGroup), None where the clusters end.
    async fn next(&mut self, tracks: &HashMap<u64, Track>) -> ApiResult<Option<Block>> {
        loop {
            let Some((id, size, hl)) = self.header().await? else { return Ok(None) };
            match id {
                CLUSTER => self.consume(hl), // into it: its children follow
                CLUSTER_TS | SIMPLE_BLOCK | BLOCK_GROUP => {
                    let size = size.ok_or_else(|| ApiError::new(415, "A block of unknown size"))? as usize;
                    if size > 64 << 20 {
                        return Err(ApiError::new(415, "A block too large"));
                    }
                    if !self.fill(hl + size).await? {
                        return Ok(None);
                    }
                    let data = Bytes::copy_from_slice(&self.buf[self.off + hl..self.off + hl + size]);
                    self.consume(hl + size);
                    match id {
                        CLUSTER_TS => self.cluster_ts = uint(&data) as i64,
                        SIMPLE_BLOCK => {
                            if let Some(b) = block(&data, self.cluster_ts, None, tracks) {
                                return Ok(Some(b));
                            }
                        }
                        _ => {
                            let mut blk = None;
                            let mut referenced = false;
                            let mut dur = None;
                            for (id, d, _) in children(&data) {
                                match id {
                                    BLOCK => blk = Some(Bytes::copy_from_slice(d)),
                                    REFERENCE_BLOCK => referenced = true,
                                    BLOCK_DURATION => dur = Some(uint(d) as i64),
                                    _ => {}
                                }
                            }
                            if let Some(mut b) = blk.and_then(|d| block(&d, self.cluster_ts, Some(!referenced), tracks)) {
                                b.dur = dur;
                                return Ok(Some(b));
                            }
                        }
                    }
                }
                _ if AFTER_CLUSTERS.contains(&id) => return Ok(None),
                _ => match size {
                    Some(s) => {
                        self.consume(hl);
                        if !self.skip(s).await? {
                            return Ok(None);
                        }
                    }
                    None => return Ok(None),
                },
            }
        }
    }
}

/// A block's frames (laced or not), their compression undone. None: a track not wanted, or not a block.
fn block(d: &[u8], cluster_ts: i64, key: Option<bool>, tracks: &HashMap<u64, Track>) -> Option<Block> {
    let (track, tl) = read_size(d)?;
    let track = track?;
    let t = tracks.get(&track)?;
    if d.len() < tl + 3 {
        return None;
    }
    let rel = i16::from_be_bytes([d[tl], d[tl + 1]]) as i64;
    let flags = d[tl + 2];
    let key = key.unwrap_or(flags & 0x80 != 0);
    let body = &d[tl + 3..];
    let parts = unlace(body, (flags >> 1) & 3)?;
    let frames = parts
        .into_iter()
        .filter_map(|f| {
            let f = if t.zlib {
                let mut out = Vec::new();
                std::io::Read::read_to_end(&mut flate2::read::ZlibDecoder::new(f), &mut out).ok()?;
                out
            } else {
                f.to_vec()
            };
            Some(if t.strip.is_empty() { Bytes::from(f) } else { Bytes::from([t.strip.as_slice(), &f].concat()) })
        })
        .collect();
    Some(Block { track, ts: cluster_ts + rel, key, frames, dur: None })
}

fn unlace(b: &[u8], lacing: u8) -> Option<Vec<&[u8]>> {
    if lacing == 0 {
        return Some(vec![b]);
    }
    let count = *b.first()? as usize + 1;
    let mut p = 1;
    let mut sizes = Vec::with_capacity(count);
    match lacing {
        1 => {
            for _ in 0..count - 1 {
                let mut s = 0usize;
                loop {
                    let x = *b.get(p)?;
                    p += 1;
                    s += x as usize;
                    if x != 255 {
                        break;
                    }
                }
                sizes.push(s);
            }
        }
        3 => {
            let (first, l) = read_size(&b[p..])?;
            p += l;
            let mut prev = first? as i64;
            sizes.push(prev as usize);
            for _ in 1..count - 1 {
                let (raw, l) = read_size(&b[p..])?;
                p += l;
                let bias = (1i64 << (7 * l - 1)) - 1;
                prev += raw? as i64 - bias;
                if prev < 0 {
                    return None;
                }
                sizes.push(prev as usize);
            }
        }
        _ => {
            let each = (b.len() - 1) / count;
            sizes = vec![each; count - 1];
        }
    }
    let mut out = Vec::with_capacity(count);
    for s in sizes {
        out.push(b.get(p..p + s)?);
        p += s;
    }
    out.push(b.get(p..)?);
    Some(out)
}

/* ───────────── the sound: what the MP4 needs to know about it ───────────── */

const AAC_RATES: [u32; 13] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350];

fn aac_asc(t: &Track) -> Vec<u8> {
    if t.private.len() >= 2 {
        return t.private.clone();
    }
    let aot: u8 = if t.codec.contains("MAIN") { 1 } else if t.codec.contains("SSR") { 3 } else if t.codec.contains("LTP") { 4 } else { 2 };
    let rate = t.rate.round() as u32;
    let idx = AAC_RATES.iter().position(|&r| r == rate).unwrap_or(3) as u8;
    let ch = (t.channels.min(7)) as u8;
    vec![(aot << 3) | (idx >> 1), ((idx & 1) << 7) | (ch << 3)]
}

struct Bits<'a> {
    b: &'a [u8],
    p: usize,
}
impl Bits<'_> {
    fn get(&mut self, n: usize) -> u32 {
        let mut v = 0;
        for _ in 0..n {
            let bit = self.b.get(self.p / 8).map(|x| (x >> (7 - self.p % 8)) & 1).unwrap_or(0);
            v = (v << 1) | bit as u32;
            self.p += 1;
        }
        v
    }
}
struct BitW {
    out: Vec<u8>,
    n: usize,
}
impl BitW {
    fn put(&mut self, v: u32, bits: usize) {
        for i in (0..bits).rev() {
            if self.n % 8 == 0 {
                self.out.push(0);
            }
            let bit = ((v >> i) & 1) as u8;
            *self.out.last_mut().unwrap() |= bit << (7 - self.n % 8);
            self.n += 1;
        }
    }
}

/// AC-3: the dac3 box's three bytes, from a frame's header.
fn ac3_info(f: &[u8]) -> Option<([u8; 3], u32)> {
    if f.len() < 8 || f[0] != 0x0B || f[1] != 0x77 {
        return None;
    }
    let mut b = Bits { b: &f[4..], p: 0 };
    let fscod = b.get(2);
    let frmsizecod = b.get(6);
    let bsid = b.get(5);
    let bsmod = b.get(3);
    let acmod = b.get(3);
    if acmod & 1 != 0 && acmod != 1 {
        b.get(2);
    }
    if acmod & 4 != 0 {
        b.get(2);
    }
    if acmod == 2 {
        b.get(2);
    }
    let lfeon = b.get(1);
    let rate = [48000, 44100, 32000].get(fscod as usize).copied()?;
    let mut w = BitW { out: Vec::new(), n: 0 };
    w.put(fscod, 2);
    w.put(bsid, 5);
    w.put(bsmod, 3);
    w.put(acmod, 3);
    w.put(lfeon, 1);
    w.put(frmsizecod >> 1, 5);
    w.put(0, 5);
    Some(([w.out[0], w.out[1], w.out[2]], rate))
}

/// E-AC-3: the dec3 box, the sample rate and the samples in a frame, from an access unit (its syncframes).
fn eac3_info(f: &[u8]) -> Option<(Vec<u8>, u32, u32)> {
    let mut p = 0;
    let mut ind: Option<(u32, u32, u32, u32, u32)> = None; // fscod, bsid, acmod, lfeon, blocks
    let mut dep = 0u32;
    let mut chan_loc = 0u32;
    let mut bytes = 0u32;
    let mut rate = 0;
    while p + 6 <= f.len() && f[p] == 0x0B && f[p + 1] == 0x77 {
        let mut b = Bits { b: &f[p + 2..], p: 0 };
        let strmtyp = b.get(2);
        let _substreamid = b.get(3);
        let frmsiz = b.get(11);
        let size = (frmsiz as usize + 1) * 2;
        let fscod = b.get(2);
        let (fscod, blocks, r) = if fscod == 3 {
            let fscod2 = b.get(2);
            (3, 6, [24000, 22050, 16000].get(fscod2 as usize).copied().unwrap_or(48000))
        } else {
            let nb = b.get(2);
            (fscod, [1, 2, 3, 6][nb as usize], [48000, 44100, 32000][fscod as usize])
        };
        let acmod = b.get(3);
        let lfeon = b.get(1);
        let bsid = b.get(5);
        if strmtyp == 1 {
            dep += 1;
            b.get(5); // dialnorm
            if b.get(1) == 1 {
                b.get(8);
            }
            if acmod == 0 {
                b.get(5);
                if b.get(1) == 1 {
                    b.get(8);
                }
            }
            if b.get(1) == 1 {
                chan_loc |= (b.get(16) >> 5) & 0x1FF;
            }
        } else if ind.is_none() {
            ind = Some((fscod, bsid, acmod, lfeon, blocks));
            rate = r;
        }
        bytes += size as u32;
        p += size;
    }
    let (fscod, bsid, acmod, lfeon, blocks) = ind?;
    let samples = 256 * blocks;
    let data_rate = (bytes as u64 * 8 * rate as u64 / samples as u64 / 1000) as u32;
    let mut w = BitW { out: Vec::new(), n: 0 };
    w.put(data_rate, 13);
    w.put(0, 3); // one independent substream
    w.put(fscod.min(2), 2);
    w.put(bsid, 5);
    w.put(0, 1);
    w.put(0, 1); // asvc
    w.put(0, 3); // bsmod: complete main
    w.put(acmod, 3);
    w.put(lfeon, 1);
    w.put(0, 3);
    w.put(dep.min(1), 4);
    if dep > 0 {
        w.put(chan_loc, 9);
    } else {
        w.put(0, 1);
    }
    Some((w.out, rate, samples))
}

/// MP3: whether it is MPEG-1 (1152 samples a frame; MPEG-2 has 576) and its sample rate.
fn mp3_info(f: &[u8]) -> Option<(bool, u32)> {
    if f.len() < 4 || f[0] != 0xFF || f[1] & 0xE0 != 0xE0 {
        return None;
    }
    let ver = (f[1] >> 3) & 3; // 3 MPEG-1, 2 MPEG-2, 0 MPEG-2.5
    let idx = ((f[2] >> 2) & 3) as usize;
    let base = [44100, 48000, 32000].get(idx).copied()?;
    let rate = match ver {
        3 => base,
        2 => base / 2,
        0 => base / 4,
        _ => return None,
    };
    Some((ver == 3, rate))
}

fn sound_codec(a: &Audio) -> String {
    match &a.sound {
        Sound::Aac { aot, .. } => format!("mp4a.40.{aot}"),
        Sound::Ac3 { .. } => "ac-3".into(),
        Sound::Eac3 { .. } => "ec-3".into(),
        Sound::Mp3 { .. } => "mp4a.40.34".into(),
    }
}

/// Dolby Vision: (profile, level, base layer compatibility), from its configuration record
fn dovi(t: &Track) -> Option<(u8, u8, u8)> {
    let d = &t.dovi;
    (d.len() >= 5).then(|| ((d[2] >> 1) & 0x7F, ((d[2] & 1) << 5) | (d[3] >> 3), d[4] >> 4))
}
/// Profile 5 is Dolby Vision only: without being marked so, its colours come out wrong (green and purple). Profile 8
/// is HDR10 or HLG underneath, which plays as HEVC where Dolby Vision doesn't; 7 has a second layer, left out here.
fn dovi_only(t: &Track) -> Option<(u8, u8)> {
    dovi(t).filter(|d| d.0 == 5).map(|d| (d.0, d.1))
}
/// What kind of picture, for the playlist's VIDEO-RANGE: PQ (HDR10, Dolby Vision), HLG, or none said (SDR)
fn video_range(t: &Track) -> Option<&'static str> {
    match (t.transfer, dovi(t)) {
        (_, Some((8, _, 4))) | (18, _) => Some("HLG"),
        (_, Some((5 | 7 | 8, _, _))) | (16, _) => Some("PQ"),
        _ => None,
    }
}

/// HEVC's NAL units in a frame: (type, the unit). `size`: the bytes of each unit's length (hvcC says).
fn hevc_nals(data: &[u8], size: usize) -> Option<Vec<(u8, &[u8])>> {
    let mut out = Vec::new();
    let mut p = 0;
    while p < data.len() {
        let len = data.get(p..p + size)?.iter().fold(0usize, |a, &b| (a << 8) | b as usize);
        let unit = data.get(p + size..p + size + len)?;
        out.push(((unit.first()? >> 1) & 0x3F, unit));
        p += size + len;
    }
    Some(out)
}
fn hevc_len_size(t: &Track) -> usize {
    t.private.get(21).map(|b| (b & 3) as usize + 1).unwrap_or(4)
}
/// Dolby Vision's own units in the picture: the enhancement layer (63) of profile 7, which Apple's decoder doesn't
/// take (it can stall on it), always; its metadata (62) unless the picture is marked as Dolby Vision (5 and 8).
fn strip_nals(t: &Track, f: Bytes) -> Bytes {
    if !t.codec.contains("HEVC") {
        return f;
    }
    let keep_rpu = matches!(dovi(t), Some((5 | 8, _, _)));
    let size = hevc_len_size(t);
    let Some(nals) = hevc_nals(&f, size) else { return f };
    if !nals.iter().any(|(k, _)| *k == 63 || (*k == 62 && !keep_rpu)) {
        return f;
    }
    let mut out = Vec::with_capacity(f.len());
    for (k, unit) in nals {
        if k == 63 || (k == 62 && !keep_rpu) {
            continue;
        }
        out.extend_from_slice(&(unit.len() as u32).to_be_bytes()[4 - size..]);
        out.extend_from_slice(unit);
    }
    Bytes::from(out)
}
/// A HEVC header (hvcC) without the parameter sets (they are in the picture itself): with those of the first
/// keyframe added, which Apple's player needs there.
fn hvcc_with_sets(t: &Track, key: &[u8]) -> Option<Vec<u8>> {
    if !t.codec.contains("HEVC") || t.private.len() < 23 || t.private[22] != 0 {
        return None;
    }
    let nals = hevc_nals(key, hevc_len_size(t))?;
    let mut out = t.private[..22].to_vec();
    let kinds: Vec<u8> = [32u8, 33, 34].into_iter().filter(|k| nals.iter().any(|(n, _)| n == k)).collect();
    if kinds.len() < 3 {
        return None;
    }
    out.push(kinds.len() as u8);
    for k in kinds {
        let units: Vec<&[u8]> = nals.iter().filter(|(n, _)| *n == k).map(|(_, u)| *u).collect();
        out.push(0x80 | k);
        out.extend_from_slice(&(units.len() as u16).to_be_bytes());
        for u in units {
            out.extend_from_slice(&(u.len() as u16).to_be_bytes());
            out.extend_from_slice(u);
        }
    }
    Some(out)
}

fn video_codec(t: &Track) -> String {
    if let Some((profile, level)) = dovi_only(t) {
        return format!("dvh1.{profile:02}.{level:02}");
    }
    let p = &t.private;
    if t.codec.contains("AVC") {
        if p.len() >= 4 {
            return format!("avc1.{:02x}{:02x}{:02x}", p[1], p[2], p[3]);
        }
        return "avc1.640028".into();
    }
    // hvc1.<profile space><profile>.<compatibility, bits reversed>.<tier><level>.<constraints>
    if p.len() >= 13 {
        let space = ["", "A", "B", "C"][(p[1] >> 6) as usize];
        let tier = if p[1] & 0x20 != 0 { "H" } else { "L" };
        let profile = p[1] & 0x1F;
        let compat = u32::from_be_bytes([p[2], p[3], p[4], p[5]]).reverse_bits();
        let mut cons: Vec<u8> = p[6..12].to_vec();
        while cons.last() == Some(&0) {
            cons.pop();
        }
        let mut s = format!("hvc1.{space}{profile}.{compat:X}.{tier}{}", p[12]);
        for c in cons {
            s.push_str(&format!(".{c:X}"));
        }
        return s;
    }
    "hvc1.1.6.L120.90".into()
}

fn lang_tag(l: &str) -> String {
    let l = l.trim().to_lowercase();
    let two = match l.as_str() {
        "eng" => "en", "nor" | "nob" => "nb", "nno" => "nn", "swe" => "sv", "dan" => "da", "fin" => "fi", "ger" | "deu" => "de",
        "fre" | "fra" => "fr", "spa" => "es", "ita" => "it", "dut" | "nld" => "nl", "por" => "pt", "rus" => "ru", "jpn" => "ja",
        "kor" => "ko", "chi" | "zho" => "zh", "ara" => "ar", "pol" => "pl", "tur" => "tr", "hin" => "hi", "ice" | "isl" => "is",
        "ukr" => "uk", "cze" | "ces" => "cs", "gre" | "ell" => "el", "heb" => "he", "hun" => "hu", "tha" => "th", "vie" => "vi",
        "und" | "" => "und",
        _ => return l,
    };
    two.into()
}

/* ───────────── reading a file's head, its tracks and its index ───────────── */

const MIN_SEG_NS: i64 = 4_000_000_000; // segments of at least 4 s, from keyframe to keyframe

async fn probe(url: url::Url, ua: String, id: String) -> ApiResult<Media> {
    let (head, total) = fetch(&url, &ua, 0, 512 * 1024).await?;
    let top = children(&head);
    let Some((EBML, ebml, _)) = top.first().copied() else { return Err(ApiError::new(415, "Not a Matroska file")) };
    let doc = children(ebml).into_iter().find(|c| c.0 == DOCTYPE).map(|c| text(c.1)).unwrap_or_default();
    if doc != "matroska" && doc != "webm" {
        return Err(ApiError::new(415, "Not a Matroska file"));
    }
    // the Segment: its header, then its children, as far as the head goes
    let seg_pos = top.get(1).filter(|c| c.0 == SEGMENT).map(|c| c.2).ok_or_else(|| ApiError::new(415, "Not a Matroska file"))?;
    let (_, il) = read_id(&head[seg_pos..]).ok_or_else(|| ApiError::new(415, "Not a Matroska file"))?;
    let (_, sl) = read_size(&head[seg_pos + il..]).ok_or_else(|| ApiError::new(415, "Not a Matroska file"))?;
    let data_start = (seg_pos + il + sl) as u64;
    let mut seeks: HashMap<u32, u64> = HashMap::new();
    let mut info: Option<Vec<u8>> = None;
    let mut tracks_el: Option<Vec<u8>> = None;
    let mut cues_el: Option<Vec<u8>> = None;
    let mut first_cluster: Option<u64> = None;
    let mut p = data_start as usize;
    while p < head.len() {
        let Some((id, il)) = read_id(&head[p..]) else { break };
        let Some((size, sl)) = read_size(&head[p + il..]) else { break };
        let start = p + il + sl;
        if id == CLUSTER {
            first_cluster = Some(p as u64 - data_start);
            break;
        }
        let Some(size) = size else { break };
        let end = start + size as usize;
        if end > head.len() {
            break; // only partly here: fetched below where the seek head says it is
        }
        let d = &head[start..end];
        match id {
            SEEKHEAD => {
                for (_, s, _) in children(d).into_iter().filter(|c| c.0 == SEEK) {
                    let mut sid = 0;
                    let mut pos = None;
                    for (id, d, _) in children(s) {
                        match id {
                            SEEK_ID => sid = uint(d) as u32,
                            SEEK_POS => pos = Some(uint(d)),
                            _ => {}
                        }
                    }
                    if let Some(pos) = pos {
                        seeks.entry(sid).or_insert(pos);
                    }
                }
            }
            INFO => info = Some(d.to_vec()),
            TRACKS => tracks_el = Some(d.to_vec()),
            CUES => cues_el = Some(d.to_vec()),
            _ => {}
        }
        p = end;
    }
    if info.is_none() {
        if let Some(&pos) = seeks.get(&INFO) {
            info = Some(fetch_element(&url, &ua, data_start + pos).await?.1.to_vec());
        }
    }
    if tracks_el.is_none() {
        if let Some(&pos) = seeks.get(&TRACKS) {
            tracks_el = Some(fetch_element(&url, &ua, data_start + pos).await?.1.to_vec());
        }
    }
    if cues_el.is_none() {
        if let Some(&pos) = seeks.get(&CUES) {
            let (cid, d) = fetch_element(&url, &ua, data_start + pos).await?;
            if cid == CUES {
                cues_el = Some(d.to_vec());
            }
        }
    }
    if cues_el.is_none() {
        // no seek head entry: the index is often near the end of the file
        if let Some(total) = total {
            let tail_len = total.min(4 << 20);
            let (tail, _) = fetch(&url, &ua, total - tail_len, tail_len).await?;
            let mark = [0x1C, 0x53, 0xBB, 0x6B];
            if let Some(i) = tail.windows(4).rposition(|w| w == mark) {
                if let Some((CUES, d, _)) = children(&tail[i..]).first().copied() {
                    cues_el = Some(d.to_vec());
                }
            }
        }
    }

    let mut tick_ns = 1_000_000u64;
    let mut duration = 0f64;
    for (id, d, _) in children(info.as_deref().unwrap_or(&[])) {
        match id {
            TIMESCALE => tick_ns = uint(d).max(1),
            DURATION => duration = float(d),
            _ => {}
        }
    }
    let tracks: Vec<Track> = children(tracks_el.as_deref().ok_or_else(|| ApiError::new(415, "No tracks in this file"))?)
        .into_iter()
        .filter(|c| c.0 == TRACK_ENTRY)
        .map(|c| parse_track(c.1))
        .collect();
    let video = tracks
        .iter()
        .find(|t| t.kind == 1)
        .cloned()
        .ok_or_else(|| ApiError::new(415, "No picture in this file"))?;
    let vok = (video.codec == "V_MPEG4/ISO/AVC" || video.codec == "V_MPEGH/ISO/HEVC") && !video.private.is_empty() && !video.encrypted;
    if !vok {
        return Err(ApiError::new(415, format!("The picture is {}, which can't be played here", video.codec.trim_start_matches("V_"))));
    }

    // the index: the picture's keyframes, a segment every few seconds
    let cues = cues_el.ok_or_else(|| ApiError::new(415, "This file has no index of its keyframes, so it can't be converted for this player"))?;
    let mut points: Vec<Cut> = Vec::new();
    for (_, cp, _) in children(&cues).into_iter().filter(|c| c.0 == CUE_POINT) {
        let mut ts = None;
        let mut best: Option<(u64, u64)> = None; // (track, cluster position)
        for (id, d, _) in children(cp) {
            match id {
                CUE_TIME => ts = Some(uint(d) as i64),
                CUE_TRACK_POSITIONS => {
                    let mut tr = 0;
                    let mut pos = None;
                    for (id, d, _) in children(d) {
                        match id {
                            CUE_TRACK => tr = uint(d),
                            CUE_CLUSTER_POS => pos = Some(uint(d)),
                            _ => {}
                        }
                    }
                    if let Some(pos) = pos {
                        if best.is_none() || tr == video.num {
                            best = Some((tr, pos));
                        }
                    }
                }
                _ => {}
            }
        }
        if let (Some(ts), Some((tr, pos))) = (ts, best) {
            if tr == video.num {
                points.push(Cut { ts, pos });
            }
        }
    }
    points.sort_by_key(|c| c.ts);
    points.dedup_by_key(|c| c.ts);
    if points.is_empty() {
        return Err(ApiError::new(415, "This file has no index of its keyframes, so it can't be converted for this player"));
    }
    let duration_ns = if duration > 0.0 { (duration * tick_ns as f64) as u64 } else { 0 };
    let mut cuts: Vec<Cut> = Vec::new();
    for c in points {
        match cuts.last() {
            Some(l) if (c.ts - l.ts).saturating_mul(tick_ns as i64) < MIN_SEG_NS => {}
            _ => cuts.push(c),
        }
    }
    // a last segment that would be only a moment long joins the one before
    if cuts.len() > 1 && duration_ns > 0 && (duration_ns as i64 - cuts.last().unwrap().ts * tick_ns as i64) < 1_000_000_000 {
        cuts.pop();
    }

    // the sound tracks: the first frame of each, for what the MP4 needs to know (AC-3's and E-AC-3's headers) and
    // where its frames start
    let mut wanted: HashMap<u64, Track> = tracks.iter().filter(|t| t.kind == 2 && !t.encrypted).map(|t| (t.num, t.clone())).collect();
    wanted.insert(video.num, video.clone()); // its first keyframe: HEVC's parameter sets, when the header lacks them
    let mut first: HashMap<u64, (i64, Bytes)> = HashMap::new();
    let mut m = Media {
        id,
        url,
        ua,
        size: total.unwrap_or(0),
        data_start,
        tick_ns,
        duration_ns,
        video,
        audio: Vec::new(),
        left_out: Vec::new(),
        subs: tracks.iter().filter(|t| t.kind == 17 && !t.encrypted && sub_text(&t.codec).is_some()).cloned().collect(),
        reading: tokio::sync::Mutex::new(()),
        reads: Mutex::new(HashMap::new()),
        log: Mutex::new(VecDeque::new()),
        playlists: AtomicUsize::new(0),
        cuts,
        shift_ns: 0,
    };
    if !wanted.is_empty() {
        let start = first_cluster.unwrap_or(m.cuts[0].pos);
        let mut blocks = Blocks::open(&m, start, Some(start + (8 << 20))).await?;
        while first.len() < wanted.len() && blocks.read < 8 << 20 {
            let Some(b) = blocks.next(&wanted).await? else { break };
            if let Some(f) = b.frames.first() {
                if b.track != m.video.num || b.key {
                    first.entry(b.track).or_insert((b.ts, f.clone()));
                }
            }
        }
    }
    if let Some((_, key)) = first.get(&m.video.num) {
        if let Some(full) = hvcc_with_sets(&m.video, key) {
            m.video.private = full;
        }
    }
    let mut names: HashMap<String, usize> = HashMap::new();
    for t in tracks.iter().filter(|t| t.kind == 2) {
        let frame = first.get(&t.num);
        let origin_ns = frame.map(|f| f.0 * tick_ns as i64).unwrap_or(0) - t.codec_delay_ns.min(1 << 30) as i64;
        let rate = t.rate.round() as u32;
        let made = if t.encrypted {
            None
        } else {
            match t.codec.as_str() {
                c if c.starts_with("A_AAC") => {
                    let asc = aac_asc(t);
                    let aot = asc.first().map(|b| b >> 3).unwrap_or(2);
                    Some((Sound::Aac { asc, aot: if aot == 0 { 2 } else { aot } }, rate, 1024))
                }
                "A_AC3" => frame.and_then(|f| ac3_info(&f.1)).map(|(dac3, r)| (Sound::Ac3 { dac3 }, r, 1536)),
                "A_EAC3" => frame.and_then(|f| eac3_info(&f.1)).map(|(dec3, r, n)| (Sound::Eac3 { dec3 }, r, n)),
                "A_MPEG/L3" => frame.and_then(|f| mp3_info(&f.1)).map(|(mpeg1, r)| (Sound::Mp3 { mpeg1 }, r, if mpeg1 { 1152 } else { 576 })),
                _ => None,
            }
        };
        match made {
            Some((sound, rate, frame)) => {
                let mut t = t.clone();
                // a name for the sound button: its own, else its language; the same name twice gets a number
                let base = if t.name.trim().is_empty() { t.lang.clone() } else { t.name.trim().to_string() };
                let n = names.entry(base.clone()).or_insert(0);
                *n += 1;
                t.name = if *n > 1 { format!("{base} ({n})") } else { base };
                m.audio.push(Audio { t, sound, rate: rate.max(1), frame, origin_ns });
            }
            None => m.left_out.push(json!({ "track": t.num, "codec": t.codec.trim_start_matches("A_"), "lang": t.lang, "name": t.name })),
        }
    }
    let earliest = m.audio.iter().map(|a| a.origin_ns).chain([m.ticks_ns(m.cuts[0].ts)]).min().unwrap_or(0);
    m.shift_ns = (-earliest).max(0);
    Ok(m)
}

/* ───────────── a segment: the frames from one keyframe to the next ───────────── */

#[derive(Clone)]
struct Frame {
    ts: i64, // ticks
    key: bool,
    data: Bytes,
}

struct SegData {
    video: Vec<Frame>,
    audio: HashMap<u64, Vec<Frame>>,
    subs: Cues,
}
impl SegData {
    fn bytes(&self) -> usize {
        self.video.iter().chain(self.audio.values().flatten()).map(|f| f.data.len()).sum()
    }
}
/// subtitle track → (start ns, end ns, text) of the lines that start in a segment
type Cues = HashMap<u64, Vec<(i64, i64, String)>>;

async fn read_segment(m: &Media, i: usize) -> ApiResult<SegData> {
    let waited = std::time::Instant::now();
    let _one_at_a_time = m.reading.lock().await;
    let began = std::time::Instant::now();
    if began.duration_since(waited).as_millis() > 300 {
        m.note(format!("part {i}: waited {:.1}s for another read", began.duration_since(waited).as_secs_f64()));
    }
    let start = m.cuts[i].ts;
    let end = m.cuts.get(i + 1).map(|c| c.ts);
    // the first segment has the sound from its very start, also what comes just before the picture
    let audio_start = if i == 0 { i64::MIN } else { start };
    let mut tracks: HashMap<u64, Track> = m.audio.iter().map(|a| (a.t.num, a.t.clone())).collect();
    tracks.insert(m.video.num, m.video.clone());
    for t in &m.subs {
        tracks.insert(t.num, t.clone());
    }
    // up to the cluster after the next segment's first: the sound just after its keyframe is in there too
    let mut blocks = Blocks::open(m, m.cuts[i].pos, m.cuts.get(i + 2).map(|c| c.pos)).await?;
    let mut seg = SegData { video: Vec::new(), audio: m.audio.iter().map(|a| (a.t.num, Vec::new())).collect(), subs: HashMap::new() };
    let mut started = false;
    let mut video_done = false;
    let mut audio_done: HashMap<u64, bool> = m.audio.iter().map(|a| (a.t.num, false)).collect();
    let mut done_at = 0u64;
    while let Some(b) = blocks.next(&tracks).await? {
        if b.track == m.video.num {
            if !started {
                if b.key && b.ts >= start {
                    started = true;
                } else {
                    continue;
                }
            } else if b.key && end.is_some_and(|e| b.ts >= e) {
                video_done = true;
                done_at = blocks.read;
            }
            if !video_done {
                for f in b.frames {
                    seg.video.push(Frame { ts: b.ts, key: b.key, data: strip_nals(&m.video, f) });
                }
            }
        } else if let Some(t) = m.subs.iter().find(|t| t.num == b.track) {
            if b.ts >= audio_start && end.is_none_or(|e| b.ts < e) {
                let start_ns = m.ticks_ns(b.ts);
                let dur_ns = b.dur.map(|d| m.ticks_ns(d)).filter(|&d| d > 0).unwrap_or(4_000_000_000);
                for f in &b.frames {
                    if let Some(text) = sub_text(&t.codec).and_then(|kind| cue_text(kind, f)) {
                        seg.subs.entry(t.num).or_default().push((start_ns, start_ns + dur_ns, text));
                    }
                }
            }
        } else if let Some(list) = seg.audio.get_mut(&b.track) {
            let a = m.audio.iter().find(|a| a.t.num == b.track).unwrap();
            // laced frames: each a frame later than the one before
            let step = (a.frame as i64 * 1_000_000_000 / a.rate as i64) / m.tick_ns.max(1) as i64;
            for (k, f) in b.frames.into_iter().enumerate() {
                let ts = b.ts + k as i64 * step;
                if ts < audio_start {
                    continue;
                }
                if end.is_some_and(|e| ts >= e) {
                    audio_done.insert(b.track, true);
                    continue;
                }
                list.push(Frame { ts, key: true, data: f });
            }
        }
        if video_done && (audio_done.values().all(|d| *d) || blocks.read > done_at + (16 << 20)) {
            break;
        }
    }
    let secs = began.elapsed().as_secs_f64();
    let mb = blocks.read as f64 / 1048576.0;
    if seg.video.is_empty() {
        m.note(format!("part {i}: NO PICTURE after {mb:.1} MB in {secs:.1}s"));
        return Err(ApiError::new(502, "This part of the file could not be read"));
    }
    m.note(format!(
        "part {i}: {:.1}s of film, {mb:.1} MB in {secs:.1}s ({:.1} MB/s; the film needs {:.1})",
        (m.seg_end_ns(i) - m.seg_start_ns(i)) as f64 / 1e9,
        mb / secs.max(0.001),
        mb / ((m.seg_end_ns(i) - m.seg_start_ns(i)) as f64 / 1e9).max(0.1)
    ));
    Ok(seg)
}

/* ───────────── subtitles ───────────── */

#[derive(Clone, Copy, PartialEq, Debug)]
enum SubKind {
    Plain, // SRT (S_TEXT/UTF8), WebVTT: the line itself, maybe with <i> and <b>
    Ass,   // ASS / SSA: "ReadOrder, Layer, Style, Name, MarginL, MarginR, MarginV, Effect, Text"
}
fn sub_text(codec: &str) -> Option<SubKind> {
    match codec {
        "S_TEXT/UTF8" | "S_TEXT/ASCII" | "S_TEXT/WEBVTT" | "D_WEBVTT/SUBTITLES" => Some(SubKind::Plain),
        "S_TEXT/ASS" | "S_TEXT/SSA" | "S_ASS" | "S_SSA" => Some(SubKind::Ass),
        _ => None,
    }
}
/// A line as WebVTT cue text: ASS's styling codes taken out, no blank lines (they end a cue).
fn cue_text(kind: SubKind, data: &[u8]) -> Option<String> {
    let s = String::from_utf8_lossy(data);
    let s = match kind {
        SubKind::Plain => s.into_owned(),
        SubKind::Ass => {
            let text = s.splitn(9, ',').nth(8)?;
            let mut out = String::new();
            let mut in_tag = false;
            for ch in text.chars() {
                match ch {
                    '{' => in_tag = true,
                    '}' if in_tag => in_tag = false,
                    _ if !in_tag => out.push(ch),
                    _ => {}
                }
            }
            out.replace("\\N", "\n").replace("\\n", "\n").replace("\\h", " ")
        }
    };
    // SRT in Matroska sometimes keeps ASS-style position codes ({\an8}); and "-->" would read as a new cue
    let mut clean = String::new();
    let mut in_tag = false;
    for ch in s.replace('\r', "").replace("-->", "->").chars() {
        match ch {
            '{' => in_tag = true,
            '}' if in_tag => in_tag = false,
            _ if !in_tag => clean.push(ch),
            _ => {}
        }
    }
    let lines: Vec<&str> = clean.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
    (!lines.is_empty()).then(|| lines.join("\n"))
}
fn vtt_time(ns: i64) -> String {
    let ms = ns.max(0) / 1_000_000;
    format!("{:02}:{:02}:{:02}.{:03}", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
}

/* ───────────── MP4 ───────────── */

struct W(Vec<u8>);
impl W {
    fn u8(&mut self, v: u8) -> &mut Self {
        self.0.push(v);
        self
    }
    fn u16(&mut self, v: u16) -> &mut Self {
        self.0.extend_from_slice(&v.to_be_bytes());
        self
    }
    fn u24(&mut self, v: u32) -> &mut Self {
        self.0.extend_from_slice(&v.to_be_bytes()[1..]);
        self
    }
    fn u32(&mut self, v: u32) -> &mut Self {
        self.0.extend_from_slice(&v.to_be_bytes());
        self
    }
    fn u64(&mut self, v: u64) -> &mut Self {
        self.0.extend_from_slice(&v.to_be_bytes());
        self
    }
    fn bytes(&mut self, v: &[u8]) -> &mut Self {
        self.0.extend_from_slice(v);
        self
    }
    fn zeros(&mut self, n: usize) -> &mut Self {
        self.0.resize(self.0.len() + n, 0);
        self
    }
    fn boxed(&mut self, kind: &[u8; 4], f: impl FnOnce(&mut W)) -> &mut Self {
        let at = self.0.len();
        self.u32(0).bytes(kind);
        f(self);
        let size = (self.0.len() - at) as u32;
        self.0[at..at + 4].copy_from_slice(&size.to_be_bytes());
        self
    }
    fn full(&mut self, kind: &[u8; 4], version: u8, flags: u32, f: impl FnOnce(&mut W)) -> &mut Self {
        self.boxed(kind, |w| {
            w.u8(version).u24(flags);
            f(w);
        })
    }
}

const MATRIX: [u32; 9] = [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x4000_0000];
const VIDEO_TIMESCALE: u32 = 90_000;

fn mdhd_lang(l: &str) -> u16 {
    let l: Vec<u8> = l.bytes().filter(|c| c.is_ascii_lowercase()).collect();
    if l.len() != 3 {
        return 0x55C4; // "und"
    }
    l.iter().fold(0u16, |v, &c| (v << 5) | (c - 0x60) as u16)
}

fn init_segment(timescale: u32, lang: &str, video: bool, entry: impl FnOnce(&mut W), width: u32, height: u32) -> Vec<u8> {
    let mut w = W(Vec::new());
    w.boxed(b"ftyp", |w| {
        w.bytes(b"iso6").u32(0).bytes(b"iso6").bytes(b"mp41").bytes(b"cmfc");
    });
    w.boxed(b"moov", |w| {
        w.full(b"mvhd", 0, 0, |w| {
            w.u32(0).u32(0).u32(1000).u32(0).u32(0x0001_0000).u16(0x0100).zeros(10);
            for m in MATRIX {
                w.u32(m);
            }
            w.zeros(24).u32(2);
        });
        w.boxed(b"trak", |w| {
            w.full(b"tkhd", 0, 3, |w| {
                w.u32(0).u32(0).u32(1).u32(0).u32(0).zeros(8).u16(0).u16(0).u16(if video { 0 } else { 0x0100 }).u16(0);
                for m in MATRIX {
                    w.u32(m);
                }
                w.u32(width << 16).u32(height << 16);
            });
            w.boxed(b"mdia", |w| {
                w.full(b"mdhd", 0, 0, |w| {
                    w.u32(0).u32(0).u32(timescale).u32(0).u16(mdhd_lang(lang)).u16(0);
                });
                w.full(b"hdlr", 0, 0, |w| {
                    w.u32(0).bytes(if video { b"vide" } else { b"soun" }).zeros(12).bytes(if video { b"Video\0" } else { b"Sound\0" });
                });
                w.boxed(b"minf", |w| {
                    if video {
                        w.full(b"vmhd", 0, 1, |w| {
                            w.zeros(8);
                        });
                    } else {
                        w.full(b"smhd", 0, 0, |w| {
                            w.zeros(4);
                        });
                    }
                    w.boxed(b"dinf", |w| {
                        w.full(b"dref", 0, 0, |w| {
                            w.u32(1).full(b"url ", 0, 1, |_| {});
                        });
                    });
                    w.boxed(b"stbl", |w| {
                        w.full(b"stsd", 0, 0, |w| {
                            w.u32(1);
                            entry(w);
                        });
                        w.full(b"stts", 0, 0, |w| {
                            w.u32(0);
                        });
                        w.full(b"stsc", 0, 0, |w| {
                            w.u32(0);
                        });
                        w.full(b"stsz", 0, 0, |w| {
                            w.u32(0).u32(0);
                        });
                        w.full(b"stco", 0, 0, |w| {
                            w.u32(0);
                        });
                    });
                });
            });
        });
        w.boxed(b"mvex", |w| {
            w.full(b"trex", 0, 0, |w| {
                w.u32(1).u32(1).u32(0).u32(0).u32(0);
            });
        });
    });
    w.0
}

fn init_video(t: &Track) -> Vec<u8> {
    let hevc = t.codec.contains("HEVC");
    let (wd, ht) = (t.width, t.height);
    let dv = if hevc { dovi(t).filter(|d| d.0 == 5 || d.0 == 8) } else { None };
    init_segment(
        VIDEO_TIMESCALE,
        "und",
        true,
        |w| {
            let entry = if !hevc { b"avc1" } else if dovi_only(t).is_some() { b"dvh1" } else { b"hvc1" };
            w.boxed(entry, |w| {
                w.zeros(6).u16(1).zeros(16).u16(wd as u16).u16(ht as u16).u32(0x0048_0000).u32(0x0048_0000).u32(0).u16(1).zeros(32).u16(0x0018).u16(0xFFFF);
                w.boxed(if hevc { b"hvcC" } else { b"avcC" }, |w| {
                    w.bytes(&t.private);
                });
                if let Some((profile, _, _)) = dv {
                    // the record as the file has it, in the box named for its profile (dvvC from 8 up)
                    let mut rec = t.dovi.clone();
                    rec.resize(24, 0);
                    w.boxed(if profile > 7 { b"dvvC" } else { b"dvcC" }, |w| {
                        w.bytes(&rec);
                    });
                }
            });
        },
        wd,
        ht,
    )
}

fn esds(w: &mut W, object: u8, asc: &[u8]) {
    // descriptors with one-byte lengths: they are small
    let dsi_len = if asc.is_empty() { 0 } else { 2 + asc.len() };
    let dcd_len = 13 + dsi_len;
    let es_len = 3 + 2 + dcd_len + 3;
    w.full(b"esds", 0, 0, |w| {
        w.u8(0x03).u8(es_len as u8).u16(1).u8(0);
        w.u8(0x04).u8(dcd_len as u8).u8(object).u8(0x15).u24(0).u32(0).u32(0);
        if !asc.is_empty() {
            w.u8(0x05).u8(asc.len() as u8).bytes(asc);
        }
        w.u8(0x06).u8(1).u8(0x02);
    });
}

fn init_audio(a: &Audio) -> Vec<u8> {
    let channels = a.t.channels.clamp(1, 8) as u16;
    let rate = a.rate;
    init_segment(
        a.rate,
        &a.t.lang,
        false,
        |w| {
            let kind: &[u8; 4] = match a.sound {
                Sound::Aac { .. } | Sound::Mp3 { .. } => b"mp4a",
                Sound::Ac3 { .. } => b"ac-3",
                Sound::Eac3 { .. } => b"ec-3",
            };
            w.boxed(kind, |w| {
                let ch = match a.sound {
                    Sound::Ac3 { .. } | Sound::Eac3 { .. } => 2,
                    _ => channels,
                };
                w.zeros(6).u16(1).zeros(8).u16(ch).u16(16).u16(0).u16(0).u32(if rate < 65536 { rate << 16 } else { 0 });
                match &a.sound {
                    Sound::Aac { asc, .. } => esds(w, 0x40, asc),
                    Sound::Mp3 { mpeg1 } => esds(w, if *mpeg1 { 0x6B } else { 0x69 }, &[]),
                    Sound::Ac3 { dac3 } => {
                        w.boxed(b"dac3", |w| {
                            w.bytes(dac3);
                        });
                    }
                    Sound::Eac3 { dec3 } => {
                        w.boxed(b"dec3", |w| {
                            w.bytes(dec3);
                        });
                    }
                }
            });
        },
        0,
        0,
    )
}

/// (duration, size, flags, composition offset) of each sample, then the samples: a moof and an mdat.
fn fragment(seq: u32, decode_time: u64, samples: &[(u32, u32, u32, i32)], data: &[&Bytes], video: bool) -> Vec<u8> {
    let mut w = W(Vec::new());
    let trun_flags: u32 = if video { 0x0001 | 0x0100 | 0x0200 | 0x0400 | 0x0800 } else { 0x0001 | 0x0100 | 0x0200 };
    let mut offset_at = 0;
    w.boxed(b"moof", |w| {
        w.full(b"mfhd", 0, 0, |w| {
            w.u32(seq);
        });
        w.boxed(b"traf", |w| {
            w.full(b"tfhd", 0, 0x02_0000, |w| {
                w.u32(1);
            });
            w.full(b"tfdt", 1, 0, |w| {
                w.u64(decode_time);
            });
            w.full(b"trun", 1, trun_flags, |w| {
                w.u32(samples.len() as u32);
                offset_at = w.0.len();
                w.u32(0);
                for &(dur, size, flags, cto) in samples {
                    w.u32(dur).u32(size);
                    if video {
                        w.u32(flags).u32(cto as u32);
                    }
                }
            });
        });
    });
    let moof_len = w.0.len();
    let data_offset = (moof_len + 8) as u32;
    w.0[offset_at..offset_at + 4].copy_from_slice(&data_offset.to_be_bytes());
    let total: usize = data.iter().map(|d| d.len()).sum();
    w.u32((total + 8) as u32).bytes(b"mdat");
    for d in data {
        w.bytes(d);
    }
    w.0
}

fn to_scale(ns: i64, scale: u32) -> i64 {
    ((ns as i128 * scale as i128 + 500_000_000) / 1_000_000_000) as i64
}

fn video_fragment(m: &Media, i: usize, seg: &SegData) -> Vec<u8> {
    // Matroska has each frame's presentation time; MP4 wants decode times too: in decode order, the presentation
    // times sorted (the B-frames' reordering undone), and each frame's offset from that.
    let pts: Vec<i64> = seg.video.iter().map(|f| to_scale(m.ticks_ns(f.ts) + m.shift_ns, VIDEO_TIMESCALE)).collect();
    let mut dts = pts.clone();
    dts.sort();
    for k in 1..dts.len() {
        if dts[k] <= dts[k - 1] {
            dts[k] = dts[k - 1] + 1;
        }
    }
    let next = to_scale(m.seg_end_ns(i) + m.shift_ns, VIDEO_TIMESCALE);
    let fallback = if m.video.default_dur_ns > 0 { to_scale(m.video.default_dur_ns as i64, VIDEO_TIMESCALE) } else { 3754 };
    let mut samples = Vec::with_capacity(pts.len());
    for k in 0..pts.len() {
        let dur = if k + 1 < dts.len() { dts[k + 1] - dts[k] } else if next > dts[k] { (next - dts[k]).min(fallback * 4).max(1) } else { fallback };
        let key = seg.video[k].key;
        let flags = if key { 0x0200_0000 } else { 0x0101_0000 };
        samples.push((dur.max(1) as u32, seg.video[k].data.len() as u32, flags, (pts[k] - dts[k]) as i32));
    }
    let data: Vec<&Bytes> = seg.video.iter().map(|f| &f.data).collect();
    fragment(i as u32 + 1, dts.first().copied().unwrap_or(0).max(0) as u64, &samples, &data, true)
}

fn audio_fragment(m: &Media, a: &Audio, i: usize, seg: &SegData) -> Vec<u8> {
    let frames = seg.audio.get(&a.t.num).map(|v| v.as_slice()).unwrap_or(&[]);
    let f = a.frame as i64;
    // on the frame grid from the track's first frame: frame after frame, without gaps or overlaps between segments
    let grid = |ns: i64| -> i64 {
        let s = to_scale(ns - a.t.codec_delay_ns as i64 - a.origin_ns, a.rate);
        ((s as f64 / f as f64).round() as i64).max(0) * f + to_scale(a.origin_ns + m.shift_ns, a.rate)
    };
    if frames.is_empty() {
        // no sound in this stretch: an empty fragment where it would be
        return fragment(i as u32 + 1, grid(m.seg_start_ns(i)).max(0) as u64, &[], &[], false);
    }
    let starts: Vec<i64> = frames.iter().map(|fr| grid(m.ticks_ns(fr.ts))).collect();
    let mut samples = Vec::with_capacity(frames.len());
    for k in 0..frames.len() {
        // a gap in the sound (a pause in the track) stays a gap
        let dur = if k + 1 < starts.len() && starts[k + 1] - starts[k] > f { starts[k + 1] - starts[k] } else { f };
        samples.push((dur as u32, frames[k].data.len() as u32, 0, 0));
    }
    let data: Vec<&Bytes> = frames.iter().map(|fr| &fr.data).collect();
    fragment(i as u32 + 1, starts[0].max(0) as u64, &samples, &data, false)
}

/* ───────────── playlists ───────────── */

/// `want`: the sound track to start with (the player's pick), else the file's default.
/// `simple`, for a player that turned the full one down: 1 leaves out the HDR label, the channel count and the Dolby
/// Vision hint; 2 the sound too (picture only); 3 also the codecs and size (the player finds them itself)
fn master(m: &Media, want: Option<u64>, simple: u8) -> String {
    let mut s = String::from("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n");
    let dur = (m.duration_ns as f64 / 1e9).max(1.0);
    let bandwidth = if m.size > 0 { (m.size as f64 * 8.0 / dur) as u64 } else { 8_000_000 };
    let mut codecs = vec![video_codec(&m.video)];
    let default = want.and_then(|n| m.audio.iter().position(|a| a.t.num == n)).or_else(|| m.audio.iter().position(|a| a.t.default)).unwrap_or(0);
    let audios: &[Audio] = if simple >= 2 { &[] } else { &m.audio };
    for (k, a) in audios.iter().enumerate() {
        let c = sound_codec(a);
        if !codecs.contains(&c) {
            codecs.push(c);
        }
        let yes = if k == default { "YES" } else { "NO" };
        let channels = if simple >= 1 { String::new() } else { format!(",CHANNELS=\"{}\"", a.t.channels.max(1)) };
        s.push_str(&format!(
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"{}\",LANGUAGE=\"{}\",DEFAULT={yes},AUTOSELECT={yes}{channels},URI=\"{}/a{}.m3u8\"\n",
            a.t.name.replace('"', "'"),
            lang_tag(&a.t.lang),
            m.id,
            a.t.num
        ));
    }
    let audio = if audios.is_empty() { String::new() } else { ",AUDIO=\"a\"".into() };
    let res = if m.video.width > 0 && simple < 3 { format!(",RESOLUTION={}x{}", m.video.width, m.video.height) } else { String::new() };
    let range = video_range(&m.video).filter(|_| simple == 0).map(|r| format!(",VIDEO-RANGE={r}")).unwrap_or_default();
    // Dolby Vision profile 8: HEVC for any player, Dolby Vision for one that has it
    let supplemental = match dovi(&m.video) {
        Some((8, level, compat @ (1 | 4))) if m.video.codec.contains("HEVC") && simple == 0 => format!(",SUPPLEMENTAL-CODECS=\"dvh1.08.{level:02}/{}\"", if compat == 4 { "db4h" } else { "db1p" }),
        _ => String::new(),
    };
    let codecs = if simple >= 3 { String::new() } else { format!(",CODECS=\"{}\"", codecs.join(",")) };
    s.push_str(&format!("#EXT-X-STREAM-INF:BANDWIDTH={bandwidth}{codecs}{supplemental}{res}{range}{audio}\n{}/v.m3u8\n", m.id));
    s
}

fn media_playlist(m: &Media, track: Option<u64>) -> String {
    let durs: Vec<f64> = (0..m.cuts.len()).map(|i| (m.seg_end_ns(i) - m.seg_start_ns(i)) as f64 / 1e9).collect();
    let target = durs.iter().cloned().fold(1.0, f64::max).ceil() as u64;
    let (init, seg) = match track {
        None => ("v.mp4".to_string(), "v".to_string()),
        Some(n) => (format!("a{n}.mp4"), format!("a{n}_")),
    };
    let mut s = format!("#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:{target}\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-INDEPENDENT-SEGMENTS\n#EXT-X-MAP:URI=\"{init}\"\n");
    for (i, d) in durs.iter().enumerate() {
        s.push_str(&format!("#EXTINF:{d:.3},\n{seg}{i}.m4s\n"));
    }
    s.push_str("#EXT-X-ENDLIST\n");
    s
}

/* ───────────── what the page asks for ───────────── */

/// The files being played (the latest few), and the segments read last, so that the picture's and a sound
/// track's request for the same segment read it from the provider once.
static MEDIA: LazyLock<Mutex<VecDeque<(String, Arc<tokio::sync::OnceCell<Arc<Media>>>)>>> = LazyLock::new(|| Mutex::new(VecDeque::new()));
type SegCell = Arc<tokio::sync::OnceCell<Arc<SegData>>>;
/// The sound of the last segments read (small: no picture), for the sound playlists
static SOUND: LazyLock<Mutex<VecDeque<(String, usize, Arc<SegData>)>>> = LazyLock::new(|| Mutex::new(VecDeque::new()));
/// The subtitle lines of every segment read so far, of the last few files: kept longer than the segments themselves,
/// so the page asking for them seldom costs a read of its own.
static SUB_LINES: LazyLock<Mutex<VecDeque<(String, HashMap<usize, Arc<Cues>>)>>> = LazyLock::new(|| Mutex::new(VecDeque::new()));
fn cached_cues(id: &str, i: usize) -> Option<Arc<Cues>> {
    SUB_LINES.lock().unwrap().iter().find(|(k, _)| k == id).and_then(|(_, m)| m.get(&i).cloned())
}
static SEGS: LazyLock<Mutex<VecDeque<(String, usize, SegCell)>>> = LazyLock::new(|| Mutex::new(VecDeque::new()));
/// What was found out about a file (url + ua → id), to find it again by its id alone.
static SOURCES: LazyLock<Mutex<HashMap<String, (url::Url, String)>>> = LazyLock::new(|| Mutex::new(HashMap::new()));

fn media_id(url: &str, ua: &str) -> String {
    // FNV-1a: an id that stays the same for the same file
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for b in url.bytes().chain([0u8]).chain(ua.bytes()) {
        h ^= b as u64;
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{h:016x}")
}

async fn media(id: &str) -> ApiResult<Arc<Media>> {
    let cell = {
        let mut list = MEDIA.lock().unwrap();
        match list.iter().find(|(k, _)| k == id) {
            Some((_, c)) => c.clone(),
            None => {
                let c = Arc::new(tokio::sync::OnceCell::new());
                list.push_back((id.to_string(), c.clone()));
                while list.len() > 6 {
                    list.pop_front();
                }
                c
            }
        }
    };
    let (url, ua) = SOURCES.lock().unwrap().get(id).cloned().ok_or_else(|| ApiError::new(404, "Not found"))?;
    let m = cell.get_or_try_init(|| async { probe(url, ua, id.to_string()).await.map(Arc::new) }).await?;
    Ok(m.clone())
}

async fn segment(m: &Arc<Media>, i: usize) -> ApiResult<Arc<SegData>> {
    let cell = {
        let mut list = SEGS.lock().unwrap();
        match list.iter().find(|(k, n, _)| k == &m.id && *n == i) {
            Some((_, _, c)) => c.clone(),
            None => {
                let c: SegCell = Arc::new(tokio::sync::OnceCell::new());
                list.push_back((m.id.clone(), i, c.clone()));
                // the last 8, and no more than 128 MB of them besides the newest two (the one playing and the one read
                // ahead): a 4K film's segment can be 100 MB, and an iPhone app that takes too much memory is closed. The
                // sound is kept apart (SOUND), so a sound request after its picture's segment went needn't read it again.
                let bytes = |l: &VecDeque<(String, usize, SegCell)>| l.iter().filter_map(|(_, _, c)| c.get()).map(|s| s.bytes()).sum::<usize>();
                while list.len() > 8 || (list.len() > 2 && bytes(&list) > 128 << 20) {
                    list.pop_front();
                }
                c
            }
        }
    };
    // Read in a task of its own: a player that gives up waiting and asks again finds the read going on, not started over.
    let (m2, c2) = (m.clone(), cell.clone());
    let task = tokio::spawn(async move {
        let r = c2.get_or_try_init(|| async { read_segment(&m2, i).await.map(Arc::new) }).await.cloned();
        m2.reads.lock().unwrap().remove(&i);
        r
    });
    if cell.get().is_none() {
        m.reads.lock().unwrap().insert(i, task.abort_handle());
    }
    let s = match task.await.map_err(|_| ApiError::new(503, "Reading this part of the file stopped")).and_then(|r| r) {
        Ok(s) => s,
        Err(e) => {
            m.note(format!("part {i}: {} ({})", e.message, e.status));
            return Err(e);
        }
    };
    {
        let mut list = SOUND.lock().unwrap();
        if !list.iter().any(|(k, n, _)| k == &m.id && *n == i) {
            list.push_back((m.id.clone(), i, Arc::new(SegData { video: Vec::new(), audio: s.audio.clone(), subs: HashMap::new() })));
            while list.len() > 64 {
                list.pop_front();
            }
        }
    }
    if !m.subs.is_empty() && cached_cues(&m.id, i).is_none() {
        let mut list = SUB_LINES.lock().unwrap();
        if !list.iter().any(|(k, _)| k == &m.id) {
            list.push_back((m.id.clone(), HashMap::new()));
            while list.len() > 3 {
                list.pop_front();
            }
        }
        if let Some((_, map)) = list.iter_mut().find(|(k, _)| k == &m.id) {
            map.insert(i, Arc::new(s.subs.clone()));
        }
    }
    Ok(s)
}
/// The sound of a segment: kept from when it was read, else read now
async fn sound(m: &Arc<Media>, i: usize) -> ApiResult<Arc<SegData>> {
    let kept = SOUND.lock().unwrap().iter().find(|(k, n, _)| k == &m.id && *n == i).map(|(_, _, s)| s.clone());
    match kept {
        Some(s) => Ok(s),
        None => segment(m, i).await,
    }
}

/// A segment, or the part of it asked for (Apple's player can ask for bytes of what it fetches).
fn mp4(body: Vec<u8>, range: Option<&str>) -> Resp {
    let size = body.len() as u64;
    let part = range.and_then(|r| r.strip_prefix("bytes=")).filter(|r| !r.contains(',')).and_then(|r| r.split_once('-')).and_then(|(a, b)| {
        let (a, b) = (a.trim(), b.trim());
        let (start, end) = if a.is_empty() { (size.saturating_sub(b.parse().ok()?), size.saturating_sub(1)) } else { (a.parse().ok()?, if b.is_empty() { size.saturating_sub(1) } else { b.parse::<u64>().ok()?.min(size.saturating_sub(1)) }) };
        Some((start, end))
    });
    match part {
        None => send(200, body, &[("content-type", "video/mp4"), ("accept-ranges", "bytes")]),
        Some((start, end)) if start > end || start >= size => send(416, "", &[("content-range", &format!("bytes */{size}"))]),
        Some((start, end)) => send(
            206,
            body[start as usize..=end as usize].to_vec(),
            &[("content-type", "video/mp4"), ("accept-ranges", "bytes"), ("content-range", &format!("bytes {start}-{end}/{size}"))],
        ),
    }
}
fn m3u8(body: String) -> Resp {
    send(200, body, &[("content-type", "application/vnd.apple.mpegurl")])
}

fn info_json(m: &Media) -> Value {
    json!({
        "id": m.id,
        "duration": m.duration_ns as f64 / 1e9,
        "video": { "codec": video_codec(&m.video), "width": m.video.width, "height": m.video.height },
        "audio": m.audio.iter().map(|a| json!({ "track": a.t.num, "codec": sound_codec(a), "lang": a.t.lang, "name": a.t.name, "default": a.t.default, "channels": a.t.channels })).collect::<Vec<_>>(),
        "leftOut": m.left_out,
        "subs": m.subs.iter().map(|t| json!({ "track": t.num, "lang": t.lang, "name": t.name, "forced": t.forced, "sdh": t.sdh || t.name.to_lowercase().contains("sdh"), "default": t.default })).collect::<Vec<_>>(),
    })
}

/// Every request to the repackaging, answered or not, for the report of a film that keeps buffering: each is listed
/// as soon as it comes in ("waiting"), so one that never gets an answer shows too
static REQUESTS: LazyLock<Mutex<VecDeque<(u64, String)>>> = LazyLock::new(|| Mutex::new(VecDeque::new()));
static REQUEST_NO: AtomicUsize = AtomicUsize::new(0);
static SINCE: LazyLock<std::time::Instant> = LazyLock::new(std::time::Instant::now);

pub async fn logged(path: &str, q: &Query, range: Option<&str>, head: bool, agent: &str) -> ApiResult<Resp> {
    let t = std::time::Instant::now();
    let file = path.trim_start_matches("/api/remux/");
    let file = file.split_once('/').map(|(_, f)| f).unwrap_or(file);
    let listed = file != "log" && !file.ends_with(".vtt");
    let no = REQUEST_NO.fetch_add(1, Ordering::Relaxed) as u64;
    // the player's name, short: "AppleCoreMedia/1.0.0.23A…" or the browser's
    let who = agent.split_whitespace().next().unwrap_or("-").chars().take(28).collect::<String>();
    let what = format!(
        "{:6.1}s {}{file}{}",
        SINCE.elapsed().as_secs_f64(),
        if head { "HEAD " } else { "" },
        range.map(|r| format!(" [{r}]")).unwrap_or_default()
    );
    if listed {
        let mut l = REQUESTS.lock().unwrap();
        l.push_back((no, format!("{what} -> waiting · {who}")));
        while l.len() > 40 {
            l.pop_front();
        }
    }
    let r = handle(path, q, range).await;
    if listed {
        let (status, size) = match &r {
            Ok(resp) => (resp.status().as_u16(), hyper::body::Body::size_hint(resp.body()).exact().map(|n| format!("{n} bytes")).unwrap_or_default()),
            Err(e) => (e.status, e.message.clone()),
        };
        let mut l = REQUESTS.lock().unwrap();
        if let Some(e) = l.iter_mut().find(|e| e.0 == no) {
            e.1 = format!("{what} -> {status} {size} in {} ms · {who}", t.elapsed().as_millis());
        }
    }
    r
}

pub async fn handle(path: &str, q: &Query, range: Option<&str>) -> ApiResult<Resp> {
    LazyLock::force(&SINCE);
    let rest = path.trim_start_matches("/api/remux/");
    if rest == "master.m3u8" || rest == "info" {
        let u = check_url(q.get("url"))?;
        let ua = q.get("ua").unwrap_or("").to_string();
        let id = media_id(u.as_str(), &ua);
        SOURCES.lock().unwrap().insert(id.clone(), (u, ua));
        let m = media(&id).await?;
        return Ok(if rest == "info" { send_json(200, &info_json(&m)) } else { m3u8(master(&m, q.get("audio").and_then(|n| n.parse().ok()), q.get("simple").and_then(|n| n.parse().ok()).unwrap_or(0))) });
    }
    let (id, file) = rest.split_once('/').ok_or_else(|| ApiError::new(404, "Not found"))?;
    if id.len() != 16 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(ApiError::new(404, "Not found"));
    }
    let m = media(id).await?;
    let audio = |n: &str| -> ApiResult<&Audio> {
        let n: u64 = n.parse().map_err(|_| ApiError::new(404, "Not found"))?;
        m.audio.iter().find(|a| a.t.num == n).ok_or_else(|| ApiError::new(404, "Not found"))
    };
    let index = |s: &str| -> ApiResult<usize> { s.parse::<usize>().ok().filter(|&i| i < m.cuts.len()).ok_or_else(|| ApiError::new(404, "Not found")) };
    if file == "log" {
        let longest = (0..m.cuts.len()).map(|i| (m.seg_end_ns(i) - m.seg_start_ns(i)) as f64 / 1e9).fold(0.0, f64::max);
        let v = &m.video;
        let about = format!(
            "{} {}x{} · {} parts, longest {:.1}s · {:.0} Mbit/s · header {} bytes, {} sets · Dolby Vision {} · transfer {} · sound {}{}",
            video_codec(v),
            v.width,
            v.height,
            m.cuts.len(),
            longest,
            if m.duration_ns > 0 { m.size as f64 * 8.0 / (m.duration_ns as f64 / 1e9) / 1e6 } else { 0.0 },
            v.private.len(),
            if v.codec.contains("HEVC") { v.private.get(22).map(|n| n.to_string()).unwrap_or_else(|| "no".into()) } else { "-".into() },
            dovi(v).map(|d| format!("profile {} level {}", d.0, d.1)).unwrap_or_else(|| "no".into()),
            v.transfer,
            m.audio.iter().map(sound_codec).collect::<Vec<_>>().join(", "),
            if m.left_out.is_empty() { String::new() } else { format!(" (left out: {})", m.left_out.iter().filter_map(|t| t["codec"].as_str()).collect::<Vec<_>>().join(", ")) }
        );
        let requests: Vec<String> = REQUESTS.lock().unwrap().iter().map(|e| e.1.clone()).collect();
        return Ok(send_json(200, &json!({ "about": about, "playlists": m.playlists.load(Ordering::Relaxed), "requests": requests, "lines": m.log.lock().unwrap().iter().collect::<Vec<_>>() })));
    }
    if file.ends_with(".m3u8") {
        m.playlists.fetch_add(1, Ordering::Relaxed);
    }
    if file == "v.m3u8" {
        return Ok(m3u8(media_playlist(&m, None)));
    }
    if file == "v.mp4" {
        return Ok(mp4(init_video(&m.video), range));
    }
    if let Some(i) = file.strip_prefix('v').and_then(|s| s.strip_suffix(".m4s")) {
        let i = index(i)?;
        // the player jumped: a read for a part far from here needn't hold up this one
        for (_, h) in m.reads.lock().unwrap().iter().filter(|(&k, _)| k + 1 < i || k > i + 1) {
            h.abort();
        }
        let seg = segment(&m, i).await?;
        // the next one is read meanwhile: the provider keeps sending while this one plays
        if i + 1 < m.cuts.len() {
            let m2 = m.clone();
            tokio::spawn(async move {
                let _ = segment(&m2, i + 1).await;
            });
        }
        return Ok(mp4(video_fragment(&m, i, &seg), range));
    }
    if let Some(n) = file.strip_prefix('s').and_then(|s| s.strip_suffix(".vtt")) {
        // the lines around ?t= (seconds): from the segment before (if read already) to two after
        let n: u64 = n.parse().map_err(|_| ApiError::new(404, "Not found"))?;
        if !m.subs.iter().any(|t| t.num == n) {
            return Err(ApiError::new(404, "Not found"));
        }
        let t_ns = (q.get("t").and_then(|t| t.parse::<f64>().ok()).unwrap_or(0.0).max(0.0) * 1e9) as i64;
        let at = (0..m.cuts.len()).rev().find(|&i| m.seg_start_ns(i) <= t_ns).unwrap_or(0);
        let mut lines: Vec<(i64, i64, String)> = Vec::new();
        for i in at.saturating_sub(1)..(at + 3).min(m.cuts.len()) {
            let cues = match cached_cues(&m.id, i) {
                Some(c) => c,
                None if i >= at => {
                    segment(&m, i).await?;
                    cached_cues(&m.id, i).unwrap_or_default()
                }
                None => continue,
            };
            lines.extend(cues.get(&n).into_iter().flatten().cloned());
        }
        lines.sort_by_key(|l| l.0);
        let mut s = String::from("WEBVTT\n");
        for (a, b, text) in lines {
            s.push_str(&format!("\n{} --> {}\n{text}\n", vtt_time(a), vtt_time(b)));
        }
        return Ok(send(200, s, &[("content-type", "text/vtt; charset=utf-8")]));
    }
    if let Some(n) = file.strip_prefix('a').and_then(|s| s.strip_suffix(".m3u8")) {
        let a = audio(n)?;
        return Ok(m3u8(media_playlist(&m, Some(a.t.num))));
    }
    if let Some(n) = file.strip_prefix('a').and_then(|s| s.strip_suffix(".mp4")) {
        return Ok(mp4(init_audio(audio(n)?), range));
    }
    if let Some((n, i)) = file.strip_prefix('a').and_then(|s| s.strip_suffix(".m4s")).and_then(|s| s.split_once('_')) {
        let a = audio(n)?.clone();
        let i = index(i)?;
        let seg = sound(&m, i).await?;
        return Ok(mp4(audio_fragment(&m, &a, i, &seg), range));
    }
    Err(ApiError::new(404, "Not found"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes_and_ids() {
        assert_eq!(read_id(&[0x1A, 0x45, 0xDF, 0xA3]), Some((EBML, 4)));
        assert_eq!(read_size(&[0x81]), Some((Some(1), 1)));
        assert_eq!(read_size(&[0x40, 0x02]), Some((Some(2), 2)));
        assert_eq!(read_size(&[0xFF]), Some((None, 1)));
        assert_eq!(read_size(&[0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), Some((None, 8)));
    }

    #[test]
    fn dolby_vision() {
        // profile 5 level 6 / profile 8 level 6 with HDR10 compatibility (1)
        let rec = |profile: u8, level: u8, compat: u8| vec![1, 0, (profile << 1) | (level >> 5), ((level & 31) << 3) | 0b111, compat << 4];
        let mut t = Track { codec: "V_MPEGH/ISO/HEVC".into(), dovi: rec(5, 6, 0), ..Default::default() };
        assert_eq!(video_codec(&t), "dvh1.05.06");
        assert_eq!(video_range(&t), Some("PQ"));
        let init = init_video(&t);
        assert!(init.windows(4).any(|w| w == b"dvh1") && init.windows(4).any(|w| w == b"dvcC"));
        t.dovi = rec(8, 6, 1);
        assert!(video_codec(&t).starts_with("hvc1"));
        let init = init_video(&t);
        assert!(init.windows(4).any(|w| w == b"hvc1") && init.windows(4).any(|w| w == b"dvvC"));
        t.dovi = rec(8, 6, 4);
        assert_eq!(video_range(&t), Some("HLG"));
        t.dovi.clear();
        assert_eq!(video_range(&t), None);
        t.transfer = 16;
        assert_eq!(video_range(&t), Some("PQ"));
    }

    #[test]
    fn hevc_units() {
        // NAL header: type in bits 1..6 of the first byte
        let unit = |kind: u8, body: &[u8]| { let mut u = vec![kind << 1, 1]; u.extend_from_slice(body); u };
        let frame = |units: &[Vec<u8>]| units.iter().flat_map(|u| [(u.len() as u32).to_be_bytes().to_vec(), u.clone()].concat()).collect::<Vec<u8>>();
        let mut private = vec![0u8; 23];
        private[21] = 0x03; // four-byte lengths
        let mut t = Track { codec: "V_MPEGH/ISO/HEVC".into(), private, ..Default::default() };
        // profile 7's enhancement layer and metadata go; the picture stays
        let f = frame(&[unit(1, &[9, 9]), unit(62, &[7]), unit(63, &[8, 8, 8])]);
        assert_eq!(&strip_nals(&t, Bytes::from(f))[..], &frame(&[unit(1, &[9, 9])])[..]);
        // nothing to take out: the very same bytes
        let f = Bytes::from(frame(&[unit(1, &[5])]));
        assert_eq!(strip_nals(&t, f.clone()).as_ptr(), f.as_ptr());
        // marked as Dolby Vision (8): its metadata stays
        t.dovi = vec![1, 0, 8 << 1, 6 << 3, 1 << 4];
        assert_eq!(strip_nals(&t, Bytes::from(frame(&[unit(1, &[9]), unit(62, &[7])]))).len(), frame(&[unit(1, &[9]), unit(62, &[7])]).len());
        // a header without parameter sets gets the keyframe's
        t.dovi.clear();
        let key = frame(&[unit(32, &[1]), unit(33, &[2, 2]), unit(34, &[3]), unit(19, &[4])]);
        let h = hvcc_with_sets(&t, &key).unwrap();
        assert_eq!(h[22], 3);
        assert_eq!(&h[23..26], &[0x80 | 32, 0, 1]);
        assert!(hvcc_with_sets(&Track { private: h, ..t.clone() }, &key).is_none());   // has them already
    }

    #[test]
    fn subtitle_text() {
        assert_eq!(cue_text(SubKind::Plain, b"<i>Hello</i>\r\n\r\nthere"), Some("<i>Hello</i>\nthere".into()));
        assert_eq!(cue_text(SubKind::Plain, b"{\\an8}Top"), Some("Top".into()));
        assert_eq!(cue_text(SubKind::Ass, b"3,0,Default,,0,0,0,,{\\i1}Two, words{\\i0}\\Nnext\\hline"), Some("Two, words\nnext line".into()));
        assert_eq!(cue_text(SubKind::Ass, b"3,0,Default"), None);
        assert_eq!(vtt_time(3_723_456_000_000), "01:02:03.456");
    }

    #[test]
    fn lacing() {
        // Xiph: three frames of 2, 3 and 1 bytes
        let b = [2u8, 2, 3, 1, 1, 2, 2, 2, 3];
        let f = unlace(&b, 1).unwrap();
        assert_eq!(f, vec![&[1u8, 1][..], &[2, 2, 2][..], &[3][..]]);
        // fixed: two of 2
        let f = unlace(&[1u8, 7, 7, 8, 8], 2).unwrap();
        assert_eq!(f, vec![&[7u8, 7][..], &[8, 8][..]]);
        // EBML: 2, then 2 + 1 = 3, then the rest
        let f = unlace(&[2u8, 0x82, 0xC0, 1, 1, 2, 2, 2, 3], 3).unwrap();
        assert_eq!(f, vec![&[1u8, 1][..], &[2, 2, 2][..], &[3][..]]);
    }

    #[test]
    fn codec_strings() {
        let t = Track { codec: "V_MPEG4/ISO/AVC".into(), private: vec![1, 0x64, 0, 0x28], ..Default::default() };
        assert_eq!(video_codec(&t), "avc1.640028");
        // HEVC Main 10, level 5.1 (from a real hvcC)
        let mut p = vec![1, 0x02, 0x20, 0, 0, 0, 0x90, 0, 0, 0, 0, 0, 153];
        p.extend_from_slice(&[0xF0, 0, 0xFC, 0xFD, 0xFA, 0xFA, 0, 0, 0x0F]);
        let t = Track { codec: "V_MPEGH/ISO/HEVC".into(), private: p, ..Default::default() };
        assert_eq!(video_codec(&t), "hvc1.2.4.L153.90");
        assert_eq!(lang_tag("nor"), "nb");
        assert_eq!(mdhd_lang("eng"), 0x15C7);
    }

    #[test]
    fn ac3_header() {
        // 48 kHz, 448 kb/s (frmsizecod 28), bsid 8, bsmod 0, acmod 7 (3/2), LFE on
        let f = [0x0B, 0x77, 0, 0, 0b0001_1100, 0b0100_0000, 0b1110_0001, 0];
        let (d, r) = ac3_info(&f).unwrap();
        assert_eq!(r, 48000);
        // fscod 00, bsid 01000, bsmod 000, acmod 111, lfeon 1, bit_rate_code 01110, 00000
        let mut w = BitW { out: Vec::new(), n: 0 };
        for (v, n) in [(0, 2), (8, 5), (0, 3), (7, 3), (1, 1), (14, 5), (0, 5)] {
            w.put(v, n);
        }
        assert_eq!(d.to_vec(), w.out);
    }
}
