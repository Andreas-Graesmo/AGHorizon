//! Casting (#84): Google Cast devices (Chromecast, Google TV, TVs with Cast built in) found on the local network,
//! what plays on them, and what they fetch. The desktop app only (Config::ui_kind "desktop").
//!
//!   GET  /api/cast/devices               the devices found; the search starts with the first call
//!   POST /api/cast/start   {device, …}   a stream to a device (Media below), from `start` seconds
//!   POST /api/cast/lan     {…}           the same stream on this computer's network address only, for AirPlay from
//!                                        the Mac (WebKit hands the address to the Apple TV, which fetches it)
//!   POST /api/cast/control {action, value}  play, pause, seek, volume, mute, stop
//!   GET  /api/cast/status                what the device plays, and where
//!
//! A TV can't reach 127.0.0.1, so what it fetches comes from a second listener, on every address of this computer,
//! that serves the one stream being cast and nothing else, under an address made of 128 random bits:
//!   http://<this computer>:<port>/cast/<token>/index.m3u8   HLS made by ffmpeg: H.264 and stereo AAC, which every
//!                                                          Cast device and Apple TV plays (s00000.ts, … beside it)
//!   http://<this computer>:<port>/cast/<token>/media        a film that plays as it is (MP4 with H.264 and AAC),
//!                                                          passed through with byte ranges, so the TV seeks in it
//! Starting another stream or stopping ends the last one: its ffmpeg is stopped and its address answers 404.

use crate::ffmpeg;
use crate::local::LocalFiles;
use crate::util::*;
use bytes::Bytes;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr};
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::{mpsc, Notify};

/* ───────────── the Cast protocol's messages (CastMessage, protocol buffers) ───────────── */

pub mod proto {
    /// CastMessage with a text payload: protocol_version 1 (CASTV2_1_0 = 0), source_id 2, destination_id 3,
    /// namespace 4, payload_type 5 (STRING = 0), payload_utf8 6
    #[derive(Debug, Clone, PartialEq, Default)]
    pub struct Msg {
        pub source: String,
        pub dest: String,
        pub ns: String,
        pub payload: String,
    }

    fn varint(out: &mut Vec<u8>, mut v: u64) {
        loop {
            let b = (v & 0x7f) as u8;
            v >>= 7;
            if v == 0 {
                out.push(b);
                return;
            }
            out.push(b | 0x80);
        }
    }

    fn text(out: &mut Vec<u8>, field: u64, s: &str) {
        varint(out, field << 3 | 2);
        varint(out, s.len() as u64);
        out.extend_from_slice(s.as_bytes());
    }

    /// The message with its length in front (4 bytes, big-endian), as it goes on the wire
    pub fn encode(m: &Msg) -> Vec<u8> {
        let mut b = Vec::with_capacity(64 + m.payload.len());
        varint(&mut b, 1 << 3);
        varint(&mut b, 0);
        text(&mut b, 2, &m.source);
        text(&mut b, 3, &m.dest);
        text(&mut b, 4, &m.ns);
        varint(&mut b, 5 << 3);
        varint(&mut b, 0);
        text(&mut b, 6, &m.payload);
        let mut out = (b.len() as u32).to_be_bytes().to_vec();
        out.extend(b);
        out
    }

    fn read_varint(b: &[u8], i: &mut usize) -> Option<u64> {
        let mut v = 0u64;
        for shift in (0..64).step_by(7) {
            let byte = *b.get(*i)?;
            *i += 1;
            v |= u64::from(byte & 0x7f) << shift;
            if byte & 0x80 == 0 {
                return Some(v);
            }
        }
        None
    }

    /// One message without its length; fields it doesn't know (a binary payload) are skipped
    pub fn decode(b: &[u8]) -> Option<Msg> {
        let mut m = Msg::default();
        let mut i = 0;
        while i < b.len() {
            let key = read_varint(b, &mut i)?;
            match key & 7 {
                0 => {
                    read_varint(b, &mut i)?;
                }
                1 => i += 8,
                5 => i += 4,
                2 => {
                    let len = read_varint(b, &mut i)? as usize;
                    let end = i.checked_add(len).filter(|&e| e <= b.len())?;
                    let s = || String::from_utf8_lossy(&b[i..end]).into_owned();
                    match key >> 3 {
                        2 => m.source = s(),
                        3 => m.dest = s(),
                        4 => m.ns = s(),
                        6 => m.payload = s(),
                        _ => {}
                    }
                    i = end;
                }
                _ => return None,
            }
        }
        (i == b.len()).then_some(m)
    }
}

const NS_CONNECTION: &str = "urn:x-cast:com.google.cast.tp.connection";
const NS_HEARTBEAT: &str = "urn:x-cast:com.google.cast.tp.heartbeat";
const NS_RECEIVER: &str = "urn:x-cast:com.google.cast.receiver";
const NS_MEDIA: &str = "urn:x-cast:com.google.cast.media";
/// Google's Default Media Receiver: plays HLS and MP4 from an address, with the TV's own controls and artwork
const DEFAULT_RECEIVER: &str = "CC1AD845";
const SENDER: &str = "sender-agh";
const PLATFORM: &str = "receiver-0";

/* ───────────────────────────── finding the devices ───────────────────────────── */

#[derive(Debug, Clone)]
struct Device {
    id: String,
    name: String,
    model: String,
    ip: IpAddr,
    port: u16,
}

struct Search {
    started: Instant,
    /// by the service's full name
    devices: HashMap<String, Device>,
}

static SEARCH: Mutex<Option<Search>> = Mutex::new(None);

/// Starts looking (mDNS, _googlecast._tcp) the first time, and keeps looking while the app runs: devices that come
/// and go show up the next time the list is asked for.
fn search() -> Result<(), String> {
    let mut s = SEARCH.lock().unwrap();
    if s.is_some() {
        return Ok(());
    }
    let daemon = mdns_sd::ServiceDaemon::new().map_err(|e| format!("Couldn't search the network: {e}"))?;
    let rx = daemon.browse("_googlecast._tcp.local.").map_err(|e| format!("Couldn't search the network: {e}"))?;
    *s = Some(Search { started: Instant::now(), devices: HashMap::new() });
    std::thread::Builder::new()
        .name("agh-cast-search".into())
        .spawn(move || {
            let _daemon = daemon; // searching as long as this thread runs, which is as long as the app
            while let Ok(ev) = rx.recv() {
                match ev {
                    mdns_sd::ServiceEvent::ServiceResolved(info) => {
                        let addrs = info.get_addresses_v4();
                        let ip = match addrs.iter().next() {
                            Some(a) => IpAddr::V4(*a),
                            None => match info.get_addresses().iter().next() {
                                Some(a) => a.to_ip_addr(),
                                None => continue,
                            },
                        };
                        let full = info.get_fullname().to_string();
                        let instance = full.split("._googlecast").next().unwrap_or(&full).to_string();
                        let txt = |k: &str| info.get_property_val_str(k).map(|s| s.to_string()).filter(|s| !s.is_empty());
                        let dev = Device {
                            id: txt("id").unwrap_or_else(|| instance.clone()),
                            name: txt("fn").unwrap_or(instance),
                            model: txt("md").unwrap_or_default(),
                            ip,
                            port: info.get_port(),
                        };
                        if let Some(s) = SEARCH.lock().unwrap().as_mut() {
                            s.devices.insert(full, dev);
                        }
                    }
                    mdns_sd::ServiceEvent::ServiceRemoved(_, full) => {
                        if let Some(s) = SEARCH.lock().unwrap().as_mut() {
                            s.devices.remove(&full);
                        }
                    }
                    _ => {}
                }
            }
        })
        .map_err(|e| e.to_string())?;
    Ok(())
}

fn devices() -> Vec<Device> {
    let mut v: Vec<Device> = SEARCH.lock().unwrap().as_ref().map(|s| s.devices.values().cloned().collect()).unwrap_or_default();
    v.sort_by_key(|d| d.name.to_lowercase());
    let mut seen = std::collections::HashSet::new();
    v.retain(|d| seen.insert(d.id.clone()));   // one device found on two networks
    v
}

/// The list; right after the search started, it waits until the devices had about two seconds to answer
pub async fn handle_devices() -> ApiResult<Resp> {
    search().map_err(|e| ApiError::new(500, e))?;
    let started = SEARCH.lock().unwrap().as_ref().map(|s| s.started).unwrap_or_else(Instant::now);
    let settle = Duration::from_millis(2500);
    let waited = started.elapsed();
    if waited < settle {
        tokio::time::sleep(settle - waited).await;
    }
    let list: Vec<Value> = devices().iter().map(|d| json!({ "id": d.id, "name": d.name, "model": d.model })).collect();
    Ok(send_json(200, &json!({ "devices": list, "active": active_device() })))
}

/* ───────────────────────────── what the TV fetches ───────────────────────────── */

enum Kind {
    /// passed through as it is, with byte ranges
    File { url: String, ua: String },
    /// ffmpeg writing HLS into `dir`
    Hls { dir: PathBuf, child: Option<tokio::process::Child> },
}

struct Job {
    token: String,
    kind: Kind,
}

impl Drop for Job {
    fn drop(&mut self) {
        if let Kind::Hls { dir, child } = &mut self.kind {
            if let Some(c) = child.as_mut() {
                let _ = c.start_kill();
            }
            let dir = dir.clone();
            // after ffmpeg has let go of its files (Windows won't remove a folder with an open file)
            std::thread::spawn(move || {
                for _ in 0..20 {
                    if std::fs::remove_dir_all(&dir).is_ok() || !dir.exists() {
                        return;
                    }
                    std::thread::sleep(Duration::from_millis(250));
                }
            });
        }
    }
}

static JOB: Mutex<Option<Job>> = Mutex::new(None);

fn token() -> String {
    let mut b = [0u8; 16];
    getrandom::getrandom(&mut b).expect("random bytes");
    b.iter().map(|x| format!("{x:02x}")).collect()
}

/// What to cast: the request's body (cast.js)
struct Media {
    url: String,
    ua: String,
    /// "file": played as it is; "hls": converted by ffmpeg
    mode: String,
    live: bool,
    start: f64,
    /// "copy": the picture is H.264 and stays as it is; anything else is converted to H.264
    video: String,
    audio: Option<u32>,
    apid: Option<u32>,
    title: String,
    subtitle: String,
    image: String,
    duration: f64,
}

impl Media {
    fn from(j: &Value) -> ApiResult<Media> {
        let s = |k: &str| j.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
        let n = |k: &str| j.get(k).and_then(|v| v.as_f64()).filter(|x| x.is_finite() && *x >= 0.0);
        let url = check_url(Some(&s("url")))?.to_string();
        let mode = s("mode");
        if mode != "file" && mode != "hls" {
            return Err(ApiError::new(400, "Unknown cast mode"));
        }
        Ok(Media {
            url,
            ua: s("ua"),
            mode,
            live: j.get("live").and_then(|v| v.as_bool()).unwrap_or(false),
            start: n("start").unwrap_or(0.0),
            video: s("video"),
            audio: n("audio").filter(|x| *x < 100.0).map(|x| x as u32),
            apid: n("apid").filter(|x| *x < 10000.0).map(|x| x as u32),
            title: s("title"),
            subtitle: s("subtitle"),
            image: s("image"),
            duration: n("duration").unwrap_or(0.0),
        })
    }
}

/// The ffmpeg that turns the stream into HLS. Live: the last ten segments; a film: from `start` on, all of it, as a
/// playlist that grows while ffmpeg works (EVENT), so the TV can go back in what is there.
fn hls_args(m: &Media, src: &ffmpeg::Source, dir: &std::path::Path) -> Vec<String> {
    let copy = m.video == "copy";
    let mut extra: Vec<String> = ["-analyzeduration", "5000000", "-probesize", "10000000"].iter().map(|s| s.to_string()).collect();
    if m.start > 0.0 && !m.live {
        if copy {
            extra.push("-noaccurate_seek".into());
        }
        extra.extend(["-ss".into(), format!("{:.3}", m.start)]);
    }
    let mut a = ffmpeg::input(src, Some(&m.ua), &extra);
    let audio = match (m.apid, m.audio) {
        (Some(p), _) => format!("0:i:{p}"),
        (None, Some(n)) => format!("0:a:{n}?"),
        (None, None) => "0:a:0?".into(),
    };
    a.extend(["-map".into(), "0:v:0".into(), "-map".into(), audio, "-sn".into(), "-dn".into()]);
    if copy {
        a.extend(["-c:v".into(), "copy".into()]);
    } else {
        a.extend(["-c:v", "libx264", "-preset", "veryfast", "-crf", "21", "-pix_fmt", "yuv420p", "-vf", "scale=-2:'min(1080,ih)'"].iter().map(|s| s.to_string()));
        a.extend(["-g", "48", "-keyint_min", "48", "-sc_threshold", "0"].iter().map(|s| s.to_string()));
    }
    a.extend(["-c:a", "aac", "-b:a", "192k", "-ac", "2", "-f", "hls", "-hls_time", "4"].iter().map(|s| s.to_string()));
    if m.live {
        a.extend(["-hls_list_size", "10", "-hls_flags", "delete_segments+independent_segments"].iter().map(|s| s.to_string()));
    } else {
        a.extend(["-hls_playlist_type", "event", "-hls_list_size", "0", "-hls_flags", "independent_segments"].iter().map(|s| s.to_string()));
    }
    a.push("-hls_segment_filename".into());
    a.push(dir.join("s%05d.ts").to_string_lossy().into_owned());
    a.push(dir.join("index.m3u8").to_string_lossy().into_owned());
    a
}

/// A new job for `m` in place of the last one; its address on the network for a device at `peer` (any device when
/// None: the computer's address on its main network)
async fn new_job(m: &Media, ffmpeg_bin: Option<String>, local: Option<&LocalFiles>, peer: Option<IpAddr>) -> ApiResult<String> {
    let port = lan_port().await?;
    let ip = local_ip(peer).ok_or_else(|| ApiError::new(503, "This computer isn't on a network the TV can reach"))?;
    let token = token();
    let parsed = check_url(Some(&m.url))?;
    let src = ffmpeg::source(&parsed, local);
    let local_file = matches!(src, ffmpeg::Source::File(_));
    let kind = if m.mode == "file" && !local_file {
        Kind::File { url: m.url.clone(), ua: m.ua.clone() }
    } else {
        let bin = ffmpeg_bin.ok_or_else(|| ApiError::new(501, "ffmpeg was not found, so this stream can't be converted for the TV"))?;
        let dir = std::env::temp_dir().join(format!("agh-cast-{token}"));
        std::fs::create_dir_all(&dir).map_err(|e| ApiError::new(500, format!("Couldn't make a folder for the cast: {e}")))?;
        let log = std::fs::File::create(dir.join("ffmpeg.log")).ok();
        let mut cmd = ffmpeg::command(&bin, &hls_args(m, &src, &dir));
        cmd.stdout(Stdio::null()).stderr(log.map(Stdio::from).unwrap_or_else(Stdio::null));
        let child = cmd.spawn().map_err(|e| ApiError::new(502, format!("Could not run ffmpeg: {e}")))?;
        Kind::Hls { dir, child: Some(child) }
    };
    let file = if matches!(kind, Kind::File { .. }) { "media" } else { "index.m3u8" };
    let host = match ip {
        IpAddr::V4(a) => a.to_string(),
        IpAddr::V6(a) => format!("[{a}]"),
    };
    let url = format!("http://{host}:{port}/cast/{token}/{file}");
    *JOB.lock().unwrap() = Some(Job { token, kind });
    Ok(url)
}

fn end_job() {
    let job = JOB.lock().unwrap().take();
    drop(job);
}

/// This computer's address towards `peer` (the address a connection to it would come from), or towards the internet
fn local_ip(peer: Option<IpAddr>) -> Option<IpAddr> {
    let to = peer.unwrap_or(IpAddr::from([192, 168, 1, 1]));
    let sock = std::net::UdpSocket::bind(if to.is_ipv4() { "0.0.0.0:0" } else { "[::]:0" }).ok()?;
    sock.connect(SocketAddr::new(to, 9)).ok()?;   // nothing is sent: it only picks the route
    let ip = sock.local_addr().ok()?.ip();
    (!ip.is_unspecified() && !ip.is_loopback()).then_some(ip)
}

static LAN_PORT: tokio::sync::OnceCell<u16> = tokio::sync::OnceCell::const_new();

/// The listener the TV fetches from: opened with the first cast, on every address, any free port
async fn lan_port() -> ApiResult<u16> {
    LAN_PORT
        .get_or_try_init(|| async {
            let listener = tokio::net::TcpListener::bind(("0.0.0.0", 0)).await.map_err(|e| ApiError::new(500, format!("Couldn't open the cast server: {e}")))?;
            let port = listener.local_addr().map_err(|e| ApiError::new(500, e.to_string()))?.port();
            tokio::spawn(async move {
                loop {
                    let Ok((tcp, _)) = listener.accept().await else {
                        tokio::time::sleep(Duration::from_millis(100)).await;
                        continue;
                    };
                    tokio::spawn(async move {
                        let svc = hyper::service::service_fn(|req| async move { Ok::<_, std::convert::Infallible>(lan_handle(req).await) });
                        let _ = hyper::server::conn::http1::Builder::new().keep_alive(true).serve_connection(hyper_util::rt::TokioIo::new(tcp), svc).await;
                    });
                }
            });
            Ok(port)
        })
        .await
        .copied()
}

fn with_cors(mut r: Resp) -> Resp {
    let h = r.headers_mut();
    use hyper::header::HeaderValue;
    h.insert("access-control-allow-origin", HeaderValue::from_static("*"));
    h.insert("access-control-allow-headers", HeaderValue::from_static("range, content-type"));
    h.insert("access-control-expose-headers", HeaderValue::from_static("content-length, content-range, accept-ranges"));
    h.insert("access-control-allow-methods", HeaderValue::from_static("GET, HEAD, OPTIONS"));
    r
}

/// What a TV asks the listener for: only the files of the stream being cast, under its token
pub async fn lan_handle<B>(req: hyper::Request<B>) -> Resp {
    let method = req.method().clone();
    if method == hyper::Method::OPTIONS {
        return with_cors(send(204, "", &[]));
    }
    if method != hyper::Method::GET && method != hyper::Method::HEAD {
        return send(405, "Method not allowed", &[]);
    }
    let path = req.uri().path().to_string();
    let range = req.headers().get("range").and_then(|v| v.to_str().ok()).map(|s| s.to_string());
    let mut parts = path.trim_start_matches('/').splitn(3, '/');
    let (Some("cast"), Some(tok), Some(name)) = (parts.next(), parts.next(), parts.next()) else {
        return send(404, "Not found", &[]);
    };
    let job = {
        let j = JOB.lock().unwrap();
        match j.as_ref() {
            Some(job) if tok.len() == 32 && same_text(&job.token, tok) => match &job.kind {
                Kind::File { url, ua } => Ok((url.clone(), ua.clone())),
                Kind::Hls { dir, .. } => Err(dir.clone()),
            },
            _ => return send(404, "Not found", &[]),
        }
    };
    let resp = match job {
        Ok((url, ua)) if name == "media" => crate::stream::handle_stream(&Query::from_pairs(&[("url", &url), ("ua", &ua)]), range).await.unwrap_or_else(|e| error_json(&e)),
        Err(dir) => hls_file(&dir, tok, name).await,
        _ => send(404, "Not found", &[]),
    };
    with_cors(resp)
}

fn same_text(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

/// The playlist once ffmpeg has written its first segment (at most 40 s), or a segment
async fn hls_file(dir: &std::path::Path, tok: &str, name: &str) -> Resp {
    static SEG: LazyLock<regex::Regex> = LazyLock::new(|| regex::Regex::new(r"^s\d{5,6}\.ts$").unwrap());
    let playlist = name == "index.m3u8";
    if !playlist && !SEG.is_match(name) {
        return send(404, "Not found", &[]);
    }
    let file = dir.join(name);
    let deadline = Instant::now() + Duration::from_secs(if playlist { 40 } else { 15 });
    loop {
        if let Ok(b) = tokio::fs::read(&file).await {
            if !playlist {
                return send(200, Bytes::from(b), &[("content-type", "video/mp2t")]);
            }
            if String::from_utf8_lossy(&b).contains("#EXTINF") {
                return send(200, Bytes::from(b), &[("content-type", "application/vnd.apple.mpegurl")]);
            }
        }
        // stopped meanwhile, or ffmpeg gave up
        let alive = {
            let mut j = JOB.lock().unwrap();
            match j.as_mut() {
                Some(Job { token, kind: Kind::Hls { child: Some(c), .. } }) if token == tok => matches!(c.try_wait(), Ok(None)),
                _ => false,
            }
        };
        if !alive && tokio::fs::metadata(&file).await.is_err() {
            let log = std::fs::read_to_string(dir.join("ffmpeg.log")).unwrap_or_default();
            let tail: String = log.lines().rev().take(3).collect::<Vec<_>>().into_iter().rev().collect::<Vec<_>>().join(" | ");
            *LAST_ERROR.lock().unwrap() = Some(if tail.is_empty() { "The stream could not be converted for the TV".into() } else { format!("The stream could not be converted for the TV: {tail}") });
            return send(502, "The stream could not be converted", &[]);
        }
        if Instant::now() >= deadline {
            return send(504, "The stream isn't ready yet", &[]);
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
}

/// why the last cast stopped by itself, for the page's message
static LAST_ERROR: Mutex<Option<String>> = Mutex::new(None);

/* ───────────────────────────── talking to the device ───────────────────────────── */

#[derive(Debug)]
struct AnyCert;

/// Cast devices show a certificate of their own making: the connection is encrypted, but there is nothing to check it
/// against (the device's identity comes from the local network's search, as in Google's own senders)
impl rustls::client::danger::ServerCertVerifier for AnyCert {
    fn verify_server_cert(
        &self,
        _: &rustls::pki_types::CertificateDer<'_>,
        _: &[rustls::pki_types::CertificateDer<'_>],
        _: &rustls::pki_types::ServerName<'_>,
        _: &[u8],
        _: rustls::pki_types::UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        Ok(rustls::client::danger::ServerCertVerified::assertion())
    }
    fn verify_tls12_signature(&self, _: &[u8], _: &rustls::pki_types::CertificateDer<'_>, _: &rustls::DigitallySignedStruct) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }
    fn verify_tls13_signature(&self, _: &[u8], _: &rustls::pki_types::CertificateDer<'_>, _: &rustls::DigitallySignedStruct) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }
    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        rustls::crypto::ring::default_provider().signature_verification_algorithms.supported_schemes()
    }
}

/// What the device last said
#[derive(Default)]
struct State {
    /// the Default Media Receiver running on it: its transport id and session id
    app: Option<(String, String)>,
    /// the transport we opened a virtual connection to
    joined: Option<String>,
    media_session: Option<i64>,
    player_state: String,
    idle_reason: Option<String>,
    time: f64,
    time_at: Option<Instant>,
    duration: Option<f64>,
    volume: f64,
    muted: bool,
    /// answers by requestId: LOAD_FAILED, INVALID_REQUEST…
    replies: HashMap<i64, Value>,
    closed: bool,
}

struct Conn {
    device: Device,
    tx: mpsc::UnboundedSender<proto::Msg>,
    state: Arc<Mutex<State>>,
    changed: Arc<Notify>,
    tasks: Vec<tokio::task::JoinHandle<()>>,
    next_id: i64,
    /// what plays: to show, and to start again from another point (a converted film)
    title: String,
    live: bool,
    mode: String,
    /// seconds into the film where the converted stream starts: the device counts from there
    offset: f64,
    duration: f64,
}

impl Drop for Conn {
    fn drop(&mut self) {
        for t in &self.tasks {
            t.abort();
        }
    }
}

impl Conn {
    fn send(&self, ns: &str, dest: &str, payload: Value) {
        let _ = self.tx.send(proto::Msg { source: SENDER.into(), dest: dest.into(), ns: ns.into(), payload: payload.to_string() });
    }

    fn request(&mut self, ns: &str, dest: &str, mut payload: Value) -> i64 {
        self.next_id += 1;
        payload["requestId"] = json!(self.next_id);
        self.send(ns, dest, payload);
        self.next_id
    }

    /// Waits until `done` says so (Some) or the device closed the connection
    async fn wait<T>(&self, limit: Duration, mut done: impl FnMut(&mut State) -> Option<Result<T, String>>) -> Result<T, String> {
        let deadline = tokio::time::Instant::now() + limit;
        loop {
            let notified = self.changed.notified();
            tokio::pin!(notified);
            notified.as_mut().enable();
            {
                let mut st = self.state.lock().unwrap();
                if let Some(r) = done(&mut st) {
                    return r;
                }
                if st.closed {
                    return Err(format!("{} closed the connection", self.device.name));
                }
            }
            if tokio::time::timeout_at(deadline, notified).await.is_err() {
                return Err(format!("{} didn't answer", self.device.name));
            }
        }
    }

    async fn open(device: Device) -> Result<Conn, String> {
        let provider = Arc::new(rustls::crypto::ring::default_provider());
        let config = rustls::ClientConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .map_err(|e| e.to_string())?
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(AnyCert))
            .with_no_client_auth();
        let connector = tokio_rustls::TlsConnector::from(Arc::new(config));
        let tcp = tokio::time::timeout(Duration::from_secs(8), tokio::net::TcpStream::connect((device.ip, device.port)))
            .await
            .map_err(|_| format!("{} didn't answer", device.name))?
            .map_err(|e| format!("Couldn't reach {}: {e}", device.name))?;
        let _ = tcp.set_nodelay(true);
        let name = rustls::pki_types::ServerName::IpAddress(device.ip.into());
        let tls = tokio::time::timeout(Duration::from_secs(8), connector.connect(name, tcp))
            .await
            .map_err(|_| format!("{} didn't answer", device.name))?
            .map_err(|e| format!("Couldn't connect to {}: {e}", device.name))?;
        let (mut rd, mut wr) = tokio::io::split(tls);
        let (tx, mut rx) = mpsc::unbounded_channel::<proto::Msg>();
        let state = Arc::new(Mutex::new(State { volume: 1.0, ..Default::default() }));
        let changed = Arc::new(Notify::new());

        let writer = tokio::spawn(async move {
            while let Some(m) = rx.recv().await {
                if wr.write_all(&proto::encode(&m)).await.is_err() {
                    break;
                }
            }
        });
        let reader = {
            let (state, changed, tx) = (state.clone(), changed.clone(), tx.clone());
            tokio::spawn(async move {
                loop {
                    let mut len = [0u8; 4];
                    if rd.read_exact(&mut len).await.is_err() {
                        break;
                    }
                    let len = u32::from_be_bytes(len) as usize;
                    if len > 4 * 1024 * 1024 {
                        break;
                    }
                    let mut buf = vec![0u8; len];
                    if rd.read_exact(&mut buf).await.is_err() {
                        break;
                    }
                    let Some(m) = proto::decode(&buf) else { continue };
                    let Ok(j) = serde_json::from_str::<Value>(&m.payload) else { continue };
                    if m.ns == NS_HEARTBEAT && j["type"] == "PING" {
                        let _ = tx.send(proto::Msg { source: SENDER.into(), dest: m.source.clone(), ns: NS_HEARTBEAT.into(), payload: json!({ "type": "PONG" }).to_string() });
                        continue;
                    }
                    on_message(&mut state.lock().unwrap(), &m, &j);
                    changed.notify_waiters();
                }
                state.lock().unwrap().closed = true;
                changed.notify_waiters();
            })
        };
        let heartbeat = {
            let tx = tx.clone();
            tokio::spawn(async move {
                let mut tick = tokio::time::interval(Duration::from_secs(5));
                loop {
                    tick.tick().await;
                    if tx.send(proto::Msg { source: SENDER.into(), dest: PLATFORM.into(), ns: NS_HEARTBEAT.into(), payload: json!({ "type": "PING" }).to_string() }).is_err() {
                        break;
                    }
                }
            })
        };
        let mut c = Conn {
            device,
            tx,
            state,
            changed,
            tasks: vec![writer, reader, heartbeat],
            next_id: 0,
            title: String::new(),
            live: false,
            mode: String::new(),
            offset: 0.0,
            duration: 0.0,
        };
        c.send(NS_CONNECTION, PLATFORM, json!({ "type": "CONNECT", "origin": {}, "userAgent": "AG Horizon", "senderInfo": { "sdkType": 2, "version": "15.605.1.3", "browserVersion": "44.0.2403.30", "platform": 4, "systemVersion": "Macintosh; Intel Mac OS X10_10_3", "connectionType": 1 } }));
        c.request(NS_RECEIVER, PLATFORM, json!({ "type": "GET_STATUS" }));
        Ok(c)
    }

    /// The Default Media Receiver running on the device (started if another app is open), and joined
    async fn app(&mut self) -> Result<String, String> {
        let running = self.wait(Duration::from_secs(6), |st| st.replies.contains_key(&1).then(|| Ok(st.app.clone()))).await.ok().flatten();
        let transport = match running {
            Some((t, _)) => t,
            None => {
                let id = self.request(NS_RECEIVER, PLATFORM, json!({ "type": "LAUNCH", "appId": DEFAULT_RECEIVER }));
                self.wait(Duration::from_secs(25), |st| {
                    if let Some((t, _)) = &st.app {
                        return Some(Ok(t.clone()));
                    }
                    st.replies.get(&id).filter(|r| r["type"] == "LAUNCH_ERROR").map(|r| Err(format!("The TV couldn't open the player: {}", r["reason"].as_str().unwrap_or("unknown reason"))))
                })
                .await?
            }
        };
        let joined = self.state.lock().unwrap().joined.clone();
        if joined.as_deref() != Some(&transport) {
            self.send(NS_CONNECTION, &transport, json!({ "type": "CONNECT", "origin": {} }));
            self.state.lock().unwrap().joined = Some(transport.clone());
        }
        Ok(transport)
    }

    async fn load(&mut self, url: &str, m: &Media) -> Result<(), String> {
        let transport = self.app().await?;
        let hls = url.ends_with(".m3u8");
        let mut metadata = json!({ "metadataType": 0, "title": m.title });
        if !m.subtitle.is_empty() {
            metadata["subtitle"] = json!(m.subtitle);
        }
        if m.image.starts_with("http://") || m.image.starts_with("https://") {
            metadata["images"] = json!([{ "url": m.image }]);
        }
        let mut media = json!({
            "contentId": url,
            "contentUrl": url,
            "streamType": if m.live { "LIVE" } else { "BUFFERED" },
            "contentType": if hls { "application/x-mpegURL" } else { "video/mp4" },
            "metadata": metadata,
        });
        if hls {
            media["hlsSegmentFormat"] = json!("ts");
            media["hlsVideoSegmentFormat"] = json!("mpeg2_ts");
        }
        // the converted film starts at `start`: the device counts from 0 there and is told how much is left
        let left = if hls && !m.live { m.duration - m.start } else { m.duration };
        if !m.live && left > 0.0 {
            media["duration"] = json!(left);
        }
        let current = if hls || m.live { 0.0 } else { m.start };
        {
            let mut st = self.state.lock().unwrap();
            st.media_session = None;
            st.player_state = "BUFFERING".into();
            st.idle_reason = None;
            st.time = current;
            st.time_at = None;
        }
        let id = self.request(NS_MEDIA, &transport, json!({ "type": "LOAD", "media": media, "autoplay": true, "currentTime": current }));
        self.title = m.title.clone();
        self.live = m.live;
        self.mode = if hls { "hls".into() } else { "file".into() };
        self.offset = if hls && !m.live { m.start } else { 0.0 };
        self.duration = m.duration;
        self.wait(Duration::from_secs(60), |st| {
            if let Some(r) = st.replies.remove(&id) {
                return Some(match r["type"].as_str().unwrap_or("") {
                    "MEDIA_STATUS" => Ok(()),
                    "LOAD_FAILED" => Err(match LAST_ERROR.lock().unwrap().take() {
                        Some(e) => e,
                        None => "The TV couldn't play this stream".into(),
                    }),
                    "LOAD_CANCELLED" => Err("Something else started playing on the TV".into()),
                    t => Err(format!("The TV refused the stream ({t})")),
                });
            }
            None
        })
        .await
    }

    fn media(&mut self, payload: Value) -> Result<(), String> {
        let transport = self.state.lock().unwrap().app.as_ref().map(|a| a.0.clone()).ok_or("Nothing is playing on the TV")?;
        let session = self.state.lock().unwrap().media_session.ok_or("Nothing is playing on the TV")?;
        let mut p = payload;
        p["mediaSessionId"] = json!(session);
        self.request(NS_MEDIA, &transport, p);
        Ok(())
    }

    fn status(&mut self) {
        let transport = self.state.lock().unwrap().app.as_ref().map(|a| a.0.clone());
        if let Some(t) = transport {
            self.request(NS_MEDIA, &t, json!({ "type": "GET_STATUS" }));
        }
    }

    /// Closes the player on the TV (its screen goes back to what it showed before)
    fn stop_app(&mut self) {
        let session = self.state.lock().unwrap().app.as_ref().map(|a| a.1.clone());
        if let Some(s) = session {
            self.request(NS_RECEIVER, PLATFORM, json!({ "type": "STOP", "sessionId": s }));
        }
    }
}

/// One message from the device, into the state
fn on_message(st: &mut State, m: &proto::Msg, j: &Value) {
    let typ = j["type"].as_str().unwrap_or("");
    if let Some(id) = j["requestId"].as_i64().filter(|&id| id > 0) {
        st.replies.insert(id, j.clone());
        if st.replies.len() > 64 {
            let oldest = *st.replies.keys().min().unwrap();
            st.replies.remove(&oldest);
        }
    }
    match (m.ns.as_str(), typ) {
        (NS_RECEIVER, "RECEIVER_STATUS") => {
            let s = &j["status"];
            if let Some(v) = s["volume"]["level"].as_f64() {
                st.volume = v;
            }
            if let Some(v) = s["volume"]["muted"].as_bool() {
                st.muted = v;
            }
            let app = s["applications"].as_array().and_then(|a| a.iter().find(|x| x["appId"] == DEFAULT_RECEIVER));
            st.app = app.and_then(|a| Some((a["transportId"].as_str()?.to_string(), a["sessionId"].as_str()?.to_string())));
            if st.app.is_none() {
                // our player was closed on the TV, or another app took over
                st.media_session = None;
                st.joined = None;
                if st.player_state != "IDLE" && !st.player_state.is_empty() {
                    st.player_state = "IDLE".into();
                    st.idle_reason.get_or_insert_with(|| "CANCELLED".into());
                }
            }
        }
        (NS_MEDIA, "MEDIA_STATUS") => {
            let Some(s) = j["status"].as_array() else { return };
            let Some(s) = s.first() else {
                st.media_session = None;
                return;
            };
            if let Some(id) = s["mediaSessionId"].as_i64() {
                st.media_session = Some(id);
            }
            if let Some(p) = s["playerState"].as_str() {
                st.player_state = p.to_string();
            }
            st.idle_reason = s["idleReason"].as_str().map(|s| s.to_string());
            if let Some(t) = s["currentTime"].as_f64() {
                st.time = t;
                st.time_at = Some(Instant::now());
            }
            if let Some(d) = s["media"]["duration"].as_f64().filter(|d| *d > 0.0) {
                st.duration = Some(d);
            }
            if let Some(v) = s["volume"]["level"].as_f64() {
                st.volume = v;
            }
            if let Some(v) = s["volume"]["muted"].as_bool() {
                st.muted = v;
            }
        }
        (NS_CONNECTION, "CLOSE") if st.app.as_ref().is_some_and(|a| a.0 == m.source) => {
            st.app = None;
            st.joined = None;
            st.media_session = None;
            st.player_state = "IDLE".into();
            st.idle_reason.get_or_insert_with(|| "CANCELLED".into());
        }
        _ => {}
    }
}

static CONN: tokio::sync::Mutex<Option<Conn>> = tokio::sync::Mutex::const_new(None);

fn active_device() -> Value {
    match CONN.try_lock() {
        Ok(c) => c.as_ref().map(|c| json!(c.device.id)).unwrap_or(Value::Null),
        Err(_) => Value::Null,
    }
}

pub async fn handle_start(body: Value, ffmpeg_bin: Option<String>, local: Option<&LocalFiles>) -> ApiResult<Resp> {
    let m = Media::from(&body)?;
    let id = body["device"].as_str().unwrap_or("");
    search().map_err(|e| ApiError::new(500, e))?;
    let device = devices().into_iter().find(|d| d.id == id).ok_or_else(|| ApiError::new(404, "That device is no longer on the network"))?;
    *LAST_ERROR.lock().unwrap() = None;
    let url = new_job(&m, ffmpeg_bin, local, Some(device.ip)).await?;
    let mut guard = CONN.lock().await;
    let reuse = guard.as_ref().is_some_and(|c| c.device.id == device.id && !c.state.lock().unwrap().closed);
    if !reuse {
        *guard = None;
        *guard = Some(Conn::open(device.clone()).await.map_err(|e| ApiError::new(502, e))?);
    }
    let conn = guard.as_mut().unwrap();
    if let Err(e) = conn.load(&url, &m).await {
        *guard = None;
        end_job();
        return Err(ApiError::new(502, e));
    }
    Ok(send_json(200, &json!({ "ok": true, "device": device.name })))
}

/// The stream on this computer's network address, for AirPlay from the Mac
pub async fn handle_lan(body: Value, ffmpeg_bin: Option<String>, local: Option<&LocalFiles>) -> ApiResult<Resp> {
    let m = Media::from(&body)?;
    *CONN.lock().await = None;
    let url = new_job(&m, ffmpeg_bin, local, None).await?;
    Ok(send_json(200, &json!({ "url": url })))
}

pub async fn handle_control(body: Value) -> ApiResult<Resp> {
    let action = body["action"].as_str().unwrap_or("");
    let value = body["value"].as_f64().filter(|x| x.is_finite());
    if action == "stop" || action == "release" {
        let mut g = CONN.lock().await;
        if let Some(c) = g.as_mut() {
            if action == "stop" {
                c.stop_app();
                tokio::time::sleep(Duration::from_millis(150)).await;   // sent before the connection closes
            }
        }
        *g = None;
        end_job();
        return Ok(send_json(200, &json!({ "ok": true })));
    }
    let mut g = CONN.lock().await;
    let c = g.as_mut().ok_or_else(|| ApiError::new(409, "Nothing is being cast"))?;
    let r = match action {
        "play" => c.media(json!({ "type": "PLAY" })),
        "pause" => c.media(json!({ "type": "PAUSE" })),
        "seek" => {
            let t = value.ok_or_else(|| ApiError::new(400, "No time"))?;
            let rel = (t - c.offset).max(0.0);
            c.media(json!({ "type": "SEEK", "currentTime": rel, "resumeState": "PLAYBACK_START" }))
        }
        "volume" => {
            let v = value.ok_or_else(|| ApiError::new(400, "No volume"))?.clamp(0.0, 1.0);
            c.request(NS_RECEIVER, PLATFORM, json!({ "type": "SET_VOLUME", "volume": { "level": v } }));
            Ok(())
        }
        "mute" => {
            c.request(NS_RECEIVER, PLATFORM, json!({ "type": "SET_VOLUME", "volume": { "muted": value.unwrap_or(1.0) != 0.0 } }));
            Ok(())
        }
        _ => return Err(ApiError::new(400, "Unknown action")),
    };
    r.map_err(|e| ApiError::new(409, e))?;
    Ok(send_json(200, &json!({ "ok": true })))
}

pub async fn handle_status() -> ApiResult<Resp> {
    let mut g = CONN.lock().await;
    let Some(c) = g.as_mut() else {
        return Ok(send_json(200, &json!({ "active": false, "error": LAST_ERROR.lock().unwrap().clone() })));
    };
    c.status();
    let st = c.state.lock().unwrap();
    // where it is now: the last time it said, plus the time since while it plays
    let mut t = st.time;
    if st.player_state == "PLAYING" {
        if let Some(at) = st.time_at {
            t += at.elapsed().as_secs_f64();
        }
    }
    let duration = if c.duration > 0.0 { c.duration } else { st.duration.map(|d| d + c.offset).unwrap_or(0.0) };
    let j = json!({
        "active": !st.closed,
        "device": c.device.name,
        "deviceId": c.device.id,
        "title": c.title,
        "live": c.live,
        "mode": c.mode,
        "state": st.player_state,
        "idleReason": st.idle_reason,
        "time": t + c.offset,
        "offset": c.offset,
        "duration": duration,
        "volume": st.volume,
        "muted": st.muted,
        "error": LAST_ERROR.lock().unwrap().clone(),
    });
    Ok(send_json(200, &j))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn message_round_trip() {
        let m = proto::Msg { source: SENDER.into(), dest: PLATFORM.into(), ns: NS_RECEIVER.into(), payload: json!({ "type": "GET_STATUS", "requestId": 1 }).to_string() };
        let wire = proto::encode(&m);
        let len = u32::from_be_bytes(wire[..4].try_into().unwrap()) as usize;
        assert_eq!(len, wire.len() - 4);
        assert_eq!(proto::decode(&wire[4..]), Some(m));
    }

    #[test]
    fn decode_skips_a_binary_payload() {
        // protocol_version 0, source "a", dest "b", namespace "n", payload_type BINARY (1), payload_binary [1,2,3]
        let b = [0x08, 0x00, 0x12, 1, b'a', 0x1a, 1, b'b', 0x22, 1, b'n', 0x28, 0x01, 0x3a, 3, 1, 2, 3];
        let m = proto::decode(&b).unwrap();
        assert_eq!((m.source.as_str(), m.dest.as_str(), m.ns.as_str(), m.payload.as_str()), ("a", "b", "n", ""));
        assert_eq!(proto::decode(&b[..b.len() - 1]), None);
    }

    #[test]
    fn media_status_and_the_app_closing() {
        let mut st = State::default();
        let recv = proto::Msg { source: PLATFORM.into(), ns: NS_RECEIVER.into(), ..Default::default() };
        on_message(&mut st, &recv, &json!({ "type": "RECEIVER_STATUS", "requestId": 1, "status": { "volume": { "level": 0.4, "muted": false }, "applications": [{ "appId": DEFAULT_RECEIVER, "transportId": "t-1", "sessionId": "s-1" }] } }));
        assert_eq!(st.app, Some(("t-1".into(), "s-1".into())));
        assert!(st.replies.contains_key(&1));
        assert_eq!(st.volume, 0.4);
        let media = proto::Msg { source: "t-1".into(), ns: NS_MEDIA.into(), ..Default::default() };
        on_message(&mut st, &media, &json!({ "type": "MEDIA_STATUS", "requestId": 0, "status": [{ "mediaSessionId": 7, "playerState": "PLAYING", "currentTime": 12.5, "media": { "duration": 100.0 } }] }));
        assert_eq!((st.media_session, st.player_state.as_str(), st.time, st.duration), (Some(7), "PLAYING", 12.5, Some(100.0)));
        let close = proto::Msg { source: "t-1".into(), ns: NS_CONNECTION.into(), ..Default::default() };
        on_message(&mut st, &close, &json!({ "type": "CLOSE" }));
        assert_eq!((st.app.clone(), st.media_session, st.player_state.as_str()), (None, None, "IDLE"));
    }

    #[test]
    fn hls_for_live_and_for_a_film() {
        let m = |live: bool, start: f64, video: &str| Media { url: "http://p/x.ts".into(), ua: String::new(), mode: "hls".into(), live, start, video: video.into(), audio: Some(1), apid: None, title: String::new(), subtitle: String::new(), image: String::new(), duration: 0.0 };
        let dir = std::path::Path::new("/tmp/agh-cast-x");
        let src = ffmpeg::Source::Url("http://p/x.ts".into());
        let live = hls_args(&m(true, 30.0, "copy"), &src, dir).join(" ");
        assert!(live.contains("-c:v copy") && live.contains("-map 0:a:1?") && live.contains("delete_segments") && !live.contains("-ss"));
        let film = hls_args(&m(false, 30.0, "h264"), &src, dir).join(" ");
        assert!(film.contains("-ss 30.000") && film.contains("libx264") && film.contains("-hls_playlist_type event"));
        assert!(film.ends_with("index.m3u8"));
    }

    #[tokio::test]
    async fn the_listener_serves_only_the_token() {
        *JOB.lock().unwrap() = Some(Job { token: "0123456789abcdef0123456789abcdef".into(), kind: Kind::File { url: "http://127.0.0.1:9/x.mp4".into(), ua: String::new() } });
        let req = |p: &str| hyper::Request::builder().uri(p).body(()).unwrap();
        assert_eq!(lan_handle(req("/cast/ffffffffffffffffffffffffffffffff/media")).await.status(), 404);
        assert_eq!(lan_handle(req("/api/stream?url=http://x")).await.status(), 404);
        assert_eq!(lan_handle(req("/cast/0123456789abcdef0123456789abcdef/other")).await.status(), 404);
        let opt = hyper::Request::builder().method("OPTIONS").uri("/cast/x/media").body(()).unwrap();
        assert_eq!(lan_handle(opt).await.headers().get("access-control-allow-origin").unwrap(), "*");
        end_job();
        assert_eq!(lan_handle(req("/cast/0123456789abcdef0123456789abcdef/media")).await.status(), 404);
    }

    /// A pretend Chromecast: TLS with a certificate of its own, answers LAUNCH and LOAD as the Default Media Receiver
    async fn fake_device() -> (u16, tokio::sync::mpsc::UnboundedReceiver<Value>) {
        let cert = rcgen::generate_simple_self_signed(vec!["cast".into()]).unwrap();
        let key = rustls::pki_types::PrivateKeyDer::Pkcs8(cert.key_pair.serialize_der().into());
        let config = rustls::ServerConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(vec![cert.cert.der().clone()], key)
            .unwrap();
        let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(config));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let (seen_tx, seen) = tokio::sync::mpsc::unbounded_channel();
        tokio::spawn(async move {
            let (tcp, _) = listener.accept().await.unwrap();
            let mut tls = acceptor.accept(tcp).await.unwrap();
            let mut launched = false;
            loop {
                let mut len = [0u8; 4];
                if tls.read_exact(&mut len).await.is_err() {
                    return;
                }
                let mut buf = vec![0u8; u32::from_be_bytes(len) as usize];
                tls.read_exact(&mut buf).await.unwrap();
                let m = proto::decode(&buf).unwrap();
                let j: Value = serde_json::from_str(&m.payload).unwrap();
                let _ = seen_tx.send(json!({ "ns": m.ns, "dest": m.dest, "msg": j }));
                let id = j["requestId"].clone();
                let apps = if launched { json!([{ "appId": DEFAULT_RECEIVER, "transportId": "web-1", "sessionId": "sess-1" }]) } else { json!([]) };
                let reply = match j["type"].as_str().unwrap_or("") {
                    "GET_STATUS" if m.ns == NS_RECEIVER => Some((NS_RECEIVER, PLATFORM, json!({ "type": "RECEIVER_STATUS", "requestId": id, "status": { "applications": apps, "volume": { "level": 0.5, "muted": false } } }))),
                    "LAUNCH" => {
                        launched = true;
                        Some((NS_RECEIVER, PLATFORM, json!({ "type": "RECEIVER_STATUS", "requestId": id, "status": { "applications": [{ "appId": DEFAULT_RECEIVER, "transportId": "web-1", "sessionId": "sess-1" }] } })))
                    }
                    "LOAD" => Some((NS_MEDIA, "web-1", json!({ "type": "MEDIA_STATUS", "requestId": id, "status": [{ "mediaSessionId": 3, "playerState": "PLAYING", "currentTime": 0.0 }] }))),
                    _ => None,
                };
                if let Some((ns, from, payload)) = reply {
                    let out = proto::encode(&proto::Msg { source: from.into(), dest: SENDER.into(), ns: ns.into(), payload: payload.to_string() });
                    tls.write_all(&out).await.unwrap();
                }
            }
        });
        (port, seen)
    }

    #[tokio::test]
    async fn launch_load_and_pause_on_a_device() {
        let (port, mut seen) = fake_device().await;
        let device = Device { id: "dev".into(), name: "Living room".into(), model: "Chromecast".into(), ip: IpAddr::from([127, 0, 0, 1]), port };
        let mut c = Conn::open(device).await.unwrap();
        let m = Media { url: "http://p/film.mp4".into(), ua: String::new(), mode: "file".into(), live: false, start: 42.0, video: "copy".into(), audio: None, apid: None, title: "Film".into(), subtitle: String::new(), image: "https://img/p.jpg".into(), duration: 600.0 };
        c.load("http://192.168.1.2:5000/cast/t/media", &m).await.unwrap();
        c.media(json!({ "type": "PAUSE" })).unwrap();
        let mut msgs = Vec::new();
        while msgs.iter().all(|v: &Value| v["msg"]["type"] != "PAUSE") {
            msgs.push(tokio::time::timeout(Duration::from_secs(5), seen.recv()).await.unwrap().unwrap());
        }
        let types: Vec<&str> = msgs.iter().map(|v| v["msg"]["type"].as_str().unwrap()).filter(|t| *t != "PING").collect();
        assert_eq!(types, ["CONNECT", "GET_STATUS", "LAUNCH", "CONNECT", "LOAD", "PAUSE"]);
        let load = &msgs.iter().find(|v| v["msg"]["type"] == "LOAD").unwrap()["msg"];
        assert_eq!(load["media"]["contentType"], "video/mp4");
        assert_eq!(load["media"]["streamType"], "BUFFERED");
        assert_eq!(load["currentTime"], 42.0);
        assert_eq!(load["media"]["metadata"]["images"][0]["url"], "https://img/p.jpg");
        let pause = &msgs.last().unwrap();
        assert_eq!((pause["dest"].as_str(), pause["msg"]["mediaSessionId"].as_i64()), (Some("web-1"), Some(3)));
    }
}
