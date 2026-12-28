# Cantella roadmap

Last audited: 2026-12-28. Item detail (status, size, dependencies, acceptance criteria) is in [FEATURES.md](FEATURES.md). IDs like `F-12` refer to it.

## Principles

- Every change can be understood before it happens and undone afterwards. Anything that damages files or writes wrong tags comes before everything else.
- Logic lives in Elixir; apps and UIs stay thin.
- Update the spec before the code.
- Small, finished steps. Scope is the biggest risk.
- Plans below are ordered, not dated. Nothing starts until the previous release is agreed as done.

## Where things stand

Cantella already does what the earlier planning brief called v1: stable IDs, history and undo, preview before write, locked fields, library guard, health reports, backups, acquisition. What remains is making it **stable and tidy**, then growing it in small minor releases.

## v1.0: Stable (feature freeze, bugs and UX only)

The aim is to be able to stop building features and only fix bugs.

Release gate:

1. LICENSE file and dependency licence list (F-01).
2. Backup restore is documented and tested, including the Tag Snapshots in the `data` volume (F-02).
3. Role permission tests on every route and event, #201 (F-03).
4. Hostile-input tests for imports, #202 (F-04).
5. Undo abuse tests: killed mid-bulk-write, undo after outside edits, undo under newer changes, rebuilt database (F-05).
6. A written bug-and-UX list in GitHub Issues, labelled, with every item either fixed or consciously deferred (F-06).
7. Two weeks of daily use with no data-damaging bug found.

How the freeze works: a "tiny feature I didn't think of" goes in the issue tracker as `needs-triage`. If it's under about a day and removes friction, it can ride along in v1.0. Otherwise it's tagged with a v1.x milestone.

Non-goals for v1.0: genres model, plays, streaming, apps.

## v1.x: small releases, one theme each

Each is shippable alone. Order is a suggestion; reorder freely.

| Release | Theme | Items |
|---|---|---|
| v1.1 | Trust extras | Backup verify (F-10), outside-changes digest (F-11) |
| v1.2 | Genres, read-only first | Genre report (F-20), then aliases with preview and undo (F-21) |
| v1.3 | Library details | Box set type, collapsible artist/album grouping, match-likelihood column (F-30 to F-32) |
| v1.4 | Booklets and PDFs (F-33) | |
| v1.5 | Play history | `plays` table and ListenBrainz/Last.fm import (F-40, F-41) |
| v1.6 | MCP, read-only | #204 (F-50) |

Genres, play history and the API are the foundations v2 depends on, so they come before it.

## v2: play it

v2.0 is the first version that serves audio. Order matters: each step proves the one before.

| Release | Theme | Items |
|---|---|---|
| v2.0 | Serving core | Versioned API `/api/v1` with OpenAPI, app passwords, stream endpoint, cover art, search (F-60 to F-63) |
| v2.1 | OpenSubsonic | Third-party players (Substreamer, Amperfy and others) work, CarPlay via those apps (F-64) |
| v2.2 | Transcoded copies | Original, High (AAC 256), Space saver (Opus 160), size-limited cache (F-65) |
| v2.3 | Web player | Simple player in the web UI (F-66) |
| v2.4 | Stations, server-side | Station schedule table plus one stream endpoint (F-70) |
| v2.5 | Own iPhone app | Gapless prototype first (F-80) |
| v2.6 | The DJ | Fact-sheet intros from library facts only (F-71) |
| later | Genre map, CarPlay entitlement, Android | F-72, F-81, F-82 |

Decision point after v2.1: if a third-party player on your iPhone is good enough, delay the native app and spend the time on stations.

## v3: sharing

### v3.0: share a library with a friend, Plex-style (F-90 to F-95)

An invited friend gets a read-only guest account that can browse and stream a library you choose, from their own player or Cantella's web player.

What it needs, all earlier in this roadmap:

- Streaming and OpenSubsonic (v2.0 to v2.1).
- Transcoding, so friends on slow links get a lighter copy (v2.2).
- Roles already exist; sharing adds per-share library scopes and limits.

What is new:

- **Invite-only guest accounts**, with a scope of libraries (or a subset: artists or collections), and one-click revoke.
- **Limits**: concurrent streams, daily hours, bitrate cap, expiry date.
- **Audit log**: who played what, when, from where.
- **No downloads by default.** Streaming only; downloads would be a separate per-share switch, off by default.
- **Reachability.** Plex relays traffic through its own servers; Cantella won't have any. The recommended path is Tailscale node sharing or a similar private network, so nothing is exposed to the internet. A reverse proxy for a trusted friend is possible later, but the roadmap won't recommend it.
- **Defaults**: sharing is a switch an admin turns on, with no public directory and no discovery.

Note: Cantella is software you run yourself, like Plex. Sharing is invite-only and has no directory or relay, so Cantella hosts nothing for anyone. The README will carry one plain sentence reminding owners to check their own country's rules. Friends' stations (F-96) is different, because one server would stream songs the other doesn't own, so it stays a separate, later decision.

### v3.x: later ideas

- Friends' stations (F-96): another server's station appears on your dial, matched by MusicBrainz ID. Data from another server is untrusted; it never runs and never changes files.
- Musical memory: listening diary, on-this-day, yearly review (needs v1.5 data).
- Whole house: synced speakers, wall display, Home Assistant.

## Parked

Not planned unless something changes: acquisition improvements beyond bug fixes, a BookOrbit-style visual overhaul (#169, UX polish stays in bug and tidy-up mode), refactors (#197, #199) and quality work (#200) that happen opportunistically while fixing bugs.
