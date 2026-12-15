# AGENTS.md

Ballast for Mac is the macOS companion of the Ballast server (separate repository, `../billing`). Swift 6, SwiftUI and
AppKit, macOS 26+. README.md is for humans; this file is for working in the repo.

## Commands

```sh
swift test --package-path Packages/BallastCore
swift test --package-path Packages/BallastActivity
swift format --in-place --recursive Ballast Packages/*/Sources Packages/*/Tests Packages/*/Package.swift
swift format lint --strict --recursive Ballast Packages/*/Sources Packages/*/Tests Packages/*/Package.swift
bash scripts/build.sh                     # xcodebuild → artifacts/Ballast.app (`release`: universal)
python3 scripts/check-strings.py          # after a build: UI strings without French
actionlint && shellcheck scripts/*.sh     # after touching workflows or scripts
```

Before finishing: format, lint, both packages' tests, build the app and check the strings. For UI changes, run the
app with `BALLAST_SNAPSHOT_DIR` and look at the light and dark renders; add `-AppleLanguages '(fr)'` for French.
Never capture the screen.

## Layout

- `Packages/BallastCore` (Swift package, GRDB): models of the REST API, `OAuth` (discovery, registration, PKCE,
  tokens, `AuthSession` that serialises refreshes), `BallastAPI` (with the activity endpoints: connectors, connector
  events, describe), `LocalStore` (SQLite mirror, outbox, replaced versions), `SyncEngine`, `QuickEntry`,
  `WorkingDay`. No SwiftUI or AppKit.
- `Packages/BallastActivity` (Swift package): activity tracking, one target per concern.
  - `ActivityKit`, the core, pure and tested: `ActivityEvent`, the `ActivitySource` protocol and `SourceRegistry`,
    `Attribution` (work folders, rules), `Exclusions`, `ActivityEngine` (work spans, start proposals, the
    untracked reminder, idle, long timers), `Review` (calendar and commits without a session), `Timeline`
    (condensation), `WorkThread` (linking sessions), `Summarizers` (choice and fallback) and `SummaryPrompt`. It
    knows no source.
  - One target per source (`AppFocusSource`, `WindowTitleSource`, `BrowserSource` with one line per browser,
    `WorkFolderSource`, `GitSource`, `CalendarSource`, `IdleSource`, `AgentSessionSource`), sharing
    `SourceSupport` (alarms, the focused window, `.git` reading off the main actor; sources wake on events, not
    polling). A new source is a new target and one line in `Ballast/Activity/ActivitySources.swift`.
  - `ActivityStore` (raw events, suggestions, observed log: it owns those tables, with its own migrations on
    `LocalStore`'s database), `Permissions` (status, request, which apply, System Settings pane per permission),
    `Summarization` (`OnDeviceSummarizer` with Foundation Models, `ServerSummarizer`).
- `Ballast/` (the app target, a synchronised folder in `Ballast.xcodeproj`): `AppModel` (main actor, `@Observable`)
  owns sign-in, the sync loop and every action; views call it and never write to the store. `ActivityCenter` wires
  activity: runs the sources the user turned on, feeds the engine, surfaces its proposals (panel, palette,
  notifications through `Notifier`) and proposes a description when a timer stops; no rules of its own. `Hotkeys`
  owns the global shortcuts (fixed ones and one per chosen project). There is no main window on purpose: the web
  app has the pages. `MenuBar/` is the menu-bar item, the panel and sign-in.
  `Palette/` is the floating palette (`PaletteController` holds its state, lines, actions and keys) and the HUD.
  `Editor/` is the session form shown inside the palette. `Design/` is the design system (see DESIGN.md), `Kit.swift`
  the pieces the panel and the palette share. `Localizable.xcstrings` holds the French;
  `InfoPlist.xcstrings` the privacy prompts'.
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
- Activity: each source is opt-in on its own and asks for its permissions when turned on. Window titles and
  browser tabs (address without query or fragment) may be read, but raw events never leave the Mac: only a
  condensed timeline (≤ 4000 characters) goes to the server, and only when the server writes descriptions (the
  user's choice, or the default on a Mac without Apple Intelligence). Never screenshots, keystroke content or
  screen recording. Excluded apps and sites are never recorded; a pause stops every source; raw events are kept
  30 days at most; reads are summarised in the observed log (Settings), which can be cleared with the events.
  Only accepted suggestions and descriptions become edits, through `AppModel`.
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
