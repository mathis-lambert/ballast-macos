# Ballast for Mac

[![CI](https://github.com/mathis-lambert/ballast-macos/actions/workflows/ci.yml/badge.svg)](https://github.com/mathis-lambert/ballast-macos/actions/workflows/ci.yml)
[![Release](https://github.com/mathis-lambert/ballast-macos/actions/workflows/release.yml/badge.svg)](https://github.com/mathis-lambert/ballast-macos/actions/workflows/release.yml)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138)

The macOS companion of [Ballast](../billing), the self-hosted invoicing app for independents. Not a copy of the web
app: the daily actions, done faster than anywhere else.

- **Menu-bar timer**: Ballast's mark in the menu bar; while a timer runs, the project's dot and the elapsed time
  (or the project too, or the dot alone: Settings › General). The panel holds the timer (start, rename, stop,
  switch), the last sessions to continue (⌘1–⌘4), the day so far and what waits for review. Nothing else: the rest is
  on the web.
- **A palette over every app** (⌃⌥Space), in the spirit of Raycast. Type a session and Return records it: "1h30
  review Ellie", "9-10h30 standup hybird", "yesterday 2h audit"; a project alone starts its timer. Or pick a line: the
  running timer, suggestions to review, sessions to continue, projects, commands. Return runs a line's first action,
  ⌘Return its second, ⌘K lists them all (⌘E edit, ⌘D duplicate, ⌘⌫ delete); sessions are edited in a form inside it.
  Read on the Mac, so it works offline.
- **Shortcuts you choose** (Settings › Shortcuts): the palette, start or stop (⌃⌥T), continue the last session, add a
  session, and one per project you pick, which starts it (switching from whatever runs) and stops it when pressed
  again. Shortcuts that act without a window confirm in a HUD at the bottom of the screen, with Undo where it applies.
- **Sign in to Ballast**: approve the Mac in the browser against the hosted service (`app.getballast.fr`), or "Use
  another server" for development (or a `ballast://connect?server=…` link). OAuth 2.1 with PKCE; tokens in the
  Keychain. When the workspace's plan ends it turns read-only: edits wait on the Mac and are sent once access is back.
- **Offline first**: a local SQLite mirror and an outbox of edits, replayed in order when the server answers again.
  Edits from other devices arrive through the change feed. Conflicts are settled per session (see
  [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)) and a replaced version can be restored in one click.
- **Activity that proposes timers and descriptions**, opt-in per source (app in front, window titles, browser tabs,
  work folders, commits, calendar, time away, Claude Code and Codex sessions), with folders and rules linked to a whole client or to one project:
  "Activity in Hybird since 14:05 — Start from 14:05", "Working 45 min without a timer", idle time while the timer runs, calendar events and commits with no session. When a timer
  stops, a description is proposed from what happened, continuing earlier sessions' wording, written on the Mac by
  Apple Intelligence or by your Ballast server (from a condensed summary, 4000 characters at most). Raw activity
  stays on the Mac 30 days at most; excluded apps and sites are never read; one click pauses everything. Never
  screenshots, keystrokes or screen recordings.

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
| `BALLAST_SNAPSHOT_DIR` | render the menu-bar panel, the palette (list, typed session, actions, session form), the HUD, the shortcut, activity and suggestion settings and the activity proposals (light and dark) to PNG files there, then write `done`; the stored account, global shortcuts and preferences are left alone |
| `BALLAST_SNAPSHOT_SIGNED_IN` | with `1`, the snapshots show the signed-in interface over the local mirror, without a server |

## Release

Three update channels through Sparkle, from one signed appcast; each copy picks its own in Settings › Updates
(Stable by default):

| Channel | Published by |
| --- | --- |
| Nightly | every merge into `main` (rolling pre-release `nightly`) |
| Beta | a tag `vX.Y.Z-beta` or `vX.Y.Z-beta.N` |
| Stable | a tag `vX.Y.Z` |

```sh
git tag -a v0.2.0 -m "Ballast for Mac 0.2.0" && git push origin v0.2.0
```

`.github/workflows/release.yml` builds a universal app, signs it with Developer ID, notarises and staples it, publishes
the DMG and the Sparkle archive in a GitHub release, then rebuilds and signs the appcast. The version comes from the
tag, the build number from the workflow's run number. The procedure, the one-time setup and every secret to create
are in [docs/RELEASING.md](docs/RELEASING.md).
