'use strict';
/* Reminders: "Remind me" on a programme that hasn't started (the guide) or on a match (Football). A little before it
   starts a notice shows, with Watch (the channel; for a match without one, the Football page). Kept in localStorage
   (tuner.reminders, per profile) until the programme has ended; only while the app runs: no push. */

const REM_KEY = 'tuner.reminders';
const REM_AHEAD = 2 * 60e3;   // the notice comes this long before the start
let reminders = LS.get(REM_KEY, []);   // [{ key, title, start, end, ch: channel snapshot | null, what: 'match' | '' , fired }]
const remKey = (id, start) => `${id}|${start}`;
const remSave = () => LS.set(REM_KEY, reminders);
const hasReminder = (key) => reminders.some((r) => r.key === key);

// on or off; returns whether it is on now
function toggleReminder(r) {
  if (hasReminder(r.key)) {
    reminders = reminders.filter((x) => x.key !== r.key);
    remSave();
    toast(`Reminder removed: ${r.title}`);
    return false;
  }
  reminders.push({ ...r, fired: false });
  reminders.sort((a, b) => a.start - b.start);
  remSave();
  toast(`We’ll remind you at ${fmtTime(r.start - REM_AHEAD)} · ${r.title}${r.ch ? ' on ' + r.ch.name : ''}`);
  remCheck();
  return true;
}
const progReminder = (ch, p) => ({ key: remKey(ch.uid, p[0]), title: p[2] || 'Untitled', start: p[0], end: p[1], ch: snap(ch), what: '' });
function matchReminder(ev, chs) {
  const ch = chs && chs[0];
  const title = `${ev.home} – ${ev.away}`;
  return { key: remKey('match:' + title, ev.at), title, start: ev.at, end: ev.at + 2 * 3600e3, ch: ch ? snap(ch) : null, what: 'match' };
}

// the notice: stays until Watch or Dismiss, or the programme ends
function remNotice(r) {
  const box = $('#toasts');
  if (!box || box.querySelector(`[data-rem="${CSS.escape(r.key)}"]`)) return;
  const started = Date.now() >= r.start;
  const el = document.createElement('div');
  el.className = 'toast rem-notice';
  el.dataset.rem = r.key;
  el.innerHTML = `<svg class="ic"><use href="#i-bell"/></svg><div><b>${esc(r.title)}</b><small>${started ? 'Has started' : `Starts at ${esc(fmtTime(r.start))}`}${r.ch ? ' on ' + esc(r.ch.name) : ''}</small></div>
    <button class="btn primary sm" data-rem-act="watch">${r.ch ? 'Watch' : 'Find channels'}</button><button class="icon-btn sm" data-rem-act="close" aria-label="Dismiss"><svg class="ic"><use href="#i-x"/></svg></button>`;
  box.appendChild(el);
  el.addEventListener('click', (e) => {
    const b = e.target.closest('[data-rem-act]');
    if (!b) return;
    el.remove();
    if (b.dataset.remAct !== 'watch') return;
    if (r.ch) openItem(r.ch);
    else go('football');
  });
  if (TV) setTimeout(() => el.querySelector('[data-rem-act="watch"]')?.focus(), 0);
  setTimeout(() => el.remove(), Math.max(60e3, r.end - Date.now()));
}

// due ones show; ended ones go
function remCheck() {
  const now = Date.now();
  let changed = false;
  for (const r of reminders) {
    if (!r.fired && now >= r.start - REM_AHEAD && now < r.end) { r.fired = true; changed = true; remNotice(r); }
  }
  const keep = reminders.filter((r) => r.end > now);
  if (keep.length !== reminders.length || changed) { reminders = keep; remSave(); }
}
setInterval(remCheck, 15e3);
setTimeout(remCheck, 3000);   // once the page has drawn: one that came due while the app was closed shows now
// another window (or sync) changed them
window.addEventListener('storage', (e) => { if (e.key === lsKey(REM_KEY)) reminders = LS.get(REM_KEY, []); });
