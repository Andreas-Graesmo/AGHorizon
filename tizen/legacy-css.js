'use strict';
/* What a 2021 Samsung TV's browser (Tizen 6.0: Chromium 76) can't read in the style sheets, made into what it can.
   lightningcss (build.js) has already lowered what it knows how to; these are the rest:
     - :focus-visible (Chromium 86): :focus. On a TV every focus is the remote's.
     - dvh, svh, lvh (Chromium 108): vh.
     - :has() (Chromium 105): a field's focus as :focus-within, the rest left out of their rules.
     - a <button> as a grid (its icon centred with place-items): a centred flexbox, which this browser lays out.
     - clamp(), min(), max() (Chromium 79): worked out for the TV's page (1120 × 630, Settings › Size › Normal), or,
       where they hold a percentage or a variable, the value that suits a TV.
     - a flex row's gap (Chromium 84): margins between its items, put first in the sheet so the page's own margins
       (margin-left: auto and the like) still win.
     - a focus ring's outline follows rounded corners only from Chromium 94: the rings become box-shadows, which do.
     - color-mix() (Chromium 111): each mix becomes a variable, var(--cm-N), that src/tizen-colormix.js works out from
       the theme's colours (and again when the theme or accent changes). */

const W = 1120, H = 630, REM = 16;

// "24px", "4vw", "calc(100vw - 24px)" -> px, or null when it can't be known here (%, var(), em of an unknown size)
function toPx(expr) {
  let e = String(expr).trim().replace(/^calc\((.*)\)$/s, '$1');
  if (/%|var\(|[a-df-uw-z(]{3,}/i.test(e.replace(/\b(px|vw|vh|rem)\b/g, ''))) return null;
  e = e.replace(/(-?\d*\.?\d+)(px|vw|vh|rem)?/g, (_, n, u) => String(Number(n) * (u === 'vw' ? W / 100 : u === 'vh' ? H / 100 : u === 'rem' ? REM : 1)));
  if (!/^[\d.\s+\-*/()]+$/.test(e)) return null;
  try { const v = Function(`"use strict";return (${e})`)(); return Number.isFinite(v) ? v : null; } catch { return null; }
}
// the arguments of a function call that starts at `open` (the "("), split at its own commas
function args(s, open) {
  const out = [];
  let depth = 0, from = open + 1;
  for (let i = open; i < s.length; i++) {
    const c = s[i];
    if (c === '(') depth++;
    else if (c === ')') { depth--; if (depth === 0) { out.push(s.slice(from, i)); return { list: out.map((a) => a.trim()), end: i + 1 }; } }
    else if (c === ',' && depth === 1) { out.push(s.slice(from, i)); from = i + 1; }
  }
  return null;
}
function mathFns(s) {
  const re = /\b(clamp|min|max)\(/g;
  let m;
  while ((m = re.exec(s))) {
    const a = args(s, m.index + m[1].length);
    if (!a) break;
    const list = a.list.map(mathFns);   // the inner ones first
    const px = list.map(toPx);
    let v;
    if (px.every((x) => x != null)) {
      const r = m[1] === 'clamp' ? Math.max(px[0], Math.min(px[1], px[2])) : m[1] === 'min' ? Math.min(...px) : Math.max(...px);
      v = `${Math.round(r * 100) / 100}px`;
    } else if (m[1] === 'clamp') v = list[1];                                  // the preferred size
    else if (m[1] === 'min') v = list.find((x, i) => px[i] == null) || list[0];   // min(820px, 58%): on a TV the share is the smaller
    else v = list.find((x, i) => px[i] != null) || list[0];                      // max(24px, calc((100% - 1100px) / 2)): the fixed one
    if (/^[^()]*[+\-*/]\s/.test(v)) v = `calc(${v})`;
    s = s.slice(0, m.index) + v + s.slice(a.end);
    re.lastIndex = m.index;
  }
  return s;
}

// The rules of a sheet with the @media they sit in: [{ media: '' | '@media …', sel, body }]
function rulesOf(sheet, media = '', out = []) {
  let i = 0;
  while (i < sheet.length) {
    const open = sheet.indexOf('{', i);
    if (open < 0) break;
    const head = sheet.slice(i, open).replace(/^[\s;}]+/, '').trim();
    // the block's end, its own braces counted
    let depth = 0, close = open;
    for (; close < sheet.length; close++) { if (sheet[close] === '{') depth++; else if (sheet[close] === '}' && --depth === 0) break; }
    const inner = sheet.slice(open + 1, close);
    if (/^@media/.test(head)) rulesOf(inner, head, out);
    else if (!head.startsWith('@')) out.push({ media, sel: head, body: inner });   // @supports, @keyframes, @font-face: not rows
    i = close + 1;
  }
  return out;
}

// the flex rows with a gap: their items get margins instead, in the same @media as the gap
function gapFallbacks(sheet) {
  const rules = rulesOf(sheet);
  const flexSel = new Set();
  for (const r of rules) {
    const d = /(?:^|;)\s*display\s*:\s*([a-z-]+)/.exec(r.body);
    r.display = d && d[1];
    if (r.display && /flex/.test(r.display)) for (const one of r.sel.split(',')) flexSel.add(one.trim());
  }
  const out = [];
  for (const r of rules) {
    const gap = /(?:^|;)\s*gap\s*:\s*([^;]+)/.exec(r.body);
    if (!gap || (r.display && !/flex/.test(r.display))) continue;
    const sels = r.sel.split(',').map((x) => x.trim()).filter((x) => (r.display ? true : flexSel.has(x)));
    if (!sels.length) continue;
    const [rowGap, colGap = rowGap] = gap[1].trim().split(/\s+/);
    const column = /flex-direction\s*:\s*column/.test(r.body), wrap = /flex-wrap\s*:\s*wrap/.test(r.body);
    const list = (suffix) => sels.map((x) => `${x}${suffix}`).join(', ');
    let rule;
    if (wrap) rule = `${list(' > *')} { margin-right: ${colGap}; margin-bottom: ${rowGap}; }`;
    else if (column) rule = `${list(' > * + *')} { margin-top: ${rowGap}; }`;
    // a row: between its items; and after an icon that is followed by plain text (a button's icon and its words,
    // where the words are no element of their own: tizen-shell.js marks such an icon .tz-ict)
    else rule = `${list(' > * + *')} { margin-left: ${colGap}; }\n${list(' > .ic.tz-ict')} { margin-right: ${colGap}; }`;   // tz-ict: tizen-shell.js
    out.push(r.media ? `${r.media} {\n${rule}\n}` : rule);
  }
  return out;
}

// color-mix(in srgb, var(--bg) 72%, transparent) -> var(--cm-N); the mixes, to be worked out in the page: [name, a, share of a, b]
const mixes = new Map();
function colorMixes(s) {
  const re = /\bcolor-mix\(/g;
  let m;
  while ((m = re.exec(s))) {
    const a = args(s, m.index + 'color-mix'.length);
    if (!a || a.list.length !== 3) { re.lastIndex = m.index + 1; continue; }
    const part = (x) => { const p = /^(.*?)\s+(\d*\.?\d+)%$/.exec(x) || /^(\d*\.?\d+)%\s+(.*)$/.exec(x); return p ? (/%/.test(p[0].split(/\s+/)[0]) ? { c: p[2], p: +p[1] / 100 } : { c: p[1], p: +p[2] / 100 }) : { c: x, p: null }; };
    const [x, y] = [part(a.list[1]), part(a.list[2])];
    // what can be known from the root: the theme's variables and plain colours, not an element's own currentColor
    const known = (c) => /^(var\(--[\w-]+\)|transparent|#[0-9a-f]{3,8}|rgba?\([^()]*\)|[a-z]+)$/i.test(c) && !/^currentcolor$/i.test(c);
    if (!known(x.c) || !known(y.c)) { re.lastIndex = m.index + 1; continue; }
    const share = x.p != null ? x.p : y.p != null ? 1 - y.p : 0.5;
    const key = `${x.c}|${share}|${y.c}`;
    if (!mixes.has(key)) mixes.set(key, `--cm-${mixes.size + 1}`);
    s = s.slice(0, m.index) + `var(${mixes.get(key)})` + s.slice(a.end);
    re.lastIndex = m.index;
  }
  return s;
}

// Focus rings: an outline is square on this browser, a box-shadow follows border-radius. Each :focus rule with an
// outline gets a rule after the sheet that draws the ring as a box-shadow instead (outline-offset kept as a ring of the
// background's colour, a negative one drawn inside), with its specificity raised (:not(#tz)) so that it still shows on
// what has a box-shadow of its own (a focused card's lift is kept, under the ring).
// a selector list split at its own commas, not those inside :is( … ) and the like
function selectors(list) {
  const out = [];
  let depth = 0, from = 0;
  for (let i = 0; i < list.length; i++) {
    if (list[i] === '(') depth++;
    else if (list[i] === ')') depth--;
    else if (list[i] === ',' && !depth) { out.push(list.slice(from, i).trim()); from = i + 1; }
  }
  out.push(list.slice(from).trim());
  return out.filter(Boolean);
}
function focusRings(sheet) {
  const FOCUS = /:focus(?![-\w])/;
  const rules = rulesOf(sheet).filter((r) => FOCUS.test(r.sel));
  const decl = (body, prop) => { const m = new RegExp(`(?:^|;)\\s*${prop}\\s*:\\s*([^;]+)`).exec(body); return m ? m[1].trim() : null; };
  const own = new Map();   // the box-shadows the focus rules give: selector -> value
  for (const r of rules) { const b = decl(r.body, 'box-shadow'); if (b) for (const x of selectors(r.sel)) own.set(x, b); }
  let base = { w: 2, c: 'var(--accent)' };
  const out = [];
  for (const r of rules) {
    const o = decl(r.body, 'outline'), off = decl(r.body, 'outline-offset');
    if (o == null && off == null) continue;
    let ring;
    if (o != null && /^(none|0)$/.test(o)) ring = 'none';
    else {
      if (o != null) {
        const w = /(\d*\.?\d+)px/.exec(o), c = o.replace(/(\d*\.?\d+)px|\bsolid\b/g, '').trim();
        base = { w: w ? +w[1] : base.w, c: c || base.c };
      }
      const d = off != null ? parseFloat(off) || 0 : 0;
      ring = d < 0 ? `inset 0 0 0 ${base.w}px ${base.c}` : d > 0 ? `0 0 0 ${d}px var(--bg), 0 0 0 ${d + base.w}px ${base.c}` : `0 0 0 ${base.w}px ${base.c}`;
    }
    const body = (x) => { const mine = own.get(x); return `outline: none; box-shadow: ${ring === 'none' ? mine || 'none' : mine && mine !== 'none' ? `${ring}, ${mine}` : ring};`; };
    const rule = selectors(r.sel).filter((x) => FOCUS.test(x)).map((x) => `${x}:not(#tz) { ${body(x)} }`).join('\n');
    if (!rule) continue;
    out.push(r.media ? `${r.media} {\n${rule}\n}` : rule);
  }
  return out.join('\n');
}

// A button laid out as a grid (display: grid; place-items: center, to put its icon in the middle): this browser lays
// a <button> out as a flexbox whatever it is told, so the icon sat at its start. As a flexbox, centred, it is the same.
function gridButtons(sheet) {
  return sheet.replace(/([^{}]+)\{([^{}]*)\}/g, (all, sel, body) => {
    if (!/\b(button|[\w-]*btn|nav-item|pc-big|c-remove|fav)\b/.test(sel) || !/place-items\s*:\s*center/.test(body)) return all;
    const b = body.replace(/(^|;)(\s*)display\s*:\s*(inline-)?grid/, (m, a, sp, inl) => `${a}${sp}display: ${inl ? 'inline-' : ''}flex; justify-content: center; align-items: center`);
    return b === body ? all : `${sel}{${b}}`;
  });
}

// :has() (Chromium 105): a field's box that shows its focus becomes :focus-within; the rest are left out of their
// selector lists (one :has() there made the browser drop the whole rule, the others in the list with it)
function hasSelectors(sheet) {
  sheet = sheet.replace(/:has\(\s*input:focus\s*\)/g, ':focus-within').replace(/span:has\(\s*>\s*kbd\s*\)/g, 'span:not(.grow)');
  return sheet.replace(/([^{}]+)\{([^{}]*)\}/g, (all, sel, body) => {
    if (!/:has\(/.test(sel) || /^\s*@/.test(sel)) return all;
    const lead = /^\s*/.exec(sel)[0], keep = selectors(sel).filter((x) => !/:has\(/.test(x));
    return keep.length ? `${lead}${keep.join(', ')} {${body}}` : '';
  });
}

module.exports = function legacyCss(sheet) {
  sheet = sheet.replace(/:focus-visible/g, ':focus');
  // dvh, svh, lvh (Chromium 108): vh, which on a TV is the same (a dialog's max-height in dvh alone was dropped)
  sheet = sheet.replace(/(\d)[dsl]vh\b/g, '$1vh');
  sheet = colorMixes(sheet);
  sheet = gridButtons(sheet);
  sheet = hasSelectors(sheet);
  sheet = mathFns(sheet);
  sheet = `${sheet}\n${focusRings(sheet)}\n`;
  const gaps = gapFallbacks(sheet);
  // first in the sheet, and only where aspect-ratio (Chromium 88, after flex gap) is missing
  return gaps.length ? `@supports not (aspect-ratio: 1 / 1) {\n${gaps.join('\n')}\n}\n${sheet}` : sheet;
};
module.exports.mathFns = mathFns;
module.exports.mixes = () => [...mixes].map(([key, name]) => { const [a, p, b] = key.split('|'); return [name, a, +p, b]; });
