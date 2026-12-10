'use strict';
/* The TV guide on a Samsung TV: what server-rs/src/epg.rs does for the other apps (/api/epg), here in the page, as
   there is no server beside it. An XMLTV guide (plain or .gz) is downloaded, read a piece at a time (the remote stays
   free meanwhile) and kept half an hour; the page gets the channels it has, by guide id or by name, in the same shape
   as from the server: { programmes: { id: [[start, stop, title, desc]] }, byName: { name: id }, totalChannels, parsedAt }. */

const tzEpg = (() => {
  const TTL = 30 * 60e3;
  const done = [];          // [{ url, at, guide }], newest last, at most 3
  const loading = new Map();   // url -> promise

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
        while ((n = NAME.exec(m[3]))) { const k = normName(decode(n[1])); if (k) names.push(k); }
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
  function load(url, force) {
    const hit = done.find((d) => d.url === url);
    if (!force && hit && Date.now() - hit.at < TTL) return Promise.resolve(hit.guide);
    if (loading.has(url)) return loading.get(url);
    const job = download(url).then((guide) => {
      const i = done.findIndex((d) => d.url === url);
      if (i >= 0) done.splice(i, 1);
      done.push({ url, at: Date.now(), guide });
      while (done.length > 3) done.shift();
      return guide;
    }).finally(() => loading.delete(url));
    loading.set(url, job);
    return job;
  }
  // only the page's channels, by guide id or by name
  function filter(g, ids, names) {
    const idSet = new Set((ids || []).map((s) => String(s).toLowerCase()));
    const nameSet = new Set((names || []).map(String));
    const programmes = {}, byName = {};
    for (const [id, list] of g.programmes) {
      let keep = idSet.has(id.toLowerCase());
      if (!keep) for (const n of g.chNames.get(id) || []) if (nameSet.has(n)) { keep = true; if (!(n in byName)) byName[n] = id; }
      if (keep) programmes[id] = list;
    }
    return { programmes, byName, totalChannels: g.programmes.size, parsedAt: g.parsedAt };
  }
  return async (body) => {
    if (!body || !body.url) { const e = new Error('Missing guide URL'); e.status = 400; throw e; }
    return filter(await load(String(body.url), !!body.force), body.ids, body.names);
  };
})();
