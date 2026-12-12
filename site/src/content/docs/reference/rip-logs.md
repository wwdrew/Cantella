---
title: Rip logs and verification
description: Reading EAC, XLD, whipper and dBpoweramp logs, placing them on discs, and checking files against them.
---

## What it does

If an album's folder holds the log your ripper wrote when you copied the disc,
Cantella reads it, works out which disc in the folder it describes, and checks
each lossless file against it. It tells you when a log reports a problem, when a
file's audio no longer matches what was ripped (bit rot, a bad copy, a different
file), and, if you allow it, how other people's rips of the same pressing compare.

Nothing is ever written to your files or logs. Rip checks belong to the **Files**
stage of an album's issues.

Where you see it:

- **An album page**: a rip section, disc by disc, with each track's verdict.
- **A file's page**: a line saying whether it matches its log.
- **Needs attention**: *Rip problems*, *Audio differs from its rip log*, and logs that couldn't be read.
- **Albums → Rip problems** (`/releases/rips`): every album with a log problem, mismatch or unreadable log.
- **Settings → Rip verification** (`/settings/rips`, Admin): schedule, concurrency and the two databases.

## How it works

### 1. Finding logs

A Release's logs are the `.log` and `.txt` files in the same folders as its lossless files, in a `Logs` or `Log` folder inside them, or above a disc folder (`CD1`, `Disc 2`). A `.txt` that isn't a rip log is ignored.
The check is by extension only (`.log`, any case). A folder's logs are read again
when any log or any lossless file changes (size, date, or audio), and not otherwise.
After a scan, logs are read once the new files have been filed under their albums,
not before.

### 2. Reading

The ripper is recognised from the log's header. Four are supported:

| Ripper | Notes |
|---|---|
| **EAC** | Any of its languages: the log is translated to English first, using the OPSnet Logchecker tables. A log can hold several sessions (re-rips appended). |
| **XLD** | Reads its CRC32 and AccurateRip signatures. |
| **whipper** | A YAML log, read by its shape. |
| **dBpoweramp** | Has no table of contents, so each track's "LBA from to" sectors give it. |

Any other `.log` file is *not a log*: it's listed as unread. Each session yields the drive, read offset,
mode, table of contents (in sectors), and per track the Test and Copy CRCs, the AccurateRip v1 and v2
checksums the ripper computed, and any problems.

Logs are also checked for tampering: EAC, XLD and whipper sign their logs, so a log is
**signed**, **edited** (the signature doesn't match, so it was changed after ripping) or **unsigned**
(older versions, or signing was off).

### 3. Placing on a disc

A log is matched to a disc by **what's in it, never its name**. A CD sector is exactly 588 samples,
so a disc fits when its files have the lengths the table of contents gives, track for track.
In order, Cantella tries:

1. **Exact**: every track's file is exactly as long as the log says.
2. **Total only**: when gaps were handled differently (prepended, not appended), the tracks' lengths
   differ but their sum matches. That fits, less surely.
3. The same two with the **data track dropped** (an enhanced CD's last entry isn't audio).
4. The same again with the **first track starting at sector 0**, when its file holds the gap before it.

If several discs fit, the file names the log records break the tie; if they still tie, the log is left
unplaced ("It fits more than one disc here"). A log that fits nothing is unplaced too ("It doesn't match
any disc here", or "Its files' exact lengths couldn't be read"). An unplaced log is shown, not used.

A **whole-disc rip** (EAC's "Selected range"; one file for the disc) places on:

- the **one file as long as the disc**, or
- once the disc is **split into tracks**, files each as long as a track, in order.

Split tracks are checked by joining them: the log's one CRC covers all of them, so each track matches when the joined
whole does. Each track also gets its place on the disc, so AccurateRip and CTDB can be asked about it.

### 4. Checking files

Each file is decoded once (ffmpeg) and its CRC32 and AccurateRip v1/v2 compared with what the log gave. It's
a **match** if any log for it agrees, a **mismatch** if a log gave checksums and none agrees, and **unverifiable**
when the log gives nothing to compare, or the file can't be (not 16-bit 44.1 kHz stereo; length unreadable; couldn't
be decoded whole). The audio is compared, never the tags, so retagging or recompressing the file doesn't matter.

A file is checked again only when its audio or what its logs say changes, when an Editor presses **Verify now**,
or when the audit interval passes.

### 5. Other people's rips (optional)

Cantella can look up the disc's table of contents (only that, never audio or names) in **AccurateRip** and **CTDB**.
Each file's checksums are compared with the submissions:

| Result | Meaning |
|---|---|
| **Accurate** | A submission matches. The confidence is how many rips agreed. |
| **Disagrees** | The database knows the pressing, but no submission matches, so even your original rip may have been off. |
| **Not found** | Neither database knows the pressing. Not a problem. |

CTDB entries ripped at another drive offset still match: each track is compared at every offset within ±2,940 samples.
Answers are asked for again when older than the audit interval (30 days when the audit is off), after a day if the
database was unreachable, and as soon as a switched-off database is turned on.

### 6. Schedule

Every checked file is checked again every **30 days** by default (0 to 365; 0 never), because bit rot changes neither size nor date,
so a scan can't see it. **Check everything now** does it immediately. **Checks at once** (1 to 32, default 1) sets how many
albums are checked in parallel.

## Examples

**An album ripped in EAC, with the log beside the flacs.** Cantella reads the log, matches its table of contents to the 11 files,
and every track says *Matches its log (EAC, ...)*. Replace one with a re-encode of different audio and that track says
*audio has changed*, the album shows under *Audio differs from its rip log*, and the other 10 still match.

**Two discs in one folder.** Each disc's log is placed on its own disc by track lengths, whatever the logs are named. A log named
`(2).log` that describes disc 1 is placed on disc 1.

**One long file, then split.** A Horrorscope-style rip is one FLAC plus a cue sheet and an EAC "Selected range" log. Before splitting,
the log places on the one file. After splitting, it places on the 11 tracks, and each track matches when the 11 joined give the log's CRC.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Logs named opposite to their discs | Placed by contents, not name | ✅ `rip_logs_test` "placed on the disc they describe, whatever they're named" |
| Two discs with the same lengths | File names in the log decide; else left unplaced | ✅ `placement_test` "two discs of the same lengths" |
| Log fits nothing | Unplaced: "It doesn't match any disc here" | ✅ `placement_test` "nothing fitting" |
| Files' lengths unreadable | Unplaced with its own message | ✅ same test |
| Enhanced CD (data track last) | Table tried without it | ✅ `placement_test` "an enhanced CD's data track" |
| First track's file includes the gap | Tried from sector 0 | ✅ `placement_test` "a first track whose file includes the gap" |
| Gaps prepended, not appended | Only totals match; still places | ✅ `placement_test` "gaps handled differently" |
| Whole-disc rip, one file | Places on the file as long as the disc | ✅ `rip_logs_test` "a whole-disc rip is placed on the file" |
| Whole-disc rip, split into tracks | Places on the tracks; checked joined | ✅ `placement_test`, `rip_verification_test` "split into tracks" |
| Whole disc rip where a two-track disc's total equals one track | Track-for-track fit is tried first | ◐ covered by the split placement test's two-track fixture |
| Log after the new files are catalogued | Read again, not thrown away | ✅ `rip_logs_test` "read again once new files are catalogued" |
| Logs unchanged | Not read again | ✅ `rip_logs_test` "the sweep reads logs when they appear or change, and not otherwise" |
| Non-rip `.log` file | Listed as unreadable | ✅ `parser_test` "other text files aren't logs", `rips_live_test` "lists .log files that couldn't be read" |
| EAC in another language | Translated first | ✅ `parser_test` "other languages" |
| EAC re-rip appended (several sessions) | Each session placed separately | ◐ fixture `eac-sessions.log`; no placement test |
| Aborted EAC track | A problem | ✅ `parser_test` "an aborted EAC track" |
| Test and Copy CRCs differ; XLD read errors | Problems on the log | ✅ `parser_test` |
| Log edited after ripping | "Edited after ripping" problem | ◐ signatures in fixtures; `rips_live_test` shows the problem |
| Retagged or recompressed file | Still matches (audio compared) | ✅ `rip_verification_test` "retagging doesn't matter" |
| Changed audio, same length | Mismatch | ✅ same test |
| Not CD audio (24-bit, 48 kHz, mono) | Unverifiable: "It isn't CD audio" | ✅ `rip_verification_test` "not CD audio can't be checked" |
| File unchanged and log unchanged | Not decoded again | ✅ `rip_verification_test` "isn't decoded again" |
| CTDB entry at another offset | Still agrees | ✅ `rip_verification_test`, `offset_search_test` |
| Database switched off | Not asked | ✅ `rip_verification_test` "a database switched off isn't asked" |
| Database unreachable | Retried after a day | ◐ `databases_test` "not answering"; no test of the retry timing |
| Hidden track (track 0) | Left out of placement | ❌ |
| Log in a `Logs/` subfolder | Found | ✅ `rip_logs_test` |
| Log above a disc folder | Found, and placed on its disc | ❌ |
| `.txt` rip log | Read; other text ignored | ✅ `rip_logs_test` |
| Release with only lossy files | No logs read | ❌ |
| dBpoweramp insecure rips | Fixture is a guess (no real log) | ◐ |
| Several logs for one file | Matching any one is enough | ◐ implied; no direct test |
| Audit interval 0 | Never re-checked; lookups refresh every 30 days | ❌ |
| Settings out of range (366 days; 0 or 33 at once) | Rejected | ❌ |

## Tests

| File | Proves |
|---|---|
| `test/cantella/rip_logs/parser_test.exs` | Each ripper's log is read; languages; problems; non-logs |
| `test/cantella/rip_logs/placement_test.exs` | Every placement rule, including split whole-disc rips |
| `test/cantella/rip_logs/checksums_test.exs` | AccurateRip v1/v2 excluding outer sectors; chunk-size independence |
| `test/cantella/rip_logs/offset_search_test.exs` | CTDB offset matching |
| `test/cantella/rip_logs/databases_test.exs` | AccurateRip and CTDB answers parsed; asking, not-known, not-answering |
| `test/cantella/rip_logs_test.exs` | The sweep, placement on real files, re-reading after cataloguing |
| `test/cantella/rip_verification_test.exs` | Match, mismatch, retagging, unchanged files, CTDB offsets, split rips |
| `test/cantella_web/live/rips_live_test.exs` | The album's rip section, file page, problems list, attention counts |
| `test/fixtures/rip_logs/` | Real EAC, XLD and whipper logs (MIT/Unlicense); dBpoweramp written for the tests |

## Gaps

1. **Where logs are searched**: the album's own folders, their `Logs` folders and the folder above a disc folder; nowhere deeper.
   Decide whether that's intended, then test it either way.
2. **EAC re-rip sessions** aren't tested through placement and verification, only through the parser fixture.
3. **Settings limits** (audit 0–365, concurrency 1–32) have no tests for their edges.
4. **Hidden track 0** is excluded from placement with no test saying what happens to a log that lists it.
5. **No real dBpoweramp log** with an insecure rip has been seen.
6. **Lookup retry timing** (a day after an unreachable database) isn't tested.
