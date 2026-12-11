'use strict';
/* What the pages use that a 2019 Samsung TV's browser (Chromium 63) hasn't got. Only what is missing is added. */
(function () {
  const def = (obj, name, fn) => { if (!obj[name]) Object.defineProperty(obj, name, { value: fn, configurable: true, writable: true }); };
  def(Object, 'fromEntries', (it) => { const o = {}; for (const [k, v] of it) o[k] = v; return o; });
  def(Array.prototype, 'flat', function flat(depth = 1) {
    return depth < 1 ? this.slice() : this.reduce((a, v) => a.concat(Array.isArray(v) ? v.flat(depth - 1) : [v]), []);
  });
  def(Array.prototype, 'flatMap', function flatMap(fn, that) { return this.map(fn, that).flat(1); });
  const at = function at(i) { i = Math.trunc(i) || 0; if (i < 0) i += this.length; return i < 0 || i >= this.length ? undefined : this[i]; };
  def(Array.prototype, 'at', at);
  def(String.prototype, 'at', at);
  def(String.prototype, 'replaceAll', function replaceAll(find, to) {
    if (find instanceof RegExp) return this.replace(find, to);
    return this.split(String(find)).join(typeof to === 'function' ? to(find) : to);
  });
  def(String.prototype, 'matchAll', function* matchAll(re) {
    const r = new RegExp(re, re.flags.includes('g') ? re.flags : re.flags + 'g');
    let m;
    while ((m = r.exec(this))) { yield m; if (m[0] === '') r.lastIndex++; }
  });
  def(Promise, 'allSettled', (ps) => Promise.all([...ps].map((p) => Promise.resolve(p).then((value) => ({ status: 'fulfilled', value }), (reason) => ({ status: 'rejected', reason })))));
  if (!window.queueMicrotask) window.queueMicrotask = (fn) => Promise.resolve().then(fn);
  if (!window.structuredClone) window.structuredClone = (v) => (v === undefined ? v : JSON.parse(JSON.stringify(v)));
  // AbortSignal.timeout (Chromium 103): sync's requests time out with it (without it sync said it couldn't reach the service)
  if (window.AbortSignal && !AbortSignal.timeout) {
    AbortSignal.timeout = (ms) => { const c = new AbortController(); setTimeout(() => c.abort(), ms); return c.signal; };
  }
  // CompressionStream / DecompressionStream (Chromium 80): sync packs its data with them. Built on fflate (loaded next,
  // also for .gz guides): the whole of it at the end, which for sync's few hundred kilobytes is no matter.
  if (!window.CompressionStream && window.TransformStream) {
    const stream = (pack) => {
      const parts = [];
      return new TransformStream({
        transform(chunk) { parts.push(chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk)); },
        flush(ctrl) {
          const all = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
          let at = 0;
          for (const p of parts) { all.set(p, at); at += p.length; }
          ctrl.enqueue(pack(all));
        },
      });
    };
    const zip = { gzip: ['gzipSync', 'gunzipSync'], deflate: ['zlibSync', 'unzlibSync'], 'deflate-raw': ['deflateSync', 'inflateSync'] };
    window.CompressionStream = function CompressionStream(format) { return stream((b) => window.fflate[zip[format][0]](b)); };
    window.DecompressionStream = function DecompressionStream(format) { return stream((b) => window.fflate[zip[format][1]](b)); };
  }
  // :focus-visible in a selector (Chromium 86) throws: matches(), closest() and the querySelectors read it as :focus.
  // On a TV every focus comes from the remote.
  if ((() => { try { document.querySelector(':focus-visible'); return false; } catch { return true; } })()) {
    const fix = (sel) => (typeof sel === 'string' ? sel.replace(/:focus-visible/g, ':focus') : sel);
    for (const proto of [Element.prototype, Document.prototype, DocumentFragment.prototype]) {
      for (const name of ['matches', 'closest', 'querySelector', 'querySelectorAll']) {
        const orig = proto[name];
        if (orig) proto[name] = function (sel) { return orig.call(this, fix(sel)); };
      }
    }
  }
  // Intl.DisplayNames (Chromium 81): the languages' names in English, as the pages show them for sound and subtitles
  if (!window.Intl.DisplayNames) {
    const NAMES = { en: 'English', no: 'Norwegian', nb: 'Norwegian Bokmål', nn: 'Norwegian Nynorsk', sv: 'Swedish', da: 'Danish', fi: 'Finnish', is: 'Icelandic',
      de: 'German', fr: 'French', es: 'Spanish', it: 'Italian', pt: 'Portuguese', nl: 'Dutch', pl: 'Polish', cs: 'Czech', sk: 'Slovak', hu: 'Hungarian',
      ro: 'Romanian', bg: 'Bulgarian', el: 'Greek', tr: 'Turkish', ru: 'Russian', uk: 'Ukrainian', sr: 'Serbian', hr: 'Croatian', bs: 'Bosnian', sl: 'Slovenian',
      sq: 'Albanian', mk: 'Macedonian', et: 'Estonian', lv: 'Latvian', lt: 'Lithuanian', ar: 'Arabic', he: 'Hebrew', fa: 'Persian', ur: 'Urdu', hi: 'Hindi',
      bn: 'Bangla', pa: 'Punjabi', ta: 'Tamil', te: 'Telugu', th: 'Thai', vi: 'Vietnamese', id: 'Indonesian', ms: 'Malay', tl: 'Filipino', zh: 'Chinese',
      ja: 'Japanese', ko: 'Korean', so: 'Somali', am: 'Amharic', sw: 'Swahili', ku: 'Kurdish', ka: 'Georgian', hy: 'Armenian', az: 'Azerbaijani' };
    window.Intl.DisplayNames = class { of(code) { const c = String(code || '').toLowerCase().split(/[-_]/)[0]; return NAMES[c] || code; } };
  }
  // ResizeObserver came with Chromium 64: told on every resize of the window and every second, which is enough to
  // place the player and the guide
  if (!window.ResizeObserver) {
    window.ResizeObserver = class {
      constructor(cb) { this.cb = cb; this.els = new Set(); this.tick = () => { if (this.els.size) this.cb([...this.els].map((target) => ({ target, contentRect: target.getBoundingClientRect() })), this); }; }
      observe(el) { if (!this.els.size) { window.addEventListener('resize', this.tick); this.timer = setInterval(this.tick, 1000); } this.els.add(el); setTimeout(this.tick, 0); }
      unobserve(el) { this.els.delete(el); if (!this.els.size) this.disconnect(); }
      disconnect() { this.els.clear(); window.removeEventListener('resize', this.tick); clearInterval(this.timer); }
    };
  }
  // checkVisibility (Chromium 105): drawn at all – not display: none, here or above
  def(Element.prototype, 'checkVisibility', function checkVisibility(o = {}) {
    if (!this.getClientRects().length) return false;
    return !(o.checkVisibilityCSS || o.visibilityProperty) || getComputedStyle(this).visibility === 'visible';
  });
  // replaceChildren (Chromium 86)
  def(Element.prototype, 'replaceChildren', function replaceChildren(...nodes) { while (this.firstChild) this.removeChild(this.firstChild); this.append(...nodes); });
  // Element.prototype.replaceWith / toggleAttribute / closest are older than 63; CSS.escape too.
  def(Element.prototype, 'toggleAttribute', function toggleAttribute(name, force) {
    const on = force === undefined ? !this.hasAttribute(name) : !!force;
    if (on) this.setAttribute(name, ''); else this.removeAttribute(name);
    return on;
  });
})();
