'use strict';
/* The pictures Seller Office asks for, drawn from the logo (docs/icon.svg) and the first screenshot:
   node tizen/store/make-pictures.js (with Playwright's Chromium). The screenshots themselves are taken of the Samsung
   build with the fictional demo catalogue (scripts/screenshots/demo-server.js), at 1920 × 1080. */
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');
const OUT = __dirname + '/';
const FONT = 'data:font/woff2;base64,' + fs.readFileSync(path.join(__dirname, '..', '..', 'public', 'fonts', 'dm-sans-latin.woff2')).toString('base64');
const shot = 'data:image/jpeg;base64,' + fs.readFileSync(OUT + '1-dashboard.jpg').toString('base64');
const mark = (size, base = '#ff7a59') => `<svg width="${size}" height="${size}" viewBox="128 340 768 540"><path d="M272 640a240 240 0 0 1 480 0z" fill="${base}"/><rect x="160" y="672" width="704" height="64" rx="32" fill="${base}"/><rect x="288" y="800" width="448" height="48" rx="24" fill="${base}" opacity=".5"/></svg>`;
const head = `<style>@font-face{font-family:'DM Sans';src:url(${FONT}) format('woff2');font-weight:400 800}*{margin:0;box-sizing:border-box}html,body{width:100%;height:100%}body{font-family:'DM Sans',sans-serif}</style>`;
const bg = `background: radial-gradient(ellipse 70% 55% at 50% 78%, rgba(255,122,89,.28), transparent 70%), linear-gradient(180deg, #0d2340 0%, #12304f 55%, #0a1a2e 100%);`;
const lockup = (s) => `<div style="display:flex;align-items:center;gap:${s * .16}px">${mark(s * .62)}<div style="color:#fff;font-weight:700;font-size:${s * .36}px;letter-spacing:-.01em;white-space:nowrap">AG Horizon</div></div>`;
const pages = {
  // 1920×1080 logo over transparency: the lockup in the middle third
  'icon-logo-1920x1080.png': { w: 1920, h: 1080, transparent: true, html: `<body style="display:flex;align-items:center;justify-content:center;background:transparent">${lockup(400)}</body>` },
  // the background it is put on
  'icon-background-1920x1080.jpg': { w: 1920, h: 1080, html: `<body style="${bg}"></body>` },
  // 512×423 full colour: background and logo together
  'icon-512x423.png': { w: 512, h: 423, html: `<body style="${bg}display:flex;flex-direction:column;align-items:center;justify-content:center;gap:10px">${mark(250)}<div style="color:#fff;font-weight:700;font-size:54px;margin-top:-30px">AG Horizon</div></body>` },
  // the detail page's background: the app on the right, the left 40 % dark for Samsung's text
  'detail-background-1920x1080.jpg': { w: 1920, h: 1080, html: `<body style="background:#0a1626;position:relative;overflow:hidden">
      <div style="position:absolute;inset:0;${bg}"></div>
      <img src="${shot}" style="position:absolute;right:-60px;top:150px;width:1320px;border-radius:22px;box-shadow:0 40px 120px rgba(0,0,0,.6);transform:perspective(2200px) rotateY(-12deg);transform-origin:right center">
      <div style="position:absolute;inset:0;background:linear-gradient(90deg,#0a1626 0%,#0a1626 34%,rgba(10,22,38,.75) 48%,rgba(10,22,38,0) 64%)"></div>
      <div style="position:absolute;right:90px;bottom:70px;opacity:.9">${lockup(150)}</div></body>` },
};
(async () => {
  const b = await chromium.launch();
  for (const [name, p] of Object.entries(pages)) {
    const pg = await b.newPage({ viewport: { width: p.w, height: p.h } });
    await pg.setContent(`<!doctype html><html><head>${head}</head>${p.html}</html>`, { waitUntil: 'load' });
    await pg.evaluate(() => document.fonts.ready);
    const jpg = name.endsWith('.jpg');
    let q = 92, buf;
    for (;;) { buf = await pg.screenshot({ type: jpg ? 'jpeg' : 'png', quality: jpg ? q : undefined, omitBackground: !!p.transparent });
      const limit = name.startsWith('detail') ? 2e6 : 300e3; if (!jpg || buf.length < limit * .95 || q < 40) break; q -= 6; }
    fs.writeFileSync(OUT + name, buf);
    console.log(name, buf.length, jpg ? `q${q}` : '');
  }
  await b.close();
})();
