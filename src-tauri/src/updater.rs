/*
 * In-app updates. The page's `updater` (tauri-shell.js): check, download, install, pushed as
 * `updater:status` events: {state: idle|checking|available|current|downloading|ready|error, version, percent, notes,
 * manual, checkedAt, message}.
 *
 * Where an update is looked for (decision 0.6):
 *   Stable  releases/latest/download/latest.json (GitHub's latest release, never a pre-release)
 *   Test    the newest published release, beta or not: the page finds it through the GitHub API (tauri-shell.js, as
 *           the Android TV app does) and passes its latest.json here. Only a latest.json from this repository's
 *           releases is accepted; anything else falls back to Stable.
 * Whatever is found, the installer is installed only if it carries a valid signature from the release key
 * (plugins.updater.pubkey in tauri.conf.json), and only if it is newer than this version.
 * AGH_UPDATER_ENDPOINT replaces the endpoint, for e2e/tauri-update.js and e2e/tauri-update-unix.js only (their test
 * builds have their own key); AGH_UPDATER_AUTO (auto_for_tests) is for the latter. Both count only in a build for the
 * tests (crate::test_env). AGH_NO_UPDATES=1 (e2e/tauri-windows.js, e2e/tauri-unix.js) finds no update, so a test of an
 * older version (main once a newer beta is out) isn't replaced by that release while it runs.
 */
use std::sync::Mutex;

use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager};
use tauri_plugin_opener::OpenerExt;
use tauri_plugin_updater::{Update, UpdaterExt};

pub const REPO: &str = "Andreas-Graesmo/AGHorizon";

fn stable_endpoint() -> String {
    format!("https://github.com/{REPO}/releases/latest/download/latest.json")
}

// the Test channel's latest.json, as the page found it: only from this repository's releases
fn accepted(url: &str) -> bool {
    let prefix = format!("https://github.com/{REPO}/releases/download/");
    // and read as written: the parser turns "%2e%2e" into ".."
    url.starts_with(&prefix)
        && url.ends_with("/latest.json")
        && !url[prefix.len()..].contains("..")
        && !url.contains(['?', '#', '\\', '%'])
        && tauri::Url::parse(url).is_ok_and(|u| u.as_str() == url)
}

#[derive(Default)]
pub struct Updater {
    channel: Mutex<String>,
    status: Mutex<Value>,
    found: Mutex<Option<Update>>,
    ready: Mutex<Option<(Update, Vec<u8>)>>,
    // this start is the app starting again by itself after installing an update (see MARK)
    just_updated: Mutex<bool>,
}

// An update installed from the app starts it again (on Windows its installer does). That start doesn't look for an
// update again: it has just taken the newest. install() writes this file (version, time) before the installer runs,
// and init() reads it once at the next start. A file, not the page's storage: on Windows the installer ends the app
// at once, before the page's storage has been written to disk.
const MARK: &str = "update-installed.json";
const MARK_FOR_MS: u64 = 5 * 60 * 1000;

fn mark_path(app: &AppHandle) -> Option<std::path::PathBuf> {
    app.path().app_local_data_dir().ok().map(|d| d.join(MARK))
}

// the mark is for this version and from the last few minutes (an install that failed and left the old version, or
// a mark left from long ago, still looks)
fn fresh(mark: &str, version: &str, now: u64) -> bool {
    let Ok(m) = serde_json::from_str::<Value>(mark) else { return false };
    let at = m.get("at").and_then(Value::as_u64).unwrap_or(0);
    m.get("version").and_then(Value::as_str) == Some(version) && at <= now && now - at < MARK_FOR_MS
}

pub fn init(app: &AppHandle) {
    let st = app.state::<Updater>();
    let version = app.package_info().version.to_string();
    *st.channel.lock().unwrap() = if version.contains('-') { "test" } else { "stable" }.into();
    *st.status.lock().unwrap() = json!({ "state": "idle" });
    if let Some(path) = mark_path(app) {
        if let Ok(mark) = std::fs::read_to_string(&path) {
            let _ = std::fs::remove_file(&path);
            *st.just_updated.lock().unwrap() = fresh(&mark, &version, now_ms());
        }
    }
}

// why updates can't be installed here ("" = they can).
fn reason() -> String {
    #[cfg(windows)]
    return String::new();
    // Linux: the updater replaces the AppImage file it was started from ($APPIMAGE), so only an AppImage in a folder
    // this user can write to updates itself
    #[cfg(target_os = "linux")]
    return match std::env::var_os("APPIMAGE").map(std::path::PathBuf::from) {
        Some(p) if p.parent().is_some_and(writable) => String::new(),
        Some(_) => "The folder this AppImage is in can't be changed: download new versions from GitHub.".into(),
        None => "Only the AppImage updates itself: download new versions from GitHub.".into(),
    };
    // macOS: the updater replaces the .app, so not while it runs from the disk image or from a copy macOS made to
    // run it from (App Translocation, for an app opened where it was downloaded), nor where it can't be written
    #[cfg(target_os = "macos")]
    return match std::env::current_exe().ok().and_then(|e| e.ancestors().nth(3).map(|p| p.to_path_buf())) {
        Some(app) if app.starts_with("/Volumes") || app.to_string_lossy().contains("/AppTranslocation/") => {
            "Move AG Horizon to the Applications folder to get new versions by itself.".into()
        }
        Some(app) if app.parent().is_some_and(writable) => String::new(),
        _ => "The folder AG Horizon is in can't be changed: download new versions from GitHub.".into(),
    };
    #[allow(unreachable_code)]
    "On this system, download new versions from GitHub.".into()
}

// a file can be made (and removed) in this folder
#[cfg(not(windows))]
fn writable(dir: &std::path::Path) -> bool {
    let probe = dir.join(format!(".agh-update-check-{}", std::process::id()));
    let ok = std::fs::OpenOptions::new().write(true).create_new(true).open(&probe).is_ok();
    let _ = std::fs::remove_file(&probe);
    ok
}

fn send(app: &AppHandle, next: Value) -> Value {
    *app.state::<Updater>().status.lock().unwrap() = next.clone();
    let _ = app.emit("updater:status", next.clone());
    next
}

fn version_of(app: &AppHandle) -> Option<String> {
    app.state::<Updater>().status.lock().unwrap().get("version").and_then(|v| v.as_str()).map(String::from)
}

fn busy(app: &AppHandle) -> bool {
    let st = app.state::<Updater>();
    let s = st.status.lock().unwrap();
    matches!(s.get("state").and_then(|v| v.as_str()), Some("downloading") | Some("ready"))
}

#[tauri::command]
pub async fn updater(app: AppHandle, op: String, args: Vec<Value>) -> Result<Value, String> {
    let st = app.state::<Updater>();
    match op.as_str() {
        "info" => Ok(json!({
            "updater": reason().is_empty(),
            "updaterReason": reason(),
            "channel": *st.channel.lock().unwrap(),
            "releasesUrl": format!("https://github.com/{REPO}/releases/latest"),
            "justUpdated": *st.just_updated.lock().unwrap(),
        })),
        "status" => Ok(st.status.lock().unwrap().clone()),
        "setChannel" => {
            let next = args.first().and_then(|v| v.as_str()).unwrap_or("");
            if (next == "stable" || next == "test") && *st.channel.lock().unwrap() != next {
                *st.channel.lock().unwrap() = next.into();
                if !busy(&app) {
                    *st.found.lock().unwrap() = None;
                    send(&app, json!({ "state": "idle" }));
                }
            }
            Ok(json!(*st.channel.lock().unwrap()))
        }
        "check" => Ok(check(&app, args.first().and_then(|v| v.as_str()).map(String::from)).await),
        "download" => Ok(download(&app).await),
        // on its own thread: the installer's hook stops the server, which waits (block_on), and that may not happen
        // on one of the async runtime's threads (found by e2e/tauri-update.js: "Cannot start a runtime from within a
        // runtime"). On Windows install() exits the process, so join() returns only if it failed.
        "install" => {
            let app2 = app.clone();
            std::thread::spawn(move || install(&app2)).join().map_err(|_| "the installer could not be started".to_string())
        }
        // the release on offer, else the newest release (or, on the Test channel, the list with the pre-releases)
        "open" => {
            let base = format!("https://github.com/{REPO}/releases");
            let state = st.status.lock().unwrap().get("state").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let url = match version_of(&app) {
                Some(v) if ["available", "downloading", "ready", "error"].contains(&state.as_str()) => format!("{base}/tag/v{v}"),
                _ if *st.channel.lock().unwrap() == "test" => base,
                _ => format!("{base}/latest"),
            };
            app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())?;
            Ok(Value::Null)
        }
        _ => Err(format!("unknown updater operation {op}")),
    }
}

async fn check(app: &AppHandle, test_manifest: Option<String>) -> Value {
    if busy(app) {
        return app.state::<Updater>().status.lock().unwrap().clone();
    }
    // the e2e tests (not tauri-update*): the app they test must not update itself to a newer release halfway
    if crate::test_env("AGH_NO_UPDATES").as_deref() == Some("1") {
        return send(app, json!({ "state": "current", "checkedAt": now_ms() }));
    }
    send(app, json!({ "state": "checking" }));
    let endpoint = crate::test_env("AGH_UPDATER_ENDPOINT").unwrap_or_else(|| {
        let on_test = *app.state::<Updater>().channel.lock().unwrap() == "test";
        match test_manifest {
            Some(url) if on_test && accepted(&url) => url,
            _ => stable_endpoint(),
        }
    });
    let found = async {
        let url = tauri::Url::parse(&endpoint).map_err(|e| e.to_string())?;
        let quit = app.clone();
        app.updater_builder()
            .endpoints(vec![url])
            .map_err(|e| e.to_string())?
            // the installer replaces the program files: the server sidecar and its ffmpeg must be gone first
            .on_before_exit(move || crate::stop_server(&quit))
            .build()
            .map_err(|e| e.to_string())?
            .check()
            .await
            .map_err(|e| e.to_string())
    }
    .await;
    match found {
        Ok(Some(update)) => {
            let next = json!({ "state": "available", "version": update.version, "notes": update.body });
            *app.state::<Updater>().found.lock().unwrap() = Some(update);
            send(app, next)
        }
        Ok(None) => send(app, json!({ "state": "current", "checkedAt": now_ms() })),
        // no latest.json there: the newest release on this channel has no build for this app
        Err(e) if e.contains("404") || e.contains("release JSON") || e.contains("ReleaseNotFound") => {
            send(app, json!({ "state": "current", "checkedAt": now_ms() }))
        }
        Err(e) => send(app, json!({ "state": "error", "message": short(&e) })),
    }
}

async fn download(app: &AppHandle) -> Value {
    let Some(update) = app.state::<Updater>().found.lock().unwrap().clone() else {
        return app.state::<Updater>().status.lock().unwrap().clone();
    };
    let version = update.version.clone();
    send(app, json!({ "state": "downloading", "version": version, "percent": 0 }));
    let (mut got, mut shown) = (0u64, 0u64);
    let progress = app.clone();
    let v = version.clone();
    let bytes = update
        .download(
            move |chunk, total| {
                got += chunk as u64;
                if let Some(total) = total.filter(|t| *t > 0) {
                    let percent = (got * 100 / total).min(100);
                    if percent != shown {
                        shown = percent;
                        send(&progress, json!({ "state": "downloading", "version": v, "percent": percent, "got": got, "total": total }));
                    }
                }
            },
            || {},
        )
        .await;
    match bytes {
        // the signature was checked by download(): a wrong or missing one is an error
        Ok(bytes) => {
            *app.state::<Updater>().ready.lock().unwrap() = Some((update, bytes));
            send(app, json!({ "state": "ready", "version": version }))
        }
        Err(e) => send(app, json!({ "state": "error", "version": version, "message": short(&e.to_string()) })),
    }
}

// runs the installer (quiet: no window of its own; the start-up window has shown the download) and exits; the
// installer starts the app again
fn install(app: &AppHandle) -> Value {
    let Some((update, bytes)) = app.state::<Updater>().ready.lock().unwrap().take() else {
        return app.state::<Updater>().status.lock().unwrap().clone();
    };
    let version = update.version.clone();
    let mark = mark_path(app);
    if let Some(path) = &mark {
        let _ = path.parent().map(std::fs::create_dir_all);
        let _ = std::fs::write(path, json!({ "version": version, "at": now_ms() }).to_string());
    }
    match update.install(&bytes) {
        // Windows exits in install(), and the installer starts the new version. macOS and Linux have replaced the
        // .app or the AppImage: start it again (through RunEvent::Exit, which stops the server first)
        Ok(()) => {
            let next = send(app, json!({ "state": "idle" }));
            app.request_restart();
            next
        }
        Err(e) => {
            if let Some(path) = &mark {
                let _ = std::fs::remove_file(path);
            }
            send(app, json!({ "state": "error", "version": version, "message": short(&e.to_string()) }))
        }
    }
}

// AGH_UPDATER_AUTO=1, for e2e/tauri-update-unix.js only (with AGH_UPDATER_ENDPOINT): at start, check, download and
// install as the page would, logging each status. WebKitGTK has no DevTools protocol for a test to drive the page
// with. Nothing is installed that the release key didn't sign.
pub fn auto_for_tests(app: &AppHandle) {
    if crate::test_env("AGH_UPDATER_AUTO").as_deref() != Some("1") {
        return;
    }
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        let log = |s: &Value| eprintln!("[updater-auto] {s}");
        let c = check(&app, None).await;
        log(&c);
        if c.get("state").and_then(|v| v.as_str()) != Some("available") {
            return;
        }
        let d = download(&app).await;
        log(&d);
        if d.get("state").and_then(|v| v.as_str()) == Some("ready") {
            let app2 = app.clone();
            let i = std::thread::spawn(move || install(&app2)).join();
            if let Ok(i) = i {
                log(&i);
            }
        }
    });
}

// The app is closing with an update downloaded: install it now, without starting the app again.
// Returns only if there was nothing to install, or it failed.
pub fn install_on_quit(app: &AppHandle) {
    let Some((update, bytes)) = app.state::<Updater>().ready.lock().unwrap().take() else { return };
    if let Err(e) = update.restart_after_install(false).install(&bytes) {
        eprintln!("[updater] could not install on quit: {e}");
    }
}

fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

fn short(s: &str) -> String {
    s.chars().take(200).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_this_repositorys_release_manifests() {
        assert!(accepted("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v3.0.0-beta.1/latest.json"));
        assert!(!accepted("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v3/other.json"));
        assert!(!accepted("https://github.com/someone/AGHorizon/releases/download/v3/latest.json"));
        assert!(!accepted("http://github.com/Andreas-Graesmo/AGHorizon/releases/download/v3/latest.json"));
        assert!(!accepted("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/../../x/latest.json"));
        assert!(!accepted("https://evil.example/https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v3/latest.json"));
        assert!(!accepted("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/%2e%2e/%2e%2e/%2e%2e/evil/repo/releases/download/v3/latest.json"));
        assert!(!accepted("https://github.com/Andreas-Graesmo/AGHorizon/releases/download/v3\\..\\x/latest.json"));
    }

    #[test]
    fn only_the_start_right_after_an_install_skips_the_check() {
        let now = 1_000_000_000;
        let mark = |v: &str, at: u64| json!({ "version": v, "at": at }).to_string();
        assert!(fresh(&mark("3.6.0", now - 20_000), "3.6.0", now));
        assert!(!fresh(&mark("3.6.0", now - 20_000), "3.5.0", now), "the install failed: still the old version");
        assert!(!fresh(&mark("3.6.0", now - 10 * 60_000), "3.6.0", now), "long ago");
        assert!(!fresh(&mark("3.6.0", now + 60_000), "3.6.0", now), "from the future");
        assert!(!fresh("not json", "3.6.0", now));
    }
}
