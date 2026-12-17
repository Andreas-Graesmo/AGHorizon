'use strict';
/* AG Horizon – the Football page: your teams' matches, from the TV guide and the channel names (football-core.js
   finds them), each team on its own; a search for any team or match; and picking the teams. The rail's ball icon. */

const fb = { q: '', picking: false };
const fbTeamsChosen = () => LS.get('tuner.fbTeams', []).map((id) => FB_TEAMS.find((t) => t.id === id)).filter(Boolean);
function fbToggleTeam(id) {
  const ids = LS.get('tuner.fbTeams', []);
  // when each was picked: sync keeps the newest choice and the order (sync.js)
  if (!ids.includes(id)) LS.set('tuner.fbTeamsAt', { ...LS.get('tuner.fbTeamsAt', {}), [id]: Date.now() });
  LS.set('tuner.fbTeams', ids.includes(id) ? ids.filter((x) => x !== id) : [...ids, id]);
  fbTeamsChanged(`[data-fb-team="${id}"]`);
}
// The teams changed: the page that shows them again, the remote still on what it pressed
function fbTeamsChanged(sel) {
  if (ui.route === 'settings') renderSettings(); else if (ui.route === 'football') renderFootball();
  if (sel) $(`#v-${ui.route} ${sel}`)?.focus();
}
// Your main team (Settings › Football): what the Football page opens on, and the dashboard's team. The first picked
// until one is chosen.
function fbMainTeam() {
  const teams = fbTeamsChosen();
  return teams.find((t) => t.id === LS.get('tuner.fbMain', '')) || teams[0] || null;
}

// The live channels of every playlist that has loaded; the current one is loaded, with its guide, if it hasn't been.
function fbChannels() {
  const pid = curPid();
  const p = pid && playlistById(pid);
  if (p && !state.cache[p.id] && !fb.loading) {
    fb.loading = true;
    loadPlaylist(p).catch(() => {}).finally(() => { fb.loading = false; if (ui.route === 'football') renderFootball(); });
  }
  if (p && state.cache[p.id] && !state.epg[p.id] && !state.epgState[p.id]) loadEpg(p);
  const out = [];
  for (const pl of state.playlists) { const info = state.cache[pl.id]; if (info && info.channels) out.push(...info.channels); }
  return shownOnly(out);
}
// The guide and channel names, ready to search: built again when a playlist or its guide changes, a little at a time
// with a pause between, so the page (and a TV's remote) stays responsive while it builds.
function fbIndex() {
  const chans = fbChannels();
  const key = hiddenVer + '#' + state.playlists.map((p) => `${p.id}:${state.cache[p.id] ? state.cache[p.id].channels.length : 0}:${state.epg[p.id] ? Object.keys(state.epg[p.id].programmes).length + '@' + state.epg[p.id].parsedAt : 0}`).join('|');
  if (fb.index && fb.index.key === key) return fb.index.done ? fb.index.data : null;
  if (fb.index && fb.index.key !== key && fb.index.job) clearTimeout(fb.index.job);
  const job = { key, data: fbNewIndex(), done: false, job: 0 };
  fb.index = job;
  const now = Date.now();
  let i = 0;
  // a piece at a time of at most ~12 ms (not 100 channels: with a full guide, one piece took up to half a second on a TV)
  const step = () => {
    if (fb.index !== job) return;
    const until = performance.now() + 12;
    for (; i < chans.length && (i % 20 || performance.now() < until); i++) fbIndexAdd(job.data, chans[i], (ch) => programmesFor(ch), now);
    if (i < chans.length) { job.job = setTimeout(step, 0); return; }
    job.done = true;
    if (ui.route === 'football') fbRefresh();
    else fbDashRefresh();
  };
  step();
  return job.done ? job.data : null;
}
// Each team's real matches from TheSportsDB (/api/fixtures), which tell a match from last weekend's replay: kept 6 hours
// (here and across restarts), a failed lookup 10 minutes. TheSportsDB's name for a team, where it differs from ours:
const FB_TSDB_NAMES = { brighton: 'Brighton and Hove Albion', athletic: 'Athletic Bilbao', inter: 'Inter Milan', psg: 'Paris SG', atletico: 'Atletico Madrid' };
// TheSportsDB's id of each team, so it isn't looked up by name first (one request less each)
const FB_TSDB_IDS = { arsenal: '133604', 'aston-villa': '133601', bournemouth: '134301', brentford: '134355', brighton: '133619', burnley: '133623', chelsea: '133610', 'crystal-palace': '133632', everton: '133615', fulham: '133600', ipswich: '133622', leeds: '133635', leicester: '133626', liverpool: '133602', 'man-city': '133613', 'man-utd': '133612', newcastle: '134777', 'nottingham-forest': '133720', southampton: '134778', sunderland: '133603', tottenham: '133616', 'west-ham': '133636', wolves: '133599', aalesund: '133998', 'bodo-glimt': '135497', brann: '134571', bryne: '134750', fredrikstad: '134749', hamkam: '134753', haugesund: '134572', kfum: '135723', kristiansund: '134754', lillestrom: '134569', molde: '133958', odd: '134573', rosenborg: '133990', sandefjord: '135715', sarpsborg: '134566', start: '134568', stromsgodset: '134564', tromso: '133997', valerenga: '134574', viking: '134570', athletic: '133727', atletico: '133729', barcelona: '133739', 'real-betis': '133722', 'real-madrid': '133738', 'real-sociedad': '133724', sevilla: '133735', valencia: '133725', villarreal: '133740', atalanta: '134782', inter: '133681', juventus: '133676', lazio: '133668', milan: '133667', napoli: '133670', roma: '133682', bayern: '133664', dortmund: '133650', frankfurt: '133814', gladbach: '134779', leipzig: '134695', leverkusen: '133666', stuttgart: '133660', lille: '133711', lyon: '133713', marseille: '133707', monaco: '133823', nice: '133712', psg: '133714', 'nt-norway': '136516', 'nt-england': '133914', 'nt-scotland': '136450', 'nt-wales': '135982', 'nt-sweden': '133916', 'nt-denmark': '133906', 'nt-germany': '133907', 'nt-france': '133913', 'nt-spain': '133909', 'nt-italy': '133910', 'nt-netherlands': '133905', 'nt-portugal': '133908', 'nt-belgium': '134515', 'nt-croatia': '133912', 'nt-brazil': '134496', 'nt-argentina': '134509', 'nt-usa': '134514' };
const fbFold = (s) => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/ø/g, 'o').replace(/Ø/g, 'O').replace(/æ/g, 'ae').replace(/å/g, 'a');
fb.fx = LS.get('tuner.fbFixtures', {});
function fbFixtures(team) {
  const c = fb.fx[team.id];
  // (kept by a version before the matches had TheSportsDB's id, for their TV channels: asked again)
  const old = c && c.v && [...(c.v.next || []), ...(c.v.last || [])].some((f) => f.id === undefined);
  if (c && !old && Date.now() - c.t < (c.v ? 6 * 3600e3 : c.miss ? 864e5 : 10 * 60e3)) return c.v;
  if (c && c.busy) return c.v || null;
  fb.fx[team.id] = { ...(c || {}), busy: true, t: c ? c.t : 0 };
  const tid = FB_TSDB_IDS[team.id];
  const names = tid ? [team.name] : [...new Set([FB_TSDB_NAMES[team.id], team.name, fbFold(team.name)].filter(Boolean))];
  (async () => {
    let v = null, miss = true;
    for (const n of names) {
      const r = await fetch(`/api/fixtures?q=${enc(n)}${tid ? `&id=${tid}` : ''}`).catch(() => null);
      if (r && r.ok) { v = await r.json().catch(() => null); if (v) break; }
      if (!r || r.status !== 404) { miss = false; break; }   // TheSportsDB is down: not "no such team"; try again soon
    }
    fb.fx[team.id] = { t: Date.now(), v, miss: !v && miss };
    fb.ver = (fb.ver || 0) + 1;
    const keep = {};
    for (const [id, x] of Object.entries(fb.fx)) if (x.v || x.miss) keep[id] = { t: x.t, v: x.v, miss: x.miss };
    LS.set('tuner.fbFixtures', keep);
    if (ui.route === 'football' && v) fbRefresh();
    else if (v) fbDashRefresh();
  })();
  return (c && c.v) || null;
}
// A match's TV channels from TheSportsDB (/api/tv): kept here and across restarts as the server keeps them (6 hours,
// none found an hour). fbTvGet waits for them; fbTvNow answers at once (null: not here yet; asked, and the page drawn
// again when they come). Only for today's matches (and one still on after midnight): each is a request to TheSportsDB,
// whose free key allows about 30 a minute.
fb.tv = LS.get('tuner.fbTv', {});
const fbTvToday = (fx) => fx.at < fbDayStart(1) && fx.at >= Math.min(fbDayStart(0), Date.now() - 3 * 3600e3);
function fbTvGet(fx) {
  if (!fx || !fx.id || !fbTvToday(fx)) return Promise.resolve([]);
  const c = fb.tv[fx.id];
  if (c && c.names && Date.now() - c.t < (c.names.length ? 6 * 3600e3 : 3600e3)) return Promise.resolve(c.names);
  if (c && c.job) return c.job;
  const job = fetch(`/api/tv?id=${enc(fx.id)}`).then((r) => (r.ok ? r.json() : null)).catch(() => null).then((j) => {
    const names = j && Array.isArray(j.channels) ? j.channels.map((x) => x.name) : (c && c.names) || [];
    fb.tv[fx.id] = { t: j ? Date.now() : (c && c.t) || 0, names };
    fb.ver = (fb.ver || 0) + 1;
    const keep = {};
    for (const [id, x] of Object.entries(fb.tv)) if (x.names && Date.now() - x.t < 2 * 864e5) keep[id] = { t: x.t, names: x.names };
    LS.set('tuner.fbTv', keep);
    return names;
  });
  fb.tv[fx.id] = { ...(c || {}), job };
  return job;
}
function fbTvNow(fx) {
  if (!fx || !fx.id || !fbTvToday(fx)) return [];
  const c = fb.tv[fx.id];
  const fresh = c && c.names && Date.now() - c.t < (c.names.length ? 6 * 3600e3 : 3600e3);
  if (!fresh && !(c && c.job)) fbTvGet(fx).then((names) => { if (names.length) { if (ui.route === 'football') fbRefresh(); else fbDashRefresh(); } });
  return c && c.names ? c.names : null;
}
const fbTvChannels = (fx) => fbTvMatch(fbTvNow(fx) || [], fbChannels());
const fbTvAlso = (fx, sure) => fbTvSiblings(fbTvNow(fx) || [], fbChannels(), sure);   // TNT Sports Ultimate beside TNT Sports 1
const fbVs = (f) => `${f.home} – ${f.away}`;
function fbFixtureLine(team) {
  const fx = fbFixtures(team);
  if (!fx) return '';
  const { next, last } = fbNextLast([...fx.next, ...fx.last], Date.now());
  const part = (label, f, extra) => f ? `<span><b>${label}</b> ${esc(fbVs(f))}${extra}<small class="muted"> · ${esc(f.league)}</small></span>` : '';
  const html = part(next && next.at <= Date.now() ? 'Now:' : 'Next:', next, next ? ` <span class="muted">${esc(fbWhen(next.at))}</span>` : '') + part('Last:', last, last ? ` <b class="fb-score">${esc(last.score)}</b>` : '');
  return html ? `<div class="fb-fx">${html}</div>` : '';
}

const fbRefresh = () => { if ($('#fbBody')) $('#fbBody').innerHTML = fbBody(); };

const fbGuideState = () => {
  const pid = curPid();
  return fb.loading ? 'loading' : String((pid && state.epgState[pid]) || '');
};

function fbWhen(ms) {
  const d = new Date(ms), today = new Date();
  const day = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const diff = Math.round((day(d) - day(today)) / 86400e3);
  const label = diff === 0 ? '' : diff === 1 ? 'Tomorrow ' : d.toLocaleDateString([], { weekday: 'short' }) + ' ';
  return label + fmtTime(ms);
}

const FB_MAX_CHANNELS = 6;
const FB_TAGS = { live: 'Live match', replay: 'Replay', show: 'Show' };
fb.open = new Set();   // the rows whose channels all show ("+16 more" pressed)
const fbRowKey = (r) => `${r.p[0]}|${r.p[2]}`;
// A live match's kick-off: from the fixture list when it confirms the match, else when the broadcast starts.
const fbKickoff = (r) => fbWhen(r.fx && r.fx.at ? r.fx.at : r.p[0]);

function fbRow(r, now, replay = false) {
  const live = r.p[0] <= now && !replay && fbIsLiveMatch(r);
  const onNow = r.p[0] <= now && r.p[1] > now;
  const open = fb.open.has(fbRowKey(r));
  // a match from the fixture list: its English name and competition, and an English description if a channel has one
  const title = r.fx ? `${r.fx.home} – ${r.fx.away}` : r.p[2] || '';
  const about = r.fx ? fbEnglishText(r.texts) : r.p[3];
  const may = (ch) => r.maybe && r.maybe.has(ch.uid);   // a guess: the guide only names the competition there
  const chs = (open ? r.chs : r.chs.slice(0, FB_MAX_CHANNELS)).map((ch) => `<button class="chip-btn fb-ch${may(ch) ? ' maybe' : ''}" data-fb-play="${esc(ch.uid)}" title="${may(ch) ? esc(fbMaybeTitle(r.fx && r.fx.league)) : `Watch on ${esc(ch.name)}`}">${esc(ch.name)}</button>`).join('');
  const more = r.chs.length <= FB_MAX_CHANNELS ? ''
    : `<button class="chip-btn ghost fb-more" data-fb-more="${esc(fbRowKey(r))}">${open ? 'Fewer' : `+${r.chs.length - FB_MAX_CHANNELS} more`}</button>`;
  const pct = onNow ? Math.max(0, Math.min(100, ((now - r.p[0]) / (r.p[1] - r.p[0])) * 100)) : 0;
  return `<div class="fb-row${live ? ' live' : ''}${replay ? ' replay' : ''}">
    <div class="fb-when">${live ? '<span class="live-badge"><i></i>LIVE</span>' : onNow && !replay ? '<span class="fb-onnow">On now</span>' : esc(fbWhen(r.p[0]))}<small>${esc(fmtTime(r.p[0]))} – ${esc(fmtTime(r.p[1]))}</small>${onNow && !replay ? `<div class="bar"><i style="width:${pct.toFixed(0)}%"></i></div>` : ''}</div>
    <div class="fb-what"><b>${esc(title)}</b>${FB_TAGS[r.tag] ? `<span class="fb-tag ${r.tag}">${FB_TAGS[r.tag]}${r.tag === 'live' ? ` · Kick-off ${esc(fbKickoff(r))}` : ''}</span>` : ''}${r.fx && !r.guess ? `<span class="fb-ok" title="Kick-off ${esc(fbWhen(r.fx.at))}: ${esc(fbVs(r.fx))}">✓ ${esc(r.fx.league || 'Match')}</span>` : ''}${r.guess ? `<span class="fb-ok fb-guess" title="${esc(FB_GUESS[r.guess][1].replace('the competition', `“${r.fx.league}”`))}">${esc(FB_GUESS[r.guess][0])}: ${esc(r.fx.league)}</span>` : ''}${about ? `<p class="muted">${esc(String(about).slice(0, 160))}</p>` : ''}</div>
    <div class="fb-chs">${chs}${more}</div></div>`;
}

// What the guide and the channel names have for a test (a team, or a text): now, later, and channels named after it.
function fbResults(test, emptyText, all = false, team = null) {
  const now = Date.now();
  const index = fbIndex();
  if (!index) return '<p class="muted fb-none">Searching the TV guide…</p>';
  const r = fbSearchIndex(test, index, now, all);
  const rows = fbGroup([...r.now, ...r.later]);
  const fx = team && fbFixtures(team);
  const split = team ? fbSplitTeam(rows, team, fx ? [...fx.next, ...fx.last] : null) : fbSplitReplays(rows);
  // the next match, where the guide names only its competition ("Premier League") at kick-off
  const fxs = fx ? [...fx.next, ...fx.last] : [];
  const nx = fbNextLast(fxs, now).next, tvs = fbTvChannels(nx);
  const guess = team && fx && fbTeamGuess(fxs, split.main, index.sport, now, tvs, fbTvAlso(nx, tvs));
  if (guess) split.main.push(guess);
  const nowRows = split.main.filter((x) => x.p[0] <= now), later = split.main.filter((x) => x.p[0] > now).slice(0, 30);
  const replays = split.replays.sort((a, b) => a.p[0] - b.p[0]).slice(0, 30);
  const named = r.channels.filter((ch) => !r.now.some((h) => h.ch === ch) && !r.later.some((h) => h.ch === ch)).slice(0, 24);
  if (!nowRows.length && !later.length && !named.length && !replays.length) {
    const g = fbGuideState();
    const why = g === 'loading' ? 'Loading the TV guide…' : g === 'none' ? 'This playlist has no TV guide, so only channel names are searched.' : g.startsWith('error') ? `The TV guide could not be loaded (${esc(g.slice(7))}): only channel names are searched.` : '';
    return `<p class="muted fb-none">${emptyText}${why ? ` ${why}` : ''}</p>`;
  }
  // the channels named after a match first (owner's request), then the matches; replays and highlights last
  const wait = fbGuideState() === 'loading' ? '<p class="muted fb-none">Loading the TV guide… more matches may show up.</p>' : '';
  return `${wait}${named.length ? `<h4 class="fb-sub">Channels</h4><div class="fb-chs wrap">${named.map((ch) => `<button class="chip-btn fb-ch" data-fb-play="${esc(ch.uid)}">${esc(ch.name)}</button>`).join('')}</div>` : ''}
    ${nowRows.length ? `<h4 class="fb-sub">On now</h4><div class="fb-list">${nowRows.map((x) => fbRow(x, now)).join('')}</div>` : ''}
    ${later.length ? `<h4 class="fb-sub">Coming up</h4><div class="fb-list">${later.map((x) => fbRow(x, now)).join('')}</div>` : ''}
    ${replays.length ? `<h4 class="fb-sub">Replays, highlights and shows</h4><div class="fb-list fb-replays">${replays.map((x) => fbRow(x, now, true)).join('')}</div>` : ''}`;
}

// Settings › Football: your main team, what the dashboard shows, and every team to pick from
function fbSettingsHtml() {
  const teams = fbTeamsChosen(), main = fbMainTeam();
  const dashAll = LS.get('tuner.fbDash', 'main') === 'all';
  const seg = `<div class="seg">${[['main', 'Main team'], ['all', 'All your teams']].map(([v, l]) => `<button data-fb-dash="${v}" class="${(dashAll ? 'all' : 'main') === v ? 'on' : ''}" aria-pressed="${(dashAll ? 'all' : 'main') === v}">${l}</button>`).join('')}</div>`;
  return `<section class="set-card">
      <div class="set-row"><div><b>Main team</b><p class="muted">The Football page opens on it.</p></div>${teams.length
        ? `<select data-fb-main aria-label="Main team">${teams.map((t) => `<option value="${t.id}"${t === main ? ' selected' : ''}>${esc(t.name)}</option>`).join('')}</select>`
        : '<span class="muted">Pick your teams below first.</span>'}</div>
      <div class="set-row"><div><b>Live football on the dashboard</b><p class="muted">Whose matches the dashboard’s “Live football” row shows while they are on. Show, hide or move the row in Settings › Dashboard.</p></div>${seg}</div>
    </section>
    <h3 class="set-sec">Your teams</h3>${fbPicker()}`;
}

function fbPicker() {
  const chosen = new Set(LS.get('tuner.fbTeams', []));
  return `<section class="set-card fb-picker"><p class="muted">Pick as many as you like. On the Football page, choose which one shows; “All live now” shows every one that is playing.</p>
    ${FB_LEAGUES.map((lg) => `<h4 class="fb-sub">${esc(lg)}</h4><div class="fb-chs wrap">${FB_TEAMS.filter((t) => t.league === lg).map((t) =>
      `<button class="chip-btn${chosen.has(t.id) ? ' on' : ''}" data-fb-team="${t.id}">${chosen.has(t.id) ? '✓ ' : ''}${esc(t.name)}</button>`).join('')}</div>`).join('')}</section>`;
}

function fbSearchHtml() {
  const q = fb.q.trim();
  if (!q) return '';
  const teams = fbFindTeams(q).slice(0, 6);
  const chosen = new Set(LS.get('tuner.fbTeams', []));
  const t = teams[0];
  // a team's name: all its names; anything else: the words, anywhere in a title, a description or a channel's name
  const test = t ? (doc) => fbMatchDoc(t, doc) : fbText(q);
  const add = teams.length ? `<div class="fb-chs wrap">${teams.map((x) => chosen.has(x.id) ? '' : `<button class="chip-btn" data-fb-team="${x.id}">＋ Add ${esc(x.name)}</button>`).join('')}</div>` : '';
  return `<section class="sec fb-team"><div class="rail-head"><h3>${t ? esc(t.name) : `“${esc(q)}”`}</h3>${t ? `<span class="muted">${esc(t.league)}</span>` : ''}</div>
    ${t ? fbFixtureLine(t) : ''}${add}${fbResults(test, `Nothing for ${esc(t ? t.name : q)} in the TV guide or the channel names right now.`, !t, t)}</section>`;
}

// With several teams, one shows at a time, picked at the top of the page; the one picked last is remembered.
const fbAllLive = () => LS.get('tuner.fbTeam', '') === '*';
function fbShownTeams(teams) {
  if (teams.length < 2) return teams;
  const id = LS.get('tuner.fbTeam', '');
  return [teams.find((t) => t.id === id) || fbMainTeam()];
}
function fbTeamPick(teams, shown) {
  const sched = '<button class="chip-btn" data-fb-act="schedule"><svg class="ic"><use href="#i-guide"/></svg>Schedule</button>';
  if (teams.length < 2) return `<div class="fb-pick">${sched}</div>`;
  const all = fbAllLive();
  return `<div class="fb-pick"><span class="muted">Team</span><select id="fbPick" aria-label="Team shown">${teams.map((t) =>
    `<option value="${t.id}"${t === shown && !all ? ' selected' : ''}>${esc(t.name)}</option>`).join('')}${all ? '<option value="*" selected hidden>All teams, live now</option>' : ''}</select>
    <button class="chip-btn${all ? ' on' : ''}" data-fb-act="all-live" aria-pressed="${all}"><span class="live-dot"></span>All live now</button>${sched}</div>`;
}

function fbBody() {
  const teams = fbTeamsChosen();
  if (!teams.length) {
    if (fb.q.trim()) return fbSearchHtml() + fbTeamPick(teams, null);
    setTimeout(fbTodayRender, 0);   // drawn into #fbToday once it is on the page
    return fbSearchHtml() + fbTeamPick(teams, null) + `<div class="hint-card fb-start"><b>Pick your teams</b><p class="muted">Choose the teams you follow, and their matches show here: what’s on now, what’s coming up, and the channels showing them.</p><button class="btn" data-fb-act="teams">Pick your teams</button></div><div id="fbToday"></div>`;
  }
  const shown = fbShownTeams(teams);
  if (teams.length > 1 && fbAllLive()) return fbSearchHtml() + fbTeamPick(teams, null) + fbAllLiveHtml(teams);
  return fbSearchHtml() + fbTeamPick(teams, shown[0]) + shown.map((t) => `<section class="sec fb-team" data-team="${t.id}">
      <div class="rail-head"><h3>${esc(t.name)}</h3><span class="muted">${esc(t.league)}</span><div class="grow"></div>
        <button class="icon-btn sm" data-fb-team="${t.id}" title="Remove ${esc(t.name)}" aria-label="Remove ${esc(t.name)}"><svg class="ic"><use href="#i-x"/></svg></button></div>
      ${fbFixtureLine(t)}
      ${fbResults((doc) => fbMatchDoc(t, doc), `No ${esc(t.name)} match in the TV guide or the channel names right now. The guide covers about the next day and a half.`, false, t)}</section>`).join('');
}

// Every one of your teams' matches that is on now, together
function fbAllLiveHtml(teams) {
  const index = fbIndex();
  if (!index) return '<p class="muted fb-none">Searching the TV guide…</p>';
  const now = Date.now();
  const rows = fbLiveRows(teams);
  return `<section class="sec fb-team"><div class="rail-head"><h3>Live now</h3><span class="muted">${esc(teams.map((t) => t.name).join(', '))}</span></div>
    ${rows.length ? `<div class="fb-list">${rows.map((r) => fbRow(r, now)).join('')}</div>` : '<p class="muted fb-none">None of your teams is playing right now.</p>'}</section>`;
}

function renderFootball() {
  const el = $('#v-football');
  if (!$('#fbBody', el)) {
    el.innerHTML = `<div class="page">${pageHead('Football', 'Your teams’ matches, from the TV guide and the channel names', '<button class="btn ghost" id="fbTeamsBtn" data-fb-act="teams">Your teams</button>')}
      <label class="fb-search"><svg class="ic"><use href="#i-search"/></svg><input id="fbInput" type="search" placeholder="Search a team or a match, e.g. Man Utd, mufc, Brann – Molde" spellcheck="false" autocomplete="off"></label>
      <div id="fbBody"></div></div>`;
  }
  $('#fbInput').value = fb.q;
  $('#fbTeamsBtn').hidden = !fbTeamsChosen().length;
  $('#fbBody').innerHTML = fbBody();   // only the results: the search box keeps its focus and caret
}

$('#v-football').addEventListener('input', (e) => {
  if (e.target.id !== 'fbInput') return;
  fb.q = e.target.value;
  clearTimeout(fb.t);
  fb.t = setTimeout(fbRefresh, 250);
});
$('#v-football').addEventListener('change', (e) => {
  if (e.target.id !== 'fbPick') return;
  LS.set('tuner.fbTeam', e.target.value);
  LS.set('tuner.fbTeamLast', e.target.value);
  fbRefresh();
  $('#fbPick')?.focus();   // the page was drawn again: the remote stays on the picker
});
$('#v-football').addEventListener('click', (e) => {
  const play = e.target.closest('[data-fb-play]');
  if (play) {
    const ch = (fb.index && fb.index.data.chans.find((c) => c.ch.uid === play.dataset.fbPlay) || {}).ch;
    if (ch) playChannel(ch);
    return;
  }
  const more = e.target.closest('[data-fb-more]');
  if (more) {
    const k = more.dataset.fbMore;
    if (fb.open.has(k)) fb.open.delete(k); else fb.open.add(k);
    fbRefresh();
    // the remote stays on the button ("Fewer" now, at the end of the list)
    $(`#v-football [data-fb-more="${CSS.escape(k)}"]`)?.focus();
    return;
  }
  const team = e.target.closest('[data-fb-team]');
  if (team) { fbToggleTeam(team.dataset.fbTeam); return; }
  const act = e.target.closest('[data-fb-act]');
  if (act && act.dataset.fbAct === 'all-live') {
    // on: every team's live match; off: back to the team picked before
    if (!fbAllLive()) LS.set('tuner.fbTeamLast', LS.get('tuner.fbTeam', ''));
    LS.set('tuner.fbTeam', fbAllLive() ? LS.get('tuner.fbTeamLast', '') : '*');
    fbRefresh();
    $('#v-football [data-fb-act="all-live"]')?.focus();
    return;
  }
  if (act && act.dataset.fbAct === 'schedule') { fbSchedOpen(); return; }
  // Your teams: Settings › Football (Back comes back here)
  if (act && act.dataset.fbAct === 'teams') openSettings('Football');
});
/* ── The dashboard's "Live football" row: your teams' matches that are on now, with the channels showing them.
   Never holds the dashboard up: it is worked out after the dashboard shows (the guide searched a few hundred channels
   at a time, the fixtures fetched in the background), and only when you have teams and the row is on. */
fb.dash = '';
function fbDashLive() {
  const all = LS.get('tuner.fbDash', 'main') === 'all';
  const teams = all ? fbTeamsChosen() : [fbMainTeam()].filter(Boolean);
  if (!teams.length || !dashOn('football')) return [];
  return fbLiveRows(teams);
}
// your teams' matches on now, one row each (with its team), from the guide and the fixtures
// Kept for half a minute, or until the index, a team's fixtures or a match's TV channels change: searching tens of
// thousands of channel names for each team was most of drawing the dashboard on a TV.
function fbLiveRows(teams) {
  const index = fbIndex();
  if (!index) return [];
  const key = `${teams.map((t) => t.id)}|${Math.floor(Date.now() / 30e3)}|${fb.ver || 0}`;
  if (fb.live && fb.live.index === index && fb.live.key === key) return fb.live.rows;
  const rows = fbLiveRowsNow(teams, index);
  fb.live = { index, key, rows };
  return rows;
}
function fbLiveRowsNow(teams, index) {
  const now = Date.now(), out = [];
  for (const t of teams) {
    const r = fbSearchIndex((doc) => fbMatchDoc(t, doc), index, now);
    const fx = fbFixtures(t);
    const main = fbSplitTeam(fbGroup(r.now), t, fx ? [...fx.next, ...fx.last] : null).main;
    const fxs = fx ? [...fx.next, ...fx.last] : [];
    // TheSportsDB's TV channels for it, and the guide's "Premier League"-only airings at its kick-off
    const nx = fbNextLast(fxs, now).next, tvs = fbTvChannels(nx);
    const guess = fx && fbTeamGuess(fxs, main, index.sport, now, tvs, fbTvAlso(nx, tvs));
    if (guess) main.push(guess);
    const live = main.filter((x) => x.p[0] <= now && x.p[1] > now && fbIsLiveMatch(x));   // on now, and the match itself: not a replay or a show
    for (const m of live) if (!out.some((o) => o.p === m.p || o.chs.some((c) => m.chs.includes(c)))) out.push({ ...m, team: t });
  }
  return out;
}
function fbDashHtml() {
  if (!fb.dashReady) return fb.dash;
  // one row, one card per match: several of your teams playing at once no longer fill the dashboard
  fb.dash = dashRail('Live football', fbDashLive(), fbMatchCard);
  return fb.dash;
}
// A match on now: the teams, the league, how far it has come, and a button per channel showing it (OK / a click
// plays that channel; on a TV ← → moves between them as between cards)
function fbMatchCard(m) {
  const now = Date.now();
  const title = m.fx ? `${m.fx.home} – ${m.fx.away}` : m.p[2] || m.team.name;
  const pct = Math.max(0, Math.min(100, ((now - m.p[0]) / (m.p[1] - m.p[0])) * 100));
  for (const ch of m.chs) cardIndex.set(ch.uid, ch);
  const key = fbRowKey(m), open = fb.dashOpen.has(key);   // +N pressed: all its channels
  const may = (ch) => m.maybe && m.maybe.has(ch.uid);
  const chips = (open ? m.chs : m.chs.slice(0, 6)).map((ch) => `<button class="chip-btn fb-ch${may(ch) ? ' maybe' : ''}" data-ch-uid="${esc(ch.uid)}" title="${may(ch) ? esc(fbMaybeTitle(m.fx && m.fx.league)) : `Watch on ${esc(ch.name)}`}">${esc(ch.name)}</button>`).join('');
  return `<div class="fb-mcard" data-fb-key="${esc(key)}"><div class="fb-mc-top"><span class="live-badge"><i></i>LIVE</span><span class="muted">${m.guess ? `<span class="fb-guess" title="${esc(FB_GUESS[m.guess][1].replace('the competition', `“${m.fx.league}”`))}">${FB_GUESS[m.guess][0]}</span> · ` : ''}${esc((m.fx && m.fx.league) || m.team.name)}</span></div>
    <b class="fb-mc-title" title="${esc(title)}">${esc(title)}</b>
    <div class="bar"><i style="width:${pct.toFixed(0)}%"></i></div><small class="muted">Kick-off ${esc(fbKickoff(m))}</small>
    <div class="fb-mc-chs">${chips}${!open && m.chs.length > 6 ? `<button class="chip-btn fb-more" data-fb-dash-more="${esc(key)}" title="Show all ${m.chs.length} channels" aria-label="Show all ${m.chs.length} channels">+${m.chs.length - 6}</button>` : ''}</div></div>`;
}
fb.dashOpen = new Set();   // the dashboard's matches whose channels all show
document.addEventListener('click', (e) => {
  const b = e.target.closest('[data-fb-dash-more]');
  if (!b) return;
  const card = b.closest('.fb-mcard'), shown = card ? card.querySelectorAll('.fb-ch').length : 0;
  fb.dashOpen.add(b.dataset.fbDashMore);
  fb.dash = '';
  const slot = $('#dashFb');
  if (slot) slot.innerHTML = fbDashHtml();
  // the focus on the first channel that came in (a TV's remote stays in the card)
  $(`#dashFb .fb-mcard[data-fb-key="${CSS.escape(b.dataset.fbDashMore)}"]`)?.querySelectorAll('.fb-ch')[shown]?.focus();
});
// the row again, in place; not while the remote is on it, unless the matches themselves changed
function fbDashRefresh() {
  const slot = $('#dashFb');
  if (ui.route !== 'dashboard' || !slot) return;
  const before = fb.dash;
  const html = fbDashHtml();
  if (html === slot.innerHTML || (slot.contains(document.activeElement) && html.replace(/style="width:\d+%"/g, '') === before.replace(/style="width:\d+%"/g, ''))) return;
  slot.innerHTML = html;
}
// a few seconds after the app starts, so starting isn't any slower
setTimeout(() => { fb.dashReady = true; fbDashRefresh(); }, 4000);

// the guide arrived, or the minute changed: what is on now moves on
setInterval(() => {
  if (ui.route === 'football' && document.activeElement !== $('#fbInput')) renderFootball();
  else if (ui.route === 'dashboard') fbDashRefresh();
}, 60e3);

// Settings › Football: a team picked or removed, the main team, the dashboard's choice
$('#v-settings').addEventListener('click', (e) => {
  const team = e.target.closest('[data-fb-team]');
  if (team) { fbToggleTeam(team.dataset.fbTeam); return; }
  const d = e.target.closest('[data-fb-dash]');
  if (d) { LS.set('tuner.fbDash', d.dataset.fbDash); fb.dash = ''; renderSettings(); $(`#v-settings [data-fb-dash="${d.dataset.fbDash}"]`)?.focus(); }
});
$('#v-settings').addEventListener('change', (e) => {
  if (!e.target.matches('[data-fb-main]')) return;
  LS.set('tuner.fbMain', e.target.value);
  LS.set('tuner.fbTeam', '');   // the Football page opens on it
  fb.dash = '';
});

/* ── Schedule: a league's matches (or your teams'), today and the next 6 days, from TheSportsDB; the ones the TV guide
   has get their channels, to watch from here. A dialog over the page; Back or ✕ closes it. ── */
const FB_SCHED_LEAGUES = [['mine', 'Your teams'], ['4328', 'Premier League'], ['4329', 'Championship'], ['4358', 'Eliteserien'],
  ['4335', 'La Liga'], ['4332', 'Serie A'], ['4331', 'Bundesliga'], ['4334', 'Ligue 1'], ['4480', 'Champions League'],
  ['4481', 'Europa League'], ['5071', 'Conference League'], ['4482', 'FA Cup']];
fb.sched = { day: 0, cache: new Map() };
const fbSchedLeague = () => LS.get('tuner.fbSchedLeague', fbTeamsChosen().length ? 'mine' : '4328');
const fbDayStart = (n) => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), d.getDate() + n).getTime(); };

function fbSchedDialog() {
  let dlg = $('#fbSchedDlg');
  if (dlg) return dlg;
  dlg = document.createElement('dialog');
  dlg.id = 'fbSchedDlg';
  dlg.className = 'fb-sched';
  dlg.setAttribute('aria-labelledby', 'fbSchedTitle');
  dlg.innerHTML = `<div class="dlg-head"><h2 id="fbSchedTitle">Schedule</h2><button class="icon-btn" data-fb-sched="close" aria-label="Close"><svg class="ic"><use href="#i-x"/></svg></button></div>
    <div class="fb-sched-bar"></div><div class="fb-sched-list"></div>`;
  document.body.appendChild(dlg);
  dlg.addEventListener('click', (e) => {
    if (e.target === dlg) { dlg.close(); return; }   // outside it
    const b = e.target.closest('[data-fb-sched]');
    if (b && b.dataset.fbSched === 'close') { dlg.close(); return; }
    if (b && b.dataset.fbSched === 'day') { fb.sched.day = +b.dataset.day; fbSchedRender(); dlg.querySelector(`[data-fb-sched="day"][data-day="${fb.sched.day}"]`)?.focus(); return; }
    const play = e.target.closest('[data-fb-play]');
    if (play) {
      const ch = (fb.index && fb.index.data && fb.index.data.chans.find((c) => c.ch.uid === play.dataset.fbPlay) || {}).ch;
      if (ch) { dlg.close(); playChannel(ch); }
    }
  });
  // closed: back on the Schedule button (unless a channel is playing)
  dlg.addEventListener('close', () => { if (ui.route === 'football') setTimeout(() => $('#v-football [data-fb-act="schedule"]')?.focus(), 0); });
  dlg.addEventListener('change', (e) => {
    if (e.target.id !== 'fbSchedLeague') return;
    LS.set('tuner.fbSchedLeague', e.target.value);
    fbSchedRender();
    $('#fbSchedLeague')?.focus();
  });
  return dlg;
}
function fbSchedOpen() {
  const dlg = fbSchedDialog();
  fb.sched.day = 0;
  fbSchedRender();
  dlg.showModal();
  $('#fbSchedLeague')?.focus();
}

// A league's matches on one of the days: TheSportsDB's day of that date (one request; its days are UTC, close enough
// here: a match just after midnight may show on the day before)
const fbLocalDate = (ms) => { const d = new Date(ms); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`; };
function fbSchedEvents(league, day) {
  const from = fbDayStart(day), to = fbDayStart(day + 1);
  const key = `${league}|${from}`;
  if (fb.sched.cache.has(key)) return fb.sched.cache.get(key);
  const job = (async () => {
    let all = [];
    if (league === 'mine') {
      for (const t of fbTeamsChosen()) { const fx = await fbFixturesReady(t); if (fx) all.push(...fx.next, ...fx.last); }
    } else {
      const r = await fetch(`/api/schedule?league=${league}&d=${fbLocalDate(from)}`);
      if (!r.ok) { const e = new Error((await r.json().catch(() => ({}))).error || `HTTP ${r.status}`); e.busy = r.status === 503; throw e; }
      all = (await r.json()).events;
    }
    const seen = new Set();
    return all.filter((e) => (league !== 'mine' || (e.at >= from && e.at < to)) && !seen.has(`${e.home}|${e.away}|${e.at}`) && seen.add(`${e.home}|${e.away}|${e.at}`)).sort((a, b) => a.at - b.at);
  })();
  job.catch(() => fb.sched.cache.delete(key));   // a failure is asked again next time
  fb.sched.cache.set(key, job);
  if (Date.now() - (fb.sched.at || 0) > 3600e3) { fb.sched.at = Date.now(); for (const k of [...fb.sched.cache.keys()]) if (k !== key) fb.sched.cache.delete(k); }
  return job;
}
// a team's fixtures, waiting for them if they are on their way
async function fbFixturesReady(team) {
  let v = fbFixtures(team);
  for (let i = 0; !v && i < 40 && fb.fx[team.id] && fb.fx[team.id].busy; i++) { await new Promise((r) => setTimeout(r, 250)); v = fbFixtures(team); }
  return v;
}

// The guide's airings of a match at its kick-off: both teams named, by their names we know or their own words
const FB_GENERIC = new Set(['real', 'club', 'city', 'united', 'town', 'sporting', 'athletic', 'atletico', 'fc', 'cf', 'ac', 'sc', 'deportivo', 'calcio', 'olympique', 'borussia', 'stade', 'racing', 'union', 'rovers', 'wanderers', 'albion', 'hotspur']);
function fbSideTest(name) {
  const t = FB_TEAMS.find((x) => fbMatches(x, name));
  if (t) return (doc) => fbMatchDoc(t, doc);
  const words = fbNorm(name).split(' ').filter((w) => w.length >= 4 && !FB_GENERIC.has(w));
  const all = ` ${fbNorm(name)} `;
  return (doc) => doc.t.includes(all) || words.some((w) => doc.t.includes(` ${w} `));
}
// The channels showing each match, found in one pass over the guide's football programmes (not the whole guide once
// per match: on a TV that took long enough to freeze the remote), a slice at a time, so the list shows at once and
// the channels arrive as they are found. done(i, channels) for each match that has some.
function fbSchedChannels(evs, index, now, done, alive) {
  if (!index) return;
  const want = evs.map((ev, i) => ({ ev, i, chs: [], a: fbSideTest(ev.home), b: fbSideTest(ev.away) }))
    .filter((x) => x.ev.at <= now + 48 * 3600e3 && x.ev.at + 3 * 3600e3 >= now);   // only what the guide reaches
  if (!want.length) return;
  const progs = index.sport;
  let k = 0;
  const step = () => {
    if (!alive()) return;
    const end = Math.min(progs.length, k + 1500);
    for (; k < end; k++) {
      const h = progs[k];
      if (h.p[1] <= now) continue;
      for (const x of want) {
        if (x.chs.includes(h.ch) || !fbAtKickoff(h.p, x.ev.at)) continue;   // the cheap test first
        if (x.a(h.doc) && x.b(h.doc)) x.chs.push(h.ch);
      }
    }
    if (k < progs.length) { setTimeout(step, 0); return; }
    const all = fbChannels();
    for (const x of want) {
      const finish = (names) => {
        if (!alive()) return;
        // TheSportsDB's TV channels for it, with those the guide names it on
        const tv = fbTvMatch(names, all).filter((ch) => !x.chs.includes(ch));
        const sure = [...x.chs, ...tv];
        // the channels whose guide says only the competition at kick-off, and those that usually show the same as one
        // TheSportsDB names (TNT Sports Ultimate): a guess, after the sure ones. With another match of it at the same
        // time (and no channel of its own), it is one of them.
        const g = fbLeagueAirings(progs, x.ev, now);
        const extra = [...fbTvSiblings(names, all, sure), ...(g ? g.chs : [])].filter((ch, i, a) => !sure.includes(ch) && a.indexOf(ch) === i);
        if (sure.length) { done(x.i, [...sure, ...extra], '', new Set(extra.map((c) => c.uid))); return; }
        if (!extra.length) return;
        const oneOf = want.some((y) => y !== x && !y.chs.length && y.ev.league === x.ev.league && Math.abs(y.ev.at - x.ev.at) < 30 * 60e3);
        done(x.i, extra, oneOf ? 'oneof' : 'likely');
      };
      if (x.chs.length) finish([]);   // named in the guide: shown at once, TheSportsDB's added when they come
      if (x.ev.id) fbTvGet(x.ev).then(finish); else if (!x.chs.length) finish([]);
    }
  };
  step();
}

// guess: 'likely' or 'oneof' when the guide only names the competition, not the teams (fbLeagueAirings)
const FB_GUESS = { likely: ['Likely', 'The TV guide only says the competition at kick-off, not the teams: most likely this match'],
  oneof: ['One of', 'The TV guide only says the competition at kick-off, and more of its matches start then: one of these channels shows it'] };
const fbGuessTag = (guess, league) => FB_GUESS[guess] ? `<span class="fb-guess" title="${esc(FB_GUESS[guess][1].replace('the competition', league ? `“${league}”` : 'the competition'))}">${FB_GUESS[guess][0]}:</span>` : '';
const fbMaybeTitle = (league) => `Likely this match: its TV guide only says “${league || 'the competition'}” at kick-off, or it usually shows what a channel showing the match does`;
// all: every channel ("+62" pressed), else the first four and a button for the rest
const fbSchedChips = (chs, guess, league, maybe, all = false) => `${fbGuessTag(guess, league)}${(all ? chs : chs.slice(0, 4)).map((ch) => `<button class="chip-btn fb-ch${maybe && maybe.has(ch.uid) ? ' maybe' : ''}" data-fb-play="${esc(ch.uid)}"${maybe && maybe.has(ch.uid) ? ` title="${esc(fbMaybeTitle(league))}"` : ''}>${esc(ch.name)}</button>`).join('')}${!all && chs.length > 4 ? `<button class="chip-btn ghost fb-more" data-fb-sched-more title="Show all ${chs.length} channels" aria-label="Show all ${chs.length} channels">+${chs.length - 4}</button>` : ''}`;
document.addEventListener('click', (e) => {
  const b = e.target.closest('[data-fb-sched-more]');
  const row = b && b.closest('[data-ev]');
  const list = row && row.closest('.fb-sched-list, .fb-list');
  const ev = list && list.fbEvents && list.fbEvents[+row.dataset.ev];
  if (!ev || !ev.chs) return;
  const box = row.querySelector('.fb-chs'), shown = box.querySelectorAll('.fb-ch').length;
  box.innerHTML = fbSchedChips(ev.chs, ev.guess, ev.league, ev.maybe, true);
  box.querySelectorAll('.fb-ch')[shown]?.focus();   // a TV's remote: on the first channel that came in
});
// a match not started yet: a reminder (reminders.js), with the first channel showing it once one is known
const fbBell = (ev, i) => { const on = hasReminder(matchReminder(ev).key); return `<button class="icon-btn sm fb-bell${on ? ' on' : ''}" data-fb-remind="${i}" title="${on ? 'Reminder set' : 'Remind me'}" aria-label="${on ? 'Reminder set' : 'Remind me'}" aria-pressed="${on}"><svg class="ic"><use href="#i-bell"/></svg></button>`; };
document.addEventListener('click', (e) => {
  const b = e.target.closest('[data-fb-remind]');
  const list = b && b.closest('.fb-sched-list, .fb-list');
  const ev = list && list.fbEvents && list.fbEvents[+b.dataset.fbRemind];
  if (!ev) return;
  const on = toggleReminder(matchReminder(ev, ev.chs));
  b.classList.toggle('on', on); b.setAttribute('aria-pressed', on); b.title = b.ariaLabel = on ? 'Reminder set' : 'Remind me';
});
function fbSchedRowHtml(ev, i, now, withLeague) {
  const live = fbPlaying(ev, now);   // with the score so far, if TheSportsDB has it
  return `<div class="fb-row fb-sched-row${live ? ' live' : ''}" data-ev="${i}">
      <div class="fb-when">${live ? '<span class="live-badge"><i></i>LIVE</span>' : `<b>${esc(fmtTime(ev.at))}</b>`}${ev.at > now ? fbBell(ev, i) : ''}</div>
      <div class="fb-what"><b>${esc(ev.home)} – ${esc(ev.away)}${ev.score ? ` <span class="fb-score">${esc(ev.score)}</span>` : ''}</b>${withLeague && ev.league ? `<p class="muted">${esc(ev.league)}</p>` : ''}</div>
      <div class="fb-chs"></div></div>`;
}

// No teams picked yet: today's matches of a league (the one last picked in the schedule, else the Premier League),
// with the channels showing them, so the page is of use from the start.
async function fbTodayRender() {
  const box = $('#fbToday');
  if (!box) return;
  const league = fbSchedLeague() === 'mine' ? '4328' : fbSchedLeague();
  const name = (FB_SCHED_LEAGUES.find(([v]) => v === league) || [, ''])[1];
  box.innerHTML = `<section class="sec fb-team"><div class="rail-head"><h3>Today</h3><span class="muted">${esc(name)} · more leagues and days in Schedule</span></div><div class="fb-list"><p class="muted fb-none">Loading today’s matches…</p></div></section>`;
  const list = box.querySelector('.fb-list');
  let evs;
  try { evs = await fbSchedEvents(league, 0); } catch (e) {
    if (box.isConnected) list.innerHTML = `<p class="muted fb-none">${e.busy ? 'TheSportsDB is busy right now; today’s matches show in a minute.' : 'Today’s matches could not be loaded.'}</p>`;
    return;
  }
  if (!box.isConnected) return;   // the page was drawn again meanwhile
  if (!evs.length) { list.innerHTML = `<p class="muted fb-none">No ${esc(name)} matches today.</p>`; return; }
  const now = Date.now();
  list.innerHTML = evs.map((ev, i) => fbSchedRowHtml(ev, i, now, false)).join('');
  list.fbEvents = evs;
  fbSchedChannels(evs, fbIndex(), now, (i, chs, guess, maybe) => { Object.assign(evs[i], { chs, guess, maybe }); const el = list.querySelector(`[data-ev="${i}"] .fb-chs`); if (el) el.innerHTML = fbSchedChips(chs, guess, evs[i].league, maybe); }, () => box.isConnected);
}

async function fbSchedRender() {
  const dlg = fbSchedDialog();
  const league = fbSchedLeague(), day = fb.sched.day;
  const days = Array.from({ length: 7 }, (_, n) => {
    const d = new Date(fbDayStart(n));
    return [n, n === 0 ? 'Today' : n === 1 ? 'Tomorrow' : d.toLocaleDateString([], { weekday: 'short', day: 'numeric', month: 'short' })];
  });
  dlg.querySelector('.fb-sched-bar').innerHTML = `<select id="fbSchedLeague" aria-label="League">${FB_SCHED_LEAGUES.map(([v, l]) => `<option value="${v}"${v === league ? ' selected' : ''}>${esc(l)}</option>`).join('')}</select>
    <div class="fb-days">${days.map(([n, l]) => `<button class="chip-btn${n === day ? ' on' : ''}" data-fb-sched="day" data-day="${n}" aria-pressed="${n === day}">${esc(l)}</button>`).join('')}</div>`;
  const list = dlg.querySelector('.fb-sched-list');
  list.innerHTML = '<p class="muted fb-none">Loading the schedule…</p>';
  let evs;
  try { evs = await fbSchedEvents(league, day); } catch (e) {
    if (fbSchedLeague() !== league || fb.sched.day !== day) return;
    if (e.busy) {
      // TheSportsDB's free key: too many requests this minute. Asked again by itself while the same choice shows.
      list.innerHTML = '<p class="muted fb-none">TheSportsDB is busy right now. Trying again in a moment…</p>';
      clearTimeout(fb.sched.retry);
      fb.sched.retry = setTimeout(() => { if (dlg.open && fbSchedLeague() === league && fb.sched.day === day) fbSchedRender(); }, 20000);
    } else list.innerHTML = `<p class="muted fb-none">The schedule could not be loaded (${esc(e.message)}).</p>`;
    return;
  }
  if (fbSchedLeague() !== league || fb.sched.day !== day) return;   // another choice was made meanwhile
  if (!evs.length) { list.innerHTML = `<p class="muted fb-none">${league === 'mine' ? (fbTeamsChosen().length ? 'None of your teams plays that day.' : 'Pick your teams in Settings › Football.') : 'No matches that day.'}</p>`; return; }
  const now = Date.now(), index = fbIndex();
  const token = fb.sched.token = (fb.sched.token || 0) + 1;
  list.innerHTML = evs.map((ev, i) => fbSchedRowHtml(ev, i, now, league === 'mine')).join('');
  list.fbEvents = evs;
  // the channels, as they are found (a newer choice of league or day stops this one)
  fbSchedChannels(evs, index, now, (i, chs, guess, maybe) => { Object.assign(evs[i], { chs, guess, maybe }); const el = list.querySelector(`[data-ev="${i}"] .fb-chs`); if (el) el.innerHTML = fbSchedChips(chs, guess, evs[i].league, maybe); },
    () => fb.sched.token === token && dlg.open);
}
