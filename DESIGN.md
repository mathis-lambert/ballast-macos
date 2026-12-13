# Ballast for Mac design system

## Direction

Timeit's design system, carried over to Ballast for Mac: a menu-bar companion for independents, used many times a day. Adjectives: precise, calm, fast. The frame is macOS itself (the menu bar, Settings, menus) so the app feels at home next to the system; the content is a small custom component kit in the spirit of [shadcn/ui](https://ui.shadcn.com): crisp borders, a neutral ink primary, quiet states, one radius family.

It takes after [Raycast](https://raycast.com): no window of its own (the web app has the pages), a menu-bar item and
a palette over every app, everything reachable from the keyboard, actions on every line, a HUD that confirms what a
shortcut did, and an Undo for anything destructive.

Sources: Apple's [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos) (sidebars, toolbars, color), Gruber's ["Mac-assed Mac apps"](https://daringfireball.net/2020/11/sketch_mac_app_mac_apps) (conventions, familiarity, craft), and Evil Martians' [macOS look](https://evilmartians.com/chronicles/how-to-make-absolutely-any-app-look-like-a-macos-app) (hover and selection rules). Raycast inspires the palette, its action panel and the HUD.

## Rules

1. **Native frame, custom content.** The menu-bar item, menus and the Settings form stay native. Inside the content, every control comes from `Components.swift`, never a one-off style.
2. **The menu bar is the frame.** The panel is a `MenuBarExtra` window; Settings is the native Settings scene with grouped forms. No page titles or marketing headlines in the content.
3. **One accent, the native way.** `AccentColor` in the asset catalog (Ballast's brand blue, #2C55D6 / #6B8CFF), declared with `NSAccentColorName`, so selection, focus rings and prominent buttons share it, and a user who picks another system accent sees theirs. In code, `Theme.accent` is `Color.accentColor`; never a hard-coded brand color.
4. **System text styles.** `.title2` for the running timer, `.headline` for card titles, `.body`, `.subheadline` for secondary lines, `.caption` for axes and the calendar. No fixed point sizes, no rounded design, no uppercase tracked labels. Durations and amounts use monospaced digits.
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

Tokens live in `Control`: `border` (#E4E4E7 / #3A3A3F), `muted`, `surface`, `ink` and `onInk`, `hover`, `pressed`.

## Color

System backgrounds and labels for the frame; `Control` tokens for the content. The primary button is ink, not accent. The accent marks selection, focus, the running timer and today. Project colours are Ballast's twelve (`ProjectTint`, each with a dark sibling) and appear as small dots, chart segments and calendar fills, always next to the project name.

Shared pieces live in `Kit.swift`: `LiveClock`, `SessionMenu`.

## Layout

**Menu-bar item**: the mark as a template image at rest (faded while offline). While a timer runs, as chosen in
Settings › General: the project's dot and the elapsed time (default), the project too, or the mark with the dot.

**Menu-bar panel (300 pt, on `Theme.panel`, so the wallpaper does not tint it)**: header (mark; on the right a dot
and "Synced …", "Offline" or "Signed out") · the timer card in a `Theme.well` (running: the elapsed time large and a
round Stop, the description editable in place, the project and a native Switch menu by client; idle: description,
project, a round play button) · today's and the week's totals on one line · Continue: the last three distinct
sessions, a click or ⌘1–⌘3 starts one again · "N to review" when anything waits · then menu items with their keys:
Search or record (the palette's shortcut), Open Ballast on the web ⌘O, Settings ⌘,, Quit ⌘Q. No more than that.

**Palette (680 × 452, glass `panel`, a hairline border, the window's own shadow)**: opens where the pointer is, top fifth of the screen; a click in
another app or Escape on an empty query closes it. A search field, sections (Record, Running, To review, Continue,
Start a timer, Commands), and a footer with the timer or today's total on the left and the highlighted line's first
action (↩) and Actions (⌘K) on the right. ⌘K opens the action panel above the footer, every action with its key.
Editing pushes the session form into the palette (back with Escape, save with Return in the description or ⌘S).
Keys go through `PaletteController.handle` (a local key monitor on the panel) before the text field sees them.

**HUD**: a glass pill near the bottom of the screen for 2 s (5 s with Undo); it never takes focus.

## Glass, motion and performance

As in Timeit: glass only for the running timer (`liveLens`), the palette and the HUD; no looping
animation; `TimelineView` only for the running timer (`LiveClock`). Motion is the shell spring for layout and
`Motion.quick` for hover; values roll with `.numericText()`; Reduce Motion is honoured through `shellAnimation`. The menu-bar label ticks every few seconds from the model, in
minutes.
