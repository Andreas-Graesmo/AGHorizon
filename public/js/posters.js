'use strict';
/* Posters the list hasn't got. Many providers leave a movie's or series' picture out of the list (get_vod_streams /
   get_series), or give one that doesn't load, while its details (get_vod_info / get_series_info) have it – the page
   after a click showed a picture its card didn't. A card without a working picture asks for the details when it comes
   into view, a few at a time, and the card gets the picture. What was found (or that nothing was) is kept on this
   device (tuner.posters), so each title is asked for once. Xtream playlists only. */

const POSTERS_KEY = 'tuner.posters';
const POSTER_MAX = 4000;          // titles kept
const POSTER_RETRY = 7 * 864e5;   // none found: asked again after a week
let posters = LS.get(POSTERS_KEY, {});   // uid -> [url or '', when]
let posterDirty = 0;
const posterSave = () => { clearTimeout(posterDirty); posterDirty = setTimeout(() => {
  const keys = Object.keys(posters);
  if (keys.length > POSTER_MAX) keys.sort((a, b) => posters[a][1] - posters[b][1]).slice(0, keys.length - POSTER_MAX).forEach((k) => delete posters[k]);
  LS.set(POSTERS_KEY, posters);
}, 2000); };
const posterOf = (uid) => (posters[uid] && posters[uid][0]) || '';
const posterKnown = (uid) => !!posters[uid] && (posters[uid][0] || Date.now() - posters[uid][1] < POSTER_RETRY);

// the details' picture, the same one the title's page shows
const posterFromInfo = (it, info) => (it.kind === 'series' ? info.cover || info.cover_big || info.movie_image : info.movie_image || info.cover_big || info.cover) || '';

const posterQueue = [];
const posterAsked = new Set();
let posterBusy = 0;
function posterWant(card) {
  const uid = card.dataset.uid;
  const it = cardIndex.get(uid);
  const p = it && playlistById(it.pid);
  if (!p || p.type !== 'xtream' || !it.id || (it.kind !== 'movie' && it.kind !== 'series') || posterAsked.has(uid)) return;
  if (posterKnown(uid)) { if (posterOf(uid)) posterShow(it, posterOf(uid)); return; }
  posterAsked.add(uid);
  posterQueue.push(it);
  posterNext();
}
async function posterNext() {
  while (posterBusy < 3 && posterQueue.length) {
    const it = posterQueue.shift();
    const p = playlistById(it.pid);
    if (!p) continue;
    posterBusy++;
    (async () => {
      let url = '';
      try {
        const had = state.detail[it.uid];
        let info = had && had.info && Object.keys(had.info).length ? had.info : null;
        if (!info) {
          const j = await apiJson(xt.api(p, it.kind === 'movie' ? 'get_vod_info' : 'get_series_info', it.kind === 'movie' ? `&vod_id=${it.id}` : `&series_id=${it.id}`), p);
          info = (j && j.info) || {};
        }
        url = posterFromInfo(it, info);
        if (!/^https?:\/\//i.test(url) || url === it.logo) url = '';
      } catch { /* offline or refused: asked again another time */ posterAsked.delete(it.uid); posterBusy--; posterNext(); return; }
      posters[it.uid] = [url, Date.now()];
      posterSave();
      if (url) posterShow(it, url);
      posterBusy--;
      posterNext();
    })();
  }
}
// every card of that title on screen, and the title itself (so it is drawn with it next time)
function posterShow(it, url) {
  it.logo = url;
  for (const c of document.querySelectorAll(`.poster-card[data-uid="${CSS.escape(it.uid)}"] .c-img`)) {
    const old = c.querySelector('img, .ph-film');
    const img = document.createElement('img');
    img.loading = 'lazy'; img.decoding = 'async'; img.referrerPolicy = 'no-referrer'; img.alt = ''; img.src = url;
    img.dataset.poster = '1';
    if (old) old.replaceWith(img); else c.prepend(img);
  }
}

// cards without a picture, or whose picture didn't load, are looked at when they come into view
const posterSeen = new IntersectionObserver((entries) => {
  for (const e of entries) if (e.isIntersecting) { posterSeen.unobserve(e.target); posterWant(e.target); }
}, { rootMargin: '200px' });
const posterLacks = (card) => !card.querySelector('.c-img img') || card.querySelector('.c-img img.broken');
function posterWatch(root) {
  const cards = root.matches && root.matches('.poster-card[data-uid]') ? [root] : root.querySelectorAll ? root.querySelectorAll('.poster-card[data-uid]') : [];
  for (const c of cards) if (posterLacks(c)) posterSeen.observe(c);
}
new MutationObserver((muts) => { for (const m of muts) for (const n of m.addedNodes) if (n.nodeType === 1) posterWatch(n); })
  .observe(document.body, { childList: true, subtree: true });
// a picture from the list that doesn't load: the film icon, and the details are asked
document.addEventListener('error', (e) => {
  const img = e.target;
  if (img.tagName !== 'IMG' || img.dataset.poster) return;
  const card = img.closest('.poster-card[data-uid]');
  if (!card) return;
  img.classList.add('broken');
  const ph = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  ph.setAttribute('class', 'ic ph-film');
  ph.innerHTML = '<use href="#i-film"/>';
  img.replaceWith(ph);
  posterWant(card);
}, true);
posterWatch(document.body);
