# Ballast for Mac

The macOS companion of [Ballast](../billing), the self-hosted invoicing app for independents. Not a copy of the web
app: the daily actions, done faster than anywhere else.

- **Menu-bar timer**: the running project and its elapsed time in the menu bar; start, stop and switch from the panel
  or from any app (⌃⌥T by default).
- **Quick entry** (⌃⌥Space): "1h30 review Ellie", "9-10h30 standup hybird", "yesterday 2h audit"; without a time, a
  timer starts. Read on the Mac, so it works offline.
- **Today and this week**, the **budget** of the running contract (Hybird 32 / 40 h, 9 days left) and what is **not
  invoiced** yet, per client.
- **Sign in with Ballast**: type your server's address (or open a `ballast://connect?server=…` link), approve the Mac in
  the browser. OAuth 2.1 with PKCE against your own server; tokens in the Keychain.
- **Offline first**: a local SQLite mirror and an outbox of edits, replayed in order when the server answers again.
  Edits from other devices arrive through the change feed. Conflicts are settled per session (see
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)) and a replaced version can be restored in one click.
- **Suggestions from activity**, opt-in per source and processed on the Mac only: idle time while the timer runs,
  timers that run unusually long, calendar events and commits with no session. Only accepted suggestions reach the
  server. Never screenshots, keystrokes, window titles or browsing history.

macOS 26 or later. Swift 6, SwiftUI and AppKit.

## Build and run

```sh
swift test --package-path Packages/BallastCore     # domain, sync and OAuth tests
bash scripts/build.sh                              # xcodebuild, Debug → artifacts/Ballast.app
open artifacts/Ballast.app
```

Or open `Ballast.xcodeproj` in Xcode and run the `Ballast` scheme.

Debug builds read a few environment variables, for testing against a local server without touching your real data:

| Variable | Effect |
| --- | --- |
| `BALLAST_DATABASE` | path of the SQLite mirror (default `~/Library/Application Support/Ballast/ballast.sqlite`) |
| `BALLAST_TOKEN_FILE` | keep tokens in this file (mode 600) instead of the Keychain: ad-hoc signed builds change identity on every build, and the Keychain asks again each time |
| `BALLAST_AUTH_URL_FILE` | write the authorization URL there instead of opening the browser |
| `BALLAST_SNAPSHOT_DIR` | render the menu-bar panel (light and dark) to PNG files there every few seconds |

## Release

Tag-driven, as Timeit was: `vX.Y.Z` (stable), `vX.Y.Z-beta.N` or a nightly. `scripts/distribute.sh` builds a
universal Release, signs it with Developer ID and the hardened runtime, notarises and staples the app and the disk
image, and signs the update archive for Sparkle. `.github/workflows/distribution.yml` runs it in CI with the
`PROD` environment's secrets (same names as Timeit's) and drafts the GitHub release.

Still to decide before the first release: where the appcast lives (`BALLAST_FEED_URL`), and its publication step.
