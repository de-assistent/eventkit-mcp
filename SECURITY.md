# Security

## Reporting a vulnerability

Report it privately through GitHub: "Report a vulnerability" under this repository's Security
tab. Please do not open a public issue for it.

Fixes go into the latest release only, so please check the problem against that release.

## What the service protects against

- Other machines: it listens on `127.0.0.1` unless `config.json` sets another `host`.
- Web pages: a request with an `Origin` header, or with a `Host` header that is not local, is
  refused.
- Other user accounts on the Mac: every request needs the bearer token, which is in a file only
  its owner can read (the service refuses it otherwise).
- People reaching beyond their grants: a person sees and changes only the calendars and
  reminder lists `config.json` gives them.

## What it does not protect against

- Programs running as the same macOS user: they can read the token and change `config.json`.
- A holder of the token acting as someone else: the person in `X-Assistent-User` is chosen by
  the client and not authenticated.
- Eavesdropping when `host` is not `127.0.0.1`: the service speaks plain HTTP, without TLS.
- What a client does with the calendars and reminders it is given.
