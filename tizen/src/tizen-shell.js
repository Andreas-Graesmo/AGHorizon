'use strict';
/* The Samsung TV shell: what the Android TV app's MainActivity gives the pages as window.AGHorizonTV (tv.js), here
   for Tizen. With it the pages turn into the TV app – the remote moves a focus ring, and what plays goes to the TV's
   own player (tizen-player.js) instead of the page's. Loaded right before tv.js (build.js puts it there). */

(() => {
  const tz = window.tizen;
  const version = (() => {
    try { return tz.application.getCurrentApplication().appInfo.version; } catch { return '0.0.0'; }
  })();

  // the remote's keys that aren't sent to a page unless asked for: the media keys, channel up/down, the digits, Tools
  try {
    tz.tvinputdevice.registerKeyBatch(['MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaStop', 'MediaFastForward', 'MediaRewind',
      'ChannelUp', 'ChannelDown', 'Tools', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9']);
  } catch { /* not on a TV */ }

  // the TV's size of everything (Settings › Appearance › Size): the page is drawn as wide as asked, and scaled to the screen
  // (kept on the TV, as the Android app keeps it; Normal is 1120 wide)
  let width = Number(localStorage.getItem('tizen.width')) || 1120;
  const applyWidth = () => { document.documentElement.style.zoom = String(window.innerWidth / width); };
  window.addEventListener('resize', applyWidth);
  applyWidth();

  window.AGHorizonTV = {
    info: () => JSON.stringify({ version, android: '', sdk: 0, device: 'Samsung TV', platform: 'tizen', width }),
    ready: () => {},
    exit: () => { try { tz.application.getCurrentApplication().exit(); } catch { window.close(); } },
    setWidth: (w) => { width = Number(w) || 1120; try { localStorage.setItem('tizen.width', String(width)); } catch { /* full */ } applyWidth(); },
    play: (json) => { try { tzPlayer.open(JSON.parse(json)); } catch (e) { console.error(e); } },
    stop: () => tzPlayer.close('stopped'),
    banner: (json) => { try { tzPlayer.banner(JSON.parse(json)); } catch { /* bad JSON */ } },
    // no updateDownload: tv.js then says that new versions are installed by hand (README)
  };

  // The remote. While the player is up it has every key; otherwise Back and Tools go to the pages (tv.js reads the
  // arrows and OK itself), and Back on the first page leaves the app, as on Android.
  window.addEventListener('keydown', (e) => {
    if (document.documentElement.classList.contains('tz-playing')) {
      if (tzPlayer.onKey(e)) { e.preventDefault(); e.stopImmediatePropagation(); }
      return;
    }
    if (e.keyCode === 10009) {   // Back
      e.preventDefault(); e.stopImmediatePropagation();
      if (!e.repeat && window.tvBack) window.tvBack();
    } else if (e.keyCode === 10135) {   // Tools: what a right-hand button does on a computer
      e.preventDefault(); e.stopImmediatePropagation();
      if (!e.repeat && window.tvMenu) window.tvMenu();
    }
  }, true);
  window.addEventListener('keyup', (e) => {
    if (document.documentElement.classList.contains('tz-playing')) { e.preventDefault(); e.stopImmediatePropagation(); }
  }, true);
})();
