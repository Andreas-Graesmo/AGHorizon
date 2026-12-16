//! Football fixtures from TheSportsDB: /api/fixtures?q=<team name> -> { id, name, next: [match], last: [match] },
//! match: { id (TheSportsDB's, for /api/tv), home, away, league, at (kick-off, ms), score ("2-1" once played, else "") }. The team is
//! looked up by name once (kept a week), unless the page gives its id (&id=); its matches kept 6 hours. AGH_TSDB_BASE points both servers at the tests' fake.

use crate::util::*;
use regex::Regex;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

static TEAMS: LazyLock<Mutex<HashMap<String, (String, String, Instant)>>> = LazyLock::new(|| Mutex::new(HashMap::new()));
static DAYS: LazyLock<Mutex<std::collections::VecDeque<(String, Value, Instant, Duration)>>> = LazyLock::new(|| Mutex::new(std::collections::VecDeque::new()));
static MATCHES: LazyLock<Mutex<HashMap<String, (Value, Instant)>>> = LazyLock::new(|| Mutex::new(HashMap::new()));

/// TheSportsDB's free key allows about 30 requests a minute: at most 25 go out in any 60 s (the rest wait their turn),
/// and a "too many" (HTTP 429) is tried again twice, a few seconds apart. AGH_TSDB_RETRY_MS: the
/// tests' shorter wait.
const PER_MIN: usize = 25;
static SENT: LazyLock<tokio::sync::Mutex<std::collections::VecDeque<Instant>>> = LazyLock::new(|| tokio::sync::Mutex::new(std::collections::VecDeque::new()));
/// After a "too many": nothing goes out until then (its Retry-After, else a pause), so the requests waiting don't keep
/// hitting the limit and keep it shut
static QUIET_UNTIL: LazyLock<Mutex<Option<Instant>>> = LazyLock::new(|| Mutex::new(None));
/// The requests someone is waiting on (a day's schedule, a team's matches) that are waiting for their turn: a TV
/// channel lookup (there is one for each match on the page) lets them go first
static FIRST: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
async fn turn(later: bool) {
    use std::sync::atomic::Ordering::SeqCst;
    if later {
        loop {
            if FIRST.load(SeqCst) == 0 {
                let mut sent = SENT.lock().await;
                let quiet = QUIET_UNTIL.lock().unwrap().is_some_and(|t| t > Instant::now());
                while sent.front().is_some_and(|t| t.elapsed() >= Duration::from_secs(60)) {
                    sent.pop_front();
                }
                if FIRST.load(SeqCst) == 0 && !quiet && sent.len() < PER_MIN {
                    sent.push_back(Instant::now());
                    return;
                }
            }
            // not holding the queue while it waits, so a request that goes first can pass
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }
    FIRST.fetch_add(1, SeqCst);
    struct Done;
    impl Drop for Done {
        fn drop(&mut self) {
            FIRST.fetch_sub(1, std::sync::atomic::Ordering::SeqCst);
        }
    }
    let _done = Done;   // also when the request is dropped while it waits
    let mut sent = SENT.lock().await;   // held while waiting: the others queue behind it
    let quiet = *QUIET_UNTIL.lock().unwrap();
    if let Some(wait) = quiet.and_then(|t| t.checked_duration_since(Instant::now())) {
        tokio::time::sleep(wait).await;
    }
    loop {
        while sent.front().is_some_and(|t| t.elapsed() >= Duration::from_secs(60)) {
            sent.pop_front();
        }
        if sent.len() < PER_MIN {
            sent.push_back(Instant::now());
            return;
        }
        let wait = Duration::from_secs(60).saturating_sub(sent.front().map(|t| t.elapsed()).unwrap_or_default()) + Duration::from_millis(10);
        tokio::time::sleep(wait).await;
    }
}
async fn get(base: &str, key: &str, path: &str, later: bool) -> ApiResult<Value> {
    let retry_ms: u64 = std::env::var("AGH_TSDB_RETRY_MS").ok().and_then(|v| v.parse().ok()).filter(|&v| v > 0).unwrap_or(5000);
    let mut attempt = 0u64;
    loop {
        turn(later).await;
        let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
        let r = send_req(client().get(format!("{base}/{}/{path}", encode_uri_component(key))), Duration::from_secs(15)).await?;
        let status = r.status().as_u16();
        if status == 429 {
            // quiet for as long as it asks (at most a minute), else a few seconds, longer each time
            let asked = r.headers().get("retry-after").and_then(|v| v.to_str().ok()).and_then(|v| v.trim().parse::<u64>().ok());
            let pause = asked.map(|s| Duration::from_secs(s.min(60))).unwrap_or(Duration::from_millis(retry_ms * (attempt + 1)));
            let until = Instant::now() + pause;
            let mut q = QUIET_UNTIL.lock().unwrap();
            if q.is_none_or(|t| t < until) {
                *q = Some(until);
            }
        }
        if status == 429 && attempt < 2 {
            attempt += 1;
            continue;   // turn() waits out the pause
        }
        if status == 429 {
            return Err(ApiError::new(503, "TheSportsDB is busy (too many requests): try again in a minute"));
        }
        if !r.status().is_success() {
            return Err(ApiError::new(502, format!("TheSportsDB answered HTTP {status}")));
        }
        let body = read_all(r, deadline).await?;
        return serde_json::from_slice(&body).map_err(|e| ApiError::new(502, e.to_string()));
    }
}

fn s(e: &Value, k: &str) -> String {
    match e.get(k) {
        Some(v) if !v.is_null() => js_string(v),
        _ => String::new(),
    }
}

/// kick-off, ms: "2026-11-28T15:00:00+00:00", "2026-11-28T15:00:00" (UTC), else the date and time apart; 0: unknown
fn time(e: &Value) -> f64 {
    static T: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^([0-9]{4})-([0-9]{2})-([0-9]{2})[T ]([0-9]{2}):([0-9]{2})(?::([0-9]{2}))?(?:\.[0-9]+)?\s*(Z|[+-][0-9]{2}:?[0-9]{2})?$").unwrap()
    });
    let st = s(e, "strTime");
    let alt = format!("{}T{}", s(e, "dateEvent"), if st.is_empty() { "00:00:00".to_string() } else { st });
    let ts = s(e, "strTimestamp");
    let Some(m) = T.captures(&ts).or_else(|| T.captures(&alt)) else { return 0.0 };
    let n = |i: usize| m.get(i).map(|x| x.as_str().parse::<i64>().unwrap_or(0)).unwrap_or(0);
    let mut t = crate::epg::date_utc(n(1), n(2) - 1, n(3), n(4), n(5), n(6));
    if let Some(z) = m.get(7).map(|z| z.as_str().replace(':', "")).filter(|z| z != "Z") {
        let sign = if z.starts_with('-') { -1.0 } else { 1.0 };
        t -= sign * (z[1..3].parse::<f64>().unwrap_or(0.0) * 60.0 + z[3..5].parse::<f64>().unwrap_or(0.0)) * 60000.0;
    }
    t
}

fn one(e: &Value) -> Value {
    let (h, a) = (s(e, "intHomeScore"), s(e, "intAwayScore"));
    json!({
        "id": s(e, "idEvent"),
        "home": s(e, "strHomeTeam"), "away": s(e, "strAwayTeam"), "league": s(e, "strLeague"), "at": js_num(time(e)),
        "score": if !h.is_empty() && !a.is_empty() { format!("{h}-{a}") } else { String::new() },
    })
}

fn list(j: &Value, k: &str) -> Vec<Value> {
    j.get(k).and_then(|v| v.as_array()).map(|a| a.iter().map(one).collect()).unwrap_or_default()
}

pub async fn handle_fixtures(base: &str, key: &str, q: &Query) -> ApiResult<Resp> {
    let name = q.get("q").unwrap_or("").trim().to_string();
    if name.is_empty() || name.encode_utf16().count() > 80 {
        return Err(ApiError::new(400, "Invalid team"));
    }
    let lk = name.to_lowercase();
    // &id=: the page knows the team's TheSportsDB id, so it isn't looked up by name
    let given = q.get("id").filter(|v| !v.is_empty() && v.len() <= 12 && v.bytes().all(|b| b.is_ascii_digit()));
    let cached = TEAMS.lock().unwrap().get(&lk).filter(|t| t.2.elapsed() < Duration::from_secs(7 * 86400)).cloned();
    let (id, tname) = match (given, cached) {
        (Some(id), _) => (id.to_string(), name.clone()),
        (None, Some((id, n, _))) => (id, n),
        (None, None) => {
            let j = get(base, key, &format!("searchteams.php?t={}", encode_uri_component(&name)), false).await?;
            // the men's football team of that name (or of that alternate name), else the first men's football team found
            let all: Vec<&Value> = j
                .get("teams")
                .and_then(|v| v.as_array())
                .map(|a| a.iter().filter(|t| s(t, "strSport") == "Soccer" && s(t, "strGender") != "Female").collect())
                .unwrap_or_default();
            let same = |t: &Value| std::iter::once(s(t, "strTeam")).chain(s(t, "strTeamAlternate").split(',').map(String::from)).any(|n| n.trim().to_lowercase() == lk);
            let Some(t) = all.iter().copied().find(|t| same(t)).or(all.first().copied()) else { return Err(ApiError::new(404, "Team not found")) };
            let tn = s(t, "strTeam");
            let v = (s(t, "idTeam"), if tn.is_empty() { name.clone() } else { tn });
            TEAMS.lock().unwrap().insert(lk, (v.0.clone(), v.1.clone(), Instant::now()));
            v
        }
    };
    let saved = MATCHES.lock().unwrap().get(&id).cloned();
    let m = match saved {
        Some((m, at)) if at.elapsed() < Duration::from_secs(6 * 3600) => m,
        _ => {
            let (np, lp) = (format!("eventsnext.php?id={id}"), format!("eventslast.php?id={id}"));
            match tokio::try_join!(get(base, key, &np, false), get(base, key, &lp, false)) {
                Ok((next, last)) => {
                    let m = json!({ "next": list(&next, "events"), "last": list(&last, "results") });
                    MATCHES.lock().unwrap().insert(id.clone(), (m.clone(), Instant::now()));
                    m
                }
                // TheSportsDB busy or away: the matches it gave last time, rather than none
                Err(e) => match saved {
                    Some((m, _)) => m,
                    None => return Err(e),
                },
            }
        }
    };
    Ok(send_json(200, &json!({ "id": id, "name": tname, "next": m["next"], "last": m["last"] })))
}

/// GET /api/schedule?league=<TheSportsDB league id>&d=YYYY-MM-DD -> { events: [match] }: the league's matches that day
/// (UTC days). Kept an hour, a past day a day.
pub async fn handle_schedule(base: &str, key: &str, q: &Query) -> ApiResult<Resp> {
    let league = q.get("league").unwrap_or("");
    let day = q.get("d").unwrap_or("");
    if league.is_empty() || league.len() > 6 || !league.bytes().all(|b| b.is_ascii_digit()) {
        return Err(ApiError::new(400, "Invalid league"));
    }
    static D: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$").unwrap());
    if !D.is_match(day) {
        return Err(ApiError::new(400, "Invalid day"));
    }
    let ck = format!("{league}|{day}");
    let saved = DAYS.lock().unwrap().iter().find(|(k, ..)| *k == ck).map(|(_, v, at, ttl)| (v.clone(), at.elapsed() < *ttl));
    if let Some((v, true)) = &saved {
        return Ok(send_json(200, v));
    }
    let j = match get(base, key, &format!("eventsday.php?d={day}&l={league}"), false).await {
        Ok(j) => j,
        // TheSportsDB busy or away: that day as it was last time, rather than nothing
        Err(e) => return saved.map(|(v, _)| send_json(200, &v)).ok_or(e),
    };
    let start = crate::epg::date_utc(day[0..4].parse().unwrap_or(0), day[5..7].parse::<i64>().unwrap_or(1) - 1, day[8..10].parse().unwrap_or(1), 0, 0, 0);
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as f64).unwrap_or(0.0);
    let ttl = if start + 2.0 * 86_400_000.0 < now { Duration::from_secs(86_400) } else { Duration::from_secs(3600) };
    let v = json!({ "events": list(&j, "events") });
    let mut d = DAYS.lock().unwrap();
    d.retain(|(k, ..)| *k != ck);
    d.push_back((ck, v.clone(), Instant::now(), ttl));
    while d.len() > 300 {
        d.pop_front();
    }
    Ok(send_json(200, &v))
}

static TV: LazyLock<Mutex<HashMap<String, (Value, Instant, Duration)>>> = LazyLock::new(|| Mutex::new(HashMap::new()));
/// GET /api/tv?id=<TheSportsDB match id> -> { channels: [{ name, country }] }: the TV channels showing a match
/// (lookuptv.php). Kept 6 hours, none found an hour; TheSportsDB busy: what it said last time.
pub async fn handle_tv(base: &str, key: &str, q: &Query) -> ApiResult<Resp> {
    let id = q.get("id").unwrap_or("");
    if id.is_empty() || id.len() > 12 || !id.bytes().all(|b| b.is_ascii_digit()) {
        return Err(ApiError::new(400, "Invalid match"));
    }
    let saved = TV.lock().unwrap().get(id).cloned();
    if let Some((v, at, ttl)) = &saved {
        if at.elapsed() < *ttl {
            return Ok(send_json(200, v));
        }
    }
    let j = match get(base, key, &format!("lookuptv.php?id={id}"), true).await {
        Ok(j) => j,
        Err(e) => return saved.map(|(v, ..)| send_json(200, &v)).ok_or(e),
    };
    let mut seen = std::collections::HashSet::new();
    let channels: Vec<Value> = j
        .get("tvevent")
        .and_then(|v| v.as_array())
        .map(|a| {
            a.iter()
                .map(|t| (s(t, "strChannel").trim().to_string(), s(t, "strCountry").trim().to_string()))
                .filter(|(n, c)| !n.is_empty() && seen.insert(format!("{n}|{c}")))
                .map(|(n, c)| json!({ "name": n, "country": c }))
                .collect()
        })
        .unwrap_or_default();
    let ttl = Duration::from_secs(if channels.is_empty() { 3600 } else { 6 * 3600 });
    let v = json!({ "channels": channels });
    let mut m = TV.lock().unwrap();
    if m.len() > 500 {
        m.clear();
    }
    m.insert(id.to_string(), (v.clone(), Instant::now(), ttl));
    Ok(send_json(200, &v))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_schedule_goes_before_the_tv_lookups() {
        // the minute is full; one place opens in 300 ms. A TV lookup waits first, the schedule comes after it.
        {
            let mut sent = SENT.lock().await;
            sent.clear();
            sent.push_back(Instant::now() - Duration::from_millis(59_700));
            sent.extend(std::iter::repeat(Instant::now()).take(PER_MIN - 1));
        }
        let tv = tokio::spawn(turn(true));
        tokio::time::sleep(Duration::from_millis(50)).await;
        let first = tokio::time::timeout(Duration::from_secs(5), turn(false)).await;
        assert!(first.is_ok(), "the schedule had the place");
        assert!(!tv.is_finished(), "the TV lookup still waits");
        tv.abort();
        assert_eq!(FIRST.load(std::sync::atomic::Ordering::SeqCst), 0);
    }
}
