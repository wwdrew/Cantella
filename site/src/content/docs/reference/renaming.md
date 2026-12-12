---
title: "Naming patterns and renaming"
description: How files are named from a Picard-style pattern, previewed, renamed only on request, and undone.
---

## What it does

Files stay where they are until an Editor asks to **rename** them. Cantella works out each file's new path from a **Naming Pattern** written in MusicBrainz Picard's scripting syntax
(ADR-0010), shows old → new in a preview, then moves the files **inside their own Storage Root**, keeping every file's identity, history and Tag Snapshots. Renames can be undone.
The names follow the **catalogue**, so they reflect edits that haven't reached the files yet.

Where you see it: an album's **Rename** page (`/releases/:id/rename`), the Finishing stage's *file names* issue, **Renames** (`/renames`), **Settings → Metadata rules** (patterns) and Needs attention (interrupted renames).

## How it works

### Patterns

A pattern uses Picard's syntax: `%variable%`, `$function(arg, …)`, `\` to escape the next character, and `/` between folders. Line breaks are ignored so long patterns can be spread across lines.
The default is Picard's:

```
$if2(%albumartist%,%artist%)/$if(%albumartist%,%album%/,)$if($gt(%totaldiscs%,1),$num(%discnumber%,2)-,)$if($and(%albumartist%,%tracknumber%),$num(%tracknumber%,2) ,)$if(%_multiartist%,%artist% - ,)%title%
```

giving `Shining/Blackjazz/01 Existential Fear Test.flac`, with a `1-` disc prefix on multi-disc albums and the artist added on compilations.

**Functions**: `if if2 noop num eq ne gt gte lt lte and or not left right len lower upper replace trim firstalphachar`. Any other function is an **error**, never silently dropped.
An unknown variable is empty, as in Picard.

**Variables** (named as in Picard): album, albumartist, albumartistsort, artist, artistsort, title, date, originaldate, originalyear, genre, compilation, tracknumber, totaltracks, discnumber, totaldiscs,
discsubtitle, label, catalognumber, barcode, media, releasecountry, releasetype, releasestatus, language, script, comment, musicbrainz_albumid, and file variables `_extension`, `_filename`, `_bitrate`,
`_bits_per_sample`, `_sample_rate`, `_channels`, `_length`, `_multiartist`. Two are Cantella's: **`%_verified%`** is "1" for a Release with a rip log, and **`%releasetype%`** falls back to the linked MusicBrainz release's
type when the file isn't tagged with one.

**Safety**: a `/` inside a value becomes `_` (values can't add folders). Names are made safe on any system: `\ : * ? " < > |` and control characters become `_`, leading dots (hidden files) too, trailing dots and spaces go,
and each name is shortened to 255 bytes keeping the extension. A path can never leave its Storage Root.

### Which pattern applies

In order: a **one-off pattern** typed for this rename (not saved); the **Release's own** pattern (for names the library pattern can't give, such as a "(Custom Remaster)" folder); the **Storage Root's own** pattern; the **library** pattern.
Blank clears an override. A pattern that doesn't parse is rejected with why. Editors set a Release's pattern; Admins the library's and roots'.
Settings has a **live preview** against sample files (a multi-disc album, a compilation, and others).

### The plan

For each Release the plan lists per Copy: files to rename (**from → to**), **other files** that follow, files **skipped** with a reason, an unchanged count and notices. Rules:

- **Nothing is ever overwritten.** A name taken by a file on disk, or by another file in the same plan, is skipped.
- A file is only ever **renamed**, never copied and deleted, so one that would have to cross disks stays put.
- **Missing files** and files in **read-only roots** stay; an empty resulting name is an error.
- Files with a **track number only in their file name** (not in their tags) can't be named yet; the plan won't rename them (the Finishing stage lists them as *can't be named yet*).
- **Other files** in a folder (cover art, cue sheets, a `Scans` folder) follow **only when all the folder's audio goes to one new folder**; if the folder's audio splits up, they stay.
- Folders left **empty**, or holding only `.DS_Store` or `Thumbs.db`, are removed.

### Doing and undoing it

An approved plan becomes a **Rename**, carried out by a background job in the tags queue (never while tags are being written to the same files). While a Rename runs in a root, **scans wait** so they don't see files half-moved.
Each file ends `renamed`, `skipped` (with reason) or `failed`.

**Undo** plans the reverse: each file goes back unless it has moved or been renamed since, or its old name has been taken; folders it removed come back as files return. Undo is a Rename of its own.

**Interrupted**: if the app stops mid-rename, the next start marks the Rename interrupted after recording any file that did reach its new name. It waits in **Needs attention**, and an Editor can **finish** it or **undo** it.

## Examples

- **A bootleg in a folder called `Overkill - Horrorscope (Custom Remaster)`.** Give the Release its own pattern that keeps the suffix; the library pattern is untouched.
- **A multi-disc set.** Files go to `Artist/Album/1-01 Title.flac` and `2-01 Title.flac`.
- **Two tracks with the same title and number after tagging.** The second is skipped ("name taken") and listed.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Picard default: artist/album/track title | Yes | ✅ `naming_test` |
| Multi-disc prefix; compilation artist prefix | Yes | ✅ `naming_test` |
| `/` in a value; unsafe characters | `_`; made safe | ✅ `naming_test` |
| Pattern can't leave the root | Enforced | ✅ `naming_test` |
| Long names shortened, extension kept | Yes | ✅ `naming_test` |
| File and edition variables | Yes | ✅ `naming_test` |
| Release type/status from tags; fallback to MusicBrainz type | Yes | ✅ `naming_test` |
| `%_verified%` with a rip log | "1" | ✅ `naming_test` |
| Root pattern, else library | Yes | ✅ `naming_test` |
| Variables, text, folders | Parsed | ✅ `pattern_test` |
| Line breaks, backslash escapes | Yes | ✅ `pattern_test` |
| Conditionals, logic, numbers, text functions, nesting | Yes | ✅ `pattern_test` |
| Commas/parentheses outside functions are text | Yes | ✅ `pattern_test` |
| Mistakes reported, never dropped | Yes | ✅ `pattern_test` |
| Release's own pattern replaces the root's | In preview and mismatch count | ✅ `renaming_test` |
| One-off beats it | Yes | ✅ `renaming_test` |
| Pattern doesn't parse / blank | Rejected / cleared | ✅ `renaming_test` |
| Only Editors set it | Enforced | ✅ `renaming_test` |
| Track number only in file name | Not renamed | ✅ `renaming_test` |
| Rename, other files follow | Yes | ✅ `renaming_test` |
| Never overwrites; same name twice | Skipped | ✅ `renaming_test` |
| Folder's audio splits up | Others stay | ✅ `renaming_test` |
| Undo, skipping files moved since | Yes | ✅ `renaming_test` |
| Missing files, read-only roots, empty name | Stay / error | ✅ `renaming_test` |
| Interrupted rename | Recorded, attention, finishable | ✅ `renaming_test` |
| Scan waits during a rename | Yes | ✅ `renaming_test` |
| Rename from the Issues card | Without leaving | ✅ `issues_live_test` |
| Case-only rename on a case-insensitive filesystem | Not specified | ❌ |
| Names with emoji, RTL text, combining characters | Not specified | ❌ |
| Total path length limits (Windows shares, 4096) | Only 255 per component | ❌ |
| Cross-device rename | Stays put | ❌ |
| Undo after a folder was recreated | Not specified | ❌ |
| Rename while another Editor retags | Queue ordering only | ❌ |
| Functions: `left`, `right`, `len`, `replace`, `trim`, `firstalphachar` individually | Listed as supported | ◐ "text functions" test groups them |
| Hidden track (track 0) naming | Not specified | ❌ |

## Tests

`naming_test`, `naming/pattern_test`, `renaming_test`, `cantella_web/live/issues_live_test`, `metadata_rules_live_test`, `cantella_web/live/renaming*` (if present).

## Gaps

1. **Case-only renames** on case-insensitive filesystems (macOS, SMB) and **whole-path length** limits aren't handled or tested.
2. **Exotic Unicode** in names isn't tested.
3. **Undo after intervening changes** is tested for moved files, not for recreated folders.
4. **Picard parity**: only the listed functions are supported; commonly used Picard functions missing include `$set`, `$get`, `$rreplace`, `$substr`, `$title`, `$initials`, `$sortname`. Decide how far to go.
5. **No rename-everything**: renaming is per Release; there's no library-wide "apply the new pattern to all albums" (by design: files move only on explicit request).
