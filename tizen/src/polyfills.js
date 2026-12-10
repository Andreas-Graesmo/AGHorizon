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
  // Element.prototype.replaceWith / toggleAttribute / closest are older than 63; CSS.escape too.
  def(Element.prototype, 'toggleAttribute', function toggleAttribute(name, force) {
    const on = force === undefined ? !this.hasAttribute(name) : !!force;
    if (on) this.setAttribute(name, ''); else this.removeAttribute(name);
    return on;
  });
})();
