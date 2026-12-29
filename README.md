# AG Horizon

An IPTV player for Windows, macOS, Linux, **Android TV**, **iPhone and iPad**, and **Samsung TVs**.

- **Dashboard** with a slideshow, *Trending this week* (TMDB, matched to your playlists), your favorites, *Continue watching* (with the next episode of what you watch, and new episodes of the series you follow, which you can follow or unfollow from a card’s menu), and what you watched last first (Auto sort)
- **Top rated**: TMDB's best rated movies and series that are in your playlists, by genre
- **Live TV** with channel numbers, search and the programme in the player; a full TV guide that also finds programmes
- **Catch-up** on channels with an archive (Xtream): watch what was on earlier, or the programme on now from its start
- **Reminders** for programmes and matches, with a button to the channel when they start
- **Movies and series** with posters, cast, seasons, Resume, and a **Next episode** button in the credits
- **Football** – your teams' matches from the TV guide and channel names, checked against the real fixtures (see below)
- **Several playlists** – Xtream Codes (server + login, or a `get.php?…` link) and M3U / M3U8 by URL or file
- **Multi view**, **Mirror picture** onto another monitor or TV, and a mini player that keeps playing while you browse
- **Cast to a TV**: Chromecast and Google TV from the computer and the iPhone or iPad, AirPlay from the Mac and the iPhone or iPad
- **Audio language and subtitles** with a preferred language, remembered for each series, movie or channel
- **Compatibility mode** – HEVC video and DTS / AC-3 audio converted on the fly with ffmpeg
- **Profiles** – everyone in the house with their own history, favorites and dashboard
- **Sync** of profiles, history, where you stopped and favorites, end-to-end encrypted
- Global search, command palette (**Ctrl K**), light / dark theme, 24- or 12-hour clock; press **?** for keyboard shortcuts

## Download

**[Download the latest version](https://github.com/Andreas-Graesmo/AGHorizon/releases/latest)** · [all releases](https://github.com/Andreas-Graesmo/AGHorizon/releases)

| System | File |
|---|---|
| Windows | `AG-Horizon-Setup-<version>.exe` |
| macOS (Apple silicon and Intel) | `AG-Horizon-<version>-universal.dmg` |
| Linux | `AG-Horizon-<version>.AppImage` |
| Android TV | `AG-Horizon-TV-<version>.apk` |
| iPhone and iPad | `AG-Horizon-iOS-<version>-unsigned.ipa` |
| Samsung TV | not a download: put on your own TV, see the [Samsung TV guide](https://andreas-graesmo.github.io/AGHorizon/samsung.html) |

On computers and Android TV the app then updates itself (**Settings › About & updates**). On an iPhone or a Samsung TV
you install a new version the same way as the first; your playlists and settings are kept.

- **Windows:** the installer isn't signed. If SmartScreen stops it, click **More info › Run anyway**.
- **macOS:** the app isn't signed. Move it to **Applications**, open it, then click **Open Anyway** in **System Settings › Privacy & Security** (on macOS 14 and earlier: right-click › **Open**).
- **Linux:** `chmod +x AG-Horizon-*.AppImage`, then run it. On a newer Ubuntu you may need `libfuse2` (`libfuse2t64` on 24.04+).
- **Android TV**, **iPhone and iPad**, **Samsung TV:** see below.

Building from source and publishing releases: [RELEASING.md](RELEASING.md).

## Android TV

The same app on Android TV and Google TV (Android 7 or newer), steered with the remote.

**Installing.** Get `AG-Horizon-TV-<version>.apk` from the [releases page](https://github.com/Andreas-Graesmo/AGHorizon/releases/latest) and install it with the *Downloader* app, *Send files to TV* from a phone, or `adb install`. After that the app tells you about updates and installs them when you leave it. Your playlists, favorites and history are kept.

**Playback** uses the TV's own player (ExoPlayer) with its hardware decoders, so HEVC and 4K play where the TV can; sound the TV can't decode (AC-3, E-AC-3, DTS) is decoded by the app.

**If pages look wrong**, update *Android System WebView* in the TV's app store (version 111 or newer is needed).

## iPhone and iPad

Its own app, written in Swift for iOS 16 or newer, with VLC's player (so MKV, HEVC, AC-3 and DTS play), the same
playlists, guide, library, football and sync as the others. It isn't in the App Store: you install the file yourself
with [Sideloadly](https://sideloadly.io) (Windows or Mac) and your Apple ID.

1. Get `AG-Horizon-iOS-<version>-unsigned.ipa` from the [releases page](https://github.com/Andreas-Graesmo/AGHorizon/releases/latest).
2. Connect the iPhone or iPad to the computer with a cable, open Sideloadly, drop the `.ipa` on it, enter your Apple ID
   and click **Start**. Sideloadly signs the app with your Apple ID and installs it.
3. On the iPhone: **Settings › General › VPN & Device Management**, tap your Apple ID and **Trust** it. On iOS 16 and
   newer, also turn on **Settings › Privacy & Security › Developer Mode** (the phone restarts).

With a free Apple ID an installed app runs for 7 days; Sideloadly can renew it before then (or install it again). A
new version installs the same way, over the old one: your playlists and settings stay. Logins are kept in the iOS
keychain.

## Samsung TV

The same app on Samsung TVs from 2019 on (Tizen 5.0 and newer; tried on a 2021 model), steered with the remote and
playing in the TV's own player. It isn't in Samsung's store, and a Samsung TV only installs apps signed with a
certificate made for that TV, so you build it into your own TV once with Samsung's free tools:

1. **On the TV:** open **Apps** and type **1 2 3 4 5** (on a remote without number keys: the on-screen number pad, or a
   USB keyboard), switch **Developer mode** on and enter your computer's IP address, then restart the TV.
2. **On the computer:** [VS Code](https://code.visualstudio.com) with Samsung's **Tizen** extension and its TV
   SDK. Connect it to the TV's IP address and make a **Samsung certificate profile** (you sign in with a Samsung
   account; the connected TV is added to the certificate).
3. **The app:** the latest build from GitHub Actions (**Samsung TV** › the newest run › Artifacts › `AG-Horizon-Tizen`,
   unzipped; you need to be signed in to GitHub), or build it yourself (`cd tizen && npm ci && npm run build`).
4. Open the folder in VS Code and choose **Build Project**, then **Run Project**: it is signed and installed on the
   TV, and AG Horizon is then among the TV's apps.

A new version installs the same way, signed with the same certificate profile: your playlists and settings stay.
**[The full guide, step by step](https://andreas-graesmo.github.io/AGHorizon/samsung.html)**, with what to do when something goes wrong. How the app is built: [tizen/README.md](tizen/README.md).

## Football

- **Your teams** from England, Norway, Spain, Italy, Germany, France and the national teams, found by every name they go by (Man Utd, MUFC, "MUN v LIV"…).
- **On now, coming up, and replays** from your TV guide and channel names. One match on several channels is one row with a button per channel.
- **Checked against the real fixtures** from [TheSportsDB](https://www.thesportsdb.com): a match at its real kick-off gets a ✓ and its competition; replays, highlights and shows are kept apart and tagged.
- **Schedule** of a league or of your teams for the next 7 days, with the channels showing each match.
- **Live football on the dashboard** while your team plays (Settings › Dashboard).

## Sync

**Settings › Sync** keeps Recently viewed, where you stopped and favorites the same on all your devices. Create a sync code on one, enter it on the others. Everything is encrypted with a key made from the code (AES-256-GCM) before it's stored, in a synced folder (Dropbox, iCloud Drive, OneDrive…) or in AG Horizon cloud. Playlists and logins are never synced.

## Compatibility mode

The desktop player is the system's web view (WebView2 / WebKit), which can't decode every format. When a stream fails or has no picture or sound, AG Horizon converts it with ffmpeg to H.264 + AAC (HEVC is re-encoded, capped at 1080p). Set it to *Always* or *Off* in Settings › Playback.

The app **bundles ffmpeg** under the [GPL v3](https://www.gnu.org/licenses/gpl-3.0.html) (this matters only if you redistribute installers):

- **Windows and Linux:** ffmpeg 8.1, the GPL builds by [BtbN/FFmpeg-Builds](https://github.com/BtbN/FFmpeg-Builds) (autobuild 2026-10-31), checked by SHA-256 at build time. Source: [this release](https://github.com/Andreas-Graesmo/AGHorizon/releases/tag/ffmpeg-n8.1.3-27-g8dca1586f4-btbn-2026-10-31-source). The AppImage also bundles GPL / LGPL libraries from Ubuntu; each release lists them with links to their source in `AG-Horizon-<version>-AppImage-sources.txt`.
- **macOS:** ffmpeg 8.1 from the same commit, built by `scripts/ffmpeg-macos.sh`. Source: [this release](https://github.com/Andreas-Graesmo/AGHorizon/releases/tag/ffmpeg-n8.1.3-27-g8dca1586f4-macos-universal-3).
- **Before 3.1** (the 2.x Electron app) other builds were shipped; their sources, as far as they can be found, are in [this release](https://github.com/Andreas-Graesmo/AGHorizon/releases/tag/ffmpeg-legacy-ffmpeg-static-b6.1.1-source).

## How it works

The app (Tauri on desktop, a WebView on Android TV) shows pages served by a small Rust server inside the app (`server-rs/`) on `127.0.0.1`. The server fetches playlists, parses the XMLTV guide, relays streams and runs ffmpeg, since providers don't allow direct calls from a web page. It only accepts requests from the app itself.

```
src-tauri/     the desktop app (Tauri)
server-rs/     the server inside the apps (Rust; server-rs/jni for Android)
android/       the Android TV app: WebView and ExoPlayer
apple/         iPhone and iPad: the Swift app (SwiftUI and VLC's player; apple/README.md)
public/        the pages: index.html, style.css and js/ (player, workspace, ui, football, tv, sync…)
test/, e2e/    tests
scripts/       build and release helpers
```

## Notes

- Playlist logins are stored in plain text in the app's local storage.
- The app uses port 47831 so your data persists; set `TUNER_PORT` if another program uses it.
- Most providers allow only 1–2 streams at once.

## Credits

Navigation icons from [Font Awesome Free](https://fontawesome.com) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)). Cast photos, trending and top rated titles from [TMDB](https://www.themoviedb.org): this product uses the TMDB API but is not endorsed or certified by TMDB. Fixtures from [TheSportsDB](https://www.thesportsdb.com). The Android TV app plays with [AndroidX Media3 / ExoPlayer](https://github.com/androidx/media), with the [Jellyfin ffmpeg decoder](https://github.com/jellyfin/jellyfin-media3-ffmpeg-decoder) (GPL).
