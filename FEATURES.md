# Cantella features

Audited 2026-12-28 from file names, migrations, README and dependency metadata. Tests were not run or read in detail, so "Done" means the code exists, not that every edge is proven.

Status: **Done**, **Partial**, **Missing**, **Unknown** (needs checking with you or by running the app).
Size: S under a day, M a few days, L one to two weeks, XL more.
Release: see [ROADMAP.md](ROADMAP.md).

## Already built (not repeated below)

| Area | Evidence |
|---|---|
| Stable IDs (`binary_id` for audio files, tracks, releases, artists); path is a plain column | `lib/cantella/library/audio_file.ex:4`, `create_catalogue.exs`, ADR-0006 |
| Change history and undo (tag changes, reverts, file history) | `lib/cantella/tagging/`, `library/file_history.ex`, `test/cantella/tagging/revert_test.exs` |
| Tag Snapshots as file skeletons | ADR-0001, `lib/cantella/tag_snapshots/` |
| Preview before write; bulk = preview, confirm, undo | `tagging/planner.ex`, `tagging/pending.ex` |
| Locked fields | `tagging/field_lock.ex`, `locks.ex` |
| Outside-edit detection and rescan | `tagging/outside_edit.ex`, ADR-0004 |
| Integrity checks | `lib/cantella/integrity/worker.ex` |
| Health and issues | `catalogue/health.ex`, `severity.ex`, `attention.ex` |
| Matching with explanations (MusicBrainz, Discogs, AcoustID) | `matching.ex`, `editions.ex`, ADR-0008 |
| Renaming with Picard syntax | `naming.ex`, ADR-0010 |
| Acquisition (Lidarr-style), Soulseek and Torznab | `lib/cantella/acquisition/` |
| Box sets, per-disc catalogue numbers | ADR-0016, `create_release_discs.exs` |
| Artist photos and info | `artist_profiles.ex` |
| Daily database backup with retention | `lib/cantella/backup.ex` |
| Login, first-run setup code, roles, encrypted secrets | `accounts/`, `encrypted.ex`, `authorization.ex` |

## v1.0: Stable

| ID | Feature | Status | Size | Depends on | Acceptance criteria |
|---|---|---|---|---|---|
| F-01 | LICENSE and dependency licences | Done (LICENSE, LICENSES.md, tool licences read from the built image) | S | none | `LICENSE` (AGPL-3.0 proposed) at repo root. A `LICENSES.md` lists every Hex dependency and runtime tool (mutagen, FFmpeg, Chromaprint, Postgres) with its licence and how it's used. Any conflict is written down. |
| F-02 | Restore drill | Done 2026-12-28. Real drill on brains: dump restored into a scratch database (7789 files, 11,369 Tag Snapshots), all 11,368 skeletons present with matching size and hash, none orphaned. Repeatable as `Cantella.Backup.Verify.run/1` (tested; README has the restore steps and the command). | M | backup | README documents restore step by step. A test or script restores a dump into a scratch database and confirms Tag Snapshots resolve. Missing `data` volume is reported clearly. |
| F-03 | Role permissions tested on every route and event (#201) | Done 2026-12-29. Pages: `route_permissions_test.exs`. Writes: `write_authorization_test.exs` reads the source and fails if the web layer reaches a write with no permission check (mutation-tested). Events, running: `event_permissions_test.exs` seeds a library, opens every page a Viewer can reach and fires each event it handles with real ids; nothing may change but the Viewer's own preferences (mutation-tested). It found one real gap, fixed: a Viewer could queue the library-wide stage count from the Overview. Editor-versus-Admin is held by the write audit, not a running test (a running Editor really renames and writes). | M | none | A test iterates all routes and LiveView events for each role and fails if a role can do something it shouldn't. |
| F-04 | Hostile import input (#202) | Done. `Library.SafeCopy` places every imported or uploaded file: refuses a source that isn't a plain file, a link on the way to the source or destination, and paths that climb; writes under a hidden name, then takes the final name with a hard link so nothing is overwritten. Tests: `safe_copy_test.exs`, `import_place_safety_test.exs`, `import_safety_test.exs`, `hostile_input_test.exs`. Body size is limited (`length: 1_000_000`). Known gap, accepted: between checking a source and copying it, someone with write access to the download folder could swap it for a link (Elixir can't open without following links).  Renames and root moves also skip any file with a link folder on its way (#246). | M | none | Tests cover symlinks, `..` in tags, paths outside a Storage Root. None writes outside the root. |
| F-05 | Undo abuse tests | Done 2026-12-28 except "database rebuilt from dump" (that is the F-02 restore drill). `test/cantella/safety/undo_abuse_test.exs` covers full restoration (custom tags, two artists, art, FLAC and MP3), kill partway, cut-off write finishing, files renamed or deleted elsewhere, and an outside edit kept on undo. It found and fixed one real bug: undo wrote a disc number onto files that never had one. | M | none | Tests for: kill mid-bulk-write then resume; undo after file moved, renamed or edited elsewhere; undoing an old change with newer ones on top; full restoration including embedded art, custom tags and multiple artists; database rebuilt from dump. |
| F-06 | Bug and UX list | Triaged 2026-12-29: backlog is in GitHub (#242 to #250). Only #246 (symlinked folders on renames and root moves) blocks v1.0, and is fixed; the rest are in the "After v1.0" milestone. New bugs from daily use get filed as they turn up. | ongoing | none | Every known bug and "tiny feature" is a GitHub issue with a label; each is fixed or deferred with a reason. |
| F-07 | Security defaults | Done 2026-12-28. No default password (first Admin needs a setup code); `SECRET_KEY_BASE` required; the entrypoint refuses `PUID`/`PGID` 0 and drops root; the port binds to `127.0.0.1` unless `BIND_ADDRESS` is set; Postgres not published; only the music roots and `data` are mounted. | S | none | Documented and checked: no default password, container runs as non-root, only the music roots and `data` are mounted, listens on localhost unless configured. |
| F-08 | Two-week soak | Started 2026-12-29 on build 88f0f33 (every v1.0 gate item is done; no open v1.0 issues). Ends 2027-01-12 if no data-damaging bug turns up. A fix restarts the clock only if it touches data safety. | S | F-01 to F-07 | Two weeks of daily use with no data-damaging bug open. |

## v1.1 to v1.6

| ID | Feature | Status | Size | Depends on | Acceptance criteria |
|---|---|---|---|---|---|
| F-10 | Backup verify | The check exists (`Backup.Verify`, F-02); the button doesn't | M | F-02 | A button restores the latest dump into a scratch database and reports pass or fail. Nothing in the live database changes. |
| F-11 | Outside-changes digest | Partial (detection exists) | S | outside_edit | A periodic summary in Needs attention: what changed outside Cantella, with per-item "accept" or "restore". No file is touched automatically. |
| F-20 | Genre report | Missing | S | none | Read-only page: every distinct genre value, track counts, likely duplicates (case, punctuation, hyphen). Nothing writes. |
| F-21 | Genre aliases and merge | Missing | M | F-20 | `genres` and `genre_aliases` tables. A merge shows "changes N tracks", then goes through the normal preview, history and undo. Locked fields stay untouched. |
| F-22 | Genre tree, strengths, sources | Missing | L | F-21 | Parent genres, `track_genres` with strength, source and locked. Moving a genre in the tree never touches files. Optional until playback needs it. |
| F-30 | Box set as an album type | Missing (box sets exist, per ADR-0016) | S | box sets | Selectable type; shows in filters and folder naming. |
| F-31 | Collapsible artist and album grouping | Missing | M | none | Grouping state is remembered per user. |
| F-32 | Match-likelihood column | Missing | S | matching | Percent column on the match list, sortable, with the "why" on hover. |
| F-33 | Booklets and PDFs | Missing | M | none | Booklet PDFs in an album folder are listed on the album and openable. No file is renamed or moved without preview. |
| F-40 | Play history table | Missing | S | none | `plays` (track ID, played_at, source, user). No UI required. |
| F-41 | Import plays from ListenBrainz or Last.fm | Partial (clients exist) | M | F-40 | Import is idempotent, previewed with counts, and maps by MusicBrainz ID. Unmatched plays kept separately. |
| F-42 | Date added | Done as `first_seen_at` | n/a | none | Shown on track and album. Confirm. |
| F-50 | Read-only MCP server (#204) | Missing | M | none | Off by default, own access key, no write tools. Search, look up, list problems. |

## v2: play it

| ID | Feature | Status | Size | Depends on | Acceptance criteria |
|---|---|---|---|---|---|
| F-60 | Versioned API and OpenAPI | Missing | M | none | `/api/v1`, OpenAPI document served. Web UI and API call the same contexts (ADR-0013). |
| F-61 | App passwords and API keys | Missing | M | none | Separate from the login password. Individually revocable. Shown once. |
| F-62 | Stream endpoint and cover art | Missing | M | F-60, F-61 | Range requests work. Only files in the user's scope are served. |
| F-63 | Fast search at scale | Unknown | M | none | Search under 200 ms on a library 10 times the current size. |
| F-64 | OpenSubsonic | Missing | L | F-60 to F-63 | Login, browse, search, stream, cover art, playlists and play reporting work in two named third-party iPhone clients. |
| F-65 | Transcoded copies | Partial (conversion exists, ADR-less) | M | F-62 | Original / High (AAC 256) / Space saver (Opus 160). Lossy sources never reconverted. Size-limited cache. Gapless and ReplayGain preserved. |
| F-66 | Web player | Missing | M | F-62 | Play, pause, queue, gapless where the browser allows. |
| F-70 | Live stations, server-side | Missing | L | F-62, F-40 | A station is a schedule table of times and track IDs. One supervised process per station. Idle stations cost close to nothing. Everyone tuned in hears the same position. |
| F-71 | The DJ | Missing | L | F-70 | Intros use only library facts. Generated ahead, cached, and the voice is configurable. |
| F-72 | Genre map | Missing | XL | F-22 | Positions computed on the server and stored. Only the strongest links drawn. |
| F-80 | iPhone app prototype | Missing | L | F-62 | Two tracks gapless with a clip between, screen locked, lock screen controls working. |
| F-81 | CarPlay | Missing | L | F-80 | Standard Now Playing first. Entitlement request after playback is solid. |
| F-82 | Android and Android Auto | Missing | XL | F-80 | Media3 media service. After the spec settles. |

## v3: sharing

| ID | Feature | Status | Size | Depends on | Acceptance criteria |
|---|---|---|---|---|---|
| F-90 | Guest accounts and invites | Missing | M | roles, F-61 | Invite link works once and expires. Guest sees only what the share allows. Admin can revoke at any time, and a revoked guest's sessions end immediately. |
| F-91 | Share scope | Missing | M | F-90 | A share covers one or more Storage Roots, or chosen artists or collections. Guests never see Needs attention, settings, paths or acquisition. |
| F-92 | Share limits | Missing | M | F-90, F-65 | Concurrent streams, hours per day, bitrate cap, expiry date. Defaults are conservative. |
| F-93 | Audit log | Missing | S | F-90 | Per guest: tracks played, times, source IP. Visible to the admin only. |
| F-94 | Reachability guide | Missing | S | none | README section on Tailscale node sharing. Says plainly: don't open Cantella to the internet. |
| F-95 | Guest safety review | Missing | M | F-90 | Every route and stream handler is tested to deny a guest anything outside scope (builds on F-03). Streaming-only by default; downloads are a separate switch, off by default. |
| F-96 | Friends' stations | Missing | XL | F-70, F-90 | A friend's station appears on your dial and plays your own copy by MusicBrainz ID. Data from another server never runs and never changes files. Invite-only, off by default. |

## Open questions for you

1. Is F-07 true today? I didn't check whether the container can run as root or whether it listens on all interfaces by default.
2. For sharing: who would be the friends, and do they need to download, or is streaming enough? This changes F-92 and F-95 a lot.
3. Should the first friend-reachability option be Tailscale only, or do you want to allow a reverse proxy for trusted friends?
