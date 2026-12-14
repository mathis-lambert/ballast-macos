# AGENTS.md

Ballast for Mac is the macOS companion of the Ballast server (separate repository, `../billing`). Swift 6, SwiftUI and
AppKit, macOS 26+. README.md is for humans; this file is for working in the repo.

## Commands

```sh
swift test --package-path Packages/BallastCore
swift format --in-place --recursive Ballast Packages/BallastCore/Sources Packages/BallastCore/Tests
swift format lint --recursive Ballast Packages/BallastCore/Sources Packages/BallastCore/Tests
bash scripts/build.sh                     # xcodebuild → artifacts/Ballast.app
python3 scripts/check-strings.py          # after a build: UI strings without French
actionlint && shellcheck scripts/*.sh     # after touching workflows or scripts
```

Before finishing: format, lint, core tests, build the app and check the strings. For UI changes, run the app with
`BALLAST_SNAPSHOT_DIR` and look at the light and dark renders; add `-AppleLanguages '(fr)'` for French. Never capture
the screen.

## Layout

- `Packages/BallastCore` (Swift package, GRDB): models of the REST API, `OAuth` (discovery, registration, PKCE,
  tokens, `AuthSession` that serialises refreshes), `BallastAPI`, `LocalStore` (SQLite mirror, outbox, replaced
  versions, suggestions, observed log), `SyncEngine`, `QuickEntry`, `WorkingDay`, `Detect`. No
  SwiftUI or AppKit.
- `Ballast/` (the app target, a synchronised folder in `Ballast.xcodeproj`): `AppModel` (main actor, `@Observable`)
  owns sign-in, the sync loop and every action; views call it and never write to the store. `ActivityCenter` owns
  the suggestion sources. `Hotkeys` owns the global shortcuts (fixed ones and one per chosen project). There is no
  main window on purpose: the web app has the pages. `MenuBar/` is the menu-bar item, the panel and sign-in.
  `Palette/` is the floating palette (`PaletteController` holds its state, lines, actions and keys) and the HUD.
  `Editor/` is the session form shown inside the palette. `Design/` is the design system (see DESIGN.md), `Kit.swift`
  the pieces the panel and the palette share. `Localizable.xcstrings` holds the French;
  `InfoPlist.xcstrings` the privacy prompt's.
- `Config/`: Info.plist and entitlements (outside the synchronised folder on purpose).
- Releases: `.github/workflows/release.yml`, `scripts/distribute.sh`, `scripts/appcast.py`; see docs/RELEASING.md.

## Rules

- The server is the source of truth and the API is the boundary. Never change `../billing` from here: list what the
  API lacks instead.
- Every edit goes through `LocalStore`, which changes the mirror and queues the operation in one transaction. The
  outbox is replayed in order; each operation carries the session's UUID and the version it was based on.
- Conflict rules live in `SyncEngine.resolve` only (docs/ARCHITECTURE.md). Don't add merges elsewhere.
- Durations derive from persisted instants. A UI timer is never the source of elapsed time.
- The working day runs 05:00 to 05:00 in the business time zone (`WorkingDay`), like the server.
- Money is a decimal string on the wire and `Decimal` in Swift, never `Double`.
- Suggestions: each source is opt-in on its own; everything stays on the Mac; only accepted suggestions become
  sessions. Never screenshots, keystrokes, window titles or browsing history. Every read of a source is logged in
  the observed list (Settings), which can be cleared.
- Tokens only in the Keychain (`KeychainTokens`); the file store exists in Debug builds for automated runs. Never log
  tokens, codes or URLs that carry them.
- Follow DESIGN.md: native frame, Timeit's components inside, Liquid Glass only through `glass(radius:)`, no
  looping animations, `TimelineView` only for the running timer.
- UI copy is English through `String(localized:)` and SwiftUI literals, with every key in French in
  `Ballast/Localizable.xcstrings` (counts as plural variations; Ballast's web vocabulary: minuteur, session, à
  facturer). Code, comments, commits and docs are English.

## Commits

Conventional Commits (`feat(sync): …`), imperative, lowercase, ≤ 72 characters, no AI co-author lines. Scopes:
`app`, `core`, `sync`, `auth`, `activity`, `design`, `build`, `ci`, `docs`.
