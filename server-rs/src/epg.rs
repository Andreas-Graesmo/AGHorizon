//! /api/epg: an XMLTV guide (plain or gzipped) as compact JSON.

use crate::util::*;
use regex::Regex;
use serde_json::{json, Map, Value};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;
use tokio::sync::watch;

/// normName in public/js/core.js: lower case, only letters and digits (Unicode).
pub fn norm_name(s: &str) -> String {
    static OTHER: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[^\p{L}\p{N}]+").unwrap());
    OTHER.replace_all(&s.to_lowercase(), "").into_owned()
}

/// decode(): CDATA, character references and the five named entities, then trimmed.
pub fn decode(s: &str) -> String {
    static CDATA: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<!\[CDATA\[(.*?)\]\]>").unwrap());
    static ENT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)&(#x[0-9a-f]+|#\d+|[a-z]+);").unwrap());
    if s.is_empty() {
        return String::new();
    }
    let s = CDATA.replace_all(s, "$1");
    let out = ENT.replace_all(&s, |c: &regex::Captures| {
        let e = &c[1];
        let whole = c[0].to_string();
        if let Some(num) = e.strip_prefix('#') {
            let n = if num.starts_with('x') || num.starts_with('X') { u32::from_str_radix(&num[1..], 16).ok() } else { num.parse::<u32>().ok() };
            return n.and_then(char::from_u32).map(|ch| ch.to_string()).unwrap_or(whole);
        }
        match e.to_lowercase().as_str() {
            "amp" => "&".into(),
            "lt" => "<".into(),
            "gt" => ">".into(),
            "quot" => "\"".into(),
            "apos" => "'".into(),
            _ => whole,
        }
    });
    js_trim(&out).to_string()
}

/// String.prototype.trim: also the byte order mark, which Rust's trim keeps.
fn js_trim(s: &str) -> &str {
    s.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
}

/// "20261023203000 +0200" -> epoch ms
pub fn parse_xmltv_time(s: &str) -> Option<f64> {
    static T: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^([0-9]{4})([0-9]{2})([0-9]{2})([0-9]{2})([0-9]{2})([0-9]{2})?\s*([+-][0-9]{4})?").unwrap());
    let m = T.captures(s)?;
    let n = |i: usize| m.get(i).map(|x| x.as_str().parse::<i64>().unwrap_or(0)).unwrap_or(0);
    let mut t = date_utc(n(1), n(2) - 1, n(3), n(4), n(5), n(6));
    if let Some(z) = m.get(7) {
        let z = z.as_str();
        let sign = if z.starts_with('-') { -1.0 } else { 1.0 };
        let h: f64 = z[1..3].parse().unwrap_or(0.0);
        let mi: f64 = z[3..5].parse().unwrap_or(0.0);
        t -= sign * (h * 60.0 + mi) * 60000.0;
    }
    Some(t)
}

/// Date.UTC, which also accepts out-of-range months, days, hours… by carrying them over.
pub(crate) fn date_utc(y: i64, mo: i64, d: i64, h: i64, mi: i64, s: i64) -> f64 {
    let y = y + mo.div_euclid(12);
    let mo = mo.rem_euclid(12) + 1;
    // days from civil (Howard Hinnant)
    let yy = if mo <= 2 { y - 1 } else { y };
    let era = yy.div_euclid(400);
    let yoe = yy - era * 400;
    let mp = (mo + 9) % 12;
    let doy = (153 * mp + 2) / 5;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468 + (d - 1);
    ((days * 86400 + h * 3600 + mi * 60 + s) * 1000) as f64
}

fn attr(attrs: &str, name: &str) -> String {
    let re = match name {
        "start" => &*ATTR_START,
        "stop" => &*ATTR_STOP,
        _ => &*ATTR_CHANNEL,
    };
    // the match is name\s*=\s*"value" (or 'value'): the value is between the first quote after the = and the last
    // character (found, not captured: capture groups make the regex crate several times slower)
    let Some(m) = re.find(attrs) else { return String::new() };
    let t = m.as_str();
    let q = t.find('=').map(|i| i + 1 + t[i + 1..].find(['"', '\'']).unwrap_or(0)).unwrap_or(0);
    t[q + 1..t.len() - 1].to_string()
}
// JS: \bname\s*=\s*(["'])(.*?)\1 (the regex crate has no back-references: one branch per quote). Compiled once:
// compiling them per programme made a large guide take minutes (4 for 176 MB here, far longer on a TV).
// \b is ASCII's word boundary, as JavaScript's is; the regex crate's default, Unicode's, also sends every search
// through a much slower engine once the text has a letter beyond ASCII (æ, ø, å ...).
fn attr_re(name: &str) -> Regex {
    Regex::new(&format!(r#"(?-u:\b){name}\s*=\s*(?:"([^"\n\r\u{{2028}}\u{{2029}}]*)"|'([^'\n\r\u{{2028}}\u{{2029}}]*)')"#)).unwrap()
}
static ATTR_START: LazyLock<Regex> = LazyLock::new(|| attr_re("start"));
static ATTR_STOP: LazyLock<Regex> = LazyLock::new(|| attr_re("stop"));
static ATTR_CHANNEL: LazyLock<Regex> = LazyLock::new(|| attr_re("channel"));

fn tag(body: &str, name: &str) -> String {
    let re = match name {
        "title" => &*TITLE,
        _ => &*DESC,
    };
    re.find(body).map(|m| decode(element_body(m.as_str(), name.len() + 3))).unwrap_or_default()
}

/// What is inside <name ...>…</name>, from a match of <name\b[^>]*>(.*?)</name> (close_len is the length of
/// </name>): after the first > and before the closing tag.
fn element_body(t: &str, close_len: usize) -> &str {
    let gt = t.find('>').map(|i| i + 1).unwrap_or(t.len());
    &t[gt.min(t.len() - close_len)..t.len() - close_len]
}
static TITLE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<title(?-u:\b)[^>]*>(.*?)</title>").unwrap());
static DESC: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<desc(?-u:\b)[^>]*>(.*?)</desc>").unwrap());


/// A JavaScript object's own string keys in its iteration order: integer-like keys first, ascending, then the rest
/// in the order they were added. filterEpg's "first channel wins" depends on it.
#[derive(Default)]
pub struct JsMap<V> {
    order: Vec<String>,
    map: HashMap<String, V>,
}

impl<V> JsMap<V> {
    fn entry(&mut self, k: &str) -> &mut V
    where
        V: Default,
    {
        if !self.map.contains_key(k) {
            self.order.push(k.to_string());
        }
        self.map.entry(k.to_string()).or_default()
    }
    fn set(&mut self, k: &str, v: V) {
        if !self.map.contains_key(k) {
            self.order.push(k.to_string());
        }
        self.map.insert(k.to_string(), v);
    }
    pub fn get(&self, k: &str) -> Option<&V> {
        self.map.get(k)
    }
    pub fn len(&self) -> usize {
        self.map.len()
    }
    pub fn keys(&self) -> Vec<&str> {
        let index = |k: &str| -> Option<u32> {
            if k == "0" {
                return Some(0);
            }
            if k.is_empty() || k.starts_with('0') || !k.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            k.parse::<u64>().ok().filter(|n| *n < u32::MAX as u64).map(|n| n as u32)
        };
        let mut ints: Vec<(&str, u32)> = self.order.iter().filter_map(|k| index(k).map(|n| (k.as_str(), n))).collect();
        ints.sort_by_key(|(_, n)| *n);
        let mut out: Vec<&str> = ints.into_iter().map(|(k, _)| k).collect();
        out.extend(self.order.iter().filter(|k| index(k).is_none()).map(|k| k.as_str()));
        out
    }
}

pub struct Guide {
    pub ch_names: JsMap<Vec<String>>,
    pub programmes: JsMap<Vec<(f64, f64, String, String)>>,
    pub parsed_at: f64,
}

/// xmltvParser(): fed text piece by piece; only whole <channel> / <programme> elements are parsed.
pub struct XmltvParser {
    from: f64,
    to: f64,
    rest: String,
    is_tv: bool,
    ch_names: JsMap<Vec<String>>,
    programmes: JsMap<Vec<(f64, f64, String, String)>>,
}

static CH_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?s)<channel(?-u:\b)[^>]*?(?-u:\b)id\s*=\s*(?:"([^"\n\r\u{2028}\u{2029}]*)"|'([^'\n\r\u{2028}\u{2029}]*)')[^>]*>(.*?)</channel>"#).unwrap()
});
static NAME_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<display-name(?-u:\b)[^>]*>(.*?)</display-name>").unwrap());
static P_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?s)<programme(?-u:\b)([^>]*)>(.*?)</programme>").unwrap());
static TV_RE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)<tv(?-u:\b)").unwrap());

impl XmltvParser {
    pub fn new(from: f64, to: f64) -> Self {
        XmltvParser { from, to, rest: String::new(), is_tv: false, ch_names: JsMap::default(), programmes: JsMap::default() }
    }

    fn parse(&mut self, xml: &str) {
        for m in CH_RE.captures_iter(xml) {
            let id = m.get(1).or(m.get(2)).map(|x| x.as_str()).unwrap_or("");
            let names: Vec<String> = NAME_RE.captures_iter(&m[3]).map(|n| norm_name(&decode(&n[1]))).filter(|k| !k.is_empty()).collect();
            self.ch_names.set(&decode(id), names);
        }
        for m in P_RE.find_iter(xml) {
            // <programme ATTRS>BODY</programme>: ATTRS up to the first >, BODY up to the closing tag
            let t = m.as_str();
            let gt = t.find('>').unwrap_or(t.len());
            let (a, b) = (&t[10..gt], element_body(t, 12));
            let (Some(start), Some(stop)) = (parse_xmltv_time(&attr(a, "start")), parse_xmltv_time(&attr(a, "stop"))) else { continue };
            if stop < self.from || start > self.to {
                continue;
            }
            let ch = decode(&attr(a, "channel"));
            if ch.is_empty() {
                continue;
            }
            let title = tag(b, "title");
            let desc = slice_utf16(&tag(b, "desc"), 400);
            self.programmes.entry(&ch).push((start, stop, title, desc));
        }
    }

    pub fn push(&mut self, text: &str) -> ApiResult<()> {
        self.rest.push_str(text);
        if !self.is_tv {
            self.is_tv = TV_RE.is_match(&self.rest);
            if !self.is_tv && self.rest.encode_utf16().count() > 1_000_000 {
                return Err(ApiError::new(502, "That URL did not return an XMLTV guide"));
            }
        }
        let p = self.rest.rfind("</programme>").map(|i| i + 12);
        let c = self.rest.rfind("</channel>").map(|i| i + 10);
        let Some(cut) = p.max(c) else { return Ok(()) };
        let head = self.rest[..cut].to_string();
        self.parse(&head);
        self.rest.drain(..cut);
        Ok(())
    }

    pub fn end(mut self) -> ApiResult<Guide> {
        if !self.is_tv && !TV_RE.is_match(&self.rest) {
            return Err(ApiError::new(502, "That URL did not return an XMLTV guide"));
        }
        let rest = std::mem::take(&mut self.rest);
        self.parse(&rest);
        for v in self.programmes.map.values_mut() {
            v.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal)); // stable, as Array.prototype.sort
        }
        Ok(Guide { ch_names: self.ch_names, programmes: self.programmes, parsed_at: now_ms() })
    }
}

/// guideText(): the file (plain or gzipped) as ~1 MB pieces of text, UTF-8 decoded across piece edges with
/// U+FFFD for invalid bytes (TextDecoder).
pub fn parse_xmltv(buf: &[u8], from: f64, to: f64) -> ApiResult<Guide> {
    parse_xmltv_from(buf, from, to)
}

/// The same, read from a source as it arrives (the download itself): only a piece at a time is held, not the file.
pub fn parse_xmltv_from<R: std::io::Read>(mut src: R, from: f64, to: f64) -> ApiResult<Guide> {
    use std::io::Read;
    const PIECE: usize = 1 << 20;
    let mut parser = XmltvParser::new(from, to);
    let mut pending: Vec<u8> = Vec::new();
    let mut feed = |piece: &[u8], last: bool, parser: &mut XmltvParser| -> ApiResult<()> {
        pending.extend_from_slice(piece);
        let mut text = String::new();
        loop {
            match std::str::from_utf8(&pending) {
                Ok(s) => {
                    text.push_str(s);
                    pending.clear();
                    break;
                }
                Err(e) => {
                    let ok = e.valid_up_to();
                    text.push_str(std::str::from_utf8(&pending[..ok]).unwrap());
                    match e.error_len() {
                        Some(n) => {
                            text.push('\u{fffd}');
                            pending.drain(..ok + n);
                        }
                        None if last => {
                            text.push('\u{fffd}');
                            pending.clear();
                            break;
                        }
                        None => {
                            pending.drain(..ok);
                            break;
                        }
                    }
                }
            }
        }
        parser.push(&text)
    };
    let read_err = |e: std::io::Error| ApiError::new(502, e.to_string());
    // gzipped or not: by its first two bytes
    let mut head = [0u8; 2];
    let mut got = 0;
    while got < 2 {
        let n = src.read(&mut head[got..]).map_err(read_err)?;
        if n == 0 {
            break;
        }
        got += n;
    }
    let whole = std::io::Cursor::new(head[..got].to_vec()).chain(src);
    let mut reader: Box<dyn Read + '_> = if got == 2 && head == [0x1f, 0x8b] { Box::new(flate2::read::MultiGzDecoder::new(whole)) } else { Box::new(whole) };
    let mut piece = vec![0u8; PIECE];
    loop {
        let mut filled = 0;
        while filled < PIECE {
            let n = reader.read(&mut piece[filled..]).map_err(read_err)?;
            if n == 0 {
                break;
            }
            filled += n;
        }
        if filled == 0 {
            break;
        }
        feed(&piece[..filled], false, &mut parser)?;
    }
    feed(&[], true, &mut parser)?;
    parser.end()
}

/* ───────────── the cache: a guide is downloaded once per 30 minutes, and once for several askers at a time ───────────── */

const EPG_TTL_MS: f64 = 30.0 * 60.0 * 1000.0;
/// A guide kept from an earlier start is shown for up to 6 hours, while the page fetches a new one behind it.
const EPG_KEPT_MS: f64 = 6.0 * 3600e3;
type Shared = Result<Arc<Guide>, ApiError>;

#[derive(Default)]
struct Cache {
    done: Vec<(String, f64, Arc<Guide>)>, // oldest first, at most MEMORY_GUIDES
    loading: HashMap<String, watch::Receiver<Option<Shared>>>,
}

static CACHE: LazyLock<Mutex<Cache>> = LazyLock::new(|| Mutex::new(Cache::default()));

/* ───────────── guides kept on disk, so the next start of the app shows one at once ───────────── */

static DISK: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();

static MEMORY_GUIDES: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(6);

/// How many parsed guides are held in memory (6; fewer on a TV, which has little memory to spare).
pub fn set_memory_guides(n: usize) {
    MEMORY_GUIDES.store(n.max(1), std::sync::atomic::Ordering::Relaxed);
}

/// Where parsed guides are kept between starts (the app's data or cache folder). Without it nothing is kept.
pub fn set_cache_dir(dir: std::path::PathBuf) {
    let _ = DISK.set(dir);
}

fn disk_file(url: &str) -> Option<std::path::PathBuf> {
    let mut h: u64 = 0xcbf29ce484222325;
    for b in url.bytes() {
        h = (h ^ b as u64).wrapping_mul(0x100000001b3);
    }
    DISK.get().map(|d| d.join(format!("guide-{h:016x}.bin")))
}

const DISK_MAGIC: &[u8; 8] = b"AGHGUID1";

fn put_str(out: &mut Vec<u8>, s: &str) {
    out.extend_from_slice(&(s.len() as u32).to_le_bytes());
    out.extend_from_slice(s.as_bytes());
}

fn guide_bytes(url: &str, g: &Guide) -> Vec<u8> {
    let mut out = Vec::with_capacity(1 << 20);
    out.extend_from_slice(DISK_MAGIC);
    out.extend_from_slice(&g.parsed_at.to_le_bytes());
    put_str(&mut out, url);
    out.extend_from_slice(&(g.ch_names.order.len() as u32).to_le_bytes());
    for k in &g.ch_names.order {
        let v = &g.ch_names.map[k];
        put_str(&mut out, k);
        out.extend_from_slice(&(v.len() as u32).to_le_bytes());
        for n in v {
            put_str(&mut out, n);
        }
    }
    out.extend_from_slice(&(g.programmes.order.len() as u32).to_le_bytes());
    for k in &g.programmes.order {
        let v = &g.programmes.map[k];
        put_str(&mut out, k);
        out.extend_from_slice(&(v.len() as u32).to_le_bytes());
        for (a, b, t, d) in v {
            out.extend_from_slice(&a.to_le_bytes());
            out.extend_from_slice(&b.to_le_bytes());
            put_str(&mut out, t);
            put_str(&mut out, d);
        }
    }
    out
}

struct Rd<'a>(&'a [u8]);
impl Rd<'_> {
    fn take(&mut self, n: usize) -> Option<&[u8]> {
        if self.0.len() < n {
            return None;
        }
        let (a, b) = self.0.split_at(n);
        self.0 = b;
        Some(a)
    }
    fn u32(&mut self) -> Option<usize> {
        Some(u32::from_le_bytes(self.take(4)?.try_into().ok()?) as usize)
    }
    fn f64(&mut self) -> Option<f64> {
        Some(f64::from_le_bytes(self.take(8)?.try_into().ok()?))
    }
    fn str(&mut self) -> Option<String> {
        let n = self.u32()?;
        String::from_utf8(self.take(n)?.to_vec()).ok()
    }
}

fn guide_from_bytes(url: &str, buf: &[u8]) -> Option<Guide> {
    let mut r = Rd(buf);
    if r.take(8)? != DISK_MAGIC {
        return None;
    }
    let parsed_at = r.f64()?;
    if r.str()? != url {
        return None;
    }
    let mut ch_names: JsMap<Vec<String>> = JsMap::default();
    for _ in 0..r.u32()? {
        let k = r.str()?;
        let n = r.u32()?;
        let mut v = Vec::with_capacity(n.min(64));
        for _ in 0..n {
            v.push(r.str()?);
        }
        ch_names.set(&k, v);
    }
    let mut programmes: JsMap<Vec<(f64, f64, String, String)>> = JsMap::default();
    for _ in 0..r.u32()? {
        let k = r.str()?;
        let n = r.u32()?;
        let mut v = Vec::with_capacity(n.min(4096));
        for _ in 0..n {
            v.push((r.f64()?, r.f64()?, r.str()?, r.str()?));
        }
        programmes.set(&k, v);
    }
    Some(Guide { ch_names, programmes, parsed_at })
}

/// The guide kept for this URL, if it is younger than 6 hours.
fn disk_load(url: &str) -> Option<Guide> {
    let file = disk_file(url)?;
    let buf = std::fs::read(&file).ok()?;
    let g = guide_from_bytes(url, &buf);
    if g.is_none() {
        let _ = std::fs::remove_file(&file);
    }
    g.filter(|g| now_ms() - g.parsed_at < EPG_KEPT_MS)
}

/// Keeps a guide for the next start (at most 3 guides: the oldest go).
fn disk_save(url: &str, g: &Guide) {
    let (Some(dir), Some(file)) = (DISK.get(), disk_file(url)) else { return };
    if std::fs::create_dir_all(dir).is_err() {
        return;
    }
    let tmp = file.with_extension("tmp");
    if std::fs::write(&tmp, guide_bytes(url, g)).is_err() || std::fs::rename(&tmp, &file).is_err() {
        let _ = std::fs::remove_file(&tmp);
        return;
    }
    let mut kept: Vec<(std::time::SystemTime, std::path::PathBuf)> = std::fs::read_dir(dir)
        .map(|it| {
            it.filter_map(|e| e.ok())
                .map(|e| e.path())
                .filter(|p| p.extension().is_some_and(|x| x == "bin") && p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("guide-")))
                .filter_map(|p| std::fs::metadata(&p).and_then(|m| m.modified()).ok().map(|t| (t, p)))
                .collect()
        })
        .unwrap_or_default();
    kept.sort_by(|a, b| b.0.cmp(&a.0));
    for (_, p) in kept.into_iter().skip(3) {
        let _ = std::fs::remove_file(p);
    }
}

/// kept: a guide up to 6 hours old will do (in memory, or kept on disk from an earlier start); the page then asks
/// again with force, behind it, when the one it got is older than 30 minutes (parsedAt).
async fn load_epg(url: String, ua: Option<String>, force: bool, kept: bool) -> Shared {
    let rx = {
        let mut c = CACHE.lock().unwrap();
        if !force {
            if let Some((_, t, g)) = c.done.iter().find(|(u, _, _)| *u == url) {
                if now_ms() - t < if kept { EPG_KEPT_MS } else { EPG_TTL_MS } {
                    return Ok(g.clone());
                }
            }
        }
        if let Some(rx) = c.loading.get(&url) {
            rx.clone()
        } else {
            let (tx, rx) = watch::channel(None);
            c.loading.insert(url.clone(), rx.clone());
            let (u2, ua2) = (url.clone(), ua.clone());
            let from_disk = kept && !force && DISK.get().is_some();
            tokio::spawn(async move {
                let mut on_disk = None;
                if from_disk {
                    let u3 = u2.clone();
                    on_disk = tokio::task::spawn_blocking(move || disk_load(&u3)).await.ok().flatten().map(Arc::new);
                }
                let result = match on_disk.clone() {
                    Some(g) => Ok(g),
                    None => download_epg(&u2, ua2.as_deref()).await,
                };
                {
                    let mut c = CACHE.lock().unwrap();
                    c.loading.remove(&u2);
                    if let Ok(g) = &result {
                        c.done.retain(|(u, _, _)| *u != u2); // a refreshed guide counts as the newest
                        // one from disk counts from when it was read from the provider, so it is fetched again in time
                        c.done.push((u2.clone(), if on_disk.is_some() { g.parsed_at } else { now_ms() }, g.clone()));
                        while c.done.len() > MEMORY_GUIDES.load(std::sync::atomic::Ordering::Relaxed).max(1) {
                            c.done.remove(0);
                        }
                    }
                }
                let _ = tx.send(Some(result.clone()));
                if let (Ok(g), None) = (result, on_disk) {
                    if DISK.get().is_some() {
                        let _ = tokio::task::spawn_blocking(move || disk_save(&u2, &g)).await;
                    }
                }
            });
            rx
        }
    };
    let mut rx = rx;
    loop {
        if let Some(r) = rx.borrow().clone() {
            return r;
        }
        if rx.changed().await.is_err() {
            return rx.borrow().clone().unwrap_or_else(|| Err(ApiError::new(502, "Guide download failed")));
        }
    }
}

async fn download_epg(url: &str, ua: Option<&str>) -> Shared {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(180);
    let u = check_url(Some(url))?;
    let r = send_req(upstream(&u, ua, None), Duration::from_secs(180)).await?;
    if !r.status().is_success() {
        return Err(ApiError::new(502, format!("Guide download failed (HTTP {})", r.status().as_u16())));
    }
    // read while it downloads: the pieces go to the parser as they come, so the whole file is never held (a big guide
    // is hundreds of MB, too much for a TV) and reading overlaps the download
    let now = now_ms();
    let (tx, rx) = std::sync::mpsc::sync_channel::<Result<bytes::Bytes, ApiError>>(64);
    let parse = tokio::task::spawn_blocking(move || {
        let failed = Arc::new(Mutex::new(None));
        let src = ChannelReader { rx, cur: bytes::Bytes::new(), failed: failed.clone() };
        let r = parse_xmltv_from(src, now - 3.0 * 3600e3, now + 36.0 * 3600e3);
        let failure = failed.lock().unwrap().take();
        match failure {
            Some(e) => Err(e), // the download's own error, not the parser's view of it
            None => r,
        }
    });
    let mut r = r;
    loop {
        match tokio::time::timeout_at(deadline, r.chunk()).await {
            Err(_) => {
                let _ = tx.send(Err(ApiError::new(504, "The provider took too long to respond")));
                break;
            }
            Ok(Err(e)) => {
                let _ = tx.send(Err(friendly(&e)));
                break;
            }
            Ok(Ok(None)) => break,
            Ok(Ok(Some(b))) => {
                let sent = match tx.try_send(Ok(b)) {
                    Ok(()) => true,
                    Err(std::sync::mpsc::TrySendError::Disconnected(_)) => false,
                    // a full channel: the parser is behind; wait for it off the runtime's threads
                    Err(std::sync::mpsc::TrySendError::Full(b)) => {
                        let tx2 = tx.clone();
                        tokio::task::spawn_blocking(move || tx2.send(b).is_ok()).await.unwrap_or(false)
                    }
                };
                if !sent {
                    break; // the parser stopped (not a guide, or failed)
                }
            }
        }
    }
    drop(tx);
    let guide = parse.await.map_err(|e| ApiError::new(502, e.to_string()))??;
    Ok(Arc::new(guide))
}

/// The download's pieces as a Read, for the parser on its own thread; a failed download ends it with that error.
struct ChannelReader {
    rx: std::sync::mpsc::Receiver<Result<bytes::Bytes, ApiError>>,
    cur: bytes::Bytes,
    failed: Arc<Mutex<Option<ApiError>>>,
}

impl std::io::Read for ChannelReader {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        while self.cur.is_empty() {
            match self.rx.recv() {
                Ok(Ok(b)) => self.cur = b,
                Ok(Err(e)) => {
                    let msg = e.message.clone();
                    *self.failed.lock().unwrap() = Some(e);
                    return Err(std::io::Error::other(msg));
                }
                Err(_) => return Ok(0), // the download is complete
            }
        }
        let n = buf.len().min(self.cur.len());
        buf[..n].copy_from_slice(&self.cur[..n]);
        let _ = self.cur.split_to(n);
        Ok(n)
    }
}

/// filterEpg(): only the channels the page has, by guide id or by normalised name.
fn filter_epg(full: &Guide, ids: &[String], names: &[String]) -> Value {
    let id_set: HashSet<String> = ids.iter().map(|s| s.to_lowercase()).collect();
    let name_set: HashSet<&str> = names.iter().map(|s| s.as_str()).collect();
    let mut programmes = Map::new();
    let mut by_name = Map::new();
    for id in full.programmes.keys() {
        let mut keep = id_set.contains(&id.to_lowercase());
        if !keep {
            for n in full.ch_names.get(id).map(|v| v.as_slice()).unwrap_or(&[]) {
                if name_set.contains(n.as_str()) {
                    keep = true;
                    if !by_name.contains_key(n) {
                        by_name.insert(n.clone(), json!(id));
                    }
                }
            }
        }
        if keep {
            let list: Vec<Value> = full.programmes.get(id).unwrap().iter().map(|(a, b, t, d)| json!([js_num(*a), js_num(*b), t, d])).collect();
            programmes.insert(id.to_string(), Value::Array(list));
        }
    }
    json!({ "programmes": programmes, "byName": by_name, "totalChannels": full.programmes.len(), "parsedAt": js_num(full.parsed_at) })
}

/// POST /api/epg { url, ua?, force?, kept?, ids?, names? }
pub async fn handle(body: Value) -> ApiResult<Value> {
    let url = match body.get("url") {
        Some(Value::String(s)) if !s.is_empty() => s.clone(),
        None | Some(Value::Null) | Some(Value::Bool(false)) => return Err(ApiError::new(400, "Missing guide URL")),
        Some(Value::String(_)) => return Err(ApiError::new(400, "Missing guide URL")),
        Some(Value::Number(n)) if n.as_f64() == Some(0.0) => return Err(ApiError::new(400, "Missing guide URL")),
        Some(other) => js_string(other),
    };
    let ua = match body.get("ua") {
        Some(Value::String(s)) => Some(s.clone()),
        Some(Value::Null) | None => None,
        Some(other) => Some(js_string(other)),
    };
    let force = truthy(body.get("force"));
    let kept = truthy(body.get("kept"));
    let list = |k: &str| -> Vec<String> {
        match body.get(k) {
            Some(Value::Array(a)) => a.iter().map(js_string).collect(),
            _ => Vec::new(),
        }
    };
    let ids = list("ids");
    let names = list("names");
    let asked = now_ms();
    let full = load_epg(url, ua, force, kept).await?;
    let mut out = filter_epg(&full, &ids, &names);
    // kept: read before this request (in memory, or on disk from an earlier start), not downloaded for it
    out["kept"] = json!(full.parsed_at < asked);
    Ok(out)
}



#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn times_honour_their_zone() {
        assert_eq!(parse_xmltv_time("20261023203000 +0200"), Some(date_utc(2026, 9, 23, 18, 30, 0)));
        assert_eq!(parse_xmltv_time("20261023203000 -0130"), Some(date_utc(2026, 9, 23, 22, 0, 0)));
        assert_eq!(parse_xmltv_time("202610232030"), Some(date_utc(2026, 9, 23, 20, 30, 0)));
        assert_eq!(parse_xmltv_time("garbage"), None);
        assert_eq!(date_utc(1970, 0, 1, 0, 0, 0), 0.0);
        assert_eq!(date_utc(2000, 0, 1, 0, 0, 0), 946684800000.0);
    }

    #[test]
    fn names_and_entities() {
        assert_eq!(norm_name("NRK1 HD+"), "nrk1hd");
        assert_eq!(norm_name("Ærø TV"), "ærøtv");
        assert_eq!(decode(" <![CDATA[a &amp; b]]> &#65;&#x42;&bogus; "), "a & b AB&bogus;");
    }

    #[test]
    fn js_key_order() {
        let mut m: JsMap<i32> = JsMap::default();
        for k in ["b", "10", "a", "2", "02"] {
            m.set(k, 0);
        }
        assert_eq!(m.keys(), vec!["2", "10", "b", "a", "02"]);
    }

    #[test]
    fn kept_guide_round_trip() {
        let xml = br#"<tv><channel id="nrk1"><display-name>NRK1 HD</display-name><display-name>NRK 1</display-name></channel>
<programme start="20261023203000 +0200" stop="20261023213000 +0200" channel="nrk1"><title>Dagsrevyen &amp; mer</title><desc>Nyheter</desc></programme>
<programme start="20261023213000 +0200" stop="20261023223000 +0200" channel="2"><title>&#216;</title></programme></tv>"#;
        let g = parse_xmltv(xml, 0.0, f64::MAX).unwrap();
        let bytes = guide_bytes("http://x/guide.xml", &g);
        assert!(guide_from_bytes("http://other/", &bytes).is_none());
        assert!(guide_from_bytes("http://x/guide.xml", &bytes[..bytes.len() - 3]).is_none());
        let back = guide_from_bytes("http://x/guide.xml", &bytes).unwrap();
        assert_eq!(back.parsed_at, g.parsed_at);
        assert_eq!(filter_epg(&back, &["NRK1".into()], &["nrk1hd".into()]), filter_epg(&g, &["NRK1".into()], &["nrk1hd".into()]));
        assert_eq!(back.programmes.keys(), g.programmes.keys());
        assert_eq!(back.ch_names.get("nrk1"), g.ch_names.get("nrk1"));
    }
}
