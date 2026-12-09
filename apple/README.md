# AG Horizon for iPhone and iPad, in Swift

The iOS app written again in Swift: SwiftUI screens, VLC's player (VLCKit 4), and the app's server logic
(playlists, the TV guide, sync…) in Swift as well. It replaces the Tauri app in `ios/`, which stays the one to
install until this one does everything it does.

- `Package.swift`, `Sources/AGHorizonKit` – everything that isn't a screen: playlists (Xtream, M3U), movies and
  series, the TV guide, where you stopped, favorites and history per profile, sync. Tested with `swift test`
  (`Tests/`), on a Mac; GitHub Actions runs them (`.github/workflows/apple.yml`).
- `App/` – the app: SwiftUI screens and the player. The Xcode project is made from `project.yml` with XcodeGen
  (`brew install xcodegen`, then `xcodegen` in `App/`). VLC's player goes in `App/VLCKit/`: run
  `ios/scripts/vlckit.sh` and copy `ios/src-tauri/gen/apple/VLCKit` there. The player itself is the Tauri app's
  (`ios/src-tauri/gen/apple/Sources/ag-horizon-ios/Player.swift`), shared until this app replaces that one.
  It installs as its own app ("Horizon", `app.aghorizon.swift`) next to the Tauri app. The CI builds it as an
  unsigned .ipa (`AG-Horizon-swift-unsigned.ipa`), to install with Sideloadly.

## Kept the same as on the other devices

What the app stores and syncs means the same as in the web app (`public/js`), so sync works between this app and
the computers, TVs and the Tauri iOS app:

- item ids (`<playlist id>:<stream id>`, `m…` movies, `s…` series, `e…` episodes; M3U entries by `hashStr`),
- the playlist key sync uses (`x|server|user`, `u|link`, `f|file name`, SHA-256),
- the sync code, its keys (HKDF), the encryption (AES-256-GCM over gzip, `vault|device` as AAD) and the records.

`Tests/make-vectors.js` makes test data with the web app's own code; the Swift tests must give the same answers.
Logins are never synced; they stay in the iOS keychain.

## Stages

1. **The core** (this package): playlists, channels, movies, series and episodes; storage per profile; sync's
   code, keys, encryption and records.
2. **The app**: tabs (Dashboard, Live TV, Series, Movies, More), adding playlists, channel lists with categories
   and search, movies and series with details, the VLC player (docked, mini, full screen, Picture in Picture),
   where you stopped, favorites, history. Still to do here: the live relay the Tauri app's server gives
   (it keeps reading a live channel while the player is paused, so Picture in Picture survives a pause).
3. **The TV guide**: XMLTV and Xtream's short guide, now and next, the guide grid, catch-up.
4. **The dashboard**: continue watching, Trending and Top rated (TMDB), new episodes.
5. **Sync and profiles**: AG Horizon cloud and a synced folder (iCloud Drive).
6. **The rest**: football, reminders, downloads, subtitles, multi view, every setting.
7. **The switch**: this app is built and released instead of the Tauri one; `ios/` goes.
