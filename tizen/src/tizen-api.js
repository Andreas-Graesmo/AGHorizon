'use strict';
/* The pages ask their server (server-rs) for things at /api/…. A Samsung TV app has no server beside it, so those
   requests are answered here, in the page: a provider's playlist or guide is fetched directly (config.xml lets the
   app reach any server), the guide is read by tizen-epg.js, the football fixtures come straight from TheSportsDB.
   What needs ffmpeg, the computer's disk or a key this build hasn't got says it isn't available. */

(() => {
  const realFetch = window.fetch.bind(window);
  const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
  const fail = (status, error) => json(status, { error });

  /* ── TheSportsDB (server-rs/src/fixtures.rs): a team's next and last matches, a league's matches on a day ── */
  const TSDB = 'https://www.thesportsdb.com/api/v1/json/123';
  const teams = new Map(), matches = new Map(), days = new Map();
  let quietUntil = 0;
  async function tsdb(path) {
    for (let attempt = 0; ; attempt++) {
      const wait = quietUntil - Date.now();
      if (wait > 0) await new Promise((r) => setTimeout(r, wait));
      const r = await realFetch(`${TSDB}/${path}`);
      if (r.status === 429) {
        quietUntil = Date.now() + Math.min(60, Number(r.headers.get('retry-after')) || 5 * (attempt + 1)) * 1000;
        if (attempt < 2) continue;
        const e = new Error('TheSportsDB is busy (too many requests): try again in a minute'); e.status = 503; throw e;
      }
      if (!r.ok) { const e = new Error(`TheSportsDB answered HTTP ${r.status}`); e.status = 502; throw e; }
      return r.json();
    }
  }
  const s = (e, k) => (e && e[k] != null ? String(e[k]) : '');
  function kickoff(e) {
    const re = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?\s*(Z|[+-]\d{2}:?\d{2})?$/;
    const m = re.exec(s(e, 'strTimestamp')) || re.exec(`${s(e, 'dateEvent')}T${s(e, 'strTime') || '00:00:00'}`);
    if (!m) return 0;
    let t = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +(m[6] || 0));
    const z = m[7] && m[7] !== 'Z' ? m[7].replace(':', '') : '';
    if (z) t -= (z[0] === '-' ? -1 : 1) * ((+z.slice(1, 3)) * 60 + (+z.slice(3, 5))) * 60000;
    return t;
  }
  const one = (e) => { const h = s(e, 'intHomeScore'), a = s(e, 'intAwayScore'); return { home: s(e, 'strHomeTeam'), away: s(e, 'strAwayTeam'), league: s(e, 'strLeague'), at: kickoff(e), score: h && a ? `${h}-${a}` : '' }; };
  const list = (j, k) => ((j && Array.isArray(j[k])) ? j[k].map(one) : []);
  async function fixtures(q) {
    const name = String(q.get('q') || '').trim();
    if (!name || name.length > 80) return fail(400, 'Invalid team');
    const lk = name.toLowerCase();
    let team = teams.get(lk);
    if (!team || Date.now() - team.at > 7 * 864e5) {
      const j = await tsdb(`searchteams.php?t=${encodeURIComponent(name)}`);
      const all = ((j && j.teams) || []).filter((t) => s(t, 'strSport') === 'Soccer' && s(t, 'strGender') !== 'Female');
      const same = (t) => [s(t, 'strTeam'), ...s(t, 'strTeamAlternate').split(',')].some((n) => n.trim().toLowerCase() === lk);
      const t = all.find(same) || all[0];
      if (!t) return fail(404, 'Team not found');
      team = { id: s(t, 'idTeam'), name: s(t, 'strTeam') || name, at: Date.now() };
      teams.set(lk, team);
    }
    let m = matches.get(team.id);
    if (!m || Date.now() - m.at > 6 * 3600e3) {
      try {
        const [next, last] = await Promise.all([tsdb(`eventsnext.php?id=${team.id}`), tsdb(`eventslast.php?id=${team.id}`)]);
        m = { next: list(next, 'events'), last: list(last, 'results'), at: Date.now() };
        matches.set(team.id, m);
      } catch (e) { if (!m) throw e; }   // busy: the matches from last time
    }
    return json(200, { id: team.id, name: team.name, next: m.next, last: m.last });
  }
  async function schedule(q) {
    const league = String(q.get('league') || ''), day = String(q.get('d') || '');
    if (!/^\d{1,6}$/.test(league)) return fail(400, 'Invalid league');
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) return fail(400, 'Invalid day');
    const key = `${league}|${day}`, hit = days.get(key);
    if (hit && Date.now() - hit.at < 3600e3) return json(200, hit.v);
    try {
      const v = { events: list(await tsdb(`eventsday.php?d=${day}&l=${league}`), 'events') };
      days.set(key, { v, at: Date.now() });
      return json(200, v);
    } catch (e) { if (hit) return json(200, hit.v); throw e; }
  }

  /* ── the requests ── */
  async function answer(path, q, init) {
    switch (path) {
      case '/api/capabilities': return json(200, { ffmpeg: false, opensubtitles: false, tmdb: false });
      case '/api/fetch':
      case '/api/stream': {
        const url = q.get('url');
        if (!/^https?:\/\//i.test(url || '')) return fail(400, 'Invalid URL');
        try { return await realFetch(url); } catch (e) { return fail(502, 'Could not reach the provider'); }
      }
      case '/api/epg': return json(200, await tzEpg(JSON.parse((init && init.body) || '{}')));
      case '/api/fixtures': return fixtures(q);
      case '/api/schedule': return schedule(q);
      case '/api/trending': case '/api/toprated': case '/api/genres': case '/api/tmdb':
        return fail(501, 'TMDB isn’t available in this build');
      default:
        if (path.startsWith('/api/ui')) return fail(404, 'Not here');   // interface updates: the whole app is updated instead
        return fail(501, 'Not available on this TV');
    }
  }
  window.fetch = function fetch(input, init) {
    const raw = typeof input === 'string' ? input : input && input.url;
    let u = null;
    try { u = new URL(raw, location.href); } catch { /* not a URL */ }
    // "/api/…" from the page: on a TV app's own (file:) address it would be a file, not the server
    if (u && /^\/api\//.test(u.pathname) && (u.protocol === 'file:' || u.origin === location.origin)) {
      return answer(u.pathname, u.searchParams, init).catch((e) => fail(e.status || 502, e.message || 'Failed'));
    }
    return realFetch(input, init);
  };
})();
