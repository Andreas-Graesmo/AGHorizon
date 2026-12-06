# AG Horizon on iPhone and iPad

An early iOS version of the app, for trying out. Like the Android TV app it runs the app's own Rust server
(`server-rs/`) inside the app and shows its page in the web view (`src-tauri/src/lib.rs`). Desktop builds don't use
anything in this folder.

Not on iOS (yet): compatibility mode (an iOS app can't run ffmpeg), downloads, folder sync, picture-in-picture
windows and the mirror window. Playback is what iOS's WebKit can play.

## What you need

- A Mac with Xcode (from the App Store), opened once so it installs its iOS parts
- [Rust](https://rustup.rs) and Node.js 18 or newer
- xcodegen: `brew install xcodegen`

No paid Apple developer account is needed for the simulator, or for your own iPhone with a free Apple ID (see below).

## Once

```bash
npm run setup          # in the repository's root: the player libraries into public/vendor
cd ios
npm install
npm run init           # makes the Xcode project in src-tauri/gen/apple
```

The API keys (TMDB, OpenSubtitles) are built in from the environment (`TMDB_API_KEY`, `OPENSUBTITLES_API_KEY`) or
from `secrets.json` in the repository's root, as for Android TV. Without them the app works, minus posters and cast
from TMDB and subtitle search.

## In the simulator

```bash
npm run dev            # pick an iPhone or iPad simulator
```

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

## Checked by CI

`.github/workflows/ios.yml` builds it for the simulator on every push to the `ios` branch, starts it on a simulated
iPhone and checks that the app's server answers with its page. The screenshot is the run's `ios-simulator-screenshot`
artifact.
