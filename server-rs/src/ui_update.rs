//! Interface updates: the pages (public/) updated on their own, without a new installer, whenever a release changed
//! nothing but them. A few hundred kB instead of the whole app, with no installer window, and on a TV without
//! Android asking.
//!
//! Each release publishes, next to the installers (scripts/ui-package.js, the release workflow's `ui` job):
//!   ui.json                           {version, native: {desktop, tv}, file}
//!   AG-Horizon-UI-<version>.tar.gz    the pages, with their own ui.json inside
//!   AG-Horizon-UI-<version>.tar.gz.sig  signed with the release key, as the installers are
//! `native` identifies everything the pages talk to on each kind of app (this server, the desktop app, the TV app):
//! a hash of their sources. The pages built into this app carry the same ui.json (stamped at build time), so the
//! server knows which pages fit it: only a package with the same native id for this kind of app, and a newer version
//! than the built-in pages, is used. Anything else needs a full update, as before.
//!
//! The page asks (POST /api/ui/check {url}: that release's ui.json, from this repository's releases only); the server
//! fetches the package, checks its signature against the release key, unpacks it into its own folder (<ui dir>/<version>)
//! and uses it from the next start, or at once after POST /api/ui/apply (the page does that while nobody watches, then
//! reloads). A start with new pages counts as a try until the page says it started (POST /api/ui/ok); a version whose
//! try never said so is dropped at the next start, and the app goes back to the pages it was built with.
//!
//! GET /api/ui: {version: the pages served, builtin, ready: the newest package on disk, native, available}.

use crate::util::*;
use serde_json::{json, Value};
use std::path::{Component, Path, PathBuf};
use std::sync::{Mutex, OnceLock, RwLock};
use std::time::Duration;

/// The release key's public half: the same as plugins.updater.pubkey in src-tauri/tauri.conf.json
pub const RELEASE_PUBKEY: &str = "dW50cnVzdGVkIGNvbW1lbnQ6IG1pbmlzaWduIHB1YmxpYyBrZXk6IEYwNzRDNjZGMUU4ODUxMUIKUldRYlVZZ2ViOFowOEtNNDRnbnlYMEFydHB1NWNneTJ4QU5jWlZlaWZqR3ZTTkpPeGFOTVF2aFgK";
/// Where packages come from: this repository's releases
pub const RELEASES: &str = "https://github.com/Andreas-Graesmo/AGHorizon/releases/";

const PACKAGE_LIMIT: usize = 40 * 1024 * 1024;
const UNPACKED_LIMIT: u64 = 120 * 1024 * 1024;

pub struct UiConfig {
    /// the pages built into the app
    pub builtin: PathBuf,
    /// where packages are kept; None: no interface updates
    pub dir: Option<PathBuf>,
    /// "desktop" or "tv": which native id must match
    pub kind: &'static str,
    /// the key packages must be signed with (base64 of minisign's public key file, as Tauri has it)
    pub pubkey: String,
    /// manifests are taken from under this address only
    pub releases: String,
}

struct Ui {
    cfg: UiConfig,
    builtin_version: String,
    /// this app's native id for its kind; None: a build without one (a developer's), which never updates its pages
    native: Option<String>,
    served: RwLock<(PathBuf, String)>,
    busy: tokio::sync::Mutex<()>,
    state: Mutex<State>,
}

#[derive(Default, Clone)]
struct State {
    /// the newest checked package on disk
    ready: Option<String>,
    /// the version the page said it started with
    confirmed: Option<String>,
    /// the version tried without the page saying so yet
    tried: Option<String>,
    /// versions that didn't start: never used again
    bad: Vec<String>,
}

static UI: OnceLock<Ui> = OnceLock::new();

fn read_json(p: &Path) -> Option<Value> {
    serde_json::from_str(&std::fs::read_to_string(p).ok()?).ok()
}

fn state_file(dir: &Path) -> PathBuf {
    dir.join("state.json")
}

fn load_state(dir: &Path) -> State {
    let j = read_json(&state_file(dir)).unwrap_or(json!({}));
    let s = |k: &str| j.get(k).and_then(|v| v.as_str()).filter(|v| is_version(v)).map(String::from);
    State {
        ready: s("ready"),
        confirmed: s("confirmed"),
        tried: s("tried"),
        bad: j.get("bad").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|v| v.as_str().map(String::from)).collect()).unwrap_or_default(),
    }
}

fn save_state(dir: &Path, st: &State) {
    let j = json!({ "ready": st.ready, "confirmed": st.confirmed, "tried": st.tried, "bad": st.bad });
    let tmp = dir.join("state.json.new");
    if std::fs::create_dir_all(dir).is_ok() && std::fs::write(&tmp, j.to_string()).is_ok() {
        let _ = std::fs::rename(&tmp, state_file(dir));
    }
}

/// A version as releases are numbered (3.2.1, 3.2.1-beta.4): also safe as a folder name.
pub fn is_version(v: &str) -> bool {
    static RE: OnceLock<regex::Regex> = OnceLock::new();
    RE.get_or_init(|| regex::Regex::new(r"^\d{1,6}\.\d{1,6}\.\d{1,6}(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$").unwrap()).is_match(v)
}

/// Semantic version order: 3.2.1 > 3.2.1-beta.10 > 3.2.1-beta.9 > 3.2.0.
pub fn compare(a: &str, b: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering::*;
    let split = |v: &str| {
        let v = v.trim_start_matches(['v', 'V']);
        let (core, pre) = v.split_once('-').map(|(c, p)| (c, Some(p))).unwrap_or((v, None));
        let nums: Vec<u64> = core.split('.').map(|n| n.parse().unwrap_or(0)).collect();
        (nums, pre.map(|p| p.split('.').map(String::from).collect::<Vec<_>>()))
    };
    let (an, ap) = split(a);
    let (bn, bp) = split(b);
    for i in 0..3 {
        match an.get(i).unwrap_or(&0).cmp(bn.get(i).unwrap_or(&0)) {
            Equal => {}
            o => return o,
        }
    }
    match (ap, bp) {
        (None, None) => Equal,
        (None, Some(_)) => Greater,
        (Some(_), None) => Less,
        (Some(a), Some(b)) => {
            for (x, y) in a.iter().zip(b.iter()) {
                let o = match (x.parse::<u64>(), y.parse::<u64>()) {
                    (Ok(x), Ok(y)) => x.cmp(&y),
                    (Ok(_), Err(_)) => Less,
                    (Err(_), Ok(_)) => Greater,
                    _ => x.cmp(y),
                };
                if o != Equal {
                    return o;
                }
            }
            a.len().cmp(&b.len())
        }
    }
}

fn newer(a: &str, b: &str) -> bool {
    compare(a, b) == std::cmp::Ordering::Greater
}

/// The native id a set of pages was made for, for this kind of app.
fn native_of(j: &Value, kind: &str) -> Option<String> {
    j.get("native").and_then(|n| n.get(kind)).and_then(|v| v.as_str()).filter(|s| !s.is_empty()).map(String::from)
}

impl Ui {
    fn dir(&self) -> Option<&Path> {
        self.cfg.dir.as_deref()
    }

    /// A package on disk that this app may use: unpacked whole, made for this app, newer than its own pages.
    fn usable(&self, v: &str, st: &State) -> bool {
        let (Some(dir), Some(native)) = (self.dir(), &self.native) else { return false };
        if !is_version(v) || st.bad.iter().any(|b| b == v) || !newer(v, &self.builtin_version) {
            return false;
        }
        let at = dir.join(v);
        let Some(j) = read_json(&at.join("ui.json")) else { return false };
        j.get("version").and_then(|x| x.as_str()) == Some(v) && native_of(&j, self.cfg.kind).as_deref() == Some(native) && at.join("index.html").is_file()
    }

    fn serve(&self, path: PathBuf, version: String) {
        *self.served.write().unwrap() = (path, version);
    }

    fn served_version(&self) -> String {
        self.served.read().unwrap().1.clone()
    }

    /// Removes every package folder but these (and the state file).
    fn tidy(&self, keep: &[&str]) {
        let Some(dir) = self.dir() else { return };
        let Ok(rd) = std::fs::read_dir(dir) else { return };
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if name == "state.json" || keep.contains(&name.as_str()) {
                continue;
            }
            let p = e.path();
            let _ = if p.is_dir() { std::fs::remove_dir_all(&p) } else { std::fs::remove_file(&p) };
        }
    }

    fn status(&self) -> Value {
        let st = self.state.lock().unwrap().clone();
        let ready = st.ready.clone().filter(|v| self.usable(v, &st));
        json!({
            "version": self.served_version(),
            "builtin": self.builtin_version,
            "ready": ready,
            "native": self.native,
            "kind": self.cfg.kind,
            "available": self.native.is_some() && self.dir().is_some(),
        })
    }
}

/// At start: which pages to serve (see the top of this file).
pub fn init(cfg: UiConfig) {
    let builtin_json = read_json(&cfg.builtin.join("ui.json")).unwrap_or(json!({}));
    let builtin_version = builtin_json.get("version").and_then(|v| v.as_str()).unwrap_or("0.0.0").to_string();
    let native = native_of(&builtin_json, cfg.kind);
    let builtin = cfg.builtin.clone();
    let ui = Ui {
        cfg,
        builtin_version: builtin_version.clone(),
        native,
        served: RwLock::new((builtin, builtin_version)),
        busy: tokio::sync::Mutex::new(()),
        state: Mutex::new(State::default()),
    };
    if let Some(dir) = ui.dir().map(Path::to_path_buf) {
        let mut st = load_state(&dir);
        let mut pick = None;
        if let Some(v) = st.ready.clone() {
            if !ui.usable(&v, &st) {
                st.ready = None;
            } else if st.confirmed.as_deref() == Some(&v) {
                pick = Some(v);
            } else if st.tried.as_deref() == Some(&v) {
                // started with it once, and the page never said it started: back to the built-in pages
                eprintln!("[ui] {v} did not start: back to the built-in pages");
                st.bad.push(v);
                st.ready = None;
                st.tried = None;
            } else {
                st.tried = Some(v.clone());
                pick = Some(v);
            }
        }
        st.bad.retain(|b| newer(b, &ui.builtin_version));
        save_state(&dir, &st);
        ui.tidy(&pick.iter().map(String::as_str).collect::<Vec<_>>());
        if let Some(v) = pick {
            eprintln!("[ui] pages {v} (built in: {})", ui.builtin_version);
            ui.serve(dir.join(&v), v);
        }
        *ui.state.lock().unwrap() = st;
    }
    let _ = UI.set(ui);
}

/// The folder the pages are served from now.
pub fn root() -> Option<PathBuf> {
    UI.get().map(|u| u.served.read().unwrap().0.clone())
}

pub fn status() -> Value {
    UI.get().map(Ui::status).unwrap_or(json!({ "available": false }))
}

/// The page started with the pages it was served: they work.
pub fn ok() -> Value {
    let Some(ui) = UI.get() else { return json!({}) };
    let Some(dir) = ui.dir() else { return json!({}) };
    let v = ui.served_version();
    let mut st = ui.state.lock().unwrap();
    if v != ui.builtin_version && st.confirmed.as_deref() != Some(&v) {
        st.confirmed = Some(v);
        st.tried = None;
        save_state(dir, &st);
    }
    json!({})
}

/// Serves the newest package from now on (the page reloads after this). Not a try: only a start is (init). The app
/// may quit right after this, before the reloaded page can say it started (closing the window on Windows hides the
/// page first, and pages from 3.2.1-beta.0 and -beta.1 applied at once): that was taken for pages that don't start.
pub fn apply() -> Value {
    let Some(ui) = UI.get() else { return json!({ "state": "current" }) };
    if ui.dir().is_none() {
        return json!({ "state": "current" });
    }
    let st = ui.state.lock().unwrap();
    let Some(v) = st.ready.clone().filter(|v| ui.usable(v, &st) && *v != ui.served_version()) else { return json!({ "state": "current" }) };
    drop(st);
    let dir = ui.dir().unwrap().to_path_buf();
    ui.serve(dir.join(&v), v.clone());
    json!({ "state": "applied", "version": v })
}

fn manifest_url(ui: &Ui, url: &str) -> ApiResult<url::Url> {
    releases_url(&ui.cfg.releases, url).ok_or_else(|| ApiError::new(400, "Not an interface update from this app's releases"))
}

/// A release's ui.json under `releases`, checked as the address it is read as: the parser turns "%2e%2e" into "..",
/// so an address it would read differently from how it is written is refused.
fn releases_url(releases: &str, url: &str) -> Option<url::Url> {
    let ok = url.starts_with(releases) && url.ends_with("/ui.json") && !url[releases.len()..].contains("..") && !url.contains(['?', '#', '\\', '%']);
    url::Url::parse(url).ok().filter(|u| ok && u.as_str() == url && u.as_str().starts_with(releases))
}

async fn get(u: &url::Url, limit: usize, secs: u64) -> ApiResult<Vec<u8>> {
    let r = send_req(client().get(u.clone()).header("accept", "*/*"), Duration::from_secs(secs)).await?;
    let status = r.status().as_u16();
    if !r.status().is_success() {
        return Err(ApiError::new(if status == 404 { 404 } else { 502 }, format!("GitHub answered HTTP {status}")));
    }
    if r.content_length().is_some_and(|n| n as usize > limit) {
        return Err(ApiError::new(502, "The update is too large"));
    }
    let b = read_limited(r, tokio::time::Instant::now() + Duration::from_secs(secs), limit)
        .await
        .map_err(|e| if e.status == 502 { ApiError::new(502, "The update is too large") } else { e })?;
    Ok(b.to_vec())
}

/// The signature Tauri's signer writes (base64 of minisign's signature file), by the key Tauri has (base64 of
/// minisign's public key file).
pub fn verify(data: &[u8], sig_b64: &str, pubkey_b64: &str) -> Result<(), String> {
    use base64::Engine;
    let text = |b: &str| -> Result<String, String> {
        let raw = base64::engine::general_purpose::STANDARD.decode(b.trim()).map_err(|_| "not base64".to_string())?;
        String::from_utf8(raw).map_err(|_| "not text".to_string())
    };
    let key = minisign_verify::PublicKey::decode(&text(pubkey_b64)?).map_err(|e| format!("the release key: {e}"))?;
    let sig = minisign_verify::Signature::decode(&text(sig_b64)?).map_err(|e| format!("the signature: {e}"))?;
    key.verify(data, &sig, true).map_err(|e| format!("the signature doesn't match: {e}"))
}

/// Unpacks a .tar.gz into `to`: files and folders only, every path inside `to`, within the size limit.
pub fn unpack(bytes: &[u8], to: &Path) -> Result<(), String> {
    let mut ar = tar::Archive::new(flate2::read::GzDecoder::new(bytes));
    let mut total = 0u64;
    for e in ar.entries().map_err(|e| e.to_string())? {
        let mut e = e.map_err(|e| e.to_string())?;
        let kind = e.header().entry_type();
        let path = e.path().map_err(|e| e.to_string())?.into_owned();
        let mut rel = PathBuf::new();
        for c in path.components() {
            match c {
                Component::Normal(x) => rel.push(x),
                Component::CurDir => {}
                _ => return Err(format!("a path outside the package: {}", path.display())),
            }
        }
        if rel.as_os_str().is_empty() {
            continue;
        }
        let out = to.join(&rel);
        if kind.is_dir() {
            std::fs::create_dir_all(&out).map_err(|e| e.to_string())?;
        } else if kind.is_file() {
            total += e.size();
            if total > UNPACKED_LIMIT {
                return Err("the package is too large".into());
            }
            if let Some(p) = out.parent() {
                std::fs::create_dir_all(p).map_err(|e| e.to_string())?;
            }
            let mut f = std::fs::File::create(&out).map_err(|e| e.to_string())?;
            std::io::copy(&mut e, &mut f).map_err(|e| e.to_string())?;
        }
        // links and anything else: not in a package of ours, left out
    }
    Ok(())
}

/// Looks at a release's interface update and, when it fits this app and is newer, fetches, checks and unpacks it.
/// {state: ready | current | incompatible | unavailable, version}
pub async fn check(url: &str) -> ApiResult<Value> {
    let Some(ui) = UI.get() else { return Ok(json!({ "state": "unavailable" })) };
    let (Some(dir), Some(native)) = (ui.dir().map(Path::to_path_buf), ui.native.clone()) else {
        return Ok(json!({ "state": "unavailable" }));
    };
    let u = manifest_url(ui, url)?;
    let Ok(_busy) = ui.busy.try_lock() else { return Ok(json!({ "state": "busy" })) };
    let m: Value = serde_json::from_slice(&get(&u, 64 * 1024, 30).await?).map_err(|_| ApiError::new(502, "The update's ui.json is not valid"))?;
    let version = m.get("version").and_then(|v| v.as_str()).filter(|v| is_version(v)).ok_or_else(|| ApiError::new(502, "The update has no version"))?.to_string();
    let file = m.get("file").and_then(|v| v.as_str()).unwrap_or("");
    if !(file.starts_with("AG-Horizon-UI-") && file.ends_with(".tar.gz") && file.bytes().all(|b| b.is_ascii_alphanumeric() || b"-._".contains(&b)) && !file.contains("..")) {
        return Err(ApiError::new(502, "The update names no package"));
    }
    let ready = { ui.state.lock().unwrap().ready.clone() };
    let have = ready.clone().filter(|r| newer(r, &ui.builtin_version)).unwrap_or_else(|| ui.builtin_version.clone());
    let have = if newer(&ui.served_version(), &have) { ui.served_version() } else { have };
    if !newer(&version, &have) {
        let state = if ready.as_deref() == Some(&version) && version != ui.served_version() { "ready" } else { "current" };
        return Ok(json!({ "state": state, "version": have }));
    }
    if native_of(&m, ui.cfg.kind).as_deref() != Some(&native) {
        return Ok(json!({ "state": "incompatible", "version": version }));
    }
    if ui.state.lock().unwrap().bad.contains(&version) {
        return Ok(json!({ "state": "incompatible", "version": version }));
    }
    let base = u.join(file).map_err(|_| ApiError::new(502, "The update names no package"))?;
    let sig_url = u.join(&format!("{file}.sig")).map_err(|_| ApiError::new(502, "The update names no package"))?;
    let (pkg, sig) = tokio::try_join!(get(&base, PACKAGE_LIMIT, 180), get(&sig_url, 16 * 1024, 30))?;
    let pubkey = ui.cfg.pubkey.clone();
    let part = dir.join(format!("{version}.part"));
    let at = dir.join(&version);
    let (kind, v2, n2) = (ui.cfg.kind, version.clone(), native.clone());
    let unpacked = tokio::task::spawn_blocking(move || -> Result<(), String> {
        verify(&pkg, &String::from_utf8_lossy(&sig), &pubkey)?;
        let _ = std::fs::remove_dir_all(&part);
        std::fs::create_dir_all(&part).map_err(|e| e.to_string())?;
        let r = unpack(&pkg, &part).and_then(|()| {
            // what the signed package itself says it is
            let inner = read_json(&part.join("ui.json")).ok_or("the package has no ui.json")?;
            if inner.get("version").and_then(|v| v.as_str()) != Some(&v2) {
                return Err("the package is another version".into());
            }
            if native_of(&inner, kind).as_deref() != Some(&n2) {
                return Err("the package is for another version of the app".into());
            }
            if !part.join("index.html").is_file() {
                return Err("the package has no index.html".into());
            }
            let _ = std::fs::remove_dir_all(&at);
            std::fs::rename(&part, &at).map_err(|e| e.to_string())
        });
        if r.is_err() {
            let _ = std::fs::remove_dir_all(&part);
        }
        r
    })
    .await
    .map_err(|e| ApiError::new(500, e.to_string()))?;
    unpacked.map_err(|e| ApiError::new(502, format!("The interface update was not used: {e}")))?;
    let mut st = ui.state.lock().unwrap();
    st.ready = Some(version.clone());
    save_state(&dir, &st);
    drop(st);
    let served = ui.served_version();
    ui.tidy(&[version.as_str(), served.as_str()]);
    eprintln!("[ui] pages {version} ready");
    Ok(json!({ "state": "ready", "version": version }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions_in_release_order() {
        let order = ["3.1.9", "3.2.0-beta.1", "3.2.0-beta.2", "3.2.0-beta.10", "3.2.0", "3.2.1", "3.10.0"];
        for w in order.windows(2) {
            assert!(newer(w[1], w[0]), "{} > {}", w[1], w[0]);
            assert!(!newer(w[0], w[1]));
        }
        assert_eq!(compare("v3.2.0", "3.2.0"), std::cmp::Ordering::Equal);
        assert!(is_version("3.2.0-beta.4") && is_version("10.0.1"));
        assert!(!is_version("3.2") && !is_version("../3.2.0") && !is_version("3.2.0/x") && !is_version("3.2.0-"));
    }

    fn tar_gz(entries: &[(&str, &[u8])]) -> Vec<u8> {
        let mut b = tar::Builder::new(flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast()));
        for (name, data) in entries {
            let mut h = tar::Header::new_gnu();
            h.set_size(data.len() as u64);
            h.set_mode(0o644);
            h.set_entry_type(tar::EntryType::Regular);
            // set_path refuses "..": write the name as a hostile package would
            let raw = &mut h.as_old_mut().name;
            raw[..name.len()].copy_from_slice(name.as_bytes());
            h.set_cksum();
            b.append(&h, *data).unwrap();
        }
        b.into_inner().unwrap().finish().unwrap()
    }

    #[test]
    fn a_package_stays_in_its_folder() {
        let t = std::env::temp_dir().join(format!("agh-ui-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&t);
        std::fs::create_dir_all(&t).unwrap();
        unpack(&tar_gz(&[("./index.html", b"<p>hi"), ("./js/a.js", b"1")]), &t.join("ok")).unwrap();
        assert_eq!(std::fs::read(t.join("ok/js/a.js")).unwrap(), b"1");
        assert!(unpack(&tar_gz(&[("../evil.txt", b"x")]), &t.join("bad")).is_err());
        assert!(!t.join("evil.txt").exists());
        assert!(unpack(&tar_gz(&[("/tmp/evil.txt", b"x")]), &t.join("bad2")).is_err());
        let _ = std::fs::remove_dir_all(&t);
    }

    #[test]
    fn manifests_only_from_the_releases() {
        let ok = |u: &str| releases_url(RELEASES, u).is_some();
        assert!(ok("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v3.5.0-beta.5/ui.json"));
        assert!(!ok("https://github.com/Andreas-Graesmo/AGHorizon/releases/%2e%2e/%2e%2e/%2e%2e/evil/repo/releases/download/v9/ui.json"));
        assert!(!ok("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/../../x/ui.json"));
        assert!(!ok("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v1/%2E%2E/ui.json"));
        assert!(!ok("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v1\\..\\x/ui.json"));
        assert!(!ok("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v1/ui.json?x=/ui.json"));
        assert!(!ok("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v1/other.json"));
        assert!(!ok("https://evil.example/https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v1/ui.json"));
    }

    #[test]
    fn only_the_release_key_counts() {
        // a signature by another key, and garbage
        assert!(verify(b"data", "bm90IGEgc2lnbmF0dXJl", RELEASE_PUBKEY).is_err());
        assert!(verify(b"data", "", RELEASE_PUBKEY).is_err());
    }
}
