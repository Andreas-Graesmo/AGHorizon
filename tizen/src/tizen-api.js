'use strict';
/* The pages ask their server (server-rs) for things at /api/…. A Samsung TV app has no server beside it, so those
   requests are answered here, in the page: a provider's playlist or guide is fetched directly (config.xml lets the
   app reach any server), the guide is read by tizen-epg.js, the football fixtures come straight from TheSportsDB.
   What needs ffmpeg, the computer's disk or a key this build hasn't got says it isn't available. */

(() => {
  const realFetch = window.fetch.bind(window);
  const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
  const fail = (status, error) => json(status, { error });
  // a big answer handed over as it is: no JSON text made here only to be read back by the page (the guide)
  const direct = (body) => ({ ok: true, status: 200, statusText: 'OK', headers: new Headers({ 'Content-Type': 'application/json' }),
    json: async () => body, text: async () => JSON.stringify(body), clone: () => direct(body) });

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
  const one = (e) => { const h = s(e, 'intHomeScore'), a = s(e, 'intAwayScore'); return { id: s(e, 'idEvent'), home: s(e, 'strHomeTeam'), away: s(e, 'strAwayTeam'), league: s(e, 'strLeague'), at: kickoff(e), score: h && a ? `${h}-${a}` : '' }; };
  const list = (j, k) => ((j && Array.isArray(j[k])) ? j[k].map(one) : []);
  async function fixtures(q) {
    const name = String(q.get('q') || '').trim();
    if (!name || name.length > 80) return fail(400, 'Invalid team');
    const lk = name.toLowerCase();
    const given = String(q.get('id') || '');   // the page knows its TheSportsDB id: not looked up by name
    let team = /^[0-9]{1,12}$/.test(given) ? { id: given, name, at: Date.now() } : teams.get(lk);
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

  // a match's TV channels (fixtures.rs handle_tv): kept 6 hours, none found an hour
  const tvs = new Map();
  async function tv(q) {
    const id = String(q.get('id') || '');
    if (!/^\d{1,12}$/.test(id)) return fail(400, 'Invalid match');
    const hit = tvs.get(id);
    if (hit && Date.now() - hit.at < (hit.v.channels.length ? 6 * 3600e3 : 3600e3)) return json(200, hit.v);
    try {
      const j = await tsdb(`lookuptv.php?id=${id}`);
      const seen = new Set();
      const channels = ((j && Array.isArray(j.tvevent)) ? j.tvevent : []).map((t) => ({ name: s(t, 'strChannel').trim(), country: s(t, 'strCountry').trim() }))
        .filter((c) => c.name && !seen.has(`${c.name}|${c.country}`) && seen.add(`${c.name}|${c.country}`));
      const v = { channels };
      tvs.set(id, { v, at: Date.now() });
      return json(200, v);
    } catch (e) { if (hit) return json(200, hit.v); throw e; }
  }

  /* ── TMDB (server-rs/src/tmdb.rs), with the key the build puts in (build.js: the repository secret TMDB_API_KEY) ── */
  const TMDB_KEY = '__AGH_TMDB_KEY__';
  const hasTmdb = TMDB_KEY !== '' && !TMDB_KEY.startsWith('__AGH_');
  const TMDB = 'https://api.themoviedb.org/3';
  const tmdbCache = new Map();   // path -> { at, j }
  async function tmdbGet(path, ttl) {
    const hit = tmdbCache.get(path);
    if (hit && Date.now() - hit.at < ttl) return hit.j;
    const r = await realFetch(`${TMDB}${path}${path.includes('?') ? '&' : '?'}api_key=${encodeURIComponent(TMDB_KEY)}`);
    if (!r.ok) { const e = new Error(`TMDB answered HTTP ${r.status}`); e.status = r.status === 404 ? 404 : 502; throw e; }
    const j = await r.json();
    tmdbCache.set(path, { at: Date.now(), j });
    if (tmdbCache.size > 300) tmdbCache.delete(tmdbCache.keys().next().value);
    return j;
  }
  const img = (p, size) => (p ? `https://image.tmdb.org/t/p/${size}${p}` : '');
  const tmdbItem = (x) => ({ id: x.id, title: x.title || x.name || '', original: x.original_title || x.original_name || '', year: String(x.release_date || x.first_air_date || '').slice(0, 4),
    overview: x.overview || '', backdrop: img(x.backdrop_path, 'w1280'), poster: img(x.poster_path, 'w342'), rating: x.vote_average || 0, votes: x.vote_count || 0 });
  async function tmdbTitle(q) {
    const type = q.get('type') === 'tv' ? 'tv' : 'movie', id = String(q.get('id') || '');
    if (!/^\d{1,10}$/.test(id)) return fail(400, 'Invalid id');
    const credits = type === 'tv' ? 'aggregate_credits' : 'credits';
    const j = await tmdbGet(`/${type}/${id}?append_to_response=${credits}`, 864e5);
    const runtime = Number(type === 'tv' ? (j.episode_run_time && j.episode_run_time[0]) || (j.last_episode_to_air && j.last_episode_to_air.runtime) : j.runtime) || 0;
    const cast = ((j[credits] && j[credits].cast) || []).slice(0, 12).map((c) => ({ name: c.name || '', role: c.character || (c.roles && c.roles[0] && c.roles[0].character) || '', photo: img(c.profile_path, 'w185') }));
    return json(200, { runtime, poster: img(j.poster_path, 'w500'), cast });
  }
  async function trending() {
    const page = async (type, n) => ((await tmdbGet(`/trending/${type}/week?page=${n}`, 6 * 3600e3)).results || []).map(tmdbItem);
    const [m1, m2, t1, t2] = await Promise.all([page('movie', 1), page('movie', 2), page('tv', 1), page('tv', 2)]);
    return json(200, { movie: [...m1, ...m2], tv: [...t1, ...t2] });
  }
  async function genres(q) {
    const j = await tmdbGet(`/genre/${q.get('type') === 'tv' ? 'tv' : 'movie'}/list?language=en`, 864e5);
    return json(200, { genres: j.genres || [] });
  }
  async function toprated(q) {
    const type = q.get('type') === 'tv' ? 'tv' : 'movie';
    const ids = String(q.get('genres') || '').split(',').filter(Boolean);
    if (ids.length > 20 || ids.some((g) => !/^\d{1,6}$/.test(g))) return fail(400, 'Invalid genres');
    const page = Math.min(500, Math.max(1, Number(q.get('page')) || 1));
    let path = `/discover/${type}?sort_by=vote_average.desc&vote_count.gte=${type === 'tv' ? 200 : 500}&include_adult=false&language=en-US&page=${page}`;
    if (ids.length) path += `&with_genres=${ids.join('%7C')}`;
    const j = await tmdbGet(path, 864e5);
    return json(200, { page, pages: Math.min(500, j.total_pages || 1), results: (j.results || []).map(tmdbItem) });
  }

  /* ── the requests ── */
  async function answer(path, q, init) {
    switch (path) {
      case '/api/capabilities': return json(200, { ffmpeg: false, opensubtitles: false, tmdb: hasTmdb });
      case '/api/fetch':
      case '/api/stream': {
        const url = q.get('url');
        if (!/^https?:\/\//i.test(url || '')) return fail(400, 'Invalid URL');
        try { return await realFetch(url); } catch (e) { return fail(502, 'Could not reach the provider'); }
      }
      case '/api/epg': return direct(await tzEpg(JSON.parse((init && init.body) || '{}')));
      case '/api/fixtures': return fixtures(q);
      case '/api/schedule': return schedule(q);
      case '/api/tv': return tv(q);
      case '/api/trending': case '/api/toprated': case '/api/genres': case '/api/tmdb':
        if (!hasTmdb) return fail(501, 'TMDB isn’t available in this build');
        return path === '/api/trending' ? trending() : path === '/api/toprated' ? toprated(q) : path === '/api/genres' ? genres(q) : tmdbTitle(q);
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
