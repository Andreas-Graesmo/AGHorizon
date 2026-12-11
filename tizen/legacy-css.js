'use strict';
/* What a 2021 Samsung TV's browser (Tizen 6.0: Chromium 76) can't read in the style sheets, made into what it can.
   lightningcss (build.js) has already lowered what it knows how to; these are the rest:
     - :focus-visible (Chromium 86): :focus. On a TV every focus is the remote's.
     - clamp(), min(), max() (Chromium 79): worked out for the TV's page (1120 × 630, Settings › Size › Normal), or,
       where they hold a percentage or a variable, the value that suits a TV.
     - a flex row's gap (Chromium 84): margins between its items, put first in the sheet so the page's own margins
       (margin-left: auto and the like) still win. */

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

// the flex rows with a gap: their items get margins instead
function gapFallbacks(sheet) {
  const flexSel = new Set();
  const rules = [];
  const RULE = /([^{}@;]+)\{([^{}]*)\}/g;
  let m;
  while ((m = RULE.exec(sheet))) {
    const sel = m[1].trim(), body = m[2];
    if (!sel || sel.startsWith('@') || /^(from|to|\d+%)$/.test(sel)) continue;
    const display = /(?:^|;)\s*display\s*:\s*([a-z-]+)/.exec(body);
    for (const one of sel.split(',').map((x) => x.trim())) if (display && /flex/.test(display[1])) flexSel.add(one);
    rules.push({ sel, body, display: display && display[1] });
  }
  const out = [];
  for (const r of rules) {
    const gap = /(?:^|;)\s*gap\s*:\s*([^;]+)/.exec(r.body);
    if (!gap || (r.display && !/flex/.test(r.display))) continue;
    const sels = r.sel.split(',').map((x) => x.trim()).filter((x) => r.display ? true : flexSel.has(x));
    if (!sels.length) continue;
    const [rowGap, colGap = rowGap] = gap[1].trim().split(/\s+/);
    const column = /flex-direction\s*:\s*column/.test(r.body), wrap = /flex-wrap\s*:\s*wrap/.test(r.body);
    const kids = sels.map((x) => `${x} > *`).join(', '), next = sels.map((x) => `${x} > * + *`).join(', ');
    if (wrap) out.push(`${kids} { margin-right: ${colGap}; margin-bottom: ${rowGap}; }`);
    else if (column) out.push(`${next} { margin-top: ${rowGap}; }`);
    else out.push(`${next} { margin-left: ${colGap}; }`);
  }
  return out;
}

module.exports = function legacyCss(sheet) {
  sheet = sheet.replace(/:focus-visible/g, ':focus');
  sheet = mathFns(sheet);
  const gaps = gapFallbacks(sheet);
  // first in the sheet, and only where aspect-ratio (Chromium 88, after flex gap) is missing
  return gaps.length ? `@supports not (aspect-ratio: 1 / 1) {\n${gaps.join('\n')}\n}\n${sheet}` : sheet;
};
module.exports.mathFns = mathFns;
