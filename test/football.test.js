'use strict';
// public/js/football-core.js: finding a team's matches in guide titles and channel names, without false hits.
const test = require('node:test');
const assert = require('node:assert');
const { FB_TEAMS, fbMatches, fbFindTeams, fbSearch, fbText, fbGroup, fbNorm } = require('../public/js/football-core');
const team = (id) => FB_TEAMS.find((t) => t.id === id);

test('Manchester United by every name it goes by', () => {
  const mu = team('man-utd');
  for (const s of ['Premier League: Manchester United v Liverpool', 'Man Utd - Arsenal', 'Man. Utd vs Chelsea', 'Man United – Everton',
    'EPL 03: MUN vs LIV 21:00', 'LIV - MUN', 'MUFC TV', 'Live: ManU v Spurs', 'Manchester Utd mot Brighton', 'Red Devils v Leeds (Premier League)']) {
    assert.ok(fbMatches(mu, s), s);
  }
});

test('…and not other teams, or other things', () => {
  const mu = team('man-utd');
  for (const s of ['Manchester City v Liverpool', 'Man City - Arsenal', 'Leeds United v Everton', 'West Ham United v Fulham', 'Newcastle United - Spurs',
    'Munich: the city', 'MUNICH v LIV', 'Manu Ginobili: a career', 'Red Devils (documentary)', 'The Sun v the Moon', 'Carlisle United v Barrow']) {
    assert.ok(!fbMatches(mu, s), s);
  }
  assert.ok(fbMatches(team('man-city'), 'Man City - Arsenal'));
  assert.ok(!fbMatches(team('man-city'), 'Manchester United v Liverpool'));
});

test('words that mean other things only count about football', () => {
  const brann = team('brann');
  assert.ok(fbMatches(brann, 'Brann - Molde'));
  assert.ok(fbMatches(brann, 'Eliteserien: Brann mot Rosenborg'));
  assert.ok(fbMatches(brann, 'SK Brann – sesongen'));
  assert.ok(!fbMatches(brann, 'Brann i Bergen sentrum'));
  assert.ok(!fbMatches(team('viking'), 'Vikings: Valhalla'));
  assert.ok(!fbMatches(team('viking'), 'The last Viking king'));
  assert.ok(fbMatches(team('viking'), 'Viking - Bodø/Glimt'));
  assert.ok(fbMatches(team('bodo-glimt'), 'Bodø/Glimt - Viking'));
  assert.ok(!fbMatches(team('nt-norway'), 'Norway from above'));
  assert.ok(fbMatches(team('nt-norway'), 'VM-kvalik: Norge - Italia'));
  assert.ok(fbMatches(team('nt-norway'), 'Norway v Italy'));
  assert.ok(!fbMatches(team('arsenal'), 'Arsenal of democracy'));
  assert.ok(fbMatches(team('arsenal'), 'Arsenal v Spurs'));
  assert.ok(fbMatches(team('real-madrid'), 'LaLiga: Real Madrid - Barcelona'));
  assert.ok(!fbMatches(team('real-madrid'), 'Atlético Madrid v Sevilla'));
  assert.ok(!fbMatches(team('milan'), 'Inter Milan v Roma'));
});

test('a search finds the team it means', () => {
  assert.strictEqual(fbFindTeams('mufc')[0].id, 'man-utd');
  assert.strictEqual(fbFindTeams('Man Utd')[0].id, 'man-utd');
  assert.strictEqual(fbFindTeams('glimt')[0].id, 'bodo-glimt');
  assert.strictEqual(fbFindTeams('Bodø')[0].id, 'bodo-glimt');
  assert.strictEqual(fbFindTeams('vålerenga')[0].id, 'valerenga');
  assert.deepStrictEqual(fbFindTeams(''), []);
  assert.strictEqual(fbNorm('Bodø/Glimt'), 'bodo glimt');
});

test('the guide and channel names: now, later, event channels; one row per programme', () => {
  const now = Date.parse('2026-11-28T15:00:00Z'), h = 3600e3;
  const chs = [{ name: 'Sky Sports Main Event' }, { name: 'Sky Sports Main Event HD' }, { name: 'EPL 03: Man Utd vs Liverpool 20:00' }, { name: 'NRK1' }];
  const guide = {
    'Sky Sports Main Event': [[now - h, now + h, 'Premier League: Man Utd v Liverpool', ''], [now + 3 * h, now + 5 * h, 'Arsenal v Chelsea', '']],
    'Sky Sports Main Event HD': [[now - h, now + h, 'Premier League: Man Utd v Liverpool', '']],
    NRK1: [[now - 3 * h, now - 2 * h, 'Man Utd v Spurs', 'old'], [now + h, now + 2 * h, 'Nyheter', '']],
  };
  const r = fbSearch((s) => fbMatches(team('man-utd'), s), chs, (c) => guide[c.name] || null, now);
  assert.strictEqual(r.now.length, 2);
  assert.strictEqual(r.later.length, 0);   // the old one has ended
  assert.deepStrictEqual(r.channels.map((c) => c.name), ['EPL 03: Man Utd vs Liverpool 20:00']);
  const rows = fbGroup(r.now);
  assert.strictEqual(rows.length, 1);
  assert.strictEqual(rows[0].chs.length, 2);
  const t = fbSearch(fbText('arsenal chelsea'), chs, (c) => guide[c.name] || null, now);
  assert.strictEqual(t.later.length, 1);
});

test("a team's own channels (MUTV, Manchester United TV): not match channels; only their live matches count", () => {
  const mu = FB_TEAMS.find((t) => t.id === 'man-utd');
  const now = Date.parse('2026-11-28T15:00:00Z'), h = 3600e3;
  const chs = [{ name: 'UK: MUTV' }, { name: 'Manchester United TV HD' }, { name: 'EPL 03: Man Utd vs Liverpool 20:00' }, { name: 'Sky Sports Main Event' }];
  const guide = {
    'UK: MUTV': [[now - h, now + h, 'Classic: Manchester United v Liverpool (1999)', ''], [now + 4 * h, now + 6 * h, 'LIVE: Pre-season friendly: Man Utd v Celtic', ''],
      [now + 7 * h, now + 9 * h, 'Man Utd v Arsenal', ''], [now + 10 * h, now + 12 * h, 'Live Replay: Man Utd v Spurs', '']],
    'Manchester United TV HD': [[now + h, now + 2 * h, 'Man Utd v Arsenal: highlights', '']],
    'Sky Sports Main Event': [[now + 2 * h, now + 4 * h, 'Man Utd v Liverpool', '']],
  };
  const r = fbSearch((s) => fbMatches(mu, s), chs, (c) => guide[c.name] || null, now);
  assert.deepStrictEqual(r.channels.map((c) => c.name), ['EPL 03: Man Utd vs Liverpool 20:00']);
  assert.strictEqual(r.now.length, 0);
  // there, only a live match (pre-season): not the classic, not a match without "live", not a replay
  assert.deepStrictEqual(r.later.map((x) => `${x.ch.name}: ${x.p[2]}`), ['Sky Sports Main Event: Man Utd v Liverpool', 'UK: MUTV: LIVE: Pre-season friendly: Man Utd v Celtic']);
});

test('replays go apart: said so, a short slot, or the same match again', () => {
  const { fbSplitReplays } = require('../public/js/football-core');
  const h = 3600e3, t0 = Date.parse('2026-11-28T12:00:00Z');
  const row = (start, mins, title, desc = '') => ({ p: [t0 + start * h, t0 + start * h + mins * 60e3, title, desc], chs: [{ name: 'x' }] });
  const s = fbSplitReplays([
    row(0, 150, 'Premier League: Man Utd v Liverpool', 'Live coverage'),      // the match
    row(5, 150, 'Man Utd v Liverpool', ''),                                     // the same match again: a replay
    row(8, 45, 'Man Utd v Liverpool: Highlights', ''),                          // said so
    row(9, 60, 'Premier League: Arsenal v Man Utd', ''),                        // a short slot
    row(20, 135, 'Man City v Man Utd', ''),                                     // one airing, long: the match
    row(22, 120, 'Man Utd v Spurs (R)', ''),                                    // (R)
    row(23, 120, 'Brann - Molde: reprise', ''),
  ]);
  assert.deepStrictEqual(s.main.map((r) => r.p[2]), ['Premier League: Man Utd v Liverpool', 'Man City v Man Utd']);
  assert.strictEqual(s.replays.length, 5);
  // the same match twice, neither marked: the first is the match, the later one the replay
  const s2 = fbSplitReplays([row(3, 120, 'Leeds v Man Utd'), row(1, 120, 'Leeds United v Manchester United')]);
  assert.deepStrictEqual(s2.main.map((r) => r.p[2]), ['Leeds United v Manchester United']);
});

test("a team's match: one stretch of time, whatever the channel's build-up; the rest apart (the owner's guide, 28 Nov)", () => {
  const { fbSplitTeam } = require('../public/js/football-core');
  const mu = FB_TEAMS.find((t) => t.id === 'man-utd');
  const at = (h, m) => Date.parse(`2026-11-28T${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:00Z`);
  const row = (a, b, title, desc = '', chs = 1) => ({ p: [a, b, title, desc], chs: Array.from({ length: chs }, (_, i) => ({ name: `c${i}` })) });
  const s = fbSplitTeam([
    row(at(15, 0), at(17, 0), 'Fudbal – Engleska liga: Manchester United – Brentford', 'Svakog avgusta 20 ekipa započinje lov na najcenjeniji trofej engleskog fudbala.'),
    row(at(15, 0), at(17, 0), 'Fussball: Liverpool FC – Manchester United', 'LFC TV – Premier League 11. Spieltag.'),
    row(at(15, 5), at(16, 55), 'Fussball: Liverpool FC – Manchester United', 'LFC TV – Premier League 11. Spieltag.'),
    row(at(15, 30), at(16, 0), 'Premier League Studie', 'Se med, når vi varmer op til den forestående Premier League-kamp mellem Manchester United og Brentford'),
    row(at(15, 30), at(18, 30), 'Manchester United vs Brentford – English Premier League 2026/27', 'Manchester Utd vs Brentford At 28-11-2026, GMT 15:00', 2),
    row(Date.parse('2026-11-29T07:00:00Z'), Date.parse('2026-11-29T09:00:00Z'), 'Fudbal – Liga šampiona: Sporting – Manchester United', 'Na predlog francuskog novinara…'),
    row(Date.parse('2026-11-29T13:40:00Z'), Date.parse('2026-11-29T15:35:00Z'), 'Fussball: Sporting Clube de Portugal – Manchester United', 'UEFA Champions League, 5. Spieltag – Deutsch.'),
  ], mu);
  // one row: the two airings of the match together, with both channels
  assert.deepStrictEqual(s.main.map((r) => [r.p[2], r.chs.length]), [['Fudbal – Engleska liga: Manchester United – Brentford', 3]]);
  assert.strictEqual(s.replays.length, 5);
  // a later match that says it is live is a match too
  const s2 = fbSplitTeam([row(at(15, 0), at(17, 0), 'Man Utd v Brentford', ''), row(Date.parse('2026-11-29T16:00:00Z'), Date.parse('2026-11-29T18:00:00Z'), 'FA Cup: Chelsea v Manchester United', 'Live coverage of the fourth round.')], mu);
  assert.strictEqual(s2.main.length, 2);
});

test("with the real fixtures: an airing at a kick-off is that match; last weekend's match again is a replay", () => {
  const { fbSplitTeam, fbNextLast } = require('../public/js/football-core');
  const mu = FB_TEAMS.find((t) => t.id === 'man-utd');
  const T = (s) => Date.parse(`2026-${s}:00Z`);
  const row = (a, b, title, desc = '', chs = 1) => ({ p: [T(a), T(b), title, desc], chs: Array.from({ length: chs }, (_, i) => ({ name: `${title}${i}` })) });
  const fixtures = [
    { home: 'Manchester United', away: 'Brentford', league: 'English Premier League', at: T('11-28T15:00'), score: '' },
    { home: 'Liverpool', away: 'Manchester United', league: 'English Premier League', at: T('11-22T17:30'), score: '1-2' },
  ];
  const s = fbSplitTeam([
    row('11-28T14:30', '11-28T17:00', 'Manchester United – Brentford', '', 2),             // the match
    row('11-28T14:55', '11-28T17:05', 'Man Utd v Brentford', 'Live'),                      // the match, another channel
    row('11-28T14:00', '11-28T15:00', 'Man Utd v Brentford: build-up'),                    // ends at kick-off
    row('11-28T15:00', '11-28T17:00', 'Chelsea v Arsenal', 'Also: Man Utd news'),          // another match at the time
    row('11-28T15:00', '11-28T17:00', 'Liverpool FC – Manchester United', 'Premier League'), // last weekend's, not marked
    row('11-28T19:00', '11-28T21:00', 'Manchester United – Brentford'),                    // the match again
    row('12-04T19:00', '12-04T21:00', 'Friendly: Man Utd v Celtic', 'Live from Dublin'),   // live, no fixture near it
  ], mu, fixtures);
  assert.deepStrictEqual(s.main.map((r) => [r.p[2], r.chs.length, r.fx && r.fx.away]), [['Manchester United – Brentford', 3, 'Brentford'], ['Friendly: Man Utd v Celtic', 1, undefined]]);
  assert.deepStrictEqual(s.replays.map((r) => r.p[2]), ['Man Utd v Brentford: build-up', 'Chelsea v Arsenal', 'Liverpool FC – Manchester United', 'Manchester United – Brentford']);
  // no kick-offs known (still loading, or TheSportsDB is down): the guide alone decides, as before
  assert.strictEqual(fbSplitTeam([row('11-28T15:00', '11-28T17:00', 'Liverpool FC – Manchester United')], mu, [{ at: 0 }]).main.length, 1);
  // the description shown: an English one, whichever channel has it
  const { fbEnglishText } = require('../public/js/football-core');
  assert.strictEqual(fbEnglishText(['Svakog avgusta 20 ekipa započinje lov na najcenjeniji trofej.', 'Live coverage of the Merseyside derby from Hill Dickinson Stadium.', 'Premier League, 13. Spieltag – Deutsch']), 'Live coverage of the Merseyside derby from Hill Dickinson Stadium.');
  assert.strictEqual(fbEnglishText(['Svakog avgusta 20 ekipa', 'Premier League, 13. Spieltag']), '');
  assert.deepStrictEqual(s.main[0].texts, ['', 'Live']);
  const nl = fbNextLast(fixtures, T('11-28T12:00'));
  assert.deepStrictEqual([nl.next.away, nl.last.score], ['Brentford', '1-2']);
});

test("a word that also means other things doesn't count in another sport (Spurs: San Antonio Spurs, basketball)", () => {
  const spurs = FB_TEAMS.find((t) => t.id === 'tottenham');
  for (const s of ['San Antonio Spurs vs Boston Celtics', 'NBA: Spurs vs Celtics', 'Spurs @ Celtics', 'Basketball: Spurs - Lakers']) assert.ok(!fbMatches(spurs, s), s);
  for (const s of ['Spurs v Arsenal', 'Premier League: Spurs - Chelsea', 'Tottenham Hotspur v Arsenal']) assert.ok(fbMatches(spurs, s), s);
});

test('tags: a match on now that was played earlier stays among what is on now, tagged Replay; shows are tagged Show', () => {
  const { fbSplitTeam } = require('../public/js/football-core');
  const rm = FB_TEAMS.find((t) => t.id === 'real-madrid');
  const T = (s) => Date.parse(`2026-${s}:00Z`);
  const row = (a, b, title, desc = '') => ({ p: [T(a), T(b), title, desc], chs: [{ name: title }] });
  const fixtures = [
    { home: 'Real Madrid', away: 'Alavés', league: 'La Liga', at: T('11-29T15:00'), score: '2-0' },
    { home: 'Girona', away: 'Real Madrid', league: 'La Liga', at: T('12-02T20:00'), score: '' },
  ];
  const now = T('11-30T18:30');
  const s = fbSplitTeam([
    row('11-30T18:00', '11-30T20:00', 'La Liga EA Sports 2026-27 - Real Madrid x Alavés', 'Assiste ao jogo da LALIGA entre Real Madrid e Alavés.'),
    row('11-30T18:15', '11-30T19:00', 'Real Madrid TV: Noticias'),
    row('12-01T10:00', '12-01T12:00', 'Real Madrid - Alavés'),
    row('12-02T19:45', '12-02T22:00', 'Girona - Real Madrid'),
  ], rm, fixtures, now);
  assert.deepStrictEqual(s.main.map((r) => [r.p[2], r.tag]), [
    ['La Liga EA Sports 2026-27 - Real Madrid x Alavés', 'replay'],
    ['Real Madrid TV: Noticias', 'show'],
    ['Girona - Real Madrid', 'live'],
  ]);
  assert.deepStrictEqual(s.replays.map((r) => [r.p[2], r.tag]), [['Real Madrid - Alavés', 'replay']]);
});

test('what is on now but is a replay or a show is not a live match (the dashboard\'s Live football row)', () => {
  const { fbSplitTeam, fbIsLiveMatch } = require('../public/js/football-core');
  const mu = FB_TEAMS.find((t) => t.id === 'man-utd');
  const T = (s) => Date.parse(`2026-${s}:00Z`);
  const row = (a, b, title, desc = '') => ({ p: [T(a), T(b), title, desc], chs: [{ name: title }] });
  // Newcastle – Man Utd was on 2 December, Sporting – Man Utd on 26 November; it is 4 December, 23:20
  const fixtures = [
    { home: 'Newcastle United', away: 'Manchester United', league: 'English Premier League', at: T('12-02T20:15'), score: '1-1' },
    { home: 'Sporting CP', away: 'Manchester United', league: 'UEFA Champions League', at: T('11-26T20:00'), score: '0-2' },
    { home: 'Manchester United', away: 'Everton', league: 'English Premier League', at: T('12-04T23:00'), score: '' },
  ];
  const now = T('12-04T23:20');
  const rows = [
    row('12-04T23:00', '12-05T01:00', 'LIGA PRVAKA: SPORTING - MANCHESTER UNITED, nogomet'),
    row('12-04T23:00', '12-05T01:00', 'ENGLESKA LIGA: Newcastle - Manchester United, snimak 02.12., fudbal'),
    row('12-04T23:15', '12-04T23:45', 'Newcastle United vs Manchester United - English Premier League 2026/2027 - Week 13'),
    row('12-04T22:55', '12-05T01:00', 'Premier League: Manchester United v Everton'),   // the match itself, at its kick-off
  ];
  const s = fbSplitTeam(rows, mu, fixtures, now);
  const live = s.main.filter((x) => x.p[0] <= now && x.p[1] > now && fbIsLiveMatch(x));
  assert.deepStrictEqual(live.map((x) => x.p[2]), ['Premier League: Manchester United v Everton']);
  // without the fixtures, the guide alone: the one that says it is a recording is not live either
  const g = fbSplitTeam(rows.slice(0, 3), mu, null, now);
  assert.ok(!g.main.filter(fbIsLiveMatch).some((x) => /snimak/.test(x.p[2])));
});


test('a guide that only names the competition: those channels at kick-off, as a guess', () => {
  const { fbNewIndex, fbIndexAdd, fbLeagueAirings, fbLeaguePhrases, fbTeamGuess } = require('../public/js/football-core');
  const at = Date.UTC(2026, 11, 13, 20, 0), h = 3600e3, now = at - h;
  const chans = [
    { uid: 'tnt', name: 'TNT Sports Ultimate', g: [[at - 0.5 * h, at + 2 * h, 'Premier League', '']] },
    { uid: 'vsp', name: 'V Sport Ultra 4K', g: [[at - 0.25 * h, at + 2.25 * h, 'Fotboll: Engelska Premier League', '']] },
    { uid: 'sky', name: 'Sky Sports', g: [[at - 0.5 * h, at + 2 * h, 'Premier League: Arsenal v Chelsea', '']] },   // another match, named
    { uid: 'rep', name: 'Sport 2', g: [[at - 0.5 * h, at + 2 * h, 'Premier League highlights', '']] },               // not the match
    { uid: 'late', name: 'Sport 3', g: [[at + 3 * h, at + 5 * h, 'Premier League', '']] },                           // another time
    { uid: 'liga', name: 'Sport 4', g: [[at - 0.5 * h, at + 2 * h, 'La Liga', '']] },                                // another competition
  ];
  const index = fbNewIndex();
  for (const c of chans) fbIndexAdd(index, c, (x) => x.g, now);
  assert.deepStrictEqual(fbLeaguePhrases('English Premier League'), [' premier league ', ' epl ']);
  const fx = { home: 'Crystal Palace', away: 'Manchester United', league: 'English Premier League', at, score: '' };
  const g = fbLeagueAirings(index.sport, fx, now);
  assert.deepStrictEqual(g.chs.map((c) => c.uid), ['tnt', 'vsp']);
  // a team's page: only when nothing in the guide names the match
  const guess = fbTeamGuess([fx], [], index.sport, now);
  assert.deepStrictEqual(guess.chs.map((c) => c.uid), ['tnt', 'vsp']);
  assert.strictEqual(guess.guess, 'likely');
  assert.strictEqual(fbTeamGuess([fx], [{ p: [at - 0.5 * h, at + 2 * h, 'Crystal Palace v Man Utd'], chs: [] }], index.sport, now), null);
  // being played (TheSportsDB has the score so far): still the match; over (2¼ hours after kick-off): nothing
  assert.ok(fbLeagueAirings(index.sport, { ...fx, score: '1-0' }, at + 0.5 * h));
  assert.strictEqual(fbLeagueAirings(index.sport, { ...fx, score: '1-2' }, at + 2.5 * h), null);
  // another competition
  assert.deepStrictEqual(fbLeagueAirings(index.sport, { ...fx, league: 'Spanish La Liga' }, now).chs.map((c) => c.uid), ['liga']);
});

test('TheSportsDB\'s TV channels found among a playlist\'s channels', () => {
  const { fbTvMatch, fbTeamGuess, fbNewIndex, fbIndexAdd } = require('../public/js/football-core');
  const chans = ['UK: TNT Sports 1 FHD', 'UK: TNT Sports 10', 'TNT Sports Ultimate 4K', '|NO| V Sport Premier League HD', 'DAZN 1 ES', 'DAZN', 'Sky Sports Main Event']
    .map((name, i) => ({ uid: `c${i}`, name }));
  const names = (list) => fbTvMatch(list, chans).map((c) => c.name);
  assert.deepStrictEqual(names(['TNT Sports 1']), ['UK: TNT Sports 1 FHD']);   // not TNT Sports 10
  assert.deepStrictEqual(names(['V Sport Premier League']), ['|NO| V Sport Premier League HD']);
  assert.deepStrictEqual(names(['DAZN']), ['DAZN']);   // one word: only a channel called just that
  assert.deepStrictEqual(names([]), []);
  // a team's next match the guide doesn't name: TheSportsDB's channel first, the guide's "Premier League" one a guess
  const at = Date.UTC(2026, 11, 13, 20, 0), h = 3600e3, now = at - h;
  const index = fbNewIndex();
  fbIndexAdd(index, chans[2], () => [[at - 0.5 * h, at + 2 * h, 'Premier League', '']], now);
  const fx = { id: '1', home: 'Crystal Palace', away: 'Manchester United', league: 'English Premier League', at, score: '' };
  const tv = fbTvMatch(['TNT Sports 1'], chans);
  const row = fbTeamGuess([fx], [], index.sport, now, tv);
  assert.deepStrictEqual(row.chs.map((c) => c.name), ['UK: TNT Sports 1 FHD', 'TNT Sports Ultimate 4K']);
  assert.deepStrictEqual([...row.maybe], ['c2']);
  assert.ok(!row.guess);
  // the guide names the match: TheSportsDB's channel is added to that row
  const named = { p: [at - 0.5 * h, at + 2 * h, 'Crystal Palace v Man Utd'], chs: [chans[6]] };
  assert.strictEqual(fbTeamGuess([fx], [named], index.sport, now, tv), null);
  assert.deepStrictEqual(named.chs.map((c) => c.name), ['Sky Sports Main Event', 'UK: TNT Sports 1 FHD']);
});

test('a match being played is the next match, with its score so far; over after 2¼ hours', () => {
  const { fbNextLast } = require('../public/js/football-core');
  const at = Date.UTC(2026, 11, 13, 19, 0), h = 3600e3;
  const playing = { id: '2494145', home: 'Crystal Palace', away: 'Manchester United', at, score: '1-0' };
  const before = { id: '1', home: 'Manchester United', away: 'RB Leipzig', at: at - 96 * h, score: '2-1' };
  assert.deepStrictEqual(fbNextLast([playing, before], at + h), { next: playing, last: before });
  assert.deepStrictEqual(fbNextLast([playing, before], at + 2.5 * h), { next: null, last: playing });
});

test('TNT Sports Ultimate as a guess beside TNT Sports 1', () => {
  const { fbTvMatch, fbTvSiblings, fbTeamGuess } = require('../public/js/football-core');
  const chans = ['UK: TNT Sports 1 FHD', 'TNT Sports Ultimate 4K [Live During Events Only]', 'UK: TNT Sports 2'].map((name, i) => ({ uid: `c${i}`, name }));
  const tv = fbTvMatch(['TNT Sports 1'], chans);
  assert.deepStrictEqual(fbTvSiblings(['TNT Sports 1'], chans, tv).map((c) => c.name), ['TNT Sports Ultimate 4K [Live During Events Only]']);
  assert.deepStrictEqual(fbTvSiblings(['TNT Sports 2'], chans, []), []);
  const at = Date.UTC(2026, 11, 13, 19, 0), now = at + 3600e3;
  const row = fbTeamGuess([{ id: '1', home: 'Crystal Palace', away: 'Manchester United', league: 'English Premier League', at, score: '2-1' }], [], [], now, tv, fbTvSiblings(['TNT Sports 1'], chans, tv));
  assert.deepStrictEqual(row.chs.map((c) => c.uid), ['c0', 'c1']);
  assert.deepStrictEqual([...row.maybe], ['c1']);
});

test("another competition's programme at a kick-off is not the match (Premier League Review at an EFL Cup match)", () => {
  const { fbSplitTeam } = require('../public/js/football-core');
  const city = FB_TEAMS.find((t) => fbMatches(t, 'Manchester City'));
  const at = Date.UTC(2026, 11, 15, 20, 0), h = 3600e3, now = at + 0.5 * h;
  const fx = { id: '2625268', home: 'Manchester City', away: 'Bradford City', league: 'EFL Cup', at, score: '2' };
  const row = (a, b, title, desc, name) => ({ p: [a, b, title, desc], chs: [{ name }] });
  const s = fbSplitTeam([
    row(at - 0.5 * h, at + 2.5 * h, 'EFL Cup', 'Manchester City v Bradford City. Live coverage of the quarter-final.', 'Sky Sports Main Event'),
    row(at, at + h, 'Premier League Review', 'All the action from the weekend, including Manchester City v Chelsea.', 'Sky Sports Premier League'),
  ], city, [fx], now);
  assert.deepStrictEqual(s.main.filter((r) => r.tag === 'live').flatMap((r) => r.chs.map((c) => c.name)), ['Sky Sports Main Event']);
  assert.deepStrictEqual(s.main.filter((r) => r.tag === 'show').map((r) => r.p[2]), ['Premier League Review']);
});
