# AG Horizon for iPhone and iPad, in Swift

The iOS app written again in Swift: SwiftUI screens, VLC's player (VLCKit 4), and the app's server logic
(playlists, the TV guide, sync…) in Swift as well. It replaced the Tauri app that was in `ios/`.

- `Package.swift`, `Sources/AGHorizonKit` – everything that isn't a screen: playlists (Xtream, M3U), movies and
  series, the TV guide, where you stopped, favorites and history per profile, sync. Tested with `swift test`
  (`Tests/`), on a Mac; GitHub Actions runs them (`.github/workflows/apple.yml`).
- `App/` – the app: SwiftUI screens and the player. The Xcode project is made from `project.yml` with XcodeGen
  (`brew install xcodegen`, then `xcodegen` in `App/`). VLC's player goes in `App/VLCKit/`: run
  `scripts/vlckit.sh`. The player's screen and controls are `App/Sources/Player.swift`. It installs as
  "AG Horizon" (`app.aghorizon.swift`, the id it had beside the Tauri app, kept so an update keeps your playlists and
  settings). The CI builds it as an unsigned .ipa (`AG-Horizon-swift-unsigned.ipa`), to install with Sideloadly.
- The look is the web app's on a phone (`public/style.css`): its colours (Midnight, coral) and DM Sans
  (`App/Fonts`, one file per weight, made from `public/fonts`), the top bar, the tab bar with its More sheet, the
  cards and pages (`App/Sources/Theme.swift`). The CI starts the app on a simulated iPhone with a made-up playlist
  (`App/Demo/make_demo.py`) and takes a picture of each screen.

## Kept the same as on the other devices

What the app stores and syncs means the same as in the web app (`public/js`), so sync works between this app and
the computers and TVs:

- item ids (`<playlist id>:<stream id>`, `m…` movies, `s…` series, `e…` episodes; M3U entries by `hashStr`),
- the playlist key sync uses (`x|server|user`, `u|link`, `f|file name`, SHA-256),
- the sync code, its keys (HKDF), the encryption (AES-256-GCM over gzip, `vault|device` as AAD) and the records.

`Tests/make-vectors.js` makes test data with the web app's own code; the Swift tests must give the same answers.
Logins are never synced; they stay in the iOS keychain.

## Stages

1. **The core** (this package): playlists, channels, movies, series and episodes; storage per profile; sync's
   code, keys, encryption and records. Done.
2. **The app**: tabs (Home, Live TV, Movies, Series, More), adding playlists, channel lists with categories and
   search, movies and series with details, the VLC player (docked, mini, full screen, Picture in Picture), where you
   stopped, favorites, history, and the live relay (`LiveRelay.swift`: it keeps reading a live channel while the
   player is paused, as the desktop app's server does, so Picture in Picture survives a pause). Done.
3. **The TV guide**: XMLTV and Xtream's short guide, now and next, the guide grid, catch-up. Done.
4. **The dashboard**: continue watching, Trending and Top rated (TMDB, with the app's key from the repository
   secret `TMDB_API_KEY`), new episodes, cast photos. Done.
5. **Sync and profiles**: AG Horizon cloud and a synced folder (iCloud Drive). Done.
6. **The rest**: football (`Football.swift`, the web app's teams and matching; fixtures from TheSportsDB),
   reminders (notifications on the phone), downloads (in the background, also in the Files app), subtitles
   (the video's own, and OpenSubtitles with the key from `OPENSUBTITLES_API_KEY`), multi view, languages, hidden
   categories, the decoder. Done; to be tried on a phone.
7. **The switch**: this app is built instead of the Tauri one; `ios/` is gone. Done.

The API keys reach the app through `Info.plist` (`AGHTMDBKey`, `AGHOpenSubtitlesKey`): the CI gives them to
`xcodebuild`, and without them the pages that need them say they aren't available in this build.
