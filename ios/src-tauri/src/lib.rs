//! AG Horizon on iPhone and iPad, the Tauri shell.
//!
//! As on Android TV (server-rs/jni), the app's Rust server (server-rs) runs inside the app's process, on
//! http://127.0.0.1:47831, and the web view shows its page. An iOS app can't start other programs, so there is no
//! sidecar and no ffmpeg (compatibility mode stays off), and no downloads or folder sync yet.
//!
//! The page gets no window.__TAURI__ (withGlobalTauri is off): it knows the app by window.AGHorizonIOS
//! (public/js/mobile.js), set before it loads, and lays itself out for a phone by the screen's width (style.css).

use std::path::PathBuf;
use std::sync::mpsc;

use tauri::path::BaseDirectory;
use tauri::{AppHandle, Manager, Url, WebviewUrl, WebviewWindowBuilder};
use tauri_plugin_opener::OpenerExt;

// The page keeps playlists in localStorage, which belongs to the origin, port included: never change it.
const PORT: u16 = 47831;

/// Starts the server on a thread of its own, with its own runtime (as server-rs/jni does); Ok(port) once it listens.
fn start_server(public_dir: PathBuf) -> Result<u16, String> {
    let cfg = aghorizon_server::Config {
        public_dir,
        ffmpeg_path: None,
        opensubtitles_key: option_env!("OPENSUBTITLES_API_KEY").unwrap_or("").into(),
        tmdb_key: option_env!("TMDB_API_KEY").unwrap_or("").into(),
        tmdb_base: "https://api.themoviedb.org/3".into(),
        opensubtitles_base: "https://api.opensubtitles.com/api/v1".into(),
        // TheSportsDB's free key (the Football page's fixtures)
        tsdb_key: "123".into(),
        tsdb_base: "https://www.thesportsdb.com/api/v1/json".into(),
        local_files: None,
        // no interface updates: the pages come with the app
        ui_dir: None,
        ui_kind: "desktop",
        ui_pubkey: aghorizon_server::ui_update::RELEASE_PUBKEY.into(),
        ui_releases: aghorizon_server::ui_update::RELEASES.into(),
    };
    let (tx, rx) = mpsc::channel::<Result<u16, String>>();
    std::thread::Builder::new()
        .name("agh-server".into())
        .spawn(move || {
            let rt = match tokio::runtime::Builder::new_multi_thread().worker_threads(4).enable_all().thread_name("agh-server").build() {
                Ok(rt) => rt,
                Err(e) => {
                    let _ = tx.send(Err(format!("no runtime: {e}")));
                    return;
                }
            };
            rt.block_on(async move {
                match aghorizon_server::start(cfg, PORT).await {
                    Ok((p, task)) => {
                        let _ = tx.send(Ok(p));
                        let _ = task.await;
                        eprintln!("AG Horizon server stopped");
                    }
                    Err(e) => {
                        let _ = tx.send(Err(e.to_string()));
                    }
                }
            });
        })
        .map_err(|e| e.to_string())?;
    rx.recv().map_err(|_| "the server thread ended before it listened".to_string())?
}

/// iOS gives Tauri no say over window.open and target=_blank (on_new_window is desktop only), and the web view
/// ignores them. So on the app's page they become navigations, which on_navigation hands to Safari.
fn links_script(origin: &str) -> String {
    format!(
        r#"(function () {{
  if (location.origin !== '{origin}') return;
  const external = (u) => {{
    try {{ const x = new URL(u, location.href); return /^https?:$/.test(x.protocol) && x.origin !== location.origin ? x.href : null; }}
    catch {{ return null; }}
  }};
  const open = window.open.bind(window);
  window.open = function (url, name, features) {{
    const ext = external(url);
    if (ext) {{ location.href = ext; return null; }}
    return open(url, name, features);
  }};
  document.addEventListener('click', (e) => {{
    const a = e.target && e.target.closest && e.target.closest('a[target="_blank"]');
    const ext = a && external(a.href);
    if (ext) {{ e.preventDefault(); location.href = ext; }}
  }}, true);
}})();"#
    )
}

/// What the pages know of the app (public/js/mobile.js)
fn app_script(app: &AppHandle) -> String {
    let info = format!(r#"{{"version":"{}"}}"#, app.package_info().version);
    format!("window.AGHorizonIOS = Object.freeze({info});")
}

/// The web view under the clock and the home indicator too: UIKit insets its scroll view by the safe area by itself,
/// which shrank the page and left a white strip at the bottom. The page leaves the safe area free itself
/// (style.css: env(safe-area-inset-*), viewport-fit=cover). And a long press is the page's own. And films get the
/// app's own player.
#[cfg(target_os = "ios")]
fn full_screen(window: &tauri::WebviewWindow) {
    let _ = window.with_webview(|w| unsafe {
        use objc2::msg_send;
        use objc2::runtime::AnyObject;
        let webview = w.inner() as *mut AnyObject;
        if webview.is_null() {
            return;
        }
        // no preview of a link or a picture on a long press: there the page opens its own menu (a card's)
        let _: () = msg_send![webview, setAllowsLinkPreview: false];
        let scroll: *mut AnyObject = msg_send![webview, scrollView];
        if !scroll.is_null() {
            // UIScrollViewContentInsetAdjustmentNever
            let _: () = msg_send![scroll, setContentInsetAdjustmentBehavior: 2isize];
        }
        // the app's own player for films (gen/apple/Sources/ag-horizon-ios/Player.swift): the page reaches it through
        // this web view. Looked up by name: the Swift class is in the app, not in this library.
        if let Some(player) = objc2::runtime::AnyClass::get(c"AGHPlayer") {
            let _: () = msg_send![player, attach: webview];
        } else {
            eprintln!("AG Horizon: no AGHPlayer in the app, films play in the web view");
        }
    });
}

fn open_main(app: &AppHandle, start: Result<u16, String>) -> tauri::Result<()> {
    let origin = format!("http://127.0.0.1:{PORT}");
    let url = match &start {
        Ok(port) => WebviewUrl::External(format!("http://127.0.0.1:{port}/").parse::<Url>().expect("valid url")),
        // the reason, on the start page (www/index.html)
        Err(e) => {
            let mut u: Url = "http://localhost/index.html".parse().expect("valid url");
            u.query_pairs_mut().append_pair("error", e);
            WebviewUrl::App(format!("index.html?{}", u.query().unwrap_or_default()).into())
        }
    };
    let (nav_app, nav_origin) = (app.clone(), origin.clone());
    #[allow(unused_variables)]
    let window = WebviewWindowBuilder::new(app, "main", url)
        .initialization_script(app_script(app))
        .initialization_script(links_script(&origin))
        // stay on the app's own page; web links go to Safari
        .on_navigation(move |u| {
            let web = u.scheme() == "http" || u.scheme() == "https";
            if web && u.origin().ascii_serialization() != nav_origin {
                let _ = nav_app.opener().open_url(u.as_str(), None::<&str>);
                return false;
            }
            true
        })
        .build()?;
    #[cfg(target_os = "ios")]
    full_screen(&window);
    Ok(())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .setup(|app| {
            // the pages, bundled as resources (tauri.conf.json: ../../public/ → public/)
            let start = app
                .path()
                .resolve("public", BaseDirectory::Resource)
                .map_err(|e| e.to_string())
                .and_then(|dir| if dir.join("index.html").is_file() { Ok(dir) } else { Err(format!("no pages in {}", dir.display())) })
                .and_then(start_server);
            match &start {
                Ok(p) => eprintln!("AG Horizon server listening on {p}"),
                Err(e) => eprintln!("AG Horizon server didn't start: {e}"),
            }
            open_main(app.handle(), start)?;
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("error while running AG Horizon");
}
