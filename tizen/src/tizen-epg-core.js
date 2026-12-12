'use strict';
/* Reading an XMLTV guide (server-rs/src/epg.rs, here in JavaScript): used by the guide's worker (tizen-epg-worker.js),
   or in the page itself where a worker can't be started (tizen-epg.js). */
// normName in core.js (the same letters and digits, build.js gives both the same class)
const tzNorm = (s) => String(s).toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');
const tzEpgCore = (() => {
  function decode(s) {
    if (!s) return '';
    s = s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1').replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (whole, e) => {
      if (e[0] === '#') {
        const n = e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
        try { return Number.isFinite(n) ? String.fromCodePoint(n) : whole; } catch { return whole; }
      }
      return { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" }[e.toLowerCase()] || whole;
    });
    return s.trim();
  }
  // "20261023203000 +0200" -> ms
  function time(s) {
    const m = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{4})?/.exec(s || '');
    if (!m) return null;
    let t = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +(m[6] || 0));
    if (m[7]) t -= (m[7][0] === '-' ? -1 : 1) * ((+m[7].slice(1, 3)) * 60 + (+m[7].slice(3, 5))) * 60000;
    return t;
  }
  const attr = (a, name) => { const m = new RegExp(`\\b${name}\\s*=\\s*(?:"([^"\\n\\r]*)"|'([^'\\n\\r]*)')`).exec(a); return m ? (m[1] !== undefined ? m[1] : m[2]) : ''; };
  const tag = (b, name) => { const m = new RegExp(`<${name}\\b[^>]*>([\\s\\S]*?)</${name}>`).exec(b); return m ? decode(m[1]) : ''; };
  const CH = /<channel\b[^>]*?\bid\s*=\s*(?:"([^"\n\r]*)"|'([^'\n\r]*)')[^>]*>([\s\S]*?)<\/channel>/g;
  const NAME = /<display-name\b[^>]*>([\s\S]*?)<\/display-name>/g;
  const PROG = /<programme\b([^>]*)>([\s\S]*?)<\/programme>/g;

  function parser(from, to) {
    const chNames = new Map(), programmes = new Map();
    let rest = '', isTv = false;
    const parse = (xml) => {
      let m;
      CH.lastIndex = 0;
      while ((m = CH.exec(xml))) {
        const names = [];
        let n;
        NAME.lastIndex = 0;
        while ((n = NAME.exec(m[3]))) { const k = tzNorm(decode(n[1])); if (k) names.push(k); }
        chNames.set(decode(m[1] !== undefined ? m[1] : m[2]), names);
      }
      PROG.lastIndex = 0;
      while ((m = PROG.exec(xml))) {
        const start = time(attr(m[1], 'start')), stop = time(attr(m[1], 'stop'));
        if (start == null || stop == null || stop < from || start > to) continue;
        const ch = decode(attr(m[1], 'channel'));
        if (!ch) continue;
        if (!programmes.has(ch)) programmes.set(ch, []);
        programmes.get(ch).push([start, stop, tag(m[2], 'title'), tag(m[2], 'desc').slice(0, 400)]);
      }
    };
    return {
      push(text) {
        rest += text;
        if (!isTv) {
          isTv = /<tv\b/i.test(rest);
          if (!isTv && rest.length > 1e6) throw new Error('That URL did not return an XMLTV guide');
        }
        const cut = Math.max(rest.lastIndexOf('</programme>') + 12, rest.lastIndexOf('</channel>') + 10);
        if (cut < 12) return;
        parse(rest.slice(0, cut));
        rest = rest.slice(cut);
      },
      end() {
        if (!isTv && !/<tv\b/i.test(rest)) throw new Error('That URL did not return an XMLTV guide');
        parse(rest);
        rest = '';
        for (const v of programmes.values()) v.sort((a, b) => a[0] - b[0]);
        return { chNames, programmes, parsedAt: Date.now() };
      },
    };
  }

  const pause = () => new Promise((r) => setTimeout(r, 0));
  async function download(url) {
    const r = await fetch(url);
    if (!r.ok) throw new Error(`Guide download failed (HTTP ${r.status})`);
    let bytes = new Uint8Array(await r.arrayBuffer());
    if (bytes[0] === 0x1f && bytes[1] === 0x8b) { await pause(); bytes = fflate.gunzipSync(bytes); }   // a .xml.gz file
    const now = Date.now();
    const p = parser(now - 3 * 3600e3, now + 36 * 3600e3);
    const dec = new TextDecoder('utf-8');
    const PIECE = 1 << 20;
    for (let i = 0; i < bytes.length; i += PIECE) {
      p.push(dec.decode(bytes.subarray(i, i + PIECE), { stream: i + PIECE < bytes.length }));
      await pause();   // the remote and the screen get a turn between pieces
    }
    return p.end();
  }
  return { download };
})();
