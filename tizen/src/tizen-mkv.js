'use strict';
/* The sound and subtitle tracks of an MKV file, from its start: AVPlay tells only a track's format ("text/plain"),
   so the language and name ("English", "English SDH", forced) are read here from the file's Tracks element, which
   muxers put before the first picture. tzMkv.tracks(url) → { audio: [{ lang, name, forced }], text: [...] } in the
   file's order (AVPlay's order too), or null when it isn't an MKV or can't be read. */

const tzMkv = (() => {
  const READ = 512 * 1024, WAIT = 2500;
  const cache = new Map();
  const ID = { EBML: 0x1A45DFA3, SEGMENT: 0x18538067, TRACKS: 0x1654AE6B, ENTRY: 0xAE, TYPE: 0x83, LANG: 0x22B59C, BCP47: 0x22B59D, NAME: 0x536E, FORCED: 0x55AA, CLUSTER: 0x1F43B675 };

  // an EBML number: the first byte's leading zeros give its length; an ID keeps its marker bit, a size doesn't
  function vint(u, p, id) {
    const b = u[p];
    if (b === undefined || b === 0) return null;
    let len = 1, m = 0x80;
    while (!(b & m)) { len++; m >>= 1; }
    if (p + len > u.length) return null;
    let v = id ? b : b & (m - 1), ones = (b & (m - 1)) === m - 1;
    for (let i = 1; i < len; i++) { v = v * 256 + u[p + i]; if (u[p + i] !== 255) ones = false; }
    return { v, len, unknown: !id && ones };
  }
  // the elements between start and end: [{ id, from, to }], to cut short where the bytes read end
  function children(u, start, end) {
    const out = [];
    for (let p = start; p < end;) {
      const id = vint(u, p, true), size = id && vint(u, p + id.len, false);
      if (!size) break;
      const from = p + id.len + size.len, to = size.unknown ? end : Math.min(end, from + size.v);
      out.push({ id: id.v, from, to });
      if (size.unknown) break;   // runs to the end: nothing after it at this level
      p = from + (size.unknown ? 0 : size.v);
    }
    return out;
  }
  const text = (u, e) => new TextDecoder().decode(u.subarray(e.from, e.to)).replace(/\0+$/, '').trim();
  const uint = (u, e) => { let v = 0; for (let i = e.from; i < e.to; i++) v = v * 256 + u[i]; return v; };

  function parse(u) {
    const top = children(u, 0, u.length);
    if (!top.length || top[0].id !== ID.EBML) return null;
    const seg = top.find((e) => e.id === ID.SEGMENT);
    if (!seg) return null;
    const out = { audio: [], text: [] };
    for (const e of children(u, seg.from, seg.to)) {
      if (e.id === ID.CLUSTER) break;
      if (e.id !== ID.TRACKS) continue;
      for (const t of children(u, e.from, e.to)) {
        if (t.id !== ID.ENTRY) continue;
        const f = {};
        for (const x of children(u, t.from, t.to)) f[x.id] = x;
        const type = f[ID.TYPE] ? uint(u, f[ID.TYPE]) : 0;
        if (type !== 2 && type !== 17) continue;
        // Matroska's default language is English
        const lang = (f[ID.BCP47] && text(u, f[ID.BCP47])) || (f[ID.LANG] ? text(u, f[ID.LANG]) : 'eng');
        (type === 2 ? out.audio : out.text).push({ lang, name: f[ID.NAME] ? text(u, f[ID.NAME]) : '', forced: !!(f[ID.FORCED] && uint(u, f[ID.FORCED])) });
      }
      return out;
    }
    return null;
  }

  // the file's first half megabyte (a server that ignores Range sends it all: the rest is not waited for)
  async function head(url) {
    const ac = new AbortController(), timer = setTimeout(() => ac.abort(), WAIT);
    try {
      const r = await fetch(url, { headers: { Range: `bytes=0-${READ - 1}` }, signal: ac.signal });
      if (!r.ok || !r.body) return null;
      const rd = r.body.getReader(), buf = new Uint8Array(READ);
      let n = 0;
      while (n < READ) {
        const { done, value } = await rd.read();
        if (done) break;
        const take = Math.min(value.length, READ - n);
        buf.set(value.subarray(0, take), n); n += take;
      }
      ac.abort();
      return buf.subarray(0, n);
    } catch { return null; } finally { clearTimeout(timer); }
  }

  function tracks(url) {
    if (!/\.mkv(\?|#|$)/i.test(String(url || ''))) return Promise.resolve(null);
    if (!cache.has(url)) {
      if (cache.size > 20) cache.clear();
      cache.set(url, head(url).then((u) => (u ? parse(u) : null)).catch(() => null));
    }
    return cache.get(url);
  }
  return { tracks, parse };
})();
