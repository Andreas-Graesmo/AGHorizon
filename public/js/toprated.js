'use strict';
/* Top rated (issue #54): TMDB's best rated movies or series, of the genres picked, that are in your playlists – best
   first, with TMDB's rating. TMDB's list is read a page (20 titles) at a time through the server (/api/toprated, kept
   a day) and matched against the playlists as Trending is (trending.js matchTrending), until there are enough to
   show; Show more reads on. Categories hidden in a playlist are left out (catalogues: shownOnly). */

const TR_WANT = 40;          // titles found before the page stops reading TMDB's list; Show more asks for this many more
const TR_PAGES_AT_ONCE = 15; // pages of TMDB's list read for one ask at most (300 titles), so a narrow pick doesn't read on and on
const tr = {
  type: LS.get('tuner.trType', 'movie'),
  genres: LS.get('tuner.trGenres', { movie: [], tv: [] }),   // TMDB genre ids picked, per type
  names: {},                // type -> [{ id, name }]
  job: null,
};
const trMode = () => (tr.type === 'tv' ? 'series' : 'movie');
const trPicked = () => (tr.genres[tr.type] || []).map(Number);

function renderTopRated() {
  const el = $('#v-toprated');
  if (state.tmdb === undefined) { el.innerHTML = `<div class="page">${pageHead('Top rated')}</div>`; return; }   // until the server says (uiCaps draws it again)
  if (!state.tmdb) { el.innerHTML = `<div class="page">${pageHead('Top rated')}${emptyState('i-star', 'Not available', 'Top rated comes from TMDB, which this build of the app has no key for.')}</div>`; return; }
  if (!state.playlists.length) { el.innerHTML = `<div class="page">${pageHead('Top rated')}${emptyState('i-star', 'No playlists', 'Add a playlist first: Top rated shows the best rated titles that are in it.', addBtn)}</div>`; return; }
  const tabs = `<div class="seg" role="tablist">${[['movie', 'Movies'], ['tv', 'Series']].map(([v, l]) => `<button role="tab" data-tr-type="${v}" aria-selected="${tr.type === v}" class="${tr.type === v ? 'on' : ''}">${l}</button>`).join('')}</div>`;
  el.innerHTML = `<div class="page">${pageHead('Top rated', 'The best rated on TMDB that are in your playlists', tabs)}
    <div class="tr-genres" id="trGenres"></div>
    <div class="grid" id="trGrid"></div>
    <div class="tr-foot"><p class="muted" id="trStatus" role="status"></p><button class="btn ghost" id="trMore" hidden>Show more</button></div></div>`;
  trGenresDraw();
  trGenresLoad();
  trStart();
}

function trGenresDraw() {
  const box = $('#trGenres');
  if (!box) return;
  const list = tr.names[tr.type];
  const picked = new Set(trPicked());
  box.innerHTML = !list ? '' : [`<button class="chip-btn${picked.size ? '' : ' on'}" data-tr-genre="" aria-pressed="${!picked.size}">All</button>`]
    .concat(list.map((g) => `<button class="chip-btn${picked.has(g.id) ? ' on' : ''}" data-tr-genre="${g.id}" aria-pressed="${picked.has(g.id)}">${esc(g.name)}</button>`)).join('');
}
function trGenresLoad() {
  const type = tr.type;
  if (tr.names[type]) return;
  fetch(`/api/genres?type=${type}`).then((r) => (r.ok ? r.json() : null)).catch(() => null).then((j) => {
    if (!j || !Array.isArray(j.genres)) return;
    tr.names[type] = j.genres.filter((g) => g && g.id && g.name);
    if (ui.route === 'toprated' && tr.type === type) trGenresDraw();
  });
}

// One list: this type and these genres, against the playlists as they are now (a reload or hidden categories: a new one)
function trKey() {
  const size = catalogues(trMode()).reduce((n, l) => n + l.length, 0);
  return `${tr.type}|${trPicked().sort((a, b) => a - b).join(',')}|${size}|${hiddenVer}`;
}
async function trStart() {
  // the playlists' movies or series, loaded if they aren't yet
  const missing = state.playlists.filter((p) => !state.cache[`${p.id}:${trMode()}`] && !(p.type !== 'xtream' && state.cache[p.id]));
  if (missing.length) {
    trSay('Loading your playlists…');
    await Promise.all(missing.map((p) => loadItems(p, trMode()).catch(() => {})));
    if (ui.route !== 'toprated') return;
  }
  const key = trKey();
  if (!tr.job || tr.job.key !== key) tr.job = { key, page: 0, pages: 1, hits: [], seen: new Set(), busy: false, err: '' };
  trDraw();
  if (!tr.job.busy && tr.job.hits.length < TR_WANT) trRead(tr.job, TR_WANT);
}
// Reads TMDB's list on until `want` titles are found, the list ends, or TR_PAGES_AT_ONCE pages were read
async function trRead(job, want) {
  job.busy = true; job.err = '';
  trDraw();
  const type = tr.type, genres = trPicked();
  let read = 0;
  try {
    while (job.hits.length < want && job.page < job.pages && read < TR_PAGES_AT_ONCE && tr.job === job) {
      const r = await fetch(`/api/toprated?type=${type}&page=${job.page + 1}${genres.length ? `&genres=${genres.join(',')}` : ''}`);
      if (!r.ok) throw new Error(r.status === 501 ? 'TMDB isn’t available in this build.' : `TMDB could not be reached (${r.status}).`);
      const j = await r.json();
      job.page = j.page; job.pages = j.pages; read++;
      for (const { it, t } of matchTrending(j.results, catalogues(trMode()))) {
        if (job.seen.has(it.uid)) continue;
        job.seen.add(it.uid);
        job.hits.push({ it, t });
      }
      if (tr.job === job && ui.route === 'toprated') trDraw();
    }
  } catch (e) { job.err = e.message || 'TMDB could not be reached.'; }
  job.busy = false;
  if (tr.job === job && ui.route === 'toprated') trDraw();
}

function trDraw() {
  const grid = $('#trGrid'), job = tr.job;
  if (!grid || !job) return;
  const shown = grid.children.length;
  // only the new ones: the focus (a TV's remote) stays where it was
  if (shown > job.hits.length) grid.innerHTML = '';
  grid.insertAdjacentHTML('beforeend', job.hits.slice(grid.children.length).map(({ it, t }, i) => trCard(it, t, grid.children.length + i + 1)).join(''));
  const more = job.page < job.pages;
  $('#trMore').hidden = job.busy || !more || !!job.err;
  const what = tr.type === 'tv' ? 'series' : 'movies';
  trSay(job.err || (job.busy ? `Looking through TMDB’s top rated ${what}… ${job.hits.length ? `${job.hits.length} found` : ''}`
    : !job.hits.length ? `None of TMDB’s top rated ${what}${trPicked().length ? ' of these genres' : ''} are in your playlists${more ? ' so far' : ''}.`
    : more ? '' : `That’s all of them: ${job.hits.length} in your playlists.`));
}
const trSay = (text) => { const s = $('#trStatus'); if (s) s.textContent = text; };
// TMDB's rating on the poster (not the provider's), the rank and the year under it
function trCard(it, t, rank) {
  const r = Number(t.rating);
  return cardHtml({ ...it, rating: r ? r.toFixed(1) : '' }, { tag: `#${rank}`, sub: [t.year || it.year, t.votes ? `${Number(t.votes).toLocaleString()} votes` : ''].filter(Boolean).join(' · ') });
}

$('#v-toprated').addEventListener('click', (e) => {
  const type = e.target.closest('[data-tr-type]');
  if (type) {
    if (tr.type === type.dataset.trType) return;
    tr.type = type.dataset.trType; LS.set('tuner.trType', tr.type);
    renderTopRated();
    if (TV) setTimeout(() => { const b = $(`#v-toprated [data-tr-type="${tr.type}"]`); if (b) b.focus(); });
    return;
  }
  const g = e.target.closest('[data-tr-genre]');
  if (g) {
    const id = Number(g.dataset.trGenre);
    const picked = new Set(trPicked());
    if (!id) picked.clear(); else if (picked.has(id)) picked.delete(id); else picked.add(id);
    tr.genres = { ...tr.genres, [tr.type]: [...picked] };
    LS.set('tuner.trGenres', tr.genres);
    trGenresDraw();
    if (TV) { const b = $(`#trGenres [data-tr-genre="${g.dataset.trGenre}"]`); if (b) b.focus(); }
    $('#trGrid').innerHTML = '';
    trStart();
    return;
  }
  if (e.target.closest('#trMore') && tr.job && !tr.job.busy) trRead(tr.job, tr.job.hits.length + TR_WANT);
});
