'use strict';
/* Profiles: everyone in the house with their own history, favorites, where they stopped, Continue watching, reminders,
   new episodes, teams, dashboard and languages (core.js PROFILE_KEYS). Playlists and the app's settings are shared.
   Switching profile loads the app again as that person. The list of profiles is synced (sync.js, "u|*|<id>"), and
   so is each profile's own history and favorites, apart from the others' (sync-core.js ptOf). */

const PROFILES_KEY = 'tuner.profiles';        // [{ id, name, ts }] – 'main' is always there: the first profile
const PROFILES_GONE = 'tuner.profilesGone';   // [{ id, ts }] removed here, for sync to pass on
const PROFILE_COLORS = ['#f2765a', '#5b8def', '#3fbf8f', '#c77dff', '#f2b84b', '#ef5d8f', '#4cc3d9', '#a3b86c'];

function profiles() {
  const saved = LS.get(PROFILES_KEY, null);
  const list = Array.isArray(saved) ? saved.filter((p) => p && /^[a-z0-9]{1,16}$/.test(p.id) && p.name) : [];
  if (!list.some((p) => p.id === 'main')) list.unshift({ id: 'main', name: 'Main', ts: 1 });
  return list;
}
const currentProfile = () => profiles().find((p) => p.id === profileId) || profiles()[0];
// by place in the list, so profiles next to each other never share a colour
const profileColor = (id) => { const i = profiles().findIndex((p) => p.id === id); return PROFILE_COLORS[(i < 0 ? 0 : i) % PROFILE_COLORS.length]; };
const profileAvatar = (p, cls = '') => `<span class="prof-av${cls ? ' ' + cls : ''}" style="--pc:${profileColor(p.id)}" aria-hidden="true">${esc(initials(p.name).slice(0, 1))}</span>`;

function switchProfile(id) {
  if (id === profileId || !profiles().some((p) => p.id === id)) return;
  if (state.current) stopPlayback();
  try { sessionStorage.setItem('tuner.asked', '1'); } catch { /* none */ }   // picked: not asked again when it loads
  LS.set('tuner.profile', id);
  location.reload();   // the app starts again with that person's history, favorites, dashboard…
}
function addProfile(name) {
  name = String(name || '').trim().slice(0, 30);
  if (!name) return null;
  const id = Array.from(crypto.getRandomValues(new Uint8Array(8)), (b) => 'abcdefghijklmnopqrstuvwxyz0123456789'[b % 36]).join('');
  LS.set(PROFILES_KEY, [...profiles(), { id, name, ts: Date.now() }]);
  return id;
}
function renameProfile(id, name) {
  name = String(name || '').trim().slice(0, 30);
  if (!name) return;
  LS.set(PROFILES_KEY, profiles().map((p) => (p.id === id ? { ...p, name, ts: Date.now() } : p)));
}
// gone here, with what it kept on this device; sync takes it off the others
function deleteProfile(id) {
  if (id === 'main') return;
  LS.set(PROFILES_KEY, profiles().filter((p) => p.id !== id));
  LS.set(PROFILES_GONE, [...LS.get(PROFILES_GONE, []).filter((g) => g.id !== id), { id, ts: Date.now() }]);
  profileForget(id);
  if (LS.get('tuner.profileDefault', '') === id) LS.set('tuner.profileDefault', '');
  if (id === profileId) { LS.set('tuner.profile', 'main'); location.reload(); }
}
function profileForget(id) {
  for (const k of PROFILE_KEYS) { try { localStorage.removeItem(`${k}@${id}`); } catch { /* blocked */ } }
}

/* ── sync: the list of profiles as records ── */
function profileRecs() {
  const recs = {};
  for (const p of profiles()) if (p.id !== 'main' || p.ts > 1) recs[`u|*|${p.id}`] = { v: { name: p.name }, ts: p.ts || 1 };
  for (const g of LS.get(PROFILES_GONE, [])) recs[`u|*|${g.id}`] = { del: 1, ts: g.ts };
  return recs;
}
function profilesApply(db) {
  const here = new Map(profiles().map((p) => [p.id, p]));
  let changed = false;
  for (const [k, r] of Object.entries(db.recs)) {
    if (!k.startsWith('u|*|')) continue;
    const id = k.slice(4);
    if (!/^[a-z0-9]{1,16}$/.test(id)) continue;
    const mine = here.get(id);
    if (r.del) {
      if (id !== 'main' && mine && (mine.ts || 0) <= r.ts) { here.delete(id); profileForget(id); changed = true; }
    } else if (!mine || (mine.ts || 0) < r.ts) {
      here.set(id, { id, name: String((r.v && r.v.name) || 'Profile').slice(0, 30), ts: r.ts });
      changed = true;
    }
  }
  if (!changed) return;
  sy.applying = true;
  try { LS.set(PROFILES_KEY, [...here.values()]); } finally { sy.applying = false; }
  if (!here.has(profileId)) { LS.set('tuner.profile', 'main'); location.reload(); return; }   // removed on another computer
  profileBtnDraw();
  if (ui.route === 'settings') renderSettings();
}

/* ── the top bar's button: who is watching, and switching ── */
function profileBtnDraw() {
  const b = $('#btnProfile');
  if (!b) return;
  const p = currentProfile();
  b.innerHTML = profileAvatar(p);
  b.title = `${p.name} – switch profile`;
  b.setAttribute('aria-label', `Profile: ${p.name}. Switch profile`);
}
$('#btnProfile').addEventListener('click', (e) => {
  const items = profiles().map((p) => ({ label: p.name + (p.id === profileId ? ' ✓' : ''), icon: 'i-user', run: () => switchProfile(p.id) }));
  items.push({ sep: true }, { label: 'Manage profiles…', icon: 'i-gear', run: () => openSettings('Profiles') });
  showMenu(e.currentTarget, items);
});
profileBtnDraw();

/* ── at start: who is watching? ── */
// Each time the app starts, when there are several profiles and this device has no "Start as" (Settings › Profiles).
const profileDefault = () => { const d = LS.get('tuner.profileDefault', ''); return profiles().some((p) => p.id === d) ? d : ''; };
function profilePicker() {
  let dlg = $('#profPick');
  if (!dlg) {
    dlg = document.createElement('dialog');
    dlg.id = 'profPick';
    dlg.className = 'prof-pick';
    dlg.setAttribute('aria-labelledby', 'profPickTitle');
    document.body.appendChild(dlg);
    dlg.addEventListener('click', (e) => {
      const b = e.target.closest('[data-prof-pick]');
      if (!b) return;
      dlg.close();
      switchProfile(b.dataset.profPick);   // the one already loaded: nothing to load
    });
  }
  dlg.innerHTML = `<h2 id="profPickTitle">Who’s watching?</h2>
    <div class="prof-pick-list">${profiles().map((p) => `<button class="prof-pick-btn" data-prof-pick="${p.id}"${p.id === profileId ? ' autofocus' : ''}>${profileAvatar(p, 'xl')}<span>${esc(p.name)}</span></button>`).join('')}</div>
    <p class="muted">Always start as one of them on this device: Settings › Profiles.</p>`;
  if (!dlg.open) dlg.showModal();
  setTimeout(() => dlg.querySelector('[autofocus]')?.focus(), 0);
}
if (appFreshStart && profiles().length > 1 && !profileDefault()) {
  try { sessionStorage.setItem('tuner.asked', '1'); } catch { /* none */ }
  profilePicker();
}

/* ── Settings › Profiles ── */
function profilesSettingsCard() {
  const rows = profiles().map((p) => `<div class="set-row prof-row">${profileAvatar(p, 'lg')}
      <input type="text" maxlength="30" value="${esc(p.name)}" data-prof-name="${p.id}" aria-label="Name of ${esc(p.name)}">
      ${p.id === profileId ? '<span class="pill">This one</span>' : `<button class="btn ghost sm" data-prof-use="${p.id}">Switch to</button>`}
      ${p.id === 'main' ? '' : `<button class="icon-btn sm" data-prof-del="${p.id}" title="Delete ${esc(p.name)}" aria-label="Delete ${esc(p.name)}"><svg class="ic"><use href="#i-trash"/></svg></button>`}</div>`).join('');
  return `<section class="set-card">${rows}
    <div class="set-row prof-row"><input type="text" maxlength="30" id="profNew" placeholder="Name" aria-label="New profile’s name"><button class="btn sm" data-prof-add>Add profile</button></div></section>
    <section class="set-card"><div class="set-row"><div><b>Start as</b><p class="muted">On this device only. “Ask who’s watching” shows the profiles each time the app starts, when there are several.</p></div>
      <select data-prof-default aria-label="Start as">${[['', 'Ask who’s watching'], ...profiles().map((p) => [p.id, p.name])].map(([v, l]) => `<option value="${v}"${profileDefault() === v ? ' selected' : ''}>${esc(l)}</option>`).join('')}</select></div></section>
    <p class="muted set-note">Each profile has its own history, favorites, Continue watching, reminders, teams, dashboard and languages. Playlists and settings are shared. With sync on, profiles and what is in them sync too.</p>`;
}
$('#v-settings').addEventListener('click', (e) => {
  const use = e.target.closest('[data-prof-use]');
  if (use) { switchProfile(use.dataset.profUse); return; }
  const del = e.target.closest('[data-prof-del]');
  if (del) {
    const p = profiles().find((x) => x.id === del.dataset.profDel);
    if (p) askConfirm({ title: `Delete ${p.name}?`, text: 'Its history, favorites and reminders go too, on every computer it syncs with.', ok: 'Delete', danger: true })
      .then((yes) => { if (yes) { deleteProfile(p.id); renderSettings(); profileBtnDraw(); } });
    return;
  }
  if (e.target.closest('[data-prof-add]')) {
    const input = $('#profNew');
    if (addProfile(input.value)) { renderSettings(); toast('Profile added. Switch to it from the profile button at the top.'); }
    else input.focus();
  }
});
$('#v-settings').addEventListener('change', (e) => {
  if (e.target.matches('[data-prof-default]')) { LS.set('tuner.profileDefault', e.target.value); return; }
  const n = e.target.closest('[data-prof-name]');
  if (!n) return;
  renameProfile(n.dataset.profName, n.value);
  profileBtnDraw();
});
$('#v-settings').addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.target.id === 'profNew') $('#v-settings [data-prof-add]')?.click(); });
