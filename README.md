# Ballast for Mac

The macOS companion of [Ballast](../billing), the self-hosted invoicing app for independents. Not a copy of the web
app: the daily actions, done faster than anywhere else.

- **Menu-bar timer**: the running project and its elapsed time in the menu bar; start, stop and switch from the panel
  or from any app (⌃⌥T by default).
- **Quick entry** (⌃⌥Space): "1h30 review Ellie", "9-10h30 standup hybird", "yesterday 2h audit"; without a time, a
  timer starts. Read on the Mac, so it works offline.
- **Today and this week**, the **budget** of the running contract (Hybird 32 / 40 h, 9 days left) and what is **not
  invoiced** yet, per client.
- **A main window** in the spirit of Linear: Today (timer, day ribbon, numbers), Calendar, Sessions (search, filters,
  inspector), Projects, Insights (charts you can hover) and Inbox, each one keystroke away (⌘1–⌘6), with a command
  palette (⌘K, or ⌃⌥Space from any app) that records "1h30 review Acme" or starts, switches and opens anything.
- **Week calendar** (Timeit's): the week's sessions on Ballast's working day, 05:00 to 05:00. Drag on empty space to
  add a session, drag a session to move it, its bottom edge to resize it, click it to edit. Billed sessions stay put.
- **Sign in with Ballast**: type your server's address (or open a `ballast://connect?server=…` link), approve the Mac in
  the browser. OAuth 2.1 with PKCE against your own server; tokens in the Keychain.
- **Offline first**: a local SQLite mirror and an outbox of edits, replayed in order when the server answers again.
  Edits from other devices arrive through the change feed. Conflicts are settled per session (see
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)) and a replaced version can be restored in one click.
- **Suggestions from activity**, opt-in per source and processed on the Mac only: idle time while the timer runs,
  timers that run unusually long, calendar events and commits with no session. Only accepted suggestions reach the
  server. Never screenshots, keystrokes, window titles or browsing history.

In English and French. macOS 26 or later. Swift 6, SwiftUI and AppKit.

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
| `BALLAST_SNAPSHOT_DIR` | render the menu-bar panel, each place of the main window, the command palette and the session editor (light and dark) to PNG files there, then write `done`; the stored account is ignored |
| `BALLAST_SNAPSHOT_SIGNED_IN` | with `1`, the snapshots show the signed-in interface over the local mirror, without a server |

## Release

Tag-driven, as Timeit was: `vX.Y.Z` (stable), `vX.Y.Z-beta.N` or a nightly. `scripts/distribute.sh` builds a
universal Release, signs it with Developer ID and the hardened runtime, notarises and staples the app and the disk
image, and signs the update archive for Sparkle. `.github/workflows/distribution.yml` runs it in CI with the
`PROD` environment's secrets (same names as Timeit's) and drafts the GitHub release.

Still to decide before the first release: where the appcast lives (`BALLAST_FEED_URL`), and its publication step.
