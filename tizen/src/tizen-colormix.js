'use strict';
/* color-mix() came with Chromium 111; a TV's browser is older. legacy-css.js made each mix in the style sheets a
   variable (var(--cm-N)) and listed them (window.tzMixes: [name, colour a, share of a, colour b]); here they are
   worked out from the theme's colours on the page's root, and again whenever the theme, palette or accent changes. */

(() => {
  const MIXES = window.tzMixes || [];
  if (!MIXES.length || (window.CSS && CSS.supports && CSS.supports('color', 'color-mix(in srgb, red 50%, blue)'))) {
    // a browser that mixes by itself: the variables are the mixes
    for (const [name, a, p, b] of MIXES) document.documentElement.style.setProperty(name, `color-mix(in srgb, ${a} ${p * 100}%, ${b})`);
    return;
  }
  const root = document.documentElement;
  const probe = document.createElement('i');
  probe.style.display = 'none';

  // a colour (a variable of the root's, or a colour) as [r, g, b, a]
  function rgba(c, vars) {
    const v = /^var\((--[\w-]+)\)$/.exec(c);
    const value = v ? vars[v[1]] : c;
    if (!value || value === 'transparent') return [0, 0, 0, 0];
    probe.style.color = '';
    probe.style.color = value;
    if (!probe.style.color) return [0, 0, 0, 0];
    const m = /rgba?\(([^)]+)\)/.exec(getComputedStyle(probe).color);
    if (!m) return [0, 0, 0, 0];
    const n = m[1].split(',').map(Number);
    return [n[0], n[1], n[2], n.length > 3 ? n[3] : 1];
  }
  // as CSS does: the alpha mixed, the colours weighted by it (premultiplied)
  function mix(x, p, y) {
    const ax = x[3] * p, ay = y[3] * (1 - p), a = ax + ay;
    if (!a) return 'rgba(0, 0, 0, 0)';
    const c = (i) => Math.round((x[i] * ax + y[i] * ay) / a);
    return `rgba(${c(0)}, ${c(1)}, ${c(2)}, ${Math.round(a * 1000) / 1000})`;
  }

  const names = [...new Set(MIXES.flatMap(([, a, , b]) => [a, b]).map((c) => (/^var\((--[\w-]+)\)$/.exec(c) || [])[1]).filter(Boolean))];
  let last = '';
  function apply() {
    if (!probe.parentNode) root.appendChild(probe);
    const cs = getComputedStyle(root), vars = {};
    for (const n of names) vars[n] = cs.getPropertyValue(n).trim();
    const sig = JSON.stringify(vars);
    if (sig === last) return;   // our own changes to the root's style come back here too
    last = sig;
    for (const [name, a, p, b] of MIXES) root.style.setProperty(name, mix(rgba(a, vars), p, rgba(b, vars)));
  }
  apply();
  new MutationObserver(apply).observe(root, { attributes: true, attributeFilter: ['style', 'class', 'data-theme', 'data-palette'] });
  document.addEventListener('DOMContentLoaded', apply);
  window.addEventListener('load', apply);
})();
