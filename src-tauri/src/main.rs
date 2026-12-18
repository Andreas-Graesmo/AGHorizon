// AG Horizon desktop app, the Tauri shell.
// Starts the app's own server (server-rs, the `aghorizon-server` sidecar, with the bundled ffmpeg) and shows its
// page, http://127.0.0.1:47831, in the main window. The page keeps its data in that origin's storage.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::Duration;

use serde_json::{json, Value};
use tokio::sync::oneshot;

use tauri::webview::{NewWindowFeatures, NewWindowResponse};
use tauri::{AppHandle, Manager, RunEvent, Url, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent, Wry};
use tauri_plugin_window_state::StateFlags;
use tauri_plugin_dialog::{DialogExt, MessageDialogKind};
use tauri_plugin_opener::OpenerExt;
use tauri_plugin_shell::process::{CommandChild, CommandEvent};
use tauri_plugin_shell::ShellExt;

// The page keeps playlists in localStorage, which belongs to the origin, port included: never change it.
const DEFAULT_PORT: u16 = 47831;
const START_TIMEOUT: Duration = Duration::from_secs(20);

// WebView2 flags (tested before the move to Tauri). Tauri's own defaults come first, because
// setting additional_browser_args replaces them.
#[cfg(windows)]
const BROWSER_ARGS: &str = "--disable-features=msWebOOUI,msPdfOOUI,msSmartScreenProtection \
    --enable-features=PlatformHEVCDecoderSupport --enable-blink-features=AudioVideoTracks \
    --autoplay-policy=no-user-gesture-required";

struct Server(Mutex<Option<CommandChild>>);

// Requests to the sidecar over its stdin, answered on its stdout (server-rs/src/main.rs): id → who waits for the answer.
#[derive(Default)]
struct Rpc {
    next: AtomicU64,
    pending: Mutex<HashMap<u64, oneshot::Sender<Result<Value, String>>>>,
}

// The server's key for this start (server-rs/src/lib.rs, Config::api_key): only the page the app opens gets it, so
// no other program or user on the computer can use the server's API. 32 random bytes, new at each start.
fn api_key() -> &'static str {
    static KEY: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    KEY.get_or_init(|| {
        let mut b = [0u8; 32];
        getrandom::fill(&mut b).expect("the system's random numbers");
        b.iter().map(|x| format!("{x:02x}")).collect()
    })
}

fn port() -> u16 {
    std::env::var("TUNER_PORT").ok().and_then(|p| p.parse().ok()).unwrap_or(DEFAULT_PORT)
}

mod updater;

// A build for the tests (AGH_TEST_HOOKS set when it was compiled, as the CI's test workflows do): only then do the
// environment variables that let the tests drive the app count (another update address, the DevTools port). In the
// app people install they do nothing, so nobody who can set a variable for a user can open the page to remote
// debugging or point its updates elsewhere. The server has the same (server-rs/src/util.rs).
const TEST_HOOKS: bool = option_env!("AGH_TEST_HOOKS").is_some();

pub(crate) fn test_env(name: &str) -> Option<String> {
    if TEST_HOOKS {
        std::env::var(name).ok().filter(|s| !s.is_empty())
    } else {
        None
    }
}

// the screen stays on while a video plays. tauri-shell.js asks for the Wake Lock API first
// (WebView2 grants it); WebKit (macOS, Linux) denies it, so the page falls back to this. Held until released or quit.
#[derive(Default)]
struct KeepAwake(#[cfg(not(windows))] Mutex<Option<keepawake::KeepAwake>>);

#[tauri::command]
fn keep_awake(#[allow(unused_variables)] state: tauri::State<'_, KeepAwake>, on: bool) -> Result<bool, String> {
    #[cfg(not(windows))]
    {
        let mut held = state.0.lock().unwrap_or_else(|e| e.into_inner());
        if on && held.is_none() {
            *held = Some(hold_awake()?);
        } else if !on {
            if let Some(k) = held.take() {
                // dropping it lets the screen sleep again; keepawake's Linux release unwraps the D-Bus answer, and a
                // screensaver that went away in between must not take the app down
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(move || drop(k)));
            }
        }
        Ok(held.is_some())
    }
    #[cfg(windows)]
    {
        let _ = on;
        Err("not used on Windows: WebView2 grants the Wake Lock API".into())
    }
}

// The screen on and no idle sleep. On Linux these are two services (the session's screensaver, logind on the system
// bus) and keepawake fails as a whole if either is missing, so take what the system has.
#[cfg(not(windows))]
fn hold_awake() -> Result<keepawake::KeepAwake, String> {
    let mut last = String::new();
    for (display, idle) in [(true, true), (true, false), (false, true)] {
        let made = std::panic::catch_unwind(|| {
            keepawake::Builder::default()
                .display(display)
                .idle(idle)
                .reason("Playing video")
                .app_name("AG Horizon")
                .app_reverse_domain("app.aghorizon.desktop")
                .create()
        });
        match made {
            Ok(Ok(k)) => return Ok(k),
            Ok(Err(e)) => last = e.to_string(),
            Err(_) => last = "keepawake panicked".into(),
        }
    }
    Err(last)
}

fn main() {
    tauri::Builder::default()
        // first, as its docs ask: a second launch focuses this one (two copies would fight over the port)
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| focus_main(app)))
        .plugin(tauri_plugin_shell::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        // size, position and maximised; not VISIBLE: the page shows the window when drawn
        .plugin(
            tauri_plugin_window_state::Builder::default()
                .with_state_flags(StateFlags::SIZE | StateFlags::POSITION | StateFlags::MAXIMIZED)
                .with_denylist(&["pip", "mirror", "splash"])
                .build(),
        )
        .manage(Server(Mutex::new(None)))
        .manage(Rpc::default())
        .manage(updater::Updater::default())
        .manage(KeepAwake::default())
        .invoke_handler(tauri::generate_handler![downloads, sync, popups, keep_awake, splash, main_window, updater::updater])
        .setup(|app| {
            updater::init(app.handle());
            updater::auto_for_tests(app.handle());
            open_splash(app.handle());
            start_server(app.handle().clone())?;
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building AG Horizon")
        .run(|app, event| match event {
            // macOS: closing the window leaves the app in the Dock (owner's decision);
            // Cmd+Q, an update's restart (an exit code) and the other systems quit
            #[cfg(target_os = "macos")]
            RunEvent::ExitRequested { code: None, api, .. } => api.prevent_exit(),
            // clicking the Dock icon brings the window back (a new one)
            #[cfg(target_os = "macos")]
            RunEvent::Reopen { .. } => match app.get_webview_window("main") {
                Some(w) => {
                    let _ = w.unminimize();
                    let _ = w.show();
                    let _ = w.set_focus();
                }
                None => {
                    if let Err(e) = open_main(app, port()) {
                        eprintln!("could not open the window again: {e}");
                    }
                }
            },
            RunEvent::Exit => {
                stop_server(app);
                updater::install_on_quit(app);   // exits if an update was waiting
            }
            _ => {}
        });
}

fn focus_main(app: &AppHandle) {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
    }
}

/* ───────────────────────── the server sidecar ───────────────────────── */

fn start_server(app: AppHandle) -> Result<(), Box<dyn std::error::Error>> {
    let port = port();
    let public = app.path().resource_dir().map_err(|e| format!("the resource folder: {e}"))?.join("public");
    // externalBin programs sit next to the app's executable, without the target triple
    let exe_dir = std::env::current_exe().map_err(|e| format!("the program's path: {e}"))?.parent().map(|p| p.to_path_buf()).unwrap_or_default();
    let ffmpeg = exe_dir.join(if cfg!(windows) { "ffmpeg.exe" } else { "ffmpeg" });

    // the downloads list and the sync folder setting live in the app's data folder
    let data_dir = app.path().app_data_dir().map_err(|e| format!("the data folder: {e}"))?;
    std::fs::create_dir_all(&data_dir).map_err(|e| format!("the data folder {}: {e}", data_dir.display()))?;
    // only this user: it holds the downloads list (provider addresses, logins included) and, on a Linux without a
    // keychain, the sync code
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&data_dir, std::fs::Permissions::from_mode(0o700));
    }
    let documents = app.path().document_dir().unwrap_or_else(|_| data_dir.clone());
    let mut envs: Vec<(String, String)> = vec![
        ("PUBLIC_DIR".into(), public.to_string_lossy().into_owned()),
        ("FFMPEG_PATH".into(), ffmpeg.to_string_lossy().into_owned()),
        ("AGH_DATA_DIR".into(), data_dir.to_string_lossy().into_owned()),
        ("AGH_DOCUMENTS_DIR".into(), documents.to_string_lossy().into_owned()),
        ("AGH_API_KEY".into(), api_key().to_string()),
    ];
    // API keys: set at build time by CI from its secrets (or by whoever builds it, as env)
    if let Some(k) = option_env!("TMDB_API_KEY") {
        envs.push(("TMDB_API_KEY".into(), k.into()));
    }
    if let Some(k) = option_env!("OPENSUBTITLES_API_KEY") {
        envs.push(("OPENSUBTITLES_API_KEY".into(), k.into()));
    }

    // stdin stays open while the app runs: the server exits when it closes
    let (mut rx, child) = app
        .shell()
        .sidecar("aghorizon-server")?
        .args([port.to_string()])
        .envs(envs)
        .spawn()?;
    #[cfg(windows)]
    job::contain(child.pid());
    *app.state::<Server>().0.lock().unwrap() = Some(child);

    let started = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let flag = started.clone();
    let app2 = app.clone();
    tauri::async_runtime::spawn(async move {
        while let Some(event) = rx.recv().await {
            match event {
                CommandEvent::Stdout(line) => {
                    let line = String::from_utf8_lossy(&line).trim().to_string();
                    if let Some(rest) = line.strip_prefix("RPC ") {
                        answer(&app2, rest);
                        continue;
                    }
                    if let Some(rest) = line.strip_prefix("EVENT ") {
                        if let Ok(ev) = serde_json::from_str::<Value>(rest) {
                            if let Some(name) = ev["name"].as_str() {
                                let _ = tauri::Emitter::emit_to(&app2, "main", name, ev["payload"].clone());
                            }
                        }
                        continue;
                    }
                    if flag.load(std::sync::atomic::Ordering::SeqCst) {
                        continue;
                    }
                    if let Some(p) = line.strip_prefix("READY ") {
                        flag.store(true, std::sync::atomic::Ordering::SeqCst);
                        if let Err(e) = open_main(&app2, p.parse().unwrap_or(port)) {
                            fail(&app2, &format!("The window could not be opened: {e}"));
                        }
                    } else if line.starts_with("ERROR") {
                        let msg = if line.contains("EADDRINUSE") {
                            format!("Port {port} is used by another program. Close it, or start AG Horizon with the environment variable TUNER_PORT set to a free port number (your saved playlists are tied to the port, so keep using the same one).")
                        } else {
                            line.clone()
                        };
                        fail(&app2, &msg);
                    }
                }
                CommandEvent::Stderr(line) => eprintln!("[server] {}", String::from_utf8_lossy(&line).trim_end()),
                CommandEvent::Terminated(status) => {
                    if !flag.load(std::sync::atomic::Ordering::SeqCst) {
                        fail(&app2, &format!("The app's server stopped while starting ({status:?})."));
                    } else {
                        eprintln!("[server] stopped: {status:?}");
                    }
                    break;
                }
                _ => {}
            }
        }
    });

    let app3 = app.clone();
    tauri::async_runtime::spawn(async move {
        tokio_sleep(START_TIMEOUT).await;
        if !started.load(std::sync::atomic::Ordering::SeqCst) {
            fail(&app3, "The app's server did not start in time.");
        }
    });
    Ok(())
}

pub(crate) fn stop_server(app: &AppHandle) {
    // already stopped (the updater stops it before its installer runs, then the app exits)
    if app.state::<Server>().0.lock().unwrap().is_none() {
        return;
    }
    // first ask: the downloads engine marks what was downloading to carry on next time, saves, and exits
    let asked = tauri::async_runtime::block_on(async {
        tokio::time::timeout(Duration::from_millis(1500), rpc(app, "quit", json!([]))).await
    });
    if asked.is_err() {
        eprintln!("[server] did not answer quit in time");
    }
    if let Some(child) = app.state::<Server>().0.lock().unwrap().take() {
        let _ = child.kill();
    }
}

/* ───────────────────────── talking to the sidecar ───────────────────────── */

async fn rpc(app: &AppHandle, cmd: &str, args: Value) -> Result<Value, String> {
    let state = app.state::<Rpc>();
    let id = state.next.fetch_add(1, Ordering::SeqCst) + 1;
    let (tx, rx) = oneshot::channel();
    state.pending.lock().unwrap().insert(id, tx);
    let msg = format!("{}\n", json!({ "id": id, "cmd": cmd, "args": args }));
    {
        let mut server = app.state::<Server>().inner().0.lock().unwrap();
        let child = server.as_mut().ok_or("the app's server is not running")?;
        child.write(msg.as_bytes()).map_err(|e| e.to_string())?;
    }
    match tokio::time::timeout(Duration::from_secs(60), rx).await {
        Ok(Ok(answer)) => answer,
        Ok(Err(_)) => Err("no answer from the app's server".into()),
        Err(_) => {
            state.pending.lock().unwrap().remove(&id);
            Err("the app's server did not answer in time".into())
        }
    }
}

fn answer(app: &AppHandle, text: &str) {
    let Ok(m) = serde_json::from_str::<Value>(text) else { return };
    let Some(id) = m["id"].as_u64() else { return };
    let waiting = app.state::<Rpc>().pending.lock().unwrap().remove(&id);
    if let Some(tx) = waiting {
        let result = if m["ok"].as_bool() == Some(true) {
            Ok(m["result"].clone())
        } else {
            Err(m["error"].as_str().unwrap_or("error").to_string())
        };
        let _ = tx.send(result);
    }
}

async fn pick_folder(app: &AppHandle, title: &str, start: Option<String>) -> Option<String> {
    let (tx, rx) = oneshot::channel();
    let mut dialog = app.dialog().file().set_title(title).set_can_create_directories(true);
    if let Some(dir) = start.filter(|d| std::path::Path::new(d).is_dir()) {
        dialog = dialog.set_directory(dir);
    }
    if let Some(w) = app.get_webview_window("main") {
        dialog = dialog.set_parent(&w);
    }
    dialog.pick_folder(move |p| {
        let _ = tx.send(p.and_then(|p| p.into_path().ok()).map(|p| p.to_string_lossy().into_owned()));
    });
    rx.await.ok().flatten()
}

/* ───────────────────────── commands for the page (public/js/tauri-shell.js) ───────────────────────── */

// Downloads (the page's `downloads.*`). The engine runs in the server sidecar (server-rs/src/downloads.rs); the
// folder dialog and Explorer are here. Only these operations exist: the page can't reach anything else.
#[tauri::command]
async fn downloads(app: AppHandle, op: String, args: Vec<Value>) -> Result<Value, String> {
    match op.as_str() {
        "list" | "orphans" | "adopt" | "add" | "pause" | "resume" | "reorder" | "remove" | "setOption" | "setWatching" => {
            rpc(&app, &format!("downloads.{op}"), Value::Array(args)).await
        }
        "chooseFolder" => {
            let current = rpc(&app, "downloads.currentFolder", json!([])).await?;
            match pick_folder(&app, "Choose the download folder", current.as_str().map(String::from)).await {
                Some(folder) => rpc(&app, "downloads.setFolder", json!([folder])).await,
                None => Ok(Value::Null),
            }
        }
        "reveal" => {
            let target = rpc(&app, "downloads.revealTarget", Value::Array(args)).await?;
            let result = match target["file"].as_str() {
                Some(file) => app.opener().reveal_item_in_dir(file),
                None => app.opener().open_path(target["folder"].as_str().unwrap_or_default(), None::<&str>),
            };
            result.map(|_| Value::Null).map_err(|e| e.to_string())
        }
        "openFolder" => {
            let folder = rpc(&app, "downloads.ensureFolder", json!([])).await?;
            // '' when it worked, else the error text
            Ok(json!(app.opener().open_path(folder.as_str().unwrap_or_default(), None::<&str>).err().map(|e| e.to_string()).unwrap_or_default()))
        }
        _ => Err(format!("unknown downloads operation {op}")),
    }
}

// Sync (the page's `sync.*`): the code in the system's keychain, the folder through the sidecar
// (desktop/sync-folder.js). The encrypted files travel as base64.
async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
    tauri::async_runtime::spawn_blocking(f).await.expect("a keychain call panicked")
}

#[tauri::command]
async fn sync(app: AppHandle, op: String, args: Vec<Value>) -> Result<Value, String> {
    match op.as_str() {
        "info" => {
            let mut info = rpc(&app, "sync.info", json!([])).await?;
            info["keychain"] = json!(blocking(code_store::secure).await);
            Ok(info)
        }
        // the keychain calls block (and on Linux run D-Bus on their own): not on the async runtime's threads
        "getCode" => {
            let a = app.clone();
            blocking(move || code_store::get(&a)).await.map(Value::String)
        }
        "setCode" => {
            let (a, code) = (app.clone(), args.first().and_then(|v| v.as_str()).unwrap_or_default().to_string());
            blocking(move || code_store::set(&a, &code)).await.map(|_| Value::Null)
        }
        "chooseFolder" => {
            let current = rpc(&app, "sync.info", json!([])).await?;
            match pick_folder(&app, "Choose a folder to sync through", current["folder"].as_str().map(String::from)).await {
                Some(folder) => rpc(&app, "sync.setFolder", json!([folder])).await,
                None => Ok(json!("")),
            }
        }
        "folderList" | "folderPut" | "folderRemove" => rpc(&app, &format!("sync.{op}"), Value::Array(args)).await,
        _ => Err(format!("unknown sync operation {op}")),
    }
}

// The sync code, kept in the system's keychain (Windows Credential Manager, the macOS
// Keychain, the Secret Service on Linux: GNOME Keyring, KWallet), and on a Linux without one in a file in the app's
// data folder.
mod code_store {
    use tauri::AppHandle;
    #[cfg(target_os = "linux")]
    use tauri::Manager;

    fn entry() -> Result<keyring::Entry, keyring::Error> {
        keyring::Entry::new("AG Horizon", "sync-code")
    }

    // the keychain answers (Linux: a Secret Service is running); else the file
    #[cfg(target_os = "linux")]
    fn keychain() -> bool {
        static OK: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
        *OK.get_or_init(|| match entry() {
            Ok(e) => !matches!(e.get_password(), Err(keyring::Error::PlatformFailure(_)) | Err(keyring::Error::NoStorageAccess(_))),
            Err(_) => false,
        })
    }
    #[cfg(not(target_os = "linux"))]
    fn keychain() -> bool {
        true
    }

    pub fn secure() -> bool {
        keychain()
    }

    pub fn get(#[allow(unused_variables)] app: &AppHandle) -> Result<String, String> {
        #[cfg(target_os = "linux")]
        if !keychain() {
            return Ok(std::fs::read_to_string(file(app)?).unwrap_or_default());
        }
        match entry().and_then(|e| e.get_password()) {
            Ok(code) => Ok(code),
            Err(keyring::Error::NoEntry) => Ok(String::new()),
            Err(e) => Err(e.to_string()),
        }
    }

    pub fn set(#[allow(unused_variables)] app: &AppHandle, code: &str) -> Result<(), String> {
        #[cfg(target_os = "linux")]
        if !keychain() {
            let f = file(app)?;
            return if code.is_empty() {
                let _ = std::fs::remove_file(f);
                Ok(())
            } else {
                write_private(&f, code).map_err(|e| e.to_string())
            };
        }
        let e = entry().map_err(|e| e.to_string())?;
        if code.is_empty() {
            match e.delete_credential() {
                Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
                Err(err) => Err(err.to_string()),
            }
        } else {
            e.set_password(code).map_err(|e| e.to_string())
        }
    }

    // readable by this user only (0600), also when the file was there before
    #[cfg(target_os = "linux")]
    fn write_private(f: &std::path::Path, text: &str) -> std::io::Result<()> {
        use std::io::Write;
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        let mut file = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(f)?;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
        file.write_all(text.as_bytes())
    }

    #[cfg(target_os = "linux")]
    fn file(app: &AppHandle) -> Result<std::path::PathBuf, String> {
        Ok(app.path().app_data_dir().map_err(|e| e.to_string())?.join("sync-code"))
    }
}

// Tell the person, then quit. AGH_NO_DIALOG=1 (tests): just print it.
// Only once: stopping the server below makes it report its end too.
static FAILED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
fn fail(app: &AppHandle, message: &str) {
    if FAILED.swap(true, std::sync::atomic::Ordering::SeqCst) {
        return;
    }
    eprintln!("AG Horizon could not start: {message}");
    if let Some(w) = app.get_webview_window("splash") {
        let _ = w.destroy();
    }
    if std::env::var("AGH_NO_DIALOG").is_err() {
        app.dialog()
            .message(message)
            .title("AG Horizon could not start")
            .kind(MessageDialogKind::Error)
            .blocking_show();
    }
    stop_server(app);
    app.exit(1);
}

async fn tokio_sleep(d: Duration) {
    tokio::time::sleep(d).await;   // a timer on the runtime: no thread held for the wait
}

/* ───────────────────────── the main window ───────────────────────── */

fn open_main(app: &AppHandle, port: u16) -> tauri::Result<()> {
    let origin = format!("http://127.0.0.1:{port}");
    // with this start's key: the server keeps it as the page's cookie and sends the page on to "/"
    let url: Url = format!("{origin}/?k={}", api_key()).parse().expect("valid url");
    let (nav_app, popup_app, nav_origin, popup_origin) = (app.clone(), app.clone(), origin.clone(), origin);

    #[allow(unused_mut)]
    let mut builder = WebviewWindowBuilder::new(app, "main", WebviewUrl::External(url))
        .title("AG Horizon")
        .inner_size(1280.0, 800.0)
        .min_inner_size(760.0, 520.0)
        .background_color(tauri::window::Color(0x0c, 0x0e, 0x12, 0xff))
        // the app's own top bar is the title bar, with HTML window buttons
        .decorations(false)
        .shadow(true)
        .visible(false) // shown by the page once it has drawn (tauri-shell.js ready()), or after 5 s
        .disable_drag_drop_handler() // the page reads dropped .m3u files itself (boot.js)
        // stay on the app's own page; real links go to the system browser 
        .on_navigation(move |u| {
            let own = u.origin().ascii_serialization() == nav_origin;
            if !own && (u.scheme() == "http" || u.scheme() == "https") {
                let _ = nav_app.opener().open_url(u.as_str(), None::<&str>);
            }
            own
        })
        // window.open: picture-in-picture and the mirror window;
        // other web links (trailers) open in the system browser
        .on_new_window(move |u, features| {
            if u.as_str() == "about:blank" || (u.origin().ascii_serialization() == popup_origin && u.path() == "/mirror.html") {
                return popup(&popup_app, &u, features);
            }
            if u.scheme() == "http" || u.scheme() == "https" {
                let _ = popup_app.opener().open_url(u.as_str(), None::<&str>);
            }
            NewWindowResponse::Deny
        });

    // 9.7 macOS: the system's traffic lights over the top bar's left end, (titleBarStyle
    // 'hidden'); the top bar stays the title bar (tauri-shell.js leaves room for them and adds no buttons)
    #[cfg(target_os = "macos")]
    {
        builder = builder
            .decorations(true)
            .title_bar_style(tauri::TitleBarStyle::Overlay)
            .hidden_title(true)
            // centred in the 42 px top bar (--topbar in style.css)
            .traffic_light_position(tauri::LogicalPosition::new(14.0, 21.0));
    }

    #[cfg(windows)]
    {
        builder = builder.additional_browser_args(&browser_args());
    }

    let window = builder.build()?;
    // closing the app window takes picture-in-picture, the mirror and the start-up window (closed early) with it
    let a = app.clone();
    window.on_window_event(move |e| {
        if let WindowEvent::Destroyed = e {
            for label in ["pip", "mirror", "splash"] {
                if let Some(w) = a.get_webview_window(label) {
                    let _ = w.destroy();
                }
            }
        }
    });
    // the page shows it (splash "done") once drawn, or after its update check; if it never says anything, after 8 s
    let a = app.clone();
    tauri::async_runtime::spawn(async move {
        tokio_sleep(Duration::from_secs(8)).await;
        if !SPLASH_DRIVEN.load(Ordering::SeqCst) {
            splash_done(&a);
        }
        let _ = window; // kept until then
    });
    Ok(())
}

/* ───────────────────────── the main window on one screen ───────────────────────── */

// The screen most of the window is on (by area). Windows' own "nearest" screen and a window across two screens with
// different scaling made full screen come out the wrong size and in the wrong place (between the owner's two screens).
fn best_screen(w: &WebviewWindow) -> Option<tauri::Monitor> {
    let (pos, size) = (w.outer_position().ok()?, w.outer_size().ok()?);
    let (x0, y0, x1, y1) = (pos.x as i64, pos.y as i64, pos.x as i64 + size.width as i64, pos.y as i64 + size.height as i64);
    let area = |m: &tauri::Monitor| {
        let (p, s) = (m.position(), m.size());
        let w = (x1.min(p.x as i64 + s.width as i64) - x0.max(p.x as i64)).max(0);
        let h = (y1.min(p.y as i64 + s.height as i64) - y0.max(p.y as i64)).max(0);
        w * h
    };
    let all = w.available_monitors().ok()?;
    all.iter().max_by_key(|m| area(m)).filter(|m| area(m) > 0).cloned().or_else(|| w.current_monitor().ok().flatten())
}

// A window lying across two screens (as it was left, or restored by window-state) moves onto the one most of it is on,
// smaller if it doesn't fit there.
fn keep_on_one_screen(w: &WebviewWindow) {
    if w.is_fullscreen().unwrap_or(false) || w.is_maximized().unwrap_or(false) {
        return;
    }
    let Some(m) = best_screen(w) else { return };
    fit_into(w, area_of(&m));
}

// A screen's work area (without the taskbar): x, y, width, height, physical pixels
type Area = (i32, i32, i32, i32);

fn area_of(m: &tauri::Monitor) -> Area {
    let wa = *m.work_area();
    (wa.position.x, wa.position.y, wa.size.width as i32, wa.size.height as i32)
}

// The window wholly inside the area: moved in, smaller if it doesn't fit
fn fit_into(w: &WebviewWindow, (ax, ay, aw, ah): Area) {
    let (Ok(pos), Ok(size)) = (w.outer_position(), w.outer_size()) else { return };
    let (ww, wh) = ((size.width as i32).min(aw), (size.height as i32).min(ah));
    let x = pos.x.clamp(ax, ax + aw - ww);
    let y = pos.y.clamp(ay, ay + ah - wh);
    if (x, y, ww, wh) == (pos.x, pos.y, size.width as i32, size.height as i32) {
        return;
    }
    if (ww, wh) != (size.width as i32, size.height as i32) {
        let _ = w.set_size(tauri::PhysicalSize::new(ww as u32, wh as u32));
    }
    let _ = w.set_position(tauri::PhysicalPosition::new(x, y));
}

// Where the window was before full screen, to go back there
struct Windowed {
    pos: tauri::PhysicalPosition<i32>,
    size: tauri::PhysicalSize<u32>,
    maximized: bool,
    screen: Area, // the screen it went full screen on, to come back to
}
static WINDOWED: Mutex<Option<Windowed>> = Mutex::new(None);

// The page's player (or a Multi view picture) went full screen, or came out of it (tauri-shell.js). Full screen: on
// the screen most of the window is on, all of it – the window first moves wholly onto that screen (taking on its
// scaling) and only then goes full screen; no minimum size meanwhile (760 wide is more than a portrait screen at
// 200 %). Back: where it was, as big as it was.
#[tauri::command]
async fn main_window(app: AppHandle, op: String) -> Result<(), String> {
    let w = app.get_webview_window("main").ok_or("no window")?;
    let e = |e: tauri::Error| e.to_string();
    match op.as_str() {
        "fullscreen" => {
            if w.is_fullscreen().unwrap_or(false) {
                return Ok(());
            }
            let m = best_screen(&w).ok_or("no screen")?;
            let maximized = w.is_maximized().unwrap_or(false);
            let (pos, size) = (w.outer_position().map_err(e)?, w.outer_size().map_err(e)?);
            *WINDOWED.lock().unwrap() = Some(Windowed { pos, size, maximized, screen: area_of(&m) });
            w.set_min_size(None::<tauri::Size>).map_err(e)?;
            if maximized {
                w.unmaximize().map_err(e)?;
            }
            w.set_position(*m.position()).map_err(e)?;
            w.set_size(*m.size()).map_err(e)?;
            tokio_sleep(Duration::from_millis(60)).await;   // the new screen's scaling arrives first
            w.set_fullscreen(true).map_err(e)
        }
        "windowed" => {
            w.set_fullscreen(false).map_err(e)?;
            let saved = WINDOWED.lock().unwrap().take();
            if let Some(s) = saved {
                tokio_sleep(Duration::from_millis(60)).await;
                if s.maximized {
                    // Not to the maximized bounds: they hang over the screen's edges, onto the next screen, and with
                    // two scalings the window came back across both screens, not maximized (#66). Inside its screen
                    // first, then maximized there.
                    let (ax, ay, aw, ah) = s.screen;
                    let (ww, wh) = (aw * 4 / 5, ah * 4 / 5);
                    let _ = w.set_position(tauri::PhysicalPosition::new(ax + (aw - ww) / 2, ay + (ah - wh) / 2));
                    let _ = w.set_size(tauri::PhysicalSize::new(ww as u32, wh as u32));
                    tokio_sleep(Duration::from_millis(60)).await; // the screen's scaling arrives first
                    let _ = w.maximize();
                } else {
                    let _ = w.set_position(s.pos);
                    let _ = w.set_size(s.size);
                }
                // Once it has settled: maximized if it was, else wholly on the screen it was on
                tokio_sleep(Duration::from_millis(250)).await;
                if w.is_fullscreen().unwrap_or(false) {
                    // full screen again meanwhile
                } else if s.maximized {
                    if !w.is_maximized().unwrap_or(false) {
                        let _ = w.maximize();
                    }
                } else {
                    fit_into(&w, s.screen);
                }
            }
            // the minimum size again, but never more than the screen (a portrait screen at 200 % is 720 wide)
            let fit = best_screen(&w).map(|m| m.work_area().size.to_logical::<f64>(m.scale_factor())).map(|s| (s.width, s.height)).unwrap_or((760.0, 520.0));
            let _ = w.set_min_size(Some(tauri::LogicalSize::new(760f64.min(fit.0), 520f64.min(fit.1))));
            Ok(())
        }
        _ => Err(format!("unknown main_window operation {op}")),
    }
}

/* ───────────────────────── the start-up window ───────────────────────── */

// Like Discord's: a small window at once, while the server starts and the page looks for an update (ui.js
// updStartup), with that update's progress. The main window shows when the page says it is ready ("done"), or
// when Later is pressed in this one. loading/splash.html, built into the app.
// Every window's WebView2 shares one browser process (the same data folder), and it must be started with the same
// arguments each time: a window with others fails to open (0x8007139F). The start-up window, the first, sets them.
#[cfg(windows)]
fn browser_args() -> String {
    let mut args = BROWSER_ARGS.to_string();
    // tests drive the page through the Chrome DevTools Protocol (e2e/tauri-windows.js)
    if let Some(p) = test_env("AGH_DEVTOOLS_PORT").filter(|p| p.bytes().all(|b| b.is_ascii_digit())) {
        args.push_str(&format!(" --remote-debugging-port={p}"));
    }
    args
}

static SPLASH_DRIVEN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

fn open_splash(app: &AppHandle) {
    #[allow(unused_mut)]
    let mut builder = WebviewWindowBuilder::new(app, "splash", WebviewUrl::App("splash.html".into()))
        .title("AG Horizon")
        .inner_size(300.0, 340.0)
        .resizable(false)
        .maximizable(false)
        .decorations(false)
        .shadow(true)
        .center()
        .focused(true)
        .background_color(tauri::window::Color(0x18, 0x19, 0x1c, 0xff));
    #[cfg(windows)]
    {
        builder = builder.additional_browser_args(&browser_args());
    }
    // on the screen the app window opens on (where it was last), not always the main one
    let screen = main_window_screen(app);
    if screen.is_some() {
        builder = builder.visible(false);
    }
    match builder.build() {
        Err(e) => eprintln!("the start-up window could not be opened: {e}"),
        Ok(w) => {
            if let Some(m) = screen {
                let (sf, pos, size) = (m.scale_factor(), m.position(), m.size());
                let (w_px, h_px) = ((300.0 * sf) as i32, (340.0 * sf) as i32);
                let _ = w.set_position(tauri::PhysicalPosition::new(
                    pos.x + (size.width as i32 - w_px) / 2,
                    pos.y + (size.height as i32 - h_px) / 2,
                ));
                let _ = w.show();
                let _ = w.set_focus();
            }
        }
    }
}

// The screen the main window was on when the app last closed: the window-state plugin keeps its place (physical
// pixels) in .window-state.json in the app's config folder, and puts it back there when the window opens.
fn main_window_screen(app: &AppHandle) -> Option<tauri::Monitor> {
    let file = app.path().app_config_dir().ok()?.join(tauri_plugin_window_state::DEFAULT_FILENAME);
    let saved: Value = serde_json::from_str(&std::fs::read_to_string(file).ok()?).ok()?;
    let main = saved.get("main")?;
    let num = |k: &str| main.get(k).and_then(Value::as_i64);
    let (x, y) = (num("x")?, num("y")?);
    let (w, h) = (num("width").unwrap_or(0), num("height").unwrap_or(0));
    let (cx, cy) = (x + w / 2, y + h / 2);
    let monitors = app.available_monitors().ok()?;
    let inside = |m: &&tauri::Monitor, px: i64, py: i64| {
        let (p, s) = (m.position(), m.size());
        px >= p.x as i64 && py >= p.y as i64 && px < p.x as i64 + s.width as i64 && py < p.y as i64 + s.height as i64
    };
    // its middle, else its top-left corner (a window partly off every screen)
    monitors.iter().find(|m| inside(m, cx, cy)).or_else(|| monitors.iter().find(|m| inside(m, x + 8, y + 8))).cloned()
}

fn splash_done(app: &AppHandle) {
    if let Some(w) = app.get_webview_window("main") {
        keep_on_one_screen(&w);
        let _ = w.show();
        let _ = w.set_focus();
    }
    if let Some(w) = app.get_webview_window("splash") {
        let _ = w.destroy();
    }
}

// say: what the page is doing ({ text, sub, pct, later, accent }); done: the app is ready (from the page);
// later: from the start-up window's button: the app starts, and the page is told (the update goes on in the background)
#[tauri::command]
fn splash(app: AppHandle, op: String, state: Option<Value>) -> Result<(), String> {
    match op.as_str() {
        "say" => {
            SPLASH_DRIVEN.store(true, Ordering::SeqCst);
            tauri::Emitter::emit_to(&app, "splash", "splash:say", state.unwrap_or(Value::Null)).map_err(|e| e.to_string())
        }
        "done" => {
            splash_done(&app);
            Ok(())
        }
        "later" => {
            splash_done(&app);
            tauri::Emitter::emit_to(&app, "main", "splash:later", Value::Null).map_err(|e| e.to_string())
        }
        _ => Err(format!("unknown splash operation {op}")),
    }
}

/* ───────────────────────── picture-in-picture and the mirror window ───────────────────────── */

// window.open("about:blank", "ag-horizon-pip") and window.open("/mirror.html[?d=<monitor>]", "tuner-mirror"):
// Tauri windows handed to WebView2, so the page keeps scripting them as before. As before:
// frameless; PiP 480x270, on top, bottom right; the mirror floating on top, or fullscreen on the monitor picked.
fn popup(app: &AppHandle, url: &Url, features: NewWindowFeatures) -> NewWindowResponse<Wry> {
    let pip = url.as_str() == "about:blank";
    let label = if pip { "pip" } else { "mirror" };
    // window.close() from the page leaves the Tauri window up: a leftover would block the label
    if let Some(old) = app.get_webview_window(label) {
        let _ = old.destroy();
    }
    let display = if pip { None } else { url.query_pairs().find(|(k, _)| k == "d").map(|(_, v)| v.into_owned()) };
    let (w, h) = if pip { (480.0, 270.0) } else { (960.0, 540.0) };
    let mut builder = WebviewWindowBuilder::new(app, label, WebviewUrl::External("about:blank".parse().expect("url")))
        .window_features(features)
        .title(if pip { "AG Horizon – picture in picture" } else { "AG Horizon – mirror picture" })
        .decorations(false)
        .shadow(true)
        .background_color(tauri::window::Color(0, 0, 0, 0xff))
        .always_on_top(display.is_none())
        .inner_size(w, h)
        .min_inner_size(260.0, 146.0);
    if display.is_none() {
        if let Some((x, y)) = bottom_right(app, w, h) {
            builder = builder.position(x, y);
        }
    }
    match builder.build() {
        Ok(window) => {
            let floating = display.is_none();
            if let Some(key) = display {
                fullscreen_on(&window, &key);
            }
            // the floating ones (picture-in-picture, the mirror without a monitor) keep the picture's shape
            if pip || floating {
                aspect::hold_16_9(&window);   // by the system, while it is dragged (#33)
                keep_16_9(&window);           // and afterwards, where the system can't (Wayland)
            }
            NewWindowResponse::Create { window }
        }
        Err(e) => {
            eprintln!("popup {label}: {e}");
            NewWindowResponse::Deny
        }
    }
}

// bottom right of the work area of the screen the app window is on, 24 px in
fn bottom_right(app: &AppHandle, w: f64, h: f64) -> Option<(f64, f64)> {
    let m = app.get_webview_window("main")?.current_monitor().ok()??;
    let (area, scale) = (m.work_area(), m.scale_factor());
    let right = (area.position.x as f64 + area.size.width as f64) / scale;
    let bottom = (area.position.y as f64 + area.size.height as f64) / scale;
    Some((right - w - 24.0, bottom - h - 24.0))
}

// the monitor picked in the page ("name@x,y", tauri-shell.js displays()): cover it, fullscreen
fn fullscreen_on(window: &WebviewWindow, key: &str) {
    let Ok(monitors) = window.available_monitors() else { return };
    let found = monitors.into_iter().find(|m| {
        format!("{}@{},{}", m.name().map(String::as_str).unwrap_or(""), m.position().x, m.position().y) == key
    });
    if let Some(m) = found {
        let _ = window.set_position(*m.position());
        let _ = window.set_size(*m.size());
        let _ = window.set_fullscreen(true);
    }
}

// #33 The system keeps a popup at 16:9 while one of its edges is dragged Tauri
// has no such setting, so it is set per system. (Before, the window was corrected during the drag, which fought it:
// dragging the top edge on Windows moved the window up and down, and the bottom edge lagged.)
mod aspect {
    use tauri::WebviewWindow;

    #[cfg(windows)]
    pub fn hold_16_9(window: &WebviewWindow) {
        let Ok(hwnd) = window.hwnd() else { return };
        let hwnd = hwnd.0 as isize;
        let _ = window.run_on_main_thread(move || unsafe {
            windows_sys::Win32::UI::Shell::SetWindowSubclass(hwnd as _, Some(sizing), 0x169, 0);
        });
    }

    // WM_SIZING: Windows hands over the window's new rectangle while it is dragged; the edge being dragged stays
    // where the pointer is and the other side follows, so the picture area (the client area) stays 16:9.
    #[cfg(windows)]
    unsafe extern "system" fn sizing(
        hwnd: windows_sys::Win32::Foundation::HWND,
        msg: u32,
        wp: windows_sys::Win32::Foundation::WPARAM,
        lp: windows_sys::Win32::Foundation::LPARAM,
        _id: usize,
        _data: usize,
    ) -> windows_sys::Win32::Foundation::LRESULT {
        use windows_sys::Win32::Foundation::RECT;
        use windows_sys::Win32::UI::Shell::DefSubclassProc;
        use windows_sys::Win32::UI::WindowsAndMessaging::*;
        if msg == WM_SIZING && lp != 0 {
            let r = &mut *(lp as *mut RECT);
            let (mut wr, mut cr): (RECT, RECT) = (std::mem::zeroed(), std::mem::zeroed());
            if GetWindowRect(hwnd, &mut wr) != 0 && GetClientRect(hwnd, &mut cr) != 0 {
                let fw = (wr.right - wr.left) - (cr.right - cr.left);   // the frame, if any, around the picture
                let fh = (wr.bottom - wr.top) - (cr.bottom - cr.top);
                let w = (r.right - r.left - fw).max(1);
                let h = (r.bottom - r.top - fh).max(1);
                match wp as u32 {
                    WMSZ_TOP | WMSZ_BOTTOM => r.right = r.left + h * 16 / 9 + fw,       // the height leads
                    WMSZ_TOPLEFT | WMSZ_TOPRIGHT => r.top = r.bottom - w * 9 / 16 - fh,  // the width leads, upwards
                    _ => r.bottom = r.top + w * 9 / 16 + fh,                             // the width leads, downwards
                }
                return 1;
            }
        }
        DefSubclassProc(hwnd, msg, wp, lp)
    }

    #[cfg(target_os = "macos")]
    pub fn hold_16_9(window: &WebviewWindow) {
        let Ok(ptr) = window.ns_window() else { return };
        let ptr = ptr as usize;
        let _ = window.run_on_main_thread(move || {
            let ns: &objc2_app_kit::NSWindow = unsafe { &*(ptr as *const objc2_app_kit::NSWindow) };
            #[allow(unused_unsafe)]
            unsafe {
                ns.setContentAspectRatio(objc2_foundation::NSSize::new(16.0, 9.0));
            }
        });
    }

    #[cfg(target_os = "linux")]
    pub fn hold_16_9(window: &WebviewWindow) {
        let w = window.clone();
        let _ = window.run_on_main_thread(move || {
            use gtk::prelude::GtkWindowExt;
            let Ok(gw) = w.gtk_window() else { return };
            let a = 16.0 / 9.0;
            let hints = gtk::gdk::Geometry::new(0, 0, 0, 0, 0, 0, 0, 0, a, a, gtk::gdk::Gravity::NorthWest);
            gw.set_geometry_hints(None::<&gtk::Widget>, Some(&hints), gtk::gdk::WindowHints::ASPECT);
        });
    }
}

// Tauri has no setAspectRatio. Once a resize has paused (250 ms), the window is put back to 16:9 by the side that was
// dragged: the bottom edge sets the height and the width follows, a side edge the other way round. Not during the
// resize: correcting it then fought the person's own drag (on Linux the picture got black bars above and below).
fn keep_16_9(window: &WebviewWindow) {
    use std::sync::atomic::AtomicU64;
    use std::sync::Arc;
    let w = window.clone();
    let start = window.inner_size().map(|s| (s.width, s.height)).unwrap_or((480, 270));
    let last = Arc::new(Mutex::new(start));
    let generation = Arc::new(AtomicU64::new(0));
    window.on_window_event(move |e| {
        let WindowEvent::Resized(size) = e else { return };
        if size.width == 0 || size.height == 0 || w.is_fullscreen().unwrap_or(false) {
            return;
        }
        let (size, w2, last, generation) = (*size, w.clone(), last.clone(), generation.clone());
        let mine = generation.fetch_add(1, Ordering::SeqCst) + 1;
        tauri::async_runtime::spawn(async move {
            tokio_sleep(Duration::from_millis(250)).await;
            if generation.load(Ordering::SeqCst) != mine {
                return; // still resizing
            }
            let (pw, ph) = *last.lock().unwrap();
            let want = if size.height.abs_diff(ph) > size.width.abs_diff(pw) {
                (size.height * 16 / 9, size.height)
            } else {
                (size.width, size.width * 9 / 16)
            };
            *last.lock().unwrap() = want;
            if size.width.abs_diff(want.0) > 2 || size.height.abs_diff(want.1) > 2 {
                let _ = w2.set_size(tauri::PhysicalSize::new(want.0, want.1));
            }
        });
    });
}

// The page asks for these through tauri-shell.js: remove a closed popup's window, or drag a frameless one.
#[tauri::command]
fn popups(app: AppHandle, op: String, label: String) -> Result<(), String> {
    if label != "pip" && label != "mirror" {
        return Err(format!("no such popup {label}"));
    }
    let Some(w) = app.get_webview_window(&label) else { return Ok(()) };
    match op.as_str() {
        "destroy" => w.destroy().map_err(|e| e.to_string()),
        "drag" => w.start_dragging().map_err(|e| e.to_string()),
        _ => Err(format!("unknown popups operation {op}")),
    }
}

/* ───────────────────────── Windows: the server dies with the app ───────────────────────── */

// The server and every ffmpeg it starts go into a job that Windows ends when the app ends, whichever way: quit,
// crash or Task Manager. The job's handle is deliberately never closed by us.
#[cfg(windows)]
mod job {
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation, SetInformationJobObject,
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    };
    use windows_sys::Win32::System::Threading::{OpenProcess, PROCESS_SET_QUOTA, PROCESS_TERMINATE};

    pub fn contain(pid: u32) {
        unsafe {
            let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
            if job.is_null() {
                eprintln!("job object: could not create one");
                return;
            }
            let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                &info as *const _ as *const core::ffi::c_void,
                std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
            );
            let process = OpenProcess(PROCESS_SET_QUOTA | PROCESS_TERMINATE, 0, pid);
            if process.is_null() || AssignProcessToJobObject(job, process) == 0 {
                eprintln!("job object: could not add the server (pid {pid})");
            }
            if !process.is_null() {
                CloseHandle(process);
            }
        }
    }
}
