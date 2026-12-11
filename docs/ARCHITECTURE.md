# Architecture

## Sign in with Ballast

1. The user types the server's address, or opens `ballast://connect?server=<url>`.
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
   means "Sign in again": local data and queued edits are kept.

API requests go to the address the user typed; OAuth checks use the issuer. They are the same in production.

## Local mirror

`LocalStore` (SQLite through GRDB) mirrors projects, clients and sessions, and holds the outbox, replaced versions,
suggestions and the observed log. Every user edit changes the mirror and appends an operation in one transaction:

| Column | Meaning |
| --- | --- |
| `entryId` | the session's UUID (created on the Mac for new sessions) |
| `kind` | `put` (create or update, `PUT /time/entries/{id}`) or `delete` |
| `payload` | the fields written |
| `baseVersion` | the server version the edit was based on (0: never reached the server) |
| `editedAt` | when the user made it |

Starting a timer stops the running one at the same instant, locally, as two operations.

## Sync round

`SyncEngine.sync()` runs after every edit, when the network comes back, on wake and every minute; while the server
is unreachable it retries with a backoff up to a minute.

1. **Push**: operations are sent in order, with `If-Match: "<baseVersion>"`. When one lands, later operations of the
   same session are rebased on the version it produced.
2. **Pull**: `GET /time/changes?since=<cursor>` pages through what changed since the last round (projects, sessions,
   tombstones). Sessions with queued operations keep their local state until the outbox settles them.
3. Clients and contract budgets are refreshed and cached for offline reading.

## Conflicts, per session

A `409` or a refused write is resolved for that session only, by `SyncEngine.resolve`:

- **Billed**: a session billed by an issued invoice is frozen on the server (integrity trigger). Its version always
  stands; the Mac's edit is kept in "Replaced versions" with the reason.
- **Latest edit wins**: otherwise the Mac's `editedAt` is compared with the server's `updatedAt`. If the Mac's edit is
  later, it is sent again on top of the server's version and the server's version is kept for restore. If not, the
  queued edits of that session are dropped and the Mac's version is kept for restore.
- **Deleted elsewhere**: the deletion stands; restore adds the session again under a new id.
- **Refused** (an archived project, a session in the future): the server's state stands, the edit is kept with the
  server's message.

"Restore" queues the kept version as a new edit, based on the current version.

**Two timers started offline** on two devices resolve like a switch, on the server (`handOver` in its entries
service): when the second running session arrives, the one that started earlier ends when the later one began.

## Suggestions

`ActivityCenter` runs the sources the user turned on, on the Mac only, and proposes `Suggestion`s, de-duplicated by
what was observed so a dismissed one never comes back:

- **Idle**: seconds since the last input event (no content), screen lock and sleep notifications, while a timer runs:
  keep, remove the idle time (the session ends when it began, a new one starts when it ended), or stop then.
- **Long timer**: running across the working-day boundary, or longer than both four hours and twice the median
  session.
- **Calendar** (EventKit, full access asked when the source is turned on): the parts of the last 7 days' events that
  no session covers, with a guessed project from the title.
- **Commits**: the user's commits (`user.email`) in listed repositories mapped to projects, grouped into sessions
  (less than 90 minutes apart, starting 30 minutes before the first commit), minus tracked time.

Each read is logged in the observed list (Settings › Suggestions), which can be cleared with the pending suggestions.
