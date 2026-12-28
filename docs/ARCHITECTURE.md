# Architecture

## Sign in with Ballast

1. "Sign in to Ballast" uses the hosted service, `https://app.getballast.fr`. "Use another server" (development,
   testing) takes a typed address; `ballast://connect?server=<url>` does the same from a link.
2. `GET /.well-known/oauth-authorization-server` gives the issuer and endpoints.
3. The app registers once per server (`POST /oauth/register`, public client, redirect `ballast://oauth/callback`) and
   keeps the client id. Ballast forgets registrations that never obtained a token; when an attempt never came back,
   the next one registers again.
4. The browser opens `/oauth/authorize` with PKCE S256, `scope=read write`, a `state` and
   `resource=<issuer>/api/v1`: the tokens are bound to the REST API, not to MCP. The owner approves on the consent
   screen.
5. The redirect comes back to the app through its URL scheme; `state` and `iss` are checked, the code is exchanged.
6. Tokens live in the Keychain, one item per server. Access tokens last an hour; `AuthSession` refreshes them one at a
   time, because Ballast rotates refresh tokens and revokes the whole session when one is replayed. A refused refresh
   (access revoked, account suspended: every call then answers 401) means "You're signed out" with "Sign in again":
   local data and queued edits are kept.

API requests go to the address the user typed; OAuth checks use the issuer. They are the same in production.

## Local mirror

`LocalStore` (SQLite through GRDB) mirrors projects, clients and sessions, and holds the outbox and replaced
versions; the same database holds activity (`ActivityStore`'s tables, with migrations of their own). Every user edit
changes the mirror and appends an operation in one transaction:

| Column | Meaning |
| --- | --- |
| `entryId` | the session's UUID (created on the Mac for new sessions) |
| `kind` | `put` (create or update, `PUT /time/entries/{id}`) or `delete` |
| `payload` | the fields written |
| `baseVersion` | the server version the edit was based on (0: never reached the server) |
| `editedAt` | when the user made it |

Starting a timer stops the running one at the same instant, locally, as two operations.

The mirror belongs to one server and one account. Signing in to another server, `GET /account` naming another
account or workspace, or a server that doesn't know one of the mirror's projects (the server never deletes a project:
a new database at the same address) resets it (`LocalStore.resetMirror`: cursor, sessions, projects, clients,
statements) and reads everything again. The outbox and the sessions it holds are never reset: unsent edits are sent
to the server now signed in to, and one it refuses is kept in replaced versions.

## Sync round

`SyncEngine.sync()` runs after every edit, when the network comes back, on wake and every minute; while the server
is unreachable it retries with a backoff up to a minute.

0. **Account**: `GET /account` (at most every minute; hourly from an older server that answers 404) gives the
   account, its workspace and its access (`offered`, `trial`, `paid`, `grace`, `read_only`, with `writable` and
   `endsAt`). Settings shows it; a trial or grace period ending soon gets one line in the panel.
1. **Push**: operations are sent in order, with `If-Match: "<baseVersion>"`. When one lands, later operations of the
   same session are rebased on the version it produced. A workspace whose plan ended is read-only: a write answered
   402 (`code: "plan_required"`), or an account that isn't `writable`, pauses writes. Nothing is dropped; the panel
   says access ended and links to the account's settings; writes are tried again every 30 minutes and when the app
   becomes active (or the panel opens). A 401, 403 or 408 on a write keeps the operation too; only a refusal about
   the session itself (400, 404, 422…) settles it, with this Mac's version kept in replaced versions. A 404 that
   isn't Ballast's own answer (no problem JSON: a proxy during a deploy) counts as unreachable. An operation is
   counted as attempted before it is sent: deleting a session whose first write may have reached the server queues a
   delete instead of forgetting it.
2. **Pull**: `GET /time/changes?since=<cursor>` pages through what changed since the last round (projects, sessions,
   tombstones). Sessions with queued operations keep their local state until the outbox settles them.
3. Clients are refreshed and cached for offline reading.

## Conflicts, per session

A `409` or a refused write is resolved for that session only, by `SyncEngine.resolve`:

- **Held**: a session held by a statement handed off is frozen on the server (integrity trigger). Its version always
  stands; the Mac's edit is kept in "Replaced versions" with the reason. The Mac shows every session a statement
  holds (draft included) as read-only.
- **Latest edit wins**: otherwise the Mac's `editedAt` is compared with the server's `updatedAt`. If the Mac's edit is
  later, it is sent again on top of the server's version and the server's version is kept for restore. If not, the
  queued edits of that session are dropped and the Mac's version is kept for restore.
- **Deleted elsewhere**: the deletion stands; restore adds the session again under a new id.
- **Refused** (an archived project, a session in the future): the server's state stands, the edit is kept with the
  server's message.

"Restore" queues the kept version as a new edit, based on the current version.

**Two timers started offline** on two devices resolve like a switch, on the server (`handOver` in its entries
service): when the second running session arrives, the one that started earlier ends when the later one began.

## Activity

Activity lives in `Packages/BallastActivity`; the app only wires it (`ActivityCenter`) and shows it. Every source is
off until the user turns it on (Settings › Activity), asks for its permissions then, and runs on the Mac only:

| Source | Reads | Permission |
| --- | --- | --- |
| App in front | which app is frontmost, and for how long | none |
| Window titles | the front window's title and document path (Accessibility) | Accessibility |
| Browser tabs | the front tab's address (no query, fragment or credentials) and title in Safari, Chrome, Arc, Brave, Edge; private windows skipped in Chrome, Brave, Edge and Arc (Safari's scripting doesn't say which windows are private: exclude Safari to keep them out); read when the browser comes to the front or its window or title changes (Accessibility, when allowed; else every 15 s while it is in front), never while the user is away | Automation, per browser |
| Work folders | which files change in the folders the user adds (FSEvents), never their content | none |
| Commits | the user's commits (`user.email`) in the work folders' git repositories (the folder itself, or repositories up to two levels inside it, tools' folders skipped); git runs only when the refs moved | none |
| Calendar | times and titles of the last 7 days' timed events, read when the calendar changes and when a meeting ends | Calendars |
| Time away | seconds since the last input event, screen lock, sleep | none |
| Agent sessions | Claude Code's (`~/.claude/projects`, subagents included) and Codex's (`~/.codex/sessions`) local session logs, for sessions whose working directory is in a work folder: when the agent worked (`agent` events, one per stretch, with the first request cut to 100 characters, the number of steps and the names of files it wrote) and when you made a request or gave an approval (`prompt` events, two minutes before to one after). Never code, diffs, tools' output or transcripts. Read from where the last read stopped (offsets kept in the user defaults), on FSEvents; a log never read is read back 7 days, nothing during a pause, nothing before a clear | none |

Each source conforms to `ActivitySource` (an `AsyncStream` of `ActivityEvent`s) and is registered once in
`SourceRegistry.standard`, with what Settings and the palette say about it. Sources are event-driven: they wake on
notifications and one-shot alarms (a long stretch in front is cut when due), not on polling timers; reading `.git`
happens off the main actor (`Repositories` in `SourceSupport`). An event that stands for something seen again (a
commit, a meeting) carries an `occurrence`, from which Review builds suggestion keys without knowing any source's
format. Events from excluded apps and sites (password managers, banks, Messages, Mail by default) are dropped; the
engine sees the rest at once, and they are stored a few seconds later in one transaction in `activityEvent`
(upserted by key, written only when they changed; the database uses write-ahead logging), then purged after the
retention (7, 14 or 30 days). A pause stops every source; those that read after the fact (commits, meetings, agent
logs) skip what happened during one. A source that stops hands over the stretch in front first, and quitting stores
everything read. Web browsers are left to Browser tabs, which knows the site: Window titles never reads them.

`ActivityStore` owns the `activityEvent`, `suggestion` and `observation` tables. The last two were created by
`LocalStore`'s first migration, which has shipped and can't change; from `activity-v1` on only `ActivityStore`'s
migrations touch them, and suggestions are written through `AppModel.propose`. The observed log keeps one line per source every 15 minutes ("Browser tabs: 12
events"); clearing it also deletes the raw events and the pending suggestions.

### Proposals

`ActivityEngine` (pure, tested) turns events into proposals:

- **Start**: two minutes of work attributed to a client or a project with no timer running proposes a timer from
  when the work began ("Activity in Hybird since 14:05 — Start from 14:05"). Folders and rules link to a `Target`:
  a whole client or one project, stored flat (`projectId`, or `clientId`) so a build that knows only projects
  still reads them; a folder or rule that can't be read is dropped alone (`Lossy`), and preferences that can't be
  read at all are set aside, never replaced. Attribution, first kind that matches: a path in a work folder, through
  one lookup (`Place`: the innermost folder, and the innermost linked folder around it, so `~/Code/hybird` → Hybird
  and `~/Code/hybird/ellie` → Hybird · Ellie give `ellie`'s files to the project, the rest to the client, and an
  unlinked folder inside `hybird` to the client), a repository named like a linked folder, a user rule (app, site
  or words in the title; the first rule that matches), a linked folder's name as a word in the window title. A
  project target is never preferred over a client target otherwise. Evidence counts per target, but a client and
  its projects are one family: a family is proposed once per span, its most specific ready target (a project's
  proposal may replace its client's, never the reverse). A client's Start starts the client's usual project
  (`QuickEntry.project(ofClient:)`: its last tracked active project, else its first by name, the rule a typed
  client name follows too), else opens the session form on a timer running since then.
- **Untracked**: 45 minutes of work (configurable, or off) without a timer: "Working 45 min without a timer". Its
  Start uses the project with the most evidence, else opens the session form on a timer running since then.
- **Idle** while a timer runs (time away ≥ 10 minutes, configurable): keep, remove the time away, or stop then. The
  answer applies to the session that covered the time away, even one stopped since (`LocalStore.takeOut`).
- **Agents**: an agent working alone (`agent`) proposes nothing; your requests and approvals in its sessions
  (`prompt`) count like any other work. A stretch is the agent's steps less than 5 minutes apart, from the request
  that set it going; the next request ends it. The panel shows today's time per agent under the totals ("Claude
  Code · 2h 10 alone"): stretches merged across sessions running side by side (`AgentTime`, so the same minute
  never counts twice), minus your windows. Stretches overlapping a stopped session reach its description's timeline.
- A file changed or a commit made more than two minutes after the last input (an agent or a tool at work while you
  are away) proposes nothing.
- Activity read late (more than 10 minutes old when it arrives: a log, a history) proposes nothing.
- **Long timer** (off by default): across the working-day boundary, or longer than four hours and twice the median.
- "Not now" holds a family back for two hours; a stopped timer holds its project's family for thirty minutes.

`Review` also proposes calendar events (timed, 15 minutes or more, over) and commit runs (less than 90 minutes apart,
from 30 minutes before the first commit) that no session covers, keyed by what was observed so a dismissed one never
comes back. A pending one that Review no longer finds (a session covers it, a later commit replaced it) is withdrawn. Commits attributed to a whole client go to the client's project named in the subject, else its usual
project (`ProjectCatalog`, the same answer a Start gives). It runs when a meeting or a commit was recorded or a timer stopped (at most every 15 minutes), and at
least hourly. The idle and long-timer suggestions come from the engine with their keys; the app only words them. Proposals
show in the panel and the palette, and as notifications (with Start / Not now) while both are closed.

### Descriptions

When a timer of five minutes or more stops (and the setting is on), `ActivityCenter` fetches the last 7 days' local
events (one read), the connected services' events during the session (`GET /api/v1/activity/events`) and the earlier
sessions. It asks for every service event of the session, not the project's: the server narrows by its web rules,
so `SummaryRequest.events(_:for:client:)` applies its fallback here: the events attributed to the project, else
those attributed to its client as a whole (`clientId`, no `projectId`), else those attributed to nobody; never
another project's or client's. `SummaryRequest(session:…)` in ActivityKit builds the rest: the session's timeline, each
earlier session's thread hints (issues, branches off the trunk, repositories by name, folders, normalised alike for
local and remote events) and, through `WorkThread.continued`, the one this session continues. The proposal shows
under the timer with its sources and a "Continues …" chip: Accept renames the session, Edit opens the form, Skip
drops it. It never blocks.

Two `SessionSummarizer`s, chosen in Settings › Suggestions (default: on this Mac when Apple Intelligence is
available, else the server):

- **On this Mac** (`OnDeviceSummarizer`): Foundation Models' system model with a guided `@Generable` answer
  (`title`, `continuesEarlier`). Nothing recorded leaves the Mac; connected services are still read from the server
  when online.
- **Ballast server** (`ServerSummarizer`): `POST /api/v1/time/describe` with `from`, `to`, `projectId`, `entryId`
  and `local.timeline`, the session condensed by `Timeline.condense` (one line per stretch of an app, at most 4000
  characters). When the server only stands in for an unavailable on-device model, the timeline is left out.

### Server endpoints

Answers come in the `{ "data": … }` envelope like every v1 route and are decoded tolerantly inside it (unknown
kinds and statuses are kept as strings, a bad field drops to `nil`):

- `GET /api/v1/activity/connectors` → `{ connectors: [{ id, name, connected, account?, status?, lastSyncedAt? }] }`,
  listed read-only in Settings; they are connected on the web (`/settings?tab=connections`).
- `GET /api/v1/activity/events?from&to[&projectId]` (31 days at most) → `{ events: [{ id, provider, kind, at, endAt?,
  title, url?, hints, projectId?, clientId? }] }`; `clientId` alone means attributed to the client as a whole.
- `POST /api/v1/time/describe` → `{ title, continues?: { entryId, title }, sources: [{ provider, kind, title, url? }] }`.
  A 503 means the server has no model configured: `ServerSummarizer` reports `serverNotConfigured` for an hour,
  Settings says so, and the on-device model writes instead when it can.

## Agent sessions and statements

Agent sessions are sessions of `kind: "agent"`. `ActivityCenter.recordAgentTime` runs every five minutes over today's
and yesterday's working days: `AgentTime.pieces` merges what the agents did per project (time counted once across
parallel sessions and agents), takes out your prompts and your own recorded sessions, and keeps pieces that ended a
stretch's gap ago; `AgentTime.reconcile` turns them into edits of the agent sessions this Mac recorded (grown, merged,
new). The Mac changes only those (`agentEntry` lists them, written in the same transaction as the session): an agent
session an agent logged itself (MCP), one another Mac recorded, one a statement holds or one that started before the
window only counts as covered, whatever its project, so its time is never recorded twice. Sessions are read by
overlap, so a run across the window's start is seen. A recorded stretch keeps its project when it grows, even if the
client's usual project changed since; where your own work now covers it, it shrinks, splits or goes (unless a
statement holds it). A session no piece overlaps is otherwise never touched. One you delete or change is yours from
then on: its time is kept in `agentSettled` for 30 days and counts as covered, so it is never recorded again. Titles are the agents' names only. Your totals,
Continue and the activity rules read only your own work (`LocalStore.entries(in:kind:)` defaults to `.work`).

Statements are read-only here: each sync stores `GET /statements` and `GET /time/unbilled`, and `BillingTodo.list`
turns them into what the panel shows (a draft to review, a finished month with unbilled time) and the once-per-month
notification. `GET /time/unbilled` gives one total per client (first and last working day): the panel names the month
only when all of it is in one past month ("Hybird · November, 16h 58 to bill"), else it says "16h 58 unbilled" without
a month. Both open the web app, where statements are prepared and handed off.

