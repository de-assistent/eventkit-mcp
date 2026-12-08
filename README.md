# eventkit-mcp

An MCP server (Swift) that runs on a Mac and gives an assistant Apple Calendar and Apple Reminders
through EventKit. It serves any MCP client that can reach it over Streamable HTTP. EventKit sees
whatever the Mac's own Calendar and Reminders apps show, including iCloud, so a change shows up
on the other devices signed in to the same accounts. EventKit is used because iCloud Reminders
are not reachable over CalDAV.

```
MCP client ─ HTTP + bearer token ─ eventkit-mcp (127.0.0.1:8790) → EventKit → iCloud
```

Each request names a person, and `config.json` says which calendars and reminder lists that
person may use.

## Requirements

- macOS 14 or later.
- Apple silicon: the installer is built for it only.
- The installer is signed with a Developer ID and notarized by Apple, so macOS opens it without a
  warning. To check a download yourself: `pkgutil --check-signature <file>.pkg` names the
  developer, and the attestation shows that the file comes from this repository's own build (see
  "Releases").

No Swift, Xcode or Command Line Tools are needed to install it.

## Install

On the Mac, logged in as the user whose Calendar and Reminders it serves:

1. Download `eventkit-mcp-<version>-macos.pkg` from the latest
   [release](https://github.com/de-assistent/eventkit-mcp/releases), check it (see
   "Requirements") and open it. It installs, for every user on the Mac:
   - the app `EventKit MCP.app` in `/Library/Application Support/eventkit-mcp/`, out of sight:
     no Dock icon, not in Applications. It is an app only because macOS gives Calendar and
     Reminders access to an app (with the reasons in its Info.plist), not to a bare program;
   - the command `eventkit-mcp` in `/usr/local/bin`.
2. `eventkit-mcp install`, as yourself (not with sudo). It never writes `config.json` itself: it
   only puts `config.example.json` next to it, and only when that file is not there yet. Without a
   `config.json` it opens the settings window and waits until it is closed: add the people there
   and choose their calendars and lists; the window makes `config.json`. When there is still none
   after that (no one added, or run over SSH while nobody is logged in at the Mac's screen, so no
   window appears) it stops, with a non-zero exit status and before it installs or changes the
   service: run it again at the Mac itself, or copy the example to `config.json` and put in the
   real list and calendar names
   (`open -e ~/Library/Application\ Support/eventkit-mcp/config.json`). It then:
   - makes a random token in `~/Library/Application Support/eventkit-mcp/token` (mode 600);
   - asks macOS for full access to Calendar and Reminders: **allow both dialogs on the Mac**;
   - checks the configured lists and calendars. One that is not on the Mac, a name that more than
     one has, or a writable calendar Apple Calendar does not let anyone change is reported, and
     install goes on: the service leaves such entries out. Remove them in `eventkit-mcp settings`;
   - installs and starts the LaunchAgent `nl.de-assistent.eventkit-mcp` (log:
     `~/Library/Logs/eventkit-mcp.log`).

   After that, change the selection with `eventkit-mcp settings` instead of in `config.json`.
3. Connect a client (see "Use with any MCP client").

| Command | What |
|---|---|
| `eventkit-mcp install` | token, access, LaunchAgent (never writes `config.json` itself; without one it opens the window first); safe to run again |
| `eventkit-mcp status` | running or not, version, where the files are |
| `eventkit-mcp settings` | the window to add people and choose their calendars and lists (first checks that `config.json` loads; without one it opens empty) |
| `eventkit-mcp check` | which configured lists and calendars exist; every one on the Mac with its identifier (run through the app, so macOS asks for access in its name, as `access` does) |
| `eventkit-mcp validate` | only reads `config.json` and says whether it loads |
| `eventkit-mcp uninstall [--purge \| --force]` | stop and remove the LaunchAgent (`--purge`: also config, token, the log and a build from source in the same folder; `--force`: everything, see below) |

**Updating:** install the newer `.pkg`, then `eventkit-mcp install` once (it restarts the service).
When there is both a `.pkg` app and a build from source, the one with the highest version is used
(`EVENTKIT_MCP_APP` overrides it).
A released build is signed with a Developer ID, so an update keeps its Calendar and Reminders
access. A build from source is signed ad hoc (unless `CODESIGN_IDENTITY` names a certificate), so
macOS can treat each build as a different app and ask again, and it asks once when you move
between a build from source and a release: answer both dialogs at the Mac itself (not over SSH).
`eventkit-mcp install` stops when access is not confirmed.

**Removing it:** `eventkit-mcp uninstall` stops the service and keeps the rest; `--purge` also
removes `config.json`, the token and the log. `eventkit-mcp uninstall --force` removes everything
for this user, without asking: all of the above, the access to Calendar and Reminders that macOS
remembers, and the files and the receipt of the `.pkg` (the app in `/Library/Application Support/eventkit-mcp`
and the command itself). The `.pkg`'s files belong to root, so for those it calls `sudo`, which
may ask for your password; run the command as yourself, not with `sudo`. Nothing of it can be
undone. Other users of the Mac keep their own config, but lose the app.

**Several users on one Mac:** each user runs their own service, so each needs their own `port` in
`config.json`. `status` and `install` only count the service as running when this user's
LaunchAgent is the one listening on the port.

**From source** (Swift 6.4 is the lowest version tested): `./install.sh` in a checkout of a
release builds the app into `~/Library/Application Support/eventkit-mcp/` and then runs the same
steps as `eventkit-mcp install`.
That does not put `eventkit-mcp` on the PATH (only the `.pkg` does); the command is in the app's
folder, and the text install prints uses its full path:
`~/Library/Application Support/eventkit-mcp/EventKit MCP.app/Contents/Resources/eventkit-mcp`.

## Use with any MCP client

The server speaks MCP over Streamable HTTP, stateless and with JSON answers only (no SSE), at
`http://127.0.0.1:8790/mcp` (`port` in `config.json`, default 8790). Every `POST` to `/mcp` needs:

| What | Missing or wrong |
|---|---|
| `Authorization: Bearer <token>`, the token from `~/Library/Application Support/eventkit-mcp/token` | 401 |
| `X-Assistent-User: <id>`, a person's key in `config.json` (compared in lowercase) | 403 |
| `Accept` that includes `application/json` | 406 |

As for any JSON request, `Content-Type: application/json` is needed too (415 without it). Other
answers: 503 while `config.json` does not load; 421 for a `Host` header that is not `127.0.0.1`,
`localhost` or `[::1]` (with any port); 403 for any `Origin` header, so a web page cannot use it;
400 for an `MCP-Protocol-Version` the server does not support, or when the token, the person or
`Host` is sent twice; 413 for a body over 1 MiB; 404 for another path. Every request is answered
on its own, so `initialize` is optional and may be sent each time.

To list the tools:

```bash
curl -s http://127.0.0.1:8790/mcp \
  -H "Authorization: Bearer $(cat ~/Library/Application\ Support/eventkit-mcp/token)" \
  -H 'X-Assistent-User: alex' \
  -H 'Accept: application/json' \
  -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

The client chooses the person: the server checks the token, not who is asking. Whoever holds the
token can act as any person in `config.json`, so give it only to a client you trust to send the
right id.

## Use with De Assistent

De Assistent, a chat assistant, is one example of a client; the server does not need
it. Its repositories, including the relay, are not public, so this section only shows how
the parts fit:

```
chat → De Assistent ═ relay (outbound WebSocket, on the Mac) ─ eventkit-mcp (127.0.0.1:8790)
```

1. Pair the relay with De Assistent (`koppel relay <name>` in the chat, then `assistent-relay
   setup` on the Mac). It reads this service's token file, so run it as the same user, or give
   the relay's user a copy at the same path in its own home folder (mode 600).
2. An admin adds the plugin in the chat (`plugin toevoegen`; the relay's name instead of
   `relay0`):

   ```
   plugin toevoegen {"id":"agenda","name":"Calendar and Reminders","transport":{"type":"relay","relay":"relay0","route":"agenda","url":"http://127.0.0.1:8790","path":"/mcp"},"auth":{"type":"token","token":"{file:~/Library/Application Support/eventkit-mcp/token}"}}
   ```

   - `url` is where the service listens, as seen from the relay's machine;
   - `auth.token` is a reference to the token file; the relay fills it in on the Mac, so the
     token never leaves it;
   - people who may use it get `agenda` in their `servers` in De Assistent's `USERS`, and their
     id there is the one sent in `X-Assistent-User`.

## Who is who (one Apple ID)

The Mac is signed in to **one** Apple ID, that of one of the people using the assistant. Everyone
else **shares** the Reminders lists and calendars the assistant may use with that Apple ID (in the
Reminders and Calendar apps on their own devices: Share list / Share calendar, with edit rights).
Their private lists stay private.

The client sends the person's id in `X-Assistent-User`. The Mac's `config.json` maps each id to
the lists and calendars that person may use. Ids are compared in lowercase, so `"Alex"` as a key
serves `alex`; two keys that differ only in capitals (`"Alex"` and `"alex"`) make the file invalid.

```jsonc
"alex": {
  "name": "Alex",
  "reminderLists": [                     // first = default for new reminders
    { "id": "6F1C0D2A-3B4E-4C5D-8E9F-0A1B2C3D4E5F", "name": "Alex" },
    "Family"
  ],
  "calendars": [                         // first = default for new events
    { "id": "A0B1C2D3-E4F5-4A6B-9C8D-7E6F5A4B3C2D", "name": "Family" }
  ],
  "readOnlyCalendars": []                // may see, not change
}
```

Each entry is one calendar or reminder list:

- `{"id": ..., "name": ...}` points at it by its EventKit identifier (`calendarIdentifier`). The
  settings window writes this form. The identifier decides; `name` is only there for people
  reading the file, and the window updates it. Renaming the calendar changes nothing, and
  another calendar that gets the same name never falls under the grant.
- A plain string is a name alone, handy for writing a config by hand. It counts only while
  exactly one calendar (or list) on the Mac has that title, or that "title (account)" (for a
  title that more than one account has). When two have it, the entry gives access to neither,
  and the tools, `eventkit-mcp check` and the window say so. The window keeps such a name as it
  is; only an entry you change there (access or default) is written in the identifier form.

`eventkit-mcp check` prints every calendar and list on the Mac with its identifier, for writing
the identifier form by hand. An identifier can change when an account is removed and added again
(EventKit then treats its calendars as new); the entry then shows as not found, and is chosen
again in the window.

**Choosing them:** run `eventkit-mcp settings` on the Mac (also over Screen Sharing). The window
uses only standard macOS parts. It is in English and Dutch and follows the language of macOS.

- The person is chosen in the toolbar. Next to it: **Add person**, and the **Person** menu to
  rename or remove the chosen one. A new person gets a name and an id, the id the client sends in
  `X-Assistent-User` (suggested from the name: lowercase, without spaces; letters, digits, `-`, `_` and `.`; unique
  in lowercase). The id is fixed once added; the name can change.
- Per calendar: **No access**, **Read**, or **Read and write**. A subscription or birthdays
  calendar is marked **Read-only** and only offers **Read**.
- Per reminder list: a checkbox.
- On top, under **New events and reminders**: where they go when the person does not name a
  calendar or list.
- iCloud and accounts someone uses are shown; the rest only after turning on **Show other
  accounts**.

Changes apply at once, like macOS settings: there is no Save button. Each change writes
`config.json`, the title bar says when, and the running service reads it on its next request.
A change only touches that person's lists and calendars in the file as it is at that moment:
other people, `host`, `port`, `timeZone` and keys the service does not know stay as they are,
and the window then shows what is in the file. When the file cannot be read, it is not
overwritten and the window says so. Unticking everything for a person is not saved (the previous
choice stays) and the window says so; read access to a single calendar is enough.

For the same reason a new person is not saved until they have a calendar or list: until then
they are only in the window, which says so, and closing it drops them. The first one saved makes
`config.json` when there is none (mode 600, with only `users`; `host`, `port` and `timeZone` keep
their defaults). Removing a person asks first; the last one cannot be removed, since the service
refuses every request on a config without people. Without `config.json` the window opens empty
and invites adding the first person (also on a double-click on the app).

An entry the Mac does not have right now (removed, an account that is still loading), or a name
that more than one calendar or list has, is listed at the top with a button to remove it. Until
then it stays in its place, so a calendar that is briefly gone comes back as it was, also when it
is the default. A calendar or list that gets access is added at the end; the default is the one
chosen at the top.

Editing `config.json` by hand works too, also while the window is open: a change in the window
is made to the file as it is at that moment. The window shows the file as it was at its last
change, though, so reopen it after a larger hand edit. While the file is missing or does not
load, the service answers `/mcp` with 503 (the last good one is not used: the file controls
access) and `eventkit-mcp status` says so; it is read again on every request until it loads.
`host` and `port` are read when the service starts, so
a change to them needs `eventkit-mcp install` to restart it. `config.json` may be a symbolic
link: the service follows it, and the window writes the file it points to.

In the tools, a calendar or list is called by its title. When two of a person's calendars (or
lists) have the same title, the name carries the account, `Tasks (iCloud)` next to `Tasks
(Work)`, and the start of the identifier when the account is the same too. `eventkit-mcp check`
also flags a calendar that Apple Calendar does not let anyone change (a subscription, birthdays,
holidays) when it is configured as writable. Such a calendar belongs in `readOnlyCalendars`; new
events go to the first calendar that can be changed. When the first calendar entry is not on the
Mac, or is a name more than one calendar has, adding an event without naming a calendar is an
error that names it, as for the first reminder list, rather than a silent move to the next one.
`eventkit-mcp check` (and `install`) says so in one line for a person who has no usable calendar
or list at all.

A tool never shows or changes anything outside those lists, and an id from another person's
list gets "not found". What someone adds through the assistant is technically added by the Mac's
Apple ID in their shared list; the Reminders app may show that.

## Tools

| Tool | Reads/changes |
|---|---|
| `reminders_lists`, `reminders_list` | read |
| `reminders_add` (also on a place: see Location reminders) | add |
| `reminders_update` (also: done) | change (destructive: replaces what was there) |
| `reminders_delete` | delete |
| `calendar_list`, `calendar_events` | read |
| `calendar_add_event` | add |
| `calendar_update_event` | change (destructive: replaces what was there) |
| `calendar_delete_event` | delete |

They carry the MCP hints (`readOnlyHint`, `destructiveHint`), so a client can tell the tools that
only read from those that change something. Dates go in as `2026-12-05` (a day) or
`2026-12-05T10:00` (local time), or with `Z` or an offset; out with the offset and the Dutch
weekday. Local time is the `timeZone` in `config.json` (without one, the Mac's). A request reads
it once and uses it for everything it does, so changing it never splits a request over two
zones. An all-day event is a run of whole days in that zone, also when the Mac itself is set to
another one, and in a zone where a day can start at 01:00 (where daylight saving time starts at
midnight). A repeating event has an id per occurrence, and changes apply to that occurrence
only (a change of its repeat: to it and the ones after it). The id stays good when the occurrence is moved, also far from its place in the series.

### Repeating reminders and events

`reminders_add` and `reminders_update` can make a reminder repeat, as "Repeat" in the Reminders
app does:

| Input | Meaning |
|---|---|
| `repeat` | `daily`, `weekly`, `monthly` or `yearly`, counted from the due date. On `reminders_update` an empty string stops the repeat, and a new value replaces the old rule whole. |
| `interval` | Every this many days, weeks, months or years (`2` with `weekly` is every other week). Default 1. |
| `repeat_until` | The last day it may come back, inclusive (`2027-02-12`). Default: no end. |

A repeating reminder needs a due date, the first time; removing the due date of one needs
`repeat` set to an empty string in the same call. `interval` and `repeat_until` only go with
`repeat`. `reminders_list` shows `repeat`, `interval`, `repeat_until` (or `repeat_count` for a
rule that ends after a number of times) on a repeating reminder; a rule made in the Reminders
app with more in it, such as certain weekdays, shows as its frequency and interval only.

`calendar_add_event` and `calendar_update_event` take the same three inputs, counted from the
event's start (an all-day event repeats as whole days). `calendar_events` shows them on every
occurrence of a series. A change to an event normally applies to that one occurrence; with
`repeat` it applies to this occurrence and the ones after it, as "this and future events" in
Apple Calendar: earlier occurrences keep the old rule and what they had. The occurrence may get
a new id: use the one in the result. An empty `repeat` makes it the last occurrence of its series. `repeat_until` must not
be before the start.

### Location reminders

`reminders_add` and `reminders_update` can make a reminder go off on arriving at or leaving a
place, as "When I Arrive" and "When I Leave" in the Reminders app:

| Input | Meaning |
|---|---|
| `location` | An address or place name ("Albert Heijn Kampen"), looked up with Apple Maps; with coordinates only the name Reminders shows. On `reminders_update` an empty string removes the location reminder, and a new place replaces the old one (keeping its trigger and radius unless given). |
| `location_latitude`, `location_longitude` | The place's coordinates, together; then Apple Maps is not asked. |
| `location_trigger` | `arrive` (the default) or `leave`. |
| `location_radius` | How close counts as there, in meters, 50 to 10,000. Default 100. |

On `reminders_update`, `location_trigger` or `location_radius` alone change the location the
reminder has. `reminders_list` and the results show `location` with `name`, `address` (when
Maps gave one), `latitude`, `longitude`, `trigger` and `radius`. A reminder has at most one
location; its alerts at a time stay as they are. The place name is sent to Apple Maps, as for
travel time; the lookup has 8 seconds and takes Maps' first match, without knowing where the
person is. The result's `location_found` then says which place that was ("Albert Heijn,
Oudestraat 1, Kampen (Apple Maps' first match for …)"), so the assistant can tell the person and
ask again with the street and town when it is another branch. The name Reminders shows is the
place's name with its address. An empty `location` on `reminders_add` is refused; coordinates
alone on `reminders_update` move the place and keep its name.

The Mac only stores the alarm (an `EKAlarm` with an `EKStructuredLocation` and a proximity); it
needs no location access itself. The reminder syncs through iCloud and goes off on the device
the person carries, which needs location access for Reminders (on iPhone: Settings > Privacy >
Location Services > Reminders, "While Using" at least, with Precise Location for a small
radius). Lists outside iCloud (Exchange, a local list) may not keep the location.

### Travel time

`calendar_add_event` and `calendar_update_event` can set the travel time Apple Calendar shows
before an event: a block before the start, from a start location, by car, transit, walking or
bicycle. It syncs through iCloud and Exchange like the rest of the event; birthdays and
subscribed calendars do not keep it.

| Input | Meaning |
|---|---|
| `travel` | `"auto"`, a number of minutes (`"25"`), or `"none"` to remove it. Without it nothing changes: a new event has no travel time, and a changed one keeps what it had, also when it moves (not when it becomes all-day). New minutes on a changed event keep its start place unless `travel_from` is given. |
| `travel_from` | Where the travel starts (an address or place). With minutes it is only the name Calendar shows. |
| `travel_home` | With `"auto"`: where to start when there is no earlier appointment close enough. |
| `travel_mode` | `car` (the default), `transit`, `walking` or `bicycle` (bicycle needs macOS 26). |

`"auto"` asks Apple Maps how long the trip takes, arriving at the start, and rounds up to whole
5 minutes. It starts from `travel_from` when given; else from the location of the latest earlier
appointment in this person's calendars that started the same day and ended at most 3 hours
before (all-day, cancelled and declined ones do not count); else from `travel_home`. Apple Maps
needs no location access: it finds places by their address. The result's `travel` says what
was set and from where, or why nothing was. The event is saved either way: no place to start
from, an address Maps does not know, no route within 8 seconds, or a calendar that does not
keep travel time only leaves the travel time out. `calendar_events` returns `travel_minutes`,
`travel_from` and `travel_mode`.

EventKit has no public API for travel time, so this uses the private properties Apple Calendar
itself uses, after checking that the event has them. A macOS without them saves events without
travel time and says so. The addresses are sent to Apple Maps, as Calendar does.

`calendar_events` covers at most 92 days at once and `reminders_list` returns at most 200
reminders. Their JSON stays under 30,000 characters: long notes are shortened first, then items
at the end are left out, and the result says so and where to continue.

A request gets its answer within about 18 seconds; set a client's timeout above that. One that
has no answer from Calendar or Reminders by then is answered with 504, and a change that was not saved
by then is not made, also one that is still waiting for its turn behind a slow call; the same
holds when the connection closes before the answer. A change that was already being saved can
still be made after that error, so the error says the outcome is unknown and to look before
trying again.

`/health` needs no token. It answers `ok` and a second line, `config: ok` or `config: not
loaded`. It answers 503 instead while a call to Calendar or Reminders has been running longer
than 18 seconds; a call that has run for more than a minute no longer counts, since EventKit
does not always finish a reminder fetch, and one it never finishes would otherwise keep `/health`
at 503 until a restart. Its `Server` header gives the running version. `eventkit-mcp status`
shows all of it, with the reason of a 503.

## Keeping the Mac available

- No sleep, and start again after a power cut: `sudo pmset -a sleep 0 disksleep 0 autorestart 1`.
- The service runs in the user's session, so the user must be logged in: System Settings >
  Users & Groups > Automatically log in. **With FileVault on, automatic login is not possible**:
  after a restart the Mac waits for the password, and the service is offline until someone logs
  in. A client on the Mac that runs as another macOS user (a relay, say) only runs while that
  user is logged in as well; for a Mac nobody sits at, run it as the same user.

## Security

See [SECURITY.md](SECURITY.md) to report a vulnerability.

- The service listens on the `host` in `config.json`, `127.0.0.1` by default, so nothing from
  another machine reaches it. Another address (`0.0.0.0`, a LAN address) opens it to the network
  over plain HTTP, with the token and the answers unencrypted. Such a client must still send a
  local `Host` header (421 otherwise), and `install` and `status` only check `127.0.0.1`. Keep
  the default and run the client, or something that forwards to it, on the Mac.
- The service checks its own bearer token (constant-time), the `Host` header and the `Origin`
  header, so other user accounts on the Mac and web pages cannot use it. Programs running as the
  same macOS user can: they can read the token and edit config.json like you can.
- The token says nothing about the person: whoever holds it chooses the person in
  `X-Assistent-User` (see "Use with any MCP client").
- The installed app only serves the config in `~/Library/Application Support/eventkit-mcp`
  (`--config` elsewhere is refused), takes the token only from the file beside it
  (`EVENTKIT_MCP_TOKEN` works in debug builds only), and logs what changed in the scope on every
  reload of config.json.
- The token file is refused unless only its owner can read it.

## Developing

```bash
swift build
scripts/test.sh           # the tests, with a fake store; no EventKit needed
scripts/test-installer.sh # the eventkit-mcp command, with stubs for launchctl, curl, open and
                          # the rest, in a temporary HOME; touches nothing of this Mac
```

`scripts/test.sh` adds the flags that the Command Line Tools need to find Swift Testing; with
Xcode installed it is plain `swift test`. To try the server against the real Calendar and
Reminders on this Mac without installing it:

```bash
EVENTKIT_MCP_TOKEN=$(openssl rand -hex 32) .build/debug/eventkit-mcp serve --config <path>
```

Started from Terminal, macOS asks for access in the name of Terminal, not of the app.

To check the window's layout without touching EventKit (no access prompts), give it a fixed list
of calendars and lists and let it write a picture of itself:

```bash
.build/debug/eventkit-mcp settings --config <config.json> --catalog <catalog.json> \
  --person alex --appearance dark --snapshot /tmp/window.png
```

`catalog.json` is `{"calendars": [{"id", "title", "account", "writable"}], "lists": [...]}`. A
`--config` path that does not exist shows the window as it first opens, without people.

## Releases

The version is in `VERSION`. A new version on `main` is a release: a macOS job builds, tests and
packages it, then publishes the GitHub release `vX.Y.Z` with notes, which tags the commit. The
release holds the installer (`eventkit-mcp-<version>-macos.pkg`, made by `support/make-pkg.sh`),
a `.tar.gz` of the same files, `SHA256SUMS` and a build attestation:
`gh attestation verify <file> --repo de-assistent/eventkit-mcp` checks a download against the
workflow run that made it. When that job fails, nothing is published or tagged; re-running the
failed run of that commit releases it. CI builds and tests on macOS for pull requests and by hand.

The release job signs the app and the installer and has Apple notarize the installer
(`support/make-pkg.sh` says which variables do that for a build by hand). It reads these
repository secrets, and in a public repository it stops before building when they are missing:

| Secret | Holds |
|---|---|
| `DEVELOPER_ID_P12_BASE64` | one `.p12`, base64-encoded, with the Developer ID Application and Developer ID Installer certificates and their private keys |
| `DEVELOPER_ID_P12_PASSWORD` | the password of that `.p12` |
| `NOTARY_KEY_P8` | the text of an App Store Connect API key (`.p8`) for notarization |
| `NOTARY_KEY_ID` | the id of that key |
| `NOTARY_ISSUER_ID` | the issuer id, for a team key; leave it out for an individual key |

A pull request never sees these secrets: its installer is signed ad hoc and not notarized.

Licensed under the [Apache License 2.0](LICENSE); see [NOTICE](NOTICE).
