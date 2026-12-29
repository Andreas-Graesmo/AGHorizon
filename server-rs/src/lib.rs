//! AG Horizon's local server in Rust: the HTTP API the pages
//! work against either. No Tauri dependency: the Windows app runs it as its sidecar, and Android TV can link it.
//!
//! test/server/ checks its answers from the outside.

mod canon_table;
pub mod cast;
pub mod downloads;
pub mod epg;
pub mod ffmpeg;
pub mod local;
pub mod opensubs;
pub mod remux;
pub mod shared;
pub mod stream;
pub mod subtitles;
pub mod sync_folder;
pub mod tmdb;
pub mod ui_update;
pub mod fixtures;
pub mod util;

use http_body_util::{BodyExt, Limited};
use hyper::body::Incoming;
use hyper::{Method, Request};
use serde_json::{json, Value};
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::Duration;
use util::*;

pub struct Config {
    /// the web app (PUBLIC_DIR)
    pub public_dir: PathBuf,
    pub ffmpeg_path: Option<String>,
    pub opensubtitles_key: String,
    pub tmdb_key: String,
    /// AGH_TMDB_BASE / AGH_OPENSUBTITLES_BASE: the test suite's fakes (a test build only, util::test_env); the real
    /// services otherwise
    pub tmdb_base: String,
    pub opensubtitles_base: String,
    /// TheSportsDB (football fixtures): THESPORTSDB_API_KEY / "tsdbApiKey", else the free key; AGH_TSDB_BASE: the tests' fake
    pub tsdb_key: String,
    pub tsdb_base: String,
    /// finished downloads by id; None: /api/local answers "Not downloaded"
    pub local_files: Option<local::LocalFiles>,
    /// interface updates (ui_update.rs): where they are kept (None: none), for which kind of app ("desktop" / "tv"),
    /// the key they must be signed with and where they may come from
    pub ui_dir: Option<PathBuf>,
    pub ui_kind: &'static str,
    pub ui_pubkey: String,
    pub ui_releases: String,
    /// The desktop app's key for this start (AGH_API_KEY, made by the app for each start): the app opens the page at
    /// /?k=<key>, which turns it into a cookie, and /api/ answers only requests that carry it. Other programs and other
    /// users on the computer, which can reach 127.0.0.1 too, can then use none of it (a download, ffmpeg, the
    /// proxy). None (the tests, the TV app, where the server is inside the app): /api/ is guarded as before only.
    pub api_key: Option<String>,
}

impl Config {
    /// From the environment: PUBLIC_DIR, FFMPEG_PATH, OPENSUBTITLES_API_KEY, TMDB_API_KEY
    /// (or secrets.json next to the program: { opensubtitlesApiKey, tmdbApiKey }).
    pub fn from_env() -> Config {
        let exe_dir = std::env::current_exe().ok().and_then(|p| p.parent().map(|d| d.to_path_buf())).unwrap_or_default();
        let secrets: Value = std::fs::read_to_string(exe_dir.join("secrets.json")).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(json!({}));
        let key = |env: &str, field: &str| {
            std::env::var(env).ok().filter(|s| !s.is_empty()).unwrap_or_else(|| secrets.get(field).and_then(|v| v.as_str()).unwrap_or("").to_string())
        };
        Config {
            public_dir: std::env::var_os("PUBLIC_DIR").map(PathBuf::from).unwrap_or_else(|| exe_dir.join("public")),
            ffmpeg_path: std::env::var("FFMPEG_PATH").ok().filter(|s| !s.is_empty()),
            opensubtitles_key: key("OPENSUBTITLES_API_KEY", "opensubtitlesApiKey"),
            tmdb_key: key("TMDB_API_KEY", "tmdbApiKey"),
            tmdb_base: test_env("AGH_TMDB_BASE").unwrap_or_else(|| "https://api.themoviedb.org/3".into()),
            tsdb_key: Some(key("THESPORTSDB_API_KEY", "tsdbApiKey")).filter(|s| !s.is_empty()).unwrap_or_else(|| "123".into()),
            tsdb_base: test_env("AGH_TSDB_BASE").unwrap_or_else(|| "https://www.thesportsdb.com/api/v1/json".into()),
            opensubtitles_base: test_env("AGH_OPENSUBTITLES_BASE").unwrap_or_else(|| "https://api.opensubtitles.com/api/v1".into()),
            // with a data folder, the downloads engine runs here (main.rs) and hands out its finished files
            local_files: std::env::var_os("AGH_DATA_DIR").filter(|s| !s.is_empty()).map(|_| -> local::LocalFiles { std::sync::Arc::new(downloads::local_file) }),
            // in the app's data folder (AGH_UI_DIR for the tests); AGH_UI_PUBKEY / AGH_UI_RELEASES: the tests' own key
            // and fake releases, in a test build only (util::test_env)
            ui_dir: std::env::var_os("AGH_UI_DIR")
                .filter(|s| !s.is_empty())
                .map(PathBuf::from)
                .or_else(|| std::env::var_os("AGH_DATA_DIR").filter(|s| !s.is_empty()).map(|d| PathBuf::from(d).join("ui"))),
            ui_kind: "desktop",
            ui_pubkey: test_env("AGH_UI_PUBKEY").unwrap_or_else(|| ui_update::RELEASE_PUBKEY.into()),
            ui_releases: test_env("AGH_UI_RELEASES").unwrap_or_else(|| ui_update::RELEASES.into()),
            api_key: std::env::var("AGH_API_KEY").ok().filter(|k| k.len() >= 32 && k.bytes().all(|b| b.is_ascii_hexdigit())),
        }
    }
}

/* ─────────────────────────────── the guard ─────────────────────────────── */

/// requestAllowed(): only the app's own page. Guards against DNS rebinding and other websites using the proxy.
fn request_allowed<B>(req: &Request<B>) -> bool {
    let h = |k: &str| req.headers().get(k).and_then(|v| v.to_str().ok());
    if let Some(site) = h("sec-fetch-site") {
        if site != "same-origin" && site != "none" {
            return false;
        }
    }
    let host = h("host").unwrap_or("");
    let hostname = match host.rfind(':') {
        Some(i) if host[i + 1..].bytes().all(|b| b.is_ascii_digit()) && i + 1 < host.len() => &host[..i],
        _ => host,
    };
    if !["localhost", "127.0.0.1", "[::1]"].contains(&hostname) {
        return false;
    }
    if let Some(origin) = h("origin") {
        match url::Url::parse(origin) {
            Ok(o) => {
                let oh = match (o.host_str(), o.port()) {
                    (Some(hn), Some(p)) => format!("{hn}:{p}"),
                    (Some(hn), None) => hn.to_string(),
                    _ => return false,
                };
                if oh != host {
                    return false;
                }
            }
            Err(_) => return false,
        }
    }
    true
}

const KEY_COOKIE: &str = "agh_k";

/// A cookie's value, from the request's Cookie headers.
fn cookie<'a, B>(req: &'a Request<B>, name: &str) -> Option<&'a str> {
    req.headers()
        .get_all("cookie")
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .filter_map(|c| c.trim().split_once('='))
        .find(|(k, _)| *k == name)
        .map(|(_, v)| v)
}

/// The same text, compared in the same time whatever differs.
fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |d, (x, y)| d | (x ^ y)) == 0
}

/* ─────────────────────────────── static files ─────────────────────────────── */

fn mime(path: &Path) -> &'static str {
    match path.extension().and_then(|e| e.to_str()).map(|e| e.to_ascii_lowercase()).as_deref() {
        Some("html") => "text/html; charset=utf-8",
        Some("js") => "text/javascript; charset=utf-8",
        Some("css") => "text/css; charset=utf-8",
        Some("json") => "application/json; charset=utf-8",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        Some("ico") => "image/x-icon",
        Some("woff2") => "font/woff2",
        Some("txt") => "text/plain; charset=utf-8",
        _ => "application/octet-stream",
    }
}

/// The pages' Content-Security-Policy: scripts only the app's own (and the player libraries from the CDN, which the
/// page checks by hash, player.js), no inline script or event attribute, no plugins, never inside another site's frame.
/// Pictures, video and requests go wherever the person's playlists, guides and the services the app uses are; inline
/// styles (style="…") stay allowed; ipc: and http://ipc.localhost are Tauri's own channel to the desktop app.
const PAGE_CSP: &str = "default-src 'self'; script-src 'self' https://cdn.jsdelivr.net; style-src 'self' 'unsafe-inline'; \
    img-src * data: blob:; media-src * data: blob:; connect-src * data: blob: ipc: http://ipc.localhost; font-src 'self' data:; \
    worker-src 'self' blob:; object-src 'none'; base-uri 'self'; frame-ancestors 'none'";

/// serveStatic(): decodeURIComponent, no NUL, "/" is index.html, nothing outside the folder.
async fn serve_static(public: &Path, pathname: &str, if_none_match: Option<&str>) -> Resp {
    let Ok(p) = percent_encoding::percent_decode_str(pathname).decode_utf8() else { return send(400, "Bad request", &[]) };
    if p.contains('\0') {
        return send(400, "Bad request", &[]);
    }
    let p = if p == "/" { "/index.html".to_string() } else { p.into_owned() };
    // path.normalize(path.join(PUBLIC_DIR, p)): lexically, with "..", and on Windows "\" as a separator too
    let rel = if cfg!(windows) { p.replace('\\', "/") } else { p };
    let mut file = public.to_path_buf();
    let mut depth: isize = 0;
    for part in rel.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                depth -= 1;
                if depth < 0 {
                    return send(403, "Forbidden", &[]);
                }
                file.pop();
            }
            _ => {
                if Path::new(part).components().any(|c| !matches!(c, Component::Normal(_))) {
                    return send(403, "Forbidden", &[]); // e.g. "C:" on Windows
                }
                depth += 1;
                file.push(part);
            }
        }
    }
    let meta = match tokio::fs::metadata(&file).await {
        Ok(m) if m.is_file() => m,
        _ => return send(404, "Not found", &[]),
    };
    // a validator: the page's scripts come back as "not modified", so the web view keeps the code it compiled
    // last time instead of compiling them again on every start (which a TV feels)
    let modified = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_nanos()).unwrap_or(0);
    let etag = format!("\"{:x}-{:x}\"", meta.len(), modified);
    if if_none_match.is_some_and(|v| v.split(',').any(|t| t.trim() == etag)) {
        return hyper::Response::builder()
            .status(304)
            .header("etag", &etag)
            .header("cache-control", "no-cache")
            .body(http_body_util::Empty::new().map_err(|never| match never {}).boxed())
            .expect("valid response");
    }
    let f = match tokio::fs::File::open(&file).await {
        Ok(f) => f,
        Err(_) => return send(404, "Not found", &[]),
    };
    let body = http_body_util::StreamBody::new(futures_util::StreamExt::map(tokio_util_like::ReaderStream::new(f), |r| r.map(hyper::body::Frame::data)));
    let mut b = hyper::Response::builder()
        .status(200)
        .header("content-type", mime(&file))
        .header("content-length", meta.len().to_string())
        .header("cache-control", "no-cache")
        .header("etag", &etag);
    if mime(&file).starts_with("text/html") {
        b = b.header("content-security-policy", PAGE_CSP);
    }
    b.body(body.boxed()).expect("valid response")
}

/// A file as a stream of chunks (what tokio-util's ReaderStream does), without the extra crate.
mod tokio_util_like {
    use bytes::Bytes;
    use std::pin::Pin;
    use std::task::{Context, Poll};
    use tokio::io::{AsyncRead, ReadBuf};

    pub struct ReaderStream<R> {
        r: R,
        buf: Vec<u8>,
    }
    impl<R> ReaderStream<R> {
        pub fn new(r: R) -> Self {
            ReaderStream { r, buf: vec![0; 64 * 1024] }
        }
    }
    impl<R: AsyncRead + Unpin> futures_util::Stream for ReaderStream<R> {
        type Item = std::io::Result<Bytes>;
        fn poll_next(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Option<Self::Item>> {
            let this = &mut *self;
            let mut rb = ReadBuf::new(&mut this.buf);
            match Pin::new(&mut this.r).poll_read(cx, &mut rb) {
                Poll::Pending => Poll::Pending,
                Poll::Ready(Err(e)) => Poll::Ready(Some(Err(e))),
                Poll::Ready(Ok(())) if rb.filled().is_empty() => Poll::Ready(None),
                Poll::Ready(Ok(())) => Poll::Ready(Some(Ok(Bytes::copy_from_slice(rb.filled())))),
            }
        }
    }
}

/* ─────────────────────────────── the API ─────────────────────────────── */

/// ffmpeg(): found once; FFMPEG_PATH or "ffmpeg" on the PATH, if it runs.
async fn ffmpeg(cfg: &Config) -> Option<String> {
    static FOUND: tokio::sync::OnceCell<Option<String>> = tokio::sync::OnceCell::const_new();
    FOUND
        .get_or_init(|| async {
            let bin = cfg.ffmpeg_path.clone().unwrap_or_else(|| "ffmpeg".into());
            let mut cmd = tokio::process::Command::new(&bin);
            cmd.arg("-version").stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).kill_on_drop(true);
            match tokio::time::timeout(Duration::from_secs(8), cmd.status()).await {
                Ok(Ok(s)) if s.success() => Some(bin),
                _ => None,
            }
        })
        .await
        .clone()
}

fn parse_json_body(text: &str) -> ApiResult<Value> {
    let text = if text.is_empty() { "{}" } else { text };
    let j: Value = serde_json::from_str(text).map_err(|_| ApiError::new(400, "The request body is not valid JSON"))?;
    if !j.is_object() && !j.is_array() {
        return Err(ApiError::new(400, "The request body is not a JSON object"));
    }
    Ok(j)
}

async fn read_body(body: Incoming, limit: usize) -> ApiResult<String> {
    match Limited::new(body, limit).collect().await {
        Ok(c) => Ok(String::from_utf8_lossy(&c.to_bytes()).into_owned()),
        Err(e) if e.downcast_ref::<http_body_util::LengthLimitError>().is_some() => Err(ApiError::new(413, "Request too large")),
        Err(e) => Err(ApiError::new(400, e.to_string())),
    }
}

async fn handle_fetch(q: &Query) -> ApiResult<Resp> {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(60);
    let u = check_url(q.get("url"))?;
    let r = send_req(upstream(&u, q.get("ua"), None), Duration::from_secs(60)).await?;
    let status = r.status().as_u16();
    if !r.status().is_success() {
        return Err(ApiError::new(if status == 401 || status == 403 { status } else { 502 }, format!("Provider answered HTTP {status}")));
    }
    let buf = maybe_gunzip(read_all(r, deadline).await?)?;
    Ok(send(200, buf, &[("content-type", "text/plain; charset=utf-8")]))
}

static LOCAL_SUBS: std::sync::LazyLock<regex::Regex> = std::sync::LazyLock::new(|| regex::Regex::new(r"^/api/local/[a-f0-9]{8,32}/subs").unwrap());

pub async fn handle(cfg: Arc<Config>, req: Request<Incoming>) -> Resp {
    let (parts, body) = req.into_parts();
    let mut body = Some(body);
    let resp = route(cfg, Request::from_parts(parts, ()), &mut body).await;
    // A body no route read (a refused request, an unknown address, a POST that needs none): read and dropped before
    // the answer goes out, at most 1 MiB within 5 s. Closed with it unread, Windows resets the connection instead of
    // closing it, and the client can lose the answer (ECONNRESET).
    if let Some(b) = body {
        let _ = tokio::time::timeout(Duration::from_secs(5), Limited::new(b, 1024 * 1024).collect()).await;
    }
    resp
}

/// The routes. body: the request's body, taken by the routes that read it
async fn route(cfg: Arc<Config>, req: Request<()>, body: &mut Option<Incoming>) -> Resp {
    if !request_allowed(&req) {
        return send(403, "Forbidden", &[]);
    }
    // new URL(req.url, 'http://local'): the same parser, so the same path (dot segments removed) and query
    static BASE: OnceLock<url::Url> = OnceLock::new();
    let base = BASE.get_or_init(|| url::Url::parse("http://local").unwrap());
    let raw = req.uri().path_and_query().map(|p| p.as_str()).unwrap_or("/");
    let Ok(url) = base.join(raw) else { return send(400, "Bad request", &[]) };
    if url.host_str() != Some("local") {
        return send(400, "Bad request", &[]); // e.g. "//x": another host
    }
    let path = url.path().to_string();
    let q = Query::parse(url.query());
    let method = req.method().clone();

    if let Some(key) = cfg.api_key.as_deref() {
        // the app opening its page with this start's key: kept as a cookie the page's requests carry, and the
        // address without it
        if path == "/" && q.get("k").is_some_and(|k| same(k, key)) {
            return hyper::Response::builder()
                .status(303)
                .header("location", "/")
                .header("set-cookie", format!("{KEY_COOKIE}={key}; Path=/; HttpOnly; SameSite=Strict"))
                .header("cache-control", "no-store")
                .body(http_body_util::Empty::new().map_err(|never| match never {}).boxed())
                .expect("valid response");
        }
        if path.starts_with("/api/") && !cookie(&req, KEY_COOKIE).is_some_and(|k| same(k, key)) {
            return send(403, "Forbidden", &[]);
        }
    }

    if !path.starts_with("/api/") {
        // the pages: the built-in ones, or an interface update's (ui_update.rs)
        let root = ui_update::root().unwrap_or_else(|| cfg.public_dir.clone());
        let inm = req.headers().get("if-none-match").and_then(|v| v.to_str().ok()).map(|s| s.to_string());
        return serve_static(&root, &path, inm.as_deref()).await;
    }
    let range = req.headers().get("range").and_then(|v| v.to_str().ok()).map(|s| s.to_string());
    let agent = req.headers().get("user-agent").and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
    let result: ApiResult<Resp> = match (path.as_str(), &method) {
        ("/api/fetch", &Method::GET) => handle_fetch(&q).await,
        ("/api/epg", &Method::POST) => async {
            let body = parse_json_body(&read_body(body.take().expect("the body, once"), 32 * 1024 * 1024).await?)?;
            Ok(send_json(200, &epg::handle(body).await?))
        }
        .await,
        ("/api/stream", &Method::GET) => stream::handle_stream(&q, range).await,
        ("/api/tracks", &Method::GET) => Ok(stream::handle_tracks(&q)),
        ("/api/capabilities", &Method::GET) => Ok(send_json(
            200,
            &json!({ "ffmpeg": ffmpeg(&cfg).await.is_some(), "cast": cfg.ui_kind == "desktop", "opensubtitles": !cfg.opensubtitles_key.is_empty(), "tmdb": !cfg.tmdb_key.is_empty() }),
        )),
        ("/api/ui", &Method::GET) => Ok(send_json(200, &ui_update::status())),
        ("/api/ui/check", &Method::POST) => async {
            let body = parse_json_body(&read_body(body.take().expect("the body, once"), 16 * 1024).await?)?;
            Ok(send_json(200, &ui_update::check(body.get("url").and_then(|v| v.as_str()).unwrap_or("")).await?))
        }
        .await,
        ("/api/ui/apply", &Method::POST) => Ok(send_json(200, &ui_update::apply())),
        ("/api/ui/ok", &Method::POST) => Ok(send_json(200, &ui_update::ok())),
        ("/api/tmdb", &Method::GET) => tmdb::handle_tmdb(&cfg.tmdb_base, &cfg.tmdb_key, &q).await,
        ("/api/fixtures", &Method::GET) => fixtures::handle_fixtures(&cfg.tsdb_base, &cfg.tsdb_key, &q).await,
        ("/api/schedule", &Method::GET) => fixtures::handle_schedule(&cfg.tsdb_base, &cfg.tsdb_key, &q).await,
        ("/api/tv", &Method::GET) => fixtures::handle_tv(&cfg.tsdb_base, &cfg.tsdb_key, &q).await,
        ("/api/trending", &Method::GET) => tmdb::handle_trending(&cfg.tmdb_base, &cfg.tmdb_key).await,
        ("/api/toprated", &Method::GET) => tmdb::handle_toprated(&cfg.tmdb_base, &cfg.tmdb_key, &q).await,
        ("/api/genres", &Method::GET) => tmdb::handle_genres(&cfg.tmdb_base, &cfg.tmdb_key, &q).await,
        ("/api/probe", &Method::GET) => ffmpeg::probe(ffmpeg(&cfg).await, &q, cfg.local_files.as_ref()).await,
        ("/api/keyframe", &Method::GET) => ffmpeg::keyframe(ffmpeg(&cfg).await, &q, cfg.local_files.as_ref()).await,
        ("/api/transcode", &Method::GET) => ffmpeg::transcode(ffmpeg(&cfg).await, &q, cfg.local_files.as_ref()).await,
        ("/api/shared", &Method::GET) => shared::handle_shared(&q).await,
        // casting to a TV (cast.rs): the desktop app only
        (p, _) if p.starts_with("/api/cast/") && cfg.ui_kind != "desktop" => Ok(send(404, "Not found", &[])),
        ("/api/cast/devices", &Method::GET) => cast::handle_devices().await,
        ("/api/cast/status", &Method::GET) => cast::handle_status().await,
        ("/api/cast/start" | "/api/cast/lan" | "/api/cast/control", &Method::POST) => async {
            let body = parse_json_body(&read_body(body.take().expect("the body, once"), 64 * 1024).await?)?;
            match path.as_str() {
                "/api/cast/start" => cast::handle_start(body, ffmpeg(&cfg).await, cfg.local_files.as_ref()).await,
                "/api/cast/lan" => cast::handle_lan(body, ffmpeg(&cfg).await, cfg.local_files.as_ref()).await,
                _ => cast::handle_control(body).await,
            }
        }
        .await,
        (p, &Method::GET | &Method::HEAD) if p.starts_with("/api/remux/") => remux::logged(p, &q, range.as_deref(), method == Method::HEAD, &agent).await,
        ("/api/shared/stats", &Method::GET) => Ok(shared::handle_stats()),
        // in this order: a download's subtitles, a conversion's subtitles, then the download itself
        (p, &Method::GET) if LOCAL_SUBS.is_match(p) => local::handle_local_subs(cfg.local_files.as_ref(), ffmpeg(&cfg).await, p, &q).await,
        (p, &Method::GET) if p.starts_with("/api/tcsubs/") => local::handle_tc_subs(p).await,
        (p, &Method::GET | &Method::HEAD) if p.starts_with("/api/local/") => local::handle_local(cfg.local_files.as_ref(), p, method == Method::HEAD, range.as_deref()).await,
        (p, &Method::POST) if p.starts_with("/api/subs/") => async {
            let body = parse_json_body(&read_body(body.take().expect("the body, once"), 64 * 1024).await?)?;
            opensubs::handle(opensubs::Os { base: &cfg.opensubtitles_base, key: &cfg.opensubtitles_key }, cfg.local_files.as_ref(), p, body).await
        }
        .await,
        _ => Ok(send(404, "Not found", &[])),
    };
    let mut resp = result.unwrap_or_else(|e| error_json(&e));
    // What the API hands back is data for the page (a provider's playlist, a stream, a subtitle), never a page of
    // its own: were one ever opened as a page, it would run with no scripts and no access to the app's origin.
    let h = resp.headers_mut();
    h.insert("x-content-type-options", hyper::header::HeaderValue::from_static("nosniff"));
    h.insert("content-security-policy", hyper::header::HeaderValue::from_static("sandbox; default-src 'none'"));
    resp
}

/// Serves until the process ends. Returns the port actually used (0: any free port) once listening.
pub async fn start(cfg: Config, port: u16) -> std::io::Result<(u16, tokio::task::JoinHandle<()>)> {
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await?;
    subtitles::tc_sub_sweep();
    ui_update::init(ui_update::UiConfig {
        builtin: cfg.public_dir.clone(),
        dir: cfg.ui_dir.clone(),
        kind: cfg.ui_kind,
        pubkey: cfg.ui_pubkey.clone(),
        releases: cfg.ui_releases.clone(),
    });
    let addr = listener.local_addr()?;
    let port = addr.port();
    let cfg = Arc::new(cfg);
    let task = tokio::spawn(async move {
        let mut listener = Some(listener);
        let mut fails = 0u32;
        loop {
            // The listening socket can stop working for good: iOS takes it back from an app that was a while in the
            // background, and then every accept fails at once (the app came back without its pages' styles, and
            // this loop spun). After a few failures in a row the server listens again, on the same port.
            let Some(l) = listener.as_ref() else {
                match tokio::net::TcpListener::bind(addr).await {
                    Ok(l) => {
                        eprintln!("listening again on {addr}");
                        listener = Some(l);
                    }
                    Err(_) => tokio::time::sleep(Duration::from_millis(200)).await,
                }
                continue;
            };
            let tcp = match l.accept().await {
                Ok((tcp, _)) => {
                    fails = 0;
                    tcp
                }
                Err(e) if matches!(e.raw_os_error(), Some(23 | 24)) => {
                    tokio::time::sleep(Duration::from_millis(100)).await;   // too many open files: they close again
                    continue;
                }
                Err(e) => {
                    fails += 1;
                    if fails >= 3 {
                        eprintln!("the listening socket failed ({e}): listening again");
                        listener = None;   // closed before it is opened again
                        fails = 0;
                    } else {
                        tokio::time::sleep(Duration::from_millis(20)).await;
                    }
                    continue;
                }
            };
            let cfg = cfg.clone();
            tokio::spawn(async move {
                let svc = hyper::service::service_fn(move |req| {
                    let cfg = cfg.clone();
                    async move { Ok::<_, std::convert::Infallible>(handle(cfg, req).await) }
                });
                let _ = hyper::server::conn::http1::Builder::new().keep_alive(true).serve_connection(hyper_util::rt::TokioIo::new(tcp), svc).await;
            });
        }
    });
    Ok((port, task))
}
