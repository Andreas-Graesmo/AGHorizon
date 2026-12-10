# AG Horizon on iPhone and iPad

An early iOS version of the app, for trying out. Like the Android TV app it runs the app's own Rust server
(`server-rs/`) inside the app and shows its page in the web view (`src-tauri/src/lib.rs`). Desktop builds don't use
anything in this folder.

Not on iOS (yet): compatibility mode (an iOS app can't run ffmpeg), downloads, folder sync, picture-in-picture
windows and the mirror window.

Films and episodes play in the app's own player, VLC's ([VLCKit 4](https://code.videolan.org/videolan/VLCKit),
LGPL 2.1; VideoLAN still calls version 4 unstable), in the page's player box, full screen and in Picture in Picture
(`src-tauri/gen/apple/Sources/ag-horizon-ios/Player.swift`, and `mobile.js` on the page's side). It plays mkv files,
DTS and Dolby TrueHD sound, and the subtitles inside the file. Live channels play in the page, with what iOS's WebKit
can play. Settings › Playback can send films to the page's player too.

## What you need

- A Mac with Xcode (from the App Store), opened once so it installs its iOS parts
- [Rust](https://rustup.rs) and Node.js 18 or newer ([nodejs.org](https://nodejs.org))

No Homebrew: the Xcode project is in the repository (`src-tauri/gen/apple`). On an Intel Mac the simulator runs the
Intel build of the app; a real iPhone gets the ARM build either way.

No paid Apple developer account is needed for the simulator, or for your own iPhone with a free Apple ID (see below).

## Once

```bash
npm run setup          # in the repository's root: the player libraries into public/vendor
cd ios
npm install
bash scripts/vlckit.sh # VLC's player for iOS, from VideoLAN, into src-tauri/gen/apple/VLCKit
```

(`npm run init` makes the Xcode project again, if you ever delete `src-tauri/gen/apple`. That one needs Homebrew:
Tauri installs xcodegen, libimobiledevice and CocoaPods with it. CI does it for you: see the bottom.)

The API keys (TMDB, OpenSubtitles) are built in from `secrets.json` in the repository's root, as for Android TV:
`{ "tmdbApiKey": "…", "opensubtitlesApiKey": "…" }` (git leaves it out). Not from the environment: Xcode doesn't pass
`TMDB_API_KEY` and `OPENSUBTITLES_API_KEY` on to the Rust build. Without them the app works, minus posters and cast
from TMDB and subtitle search.

## In the simulator

```bash
xcrun simctl list devices available     # the simulators this Xcode has
npm run dev -- "iPhone 15"              # one of them, by name
```

Without a name `npm run dev` picks a connected iPhone before any simulator.

## Which Xcode

A real iPhone needs an Xcode that knows its iOS version: an iPhone on iOS 26 needs Xcode 26 (macOS 15.6 or newer).
The simulator works with Xcode 15 and newer.

## On your own iPhone, with a free Apple ID

1. Xcode › Settings › Accounts: add your Apple ID. It gets a *Personal Team*.
2. On the iPhone: Settings › Privacy & Security › **Developer Mode** on (the phone restarts). Connect it with a cable
   and trust the Mac.
3. `npm run open` builds the app and opens the project in Xcode. Under the app's target (its name ends in `_iOS`) ›
   Signing & Capabilities, choose your Personal Team, pick your iPhone at the top and press Run. Keep the terminal
   running: Xcode builds the Rust part through it.
   Instead of choosing the team in Xcode each time, you can set it once:
   `export APPLE_DEVELOPMENT_TEAM=<your team ID>` (Xcode shows it, or `npx tauri info` lists it).
4. The first time: on the iPhone, Settings › General › VPN & Device Management › trust your Apple ID.

With a free Apple ID the app stops opening after 7 days; build it again to get 7 more. At most 3 such apps at a time.
TestFlight (sharing it with others) needs the paid program.

## On your iPhone without building it: Sideloadly

CI builds an unsigned `.ipa` for real iPhones and iPads on every push to the `ios` branch. [Sideloadly](https://sideloadly.io)
(Mac and Windows, free) signs it with your own Apple ID and installs it. No Xcode, and any iOS version.

1. GitHub › Actions › **iOS** › the latest green run › Artifacts: download `AG-Horizon-<version>-ios-unsigned.ipa`
   (GitHub gives it as a .zip: unzip it to get the .ipa).
2. On the iPhone: Settings › Privacy & Security › **Developer Mode** on (the phone restarts). Connect it with a cable
   and trust the computer.
3. In Sideloadly: choose the iPhone, drag the .ipa in, type your Apple ID and press Start. Sideloadly sends your
   Apple ID to Apple to make the signing certificate; a separate Apple ID for this is a good idea.
4. The first time: on the iPhone, Settings › General › VPN & Device Management › trust your Apple ID.

The same limits as above: it stops opening after 7 days (install it again, or let Sideloadly refresh it), at most 3
such apps at a time. Your playlists and settings stay when you install a newer build over it.

## Checked by CI

`.github/workflows/ios.yml` builds it for the simulator on every push to the `ios` branch, starts it on a simulated
iPhone and checks that the app's server answers with its page. The screenshot is the run's `ios-simulator-screenshot`
artifact; the `.ipa` for Sideloadly is the other one. If `src-tauri/gen/apple` is missing, it makes the Xcode project and prints it in the log, to add to the
repository.
