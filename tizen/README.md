# AG Horizon on Samsung TVs (Tizen)

The same pages as the other apps (`public/`), with a Samsung shell in front of them (`src/`):

- **tizen-shell.js** – `window.AGHorizonTV`, as the Android TV app gives it: the pages turn into the TV app (the
  remote moves a focus ring), and Back / Tools on the remote reach them.
- **tizen-player.js** – what plays goes to Samsung's own player (AVPlay: HLS, MPEG-TS, MP4, MKV with the TV's decoders),
  with controls like the Android TV app's.
- **tizen-api.js**, **tizen-epg.js** – there is no server beside the app, so the pages' `/api/…` requests are answered
  in the page: playlists and guides are fetched directly, the guide is read here, football fixtures come from
  TheSportsDB, Trending / Top rated and details from TMDB (with the key the build is given in `TMDB_API_KEY`; the
  repository secret of the same name on GitHub Actions). Not on a TV: downloads, ffmpeg conversion and OpenSubtitles.
- **polyfills.js**, **legacy.css**, **../legacy-css.js** – what a 2019–2021 TV's browser (Chromium 63–76) lacks.
  `build.js` also turns every script and style sheet into what that browser runs.

For TVs from 2019 on (Tizen 5.0 and newer).

## Build

```bash
cd tizen
npm install
npm run build
```

The app's files are then in `tizen/build/www`. GitHub Actions builds them too, on every push to `test` and `main` that changes them
(Actions › Samsung TV › the run › Artifacts › `AG-Horizon-Tizen`).

## Install on your own TV

A Samsung TV only installs an app signed with a certificate made for that TV. This is free, and done once.

1. **On the PC:** install [Tizen Studio](https://developer.tizen.org/development/tizen-studio/download) and, in its
   Package Manager, the **TV Extensions** and **Samsung Certificate Extension**.
2. **On the TV:** open **Apps**, press **1 2 3 4 5** on the remote (on a remote without number keys: the on-screen number
   pad, or a USB keyboard), switch **Developer mode** on, and type the PC's IP
   address. Restart the TV (hold the power button until it turns off and on).
3. **Connect:** Tizen Studio › Tools › **Device Manager** › Remote Device Manager › **+** › the TV's IP address › Connect.
4. **Certificate:** Tools › **Certificate Manager** › **+** › Samsung › TV › make an author certificate and a
   distributor certificate (sign in with a Samsung account; the TV connected in step 3 is added to it).
5. **Package and install** (Tizen Studio's `tizen` command, in `tizen-studio/tools/ide/bin`):

   ```bash
   tizen package -t wgt -s <your certificate profile> -- tizen/build/www
   ```
   ```bash
   tizen install -n "tizen/build/www/AG Horizon.wgt" -t <the TV's name in Device Manager>
   ```

With VS Code instead of Tizen Studio: the **Tizen** extension, its **TV** SDK, a Samsung certificate profile made
in it, and the TV connected in its device list; then open `tizen/build/www` and use **Build Project** and
**Run Project**.

AG Horizon is then among the TV's apps. A new version is installed the same way (step 5), over the old one: what is
saved in the app (playlists, logins, settings) stays, as long as it is signed with the same certificate profile.
Uninstalling the app first, or signing with another certificate, starts it empty.
