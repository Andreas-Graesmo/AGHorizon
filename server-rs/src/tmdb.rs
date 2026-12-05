//! TMDB, with the app's key: /api/tmdb (runtime and cast of one title), /api/trending (this week's most
//! popular), /api/toprated and /api/genres (the Top rated page). AGH_TMDB_BASE points it at the test suite's fake TMDB.

use crate::util::*;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::sync::{LazyLock, Mutex};
use std::time::Duration;
use tokio::sync::watch;

async fn get_json(url: &str) -> ApiResult<(u16, Option<Value>)> {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
    let r = send_req(client().get(url), Duration::from_secs(15)).await?;
    let status = r.status().as_u16();
    if !r.status().is_success() {
        return Ok((status, None));
    }
    let body = read_all(r, deadline).await?;
    let j = serde_json::from_slice(&body).map_err(|e| ApiError::new(502, e.to_string()))?;
    Ok((status, Some(j)))
}

static TITLES: LazyLock<Mutex<VecDeque<(String, Value)>>> = LazyLock::new(|| Mutex::new(VecDeque::new()));

/// GET /api/tmdb?type=movie|tv&id=… -> { runtime, poster, cast: [{ name, role, photo }] }; one request per title
pub async fn handle_tmdb(base: &str, key: &str, q: &Query) -> ApiResult<Resp> {
    if key.is_empty() {
        return Err(ApiError::new(501, "TMDB isn’t available in this build"));
    }
    let typ = if q.get("type") == Some("tv") { "tv" } else { "movie" };
    let id = q.get("id").unwrap_or("");
    if id.is_empty() || id.len() > 10 || !id.bytes().all(|b| b.is_ascii_digit()) {
        return Err(ApiError::new(400, "Invalid id"));
    }
    let ck = format!("{typ}:{id}");
    if let Some((_, v)) = TITLES.lock().unwrap().iter().find(|(k, _)| *k == ck) {
        return Ok(send_json(200, v));
    }
    // series: aggregate_credits lists everyone across all seasons, with their character names under roles
    let credits = if typ == "tv" { "aggregate_credits" } else { "credits" };
    let (status, j) = get_json(&format!("{base}/{typ}/{id}?append_to_response={credits}&api_key={}", encode_uri_component(key))).await?;
    let Some(j) = j else { return Err(ApiError::new(if status == 404 { 404 } else { 502 }, format!("TMDB answered HTTP {status}"))) };
    let runtime_v = if typ == "tv" {
        let first = j.get("episode_run_time").and_then(|e| e.get(0)).cloned();
        js_or(first.as_ref(), j.get("last_episode_to_air").filter(|v| truthy(Some(v))).and_then(|e| e.get("runtime")).cloned().unwrap_or(Value::Null))
    } else {
        j.get("runtime").cloned().unwrap_or(Value::Null)
    };
    let runtime = { let x = js_value_number(&runtime_v); if x.is_nan() || x == 0.0 { 0.0 } else { x } };
    let cast: Vec<Value> = j
        .get(credits)
        .filter(|c| truthy(Some(c)))
        .and_then(|c| c.get("cast"))
        .filter(|c| truthy(Some(c)))
        .and_then(|c| c.as_array())
        .map(|a| a.iter().take(12).collect::<Vec<_>>())
        .unwrap_or_default()
        .into_iter()
        .map(|c| {
            let role = js_or(c.get("character"), c.get("roles").and_then(|r| r.get(0)).filter(|r| truthy(Some(r))).and_then(|r| r.get("character")).filter(|v| truthy(Some(v))).cloned().unwrap_or(json!("")));
            let photo = match c.get("profile_path") {
                Some(p) if truthy(Some(p)) => json!(format!("https://image.tmdb.org/t/p/w185{}", js_string(p))),
                _ => json!(""),
            };
            json!({ "name": js_or(c.get("name"), json!("")), "role": role, "photo": photo })
        })
        .collect();
    let poster = match j.get("poster_path") {
        Some(p) if truthy(Some(p)) => json!(format!("https://image.tmdb.org/t/p/w500{}", js_string(p))),
        _ => json!(""),
    };
    let v = json!({ "runtime": js_num(runtime), "poster": poster, "cast": cast });
    let mut t = TITLES.lock().unwrap();
    t.retain(|(k, _)| *k != ck);
    t.push_back((ck, v.clone()));
    while t.len() > 200 {
        t.pop_front();
    }
    Ok(send_json(200, &v))
}

/// Number(value) for a JSON value
fn js_value_number(v: &Value) -> f64 {
    match v {
        Value::Null => 0.0,
        Value::Bool(b) => if *b { 1.0 } else { 0.0 },
        Value::Number(n) => n.as_f64().unwrap_or(f64::NAN),
        Value::String(s) => js_number(Some(s)),
        Value::Array(a) if a.is_empty() => 0.0,
        Value::Array(a) if a.len() == 1 => js_value_number(&a[0]),
        _ => f64::NAN,
    }
}

type Trending = Result<Value, ApiError>;
struct TrendingJob {
    t: f64,
    rx: watch::Receiver<Option<Trending>>,
}
static TRENDING: LazyLock<Mutex<Option<TrendingJob>>> = LazyLock::new(|| Mutex::new(None));
const TRENDING_TTL_MS: f64 = 6.0 * 3600e3;

async fn trending_page(base: &str, key: &str, typ: &str, page: u32) -> ApiResult<Vec<Value>> {
    let (status, j) = get_json(&format!("{base}/trending/{typ}/week?page={page}&api_key={}", encode_uri_component(key))).await?;
    let Some(j) = j else { return Err(ApiError::new(502, format!("TMDB answered HTTP {status}"))) };
    let results = j.get("results").filter(|r| truthy(Some(r))).and_then(|r| r.as_array()).cloned().unwrap_or_default();
    Ok(results.iter().map(tmdb_item).collect())
}

/// GET /api/trending -> { movie: [...], tv: [...] }: 40 of each, kept 6 hours; a failed ask is tried again next time
pub async fn handle_trending(base: &str, key: &str) -> ApiResult<Resp> {
    if key.is_empty() {
        return Err(ApiError::new(501, "Trending isn’t available in this build"));
    }
    let mut rx = {
        let mut g = TRENDING.lock().unwrap();
        let fresh = g.as_ref().map(|j| now_ms() - j.t <= TRENDING_TTL_MS).unwrap_or(false);
        if !fresh {
            let (tx, rx) = watch::channel(None);
            *g = Some(TrendingJob { t: now_ms(), rx: rx.clone() });
            let (base, key) = (base.to_string(), key.to_string());
            tokio::spawn(async move {
                let (m1, m2, t1, t2) = tokio::join!(
                    trending_page(&base, &key, "movie", 1),
                    trending_page(&base, &key, "movie", 2),
                    trending_page(&base, &key, "tv", 1),
                    trending_page(&base, &key, "tv", 2)
                );
                let result = (|| -> Trending {
                    let (m1, m2, t1, t2) = (m1?, m2?, t1?, t2?);
                    let (movie, tv) = ([m1, m2].concat(), [t1, t2].concat());
                    Ok(json!({ "movie": movie, "tv": tv }))
                })();
                if result.is_err() {
                    *TRENDING.lock().unwrap() = None;
                }
                let _ = tx.send(Some(result));
            });
        }
        g.as_ref().unwrap().rx.clone()
    };
    loop {
        if let Some(r) = rx.borrow().clone() {
            return r.map(|v| send_json(200, &v));
        }
        if rx.changed().await.is_err() {
            return Err(ApiError::new(502, "TMDB did not answer"));
        }
    }
}

/// One title from a TMDB list (trending, discover): what the pages match against the playlists and show
fn tmdb_item(x: &Value) -> Value {
    let mut o = serde_json::Map::new();
    if let Some(id) = x.get("id") {
        o.insert("id".into(), id.clone());
    }
    o.insert("title".into(), js_or(x.get("title"), js_or(x.get("name"), json!(""))));
    o.insert("original".into(), js_or(x.get("original_title"), js_or(x.get("original_name"), json!(""))));
    let date = js_or(x.get("release_date"), js_or(x.get("first_air_date"), json!("")));
    o.insert("year".into(), json!(slice_utf16(&js_string(&date), 4)));
    o.insert("overview".into(), js_or(x.get("overview"), json!("")));
    let img = |field: &str, size: &str| match x.get(field) {
        Some(p) if truthy(Some(p)) => json!(format!("https://image.tmdb.org/t/p/{size}{}", js_string(p))),
        _ => json!(""),
    };
    o.insert("backdrop".into(), img("backdrop_path", "w1280"));
    o.insert("poster".into(), img("poster_path", "w342"));
    o.insert("rating".into(), x.get("vote_average").cloned().unwrap_or(json!(0)));
    o.insert("votes".into(), x.get("vote_count").cloned().unwrap_or(json!(0)));
    Value::Object(o)
}

/* ── the Top rated page: TMDB's best rated titles, of the genres picked, a page (20) at a time ── */
static LISTS: LazyLock<Mutex<VecDeque<(String, f64, Value)>>> = LazyLock::new(|| Mutex::new(VecDeque::new()));
const LISTS_TTL_MS: f64 = 24.0 * 3600e3;

async fn cached(path: &str, base: &str, key: &str) -> ApiResult<Value> {
    if let Some((_, t, v)) = LISTS.lock().unwrap().iter().find(|(k, _, _)| k == path) {
        if now_ms() - t <= LISTS_TTL_MS {
            return Ok(v.clone());
        }
    }
    let sep = if path.contains('?') { '&' } else { '?' };
    let (status, j) = get_json(&format!("{base}{path}{sep}api_key={}", encode_uri_component(key))).await?;
    let Some(j) = j else { return Err(ApiError::new(502, format!("TMDB answered HTTP {status}"))) };
    let mut l = LISTS.lock().unwrap();
    l.retain(|(k, _, _)| k != path);
    l.push_back((path.to_string(), now_ms(), j.clone()));
    while l.len() > 300 {
        l.pop_front();
    }
    Ok(j)
}

fn list_type(q: &Query) -> &'static str {
    if q.get("type") == Some("tv") { "tv" } else { "movie" }
}

/// GET /api/genres?type=movie|tv -> { genres: [{ id, name }] }
pub async fn handle_genres(base: &str, key: &str, q: &Query) -> ApiResult<Resp> {
    if key.is_empty() {
        return Err(ApiError::new(501, "TMDB isn’t available in this build"));
    }
    let j = cached(&format!("/genre/{}/list?language=en", list_type(q)), base, key).await?;
    Ok(send_json(200, &json!({ "genres": j.get("genres").cloned().unwrap_or(json!([])) })))
}

/// GET /api/toprated?type=movie|tv&genres=28,35&page=1 -> { page, pages, results: [...] }: best rated first, among
/// titles enough people rated (one great vote isn't a top title); with genres: titles of any of them
pub async fn handle_toprated(base: &str, key: &str, q: &Query) -> ApiResult<Resp> {
    if key.is_empty() {
        return Err(ApiError::new(501, "TMDB isn’t available in this build"));
    }
    let typ = list_type(q);
    let genres = q.get("genres").unwrap_or("");
    let ids: Vec<&str> = genres.split(',').filter(|g| !g.is_empty()).collect();
    if ids.len() > 20 || ids.iter().any(|g| g.len() > 6 || !g.bytes().all(|b| b.is_ascii_digit())) {
        return Err(ApiError::new(400, "Invalid genres"));
    }
    let page: u32 = q.get("page").and_then(|p| p.parse().ok()).filter(|p| (1..=500).contains(p)).unwrap_or(1);
    let votes = if typ == "tv" { 200 } else { 500 };
    let mut path = format!("/discover/{typ}?sort_by=vote_average.desc&vote_count.gte={votes}&include_adult=false&language=en-US&page={page}");
    if !ids.is_empty() {
        path.push_str(&format!("&with_genres={}", ids.join("%7C")));   // | : any of them
    }
    let j = cached(&path, base, key).await?;
    let results: Vec<Value> = j.get("results").and_then(|r| r.as_array()).map(|a| a.iter().map(tmdb_item).collect()).unwrap_or_default();
    let pages = j.get("total_pages").and_then(|p| p.as_u64()).unwrap_or(1).min(500);
    Ok(send_json(200, &json!({ "page": page, "pages": pages, "results": results })))
}
