# Ballast for Mac design system

## Direction

Timeit's design system, carried over to Ballast for Mac: a menu-bar companion for independents, used many times a day. Adjectives: precise, calm, fast. The frame is macOS itself (the menu bar, Settings, menus) so the app feels at home next to the system; the content is a small custom component kit in the spirit of [shadcn/ui](https://ui.shadcn.com): crisp borders, a neutral ink primary, quiet states, one radius family.

Since December 2026 the app also takes after [Linear](https://linear.app) and [Raycast](https://raycast.com):
one place per job in a main window, everything reachable from the keyboard and a command palette, dense calm
lists with actions that appear under the pointer, numbers that roll when they change, and an Undo for anything
destructive.

Sources: Apple's [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) (sidebars, toolbars, color), Gruber's ["Mac-assed Mac apps"](https://daringfireball.net/2020/11/sketch_mac_app_mac_apps) (conventions, familiarity, craft), and Evil Martians' [macOS look](https://evilmartians.com/chronicles/how-to-make-absolutely-any-app-look-like-a-macos-app) (hover and selection rules). Raycast inspires the command palette; Linear the sidebar, the lists and the inspector.

## Rules

1. **Native frame, custom content.** `NavigationSplitView` with a `.sidebar` list, the window toolbar, menus and the Settings form stay native. Inside the content, every control comes from `Components.swift`, never a one-off style.
2. **The menu bar is the frame.** The panel is a `MenuBarExtra` window; Settings is the native Settings scene with grouped forms. No page titles or marketing headlines in the content.
3. **One accent, the native way.** `AccentColor` in the asset catalog (Ballast's brand blue, #2C55D6 / #6B8CFF), declared with `NSAccentColorName`, so sidebar icons, selection, focus rings and prominent buttons share it, and a user who picks another system accent sees theirs. In code, `Theme.accent` is `Color.accentColor`; never a hard-coded brand color.
4. **System text styles.** The running timer on Today and the inspector's duration are the only fixed sizes
   (40 and 34 pt, monospaced digits). `.title` for metric values, `.headline` for card titles, `.body`, `.subheadline` for secondary lines, `.caption` for axes and the calendar. No fixed point sizes, no rounded design, no uppercase tracked labels. Durations and amounts use monospaced digits.
5. **Buttons are buttons.** One `primary` (ink) per context, `outline` or `secondary` beside it, `ghost` and `IconButton` for row actions, `destructiveGhost` for Delete in a dialog. No round floating action buttons, no colored text links.
6. **Tables are calm.** A header with a rule, rows with a rule between them, a faint fill under the pointer, the running row washed with its project color; double-click edits, the context menu holds the rest.

## Components (Components.swift)

| Piece | After shadcn | Here |
| --- | --- | --- |
| Button | variants default, secondary, outline, ghost, destructive | `BallastButtonStyle(kind:large:)`, 30 / 34 pt high, radius 7, hover and press overlays, 45 % when disabled |
| Input | 1 px border, shadow-xs, 3 px focus ring | `ballastField()` and `inputFrame()`: surface, `Control.border`, accent border and ring while focused |
| Combobox | popover with a search field and a command list | `Combobox` (`Combobox.swift`): ↑↓, Return, Escape, sections, a check on the current value, optional "Create “…”"; used by `ProjectPicker` and the Switch menu |
| Tabs | muted track, raised active tab | `SegmentedControl`, the raised tab slides with the shell spring |
| Switch | label and description beside a switch | `SwitchRow` |
| Badge | small rounded label | `Badge` for "Offline · 3 waiting", "Signed out", counts |
| Card | border, rounded-xl, faint shadow | `card()`: `Control.surface`, radius 12, `Control.border`, shadow at 4 % |
| Table | header rule, row rules, muted hover | `ColumnHeader`, `ListRow`, `ShareBar` |
| Kbd | muted key | `KeyCap`, with an on-ink variant inside the primary button |
| Empty | icon tile, title, description, action | `EmptyState` |

Tokens live in `Control`: `border` (#E4E4E7 / #3A3A3F), `muted`, `surface`, `ink` and `onInk`, `hover`, `pressed`.

## Color

System backgrounds and labels for the frame; `Control` tokens for the content. The primary button is ink, not accent. The accent marks selection, focus, the running timer and today. Project colours are Ballast's twelve (`ProjectTint`, each with a dark sibling) and appear as small dots, chart segments and calendar fills, always next to the project name.

Main-window pieces live in `Kit.swift`: `PageHeader`, `Panel` (titled card), `StatTile` (rolling value),
`DayRibbon` (a working day as a strip), `LiveClock`, `SessionRow` and `SessionMenu`, `HoverActions`, `Toast`,
`EmptyState`. `Theme.canvas` is the page behind cards.

## Layout

**Menu-bar panel (340 pt)**: header (mark, sync badge, palette, main window, Settings) · the hero timer (idle:
description, project, Start, the last projects as Resume chips; running: project, title editable in place, elapsed
time, Stop, Switch to…) · today as a ribbon and its last three sessions · "N to review" when the inbox has anything ·
Open Ballast ⌘O, Week calendar ⌘2, Command palette, Quit. Nothing else: the rest has its place in the main window.

**Main window**: a native sidebar (search trigger ⌘K, the six places, recent projects with Start on hover; the live
timer and the sync line at its foot) and one page per place, each reachable with ⌘1–⌘6:

| Place | What it holds |
| --- | --- |
| Today | the hero timer, the day ribbon, four stat tiles, today's sessions, the contract's ring and the week by project |
| Calendar | Timeit's week calendar on the working day: draw, move, resize, click to edit |
| Sessions | 100 days grouped by working day; search, project and state filters, ↑↓, Return edits, Space continues, ⌫ deletes; an inspector edits the selected session in place (⌘S, Escape reverts) |
| Projects | cards by client: this week, eight weeks of bars, rate, Start on hover; the client's contract and what is left to bill |
| Insights | week / month / 90 days: totals, hours per day by project (hover a day), share by client (hover a slice), the hours of the week you work |
| Inbox | suggestions and replaced versions, one card per decision |

The session editor is a sheet over any page (⌘N). Deleting shows a toast with Undo (⌘Z) for five seconds.

**Command palette**: over the main window with ⌘K, and floating over every app with ⌃⌥Space (glass `panel`, light
ring). Typing a session ("1h30 review Acme") puts "Record" first; otherwise it searches actions, projects to start,
recent sessions and places. ↑↓, Return, Escape.

## Glass, motion and performance

As in Timeit: glass only for the running timer (`liveLens`) and the floating quick-entry panel; no looping
animation; `TimelineView` only for the running timer (`LiveClock`). Motion is the shell spring for layout and
`Motion.quick` for hover; values roll with `.numericText()`; Reduce Motion is honoured through `shellAnimation`. The menu-bar label ticks every few seconds from the model, in
minutes.
