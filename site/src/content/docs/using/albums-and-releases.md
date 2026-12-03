---
title: Albums and releases
description: "Browse your albums, and work on a Release: tags, covers, links, renaming, converting and undo."
---

An **album** is a Release Group (*Blackjazz*, whatever the label or format). A
**Release** is one edition you hold (*the 2010 Indie Recordings CD*). Editions
of one album share a cover.

## The Albums screen

Everything you hold, as a cover grid or a list. Search albums and artists; sort;
narrow by **format family** or **library** (Storage Root); jump with the **A–Z
rail**. **Select** switches to multi-select, so you can act on several albums
at once (for example, convert them). Opened from
[Metadata → Completeness](/Cantella/using/metadata/#completeness), it lists
only the Releases missing a given field, or whose files hold it differently.

If you hold more than one edition of an album, opening it first shows the
**editions** to choose between. With one edition it goes straight to that
Release.

## A Release page

Everything about one edition, on one page:

- **Header**: cover, artist, title, how you hold it ("Held as FLAC…"), and
  *You also own this on* when Copies exist in other formats. Buttons:
  **Edit tags**, **Revert tags…**, **Move tracks…**, **Rename files…**,
  **Convert…**, **Mark as uncatalogued…**. If an upgrade is Wanted, or the
  album can be upgraded, **Want an upgrade** is here too.
- **Issues**: whatever is wrong with this Release, each fixed in place. See
  [Fixing issues](#fixing-issues).
- **Tracks by disc**: expand one for its files, technical details and history
  (see [Files](/Cantella/using/files-and-history/)). *Duplicate* marks two
  files holding the same track in the same format and quality.
- **Values**: the catalogue's values for this Release (album, date, label,
  catalogue number, barcode, country, genre and so on), with a **Locked**
  marker where you've locked one.
- **Other editions in your library**, with *Same album as…* and *Not the same
  album* to group or separate them.
- **Rip summary**, **ReplayGain** and **Links** sections when they apply.
- How the latest **Tag Change** and **Rename** went, with **Undo**.

## Editing tags

**Edit tags** opens a form in place. You edit the Release, not file by file:
album fields, per-track title, artist, artist sort, composer and ISRC, and
other tags. Cantella works out what each file needs and **writes to every file
of the Release, including its Copies**, after you've checked a preview of what
each file will get. Fields that differ between files show as *Mixed*, and you
can use one value for all.

Other tags Cantella doesn't edit are *kept exactly as they are*.

### How writing keeps your files safe

Each file goes through the same cycle: check it hasn't changed since Cantella
last read it; make sure a Tag Snapshot exists; write to a hidden copy; read the
copy back and verify it; check the audio is untouched; then swap it in
atomically. A file that fails is left exactly as it was, and its edit waits as
an *Unwritten* change you can **Write** or **Discard**.

### Locking fields

**Lock** a field (or the whole Release) and Cantella never suggests or changes
it, such as a genre you've curated by hand. To edit a locked field you unlock
it first. If another tool changes a locked field, Cantella flags it to **put
back** or **keep**, and writes nothing by itself. Locks live in Cantella only,
never in your files.

## Suggested values

Where Discogs and MusicBrainz hold something your files leave empty or hold
differently, Cantella shows a **Suggested value**, naming every source that
holds it. When sources disagree, you pick one. For each suggestion:

- **Preview writing these** shows exactly what would change.
- **Keep mine** remembers your value, for every source, until it changes.

Nothing is written until you accept. Suggestions that need a decision are
gathered under [Metadata → Suggested values](/Cantella/using/metadata/).

## Linking an edition

Cantella finds which Discogs and MusicBrainz release your files are from, using
barcode, catalogue number, year and track count. It links by itself **only when
exactly one release matches on a barcode or catalogue number and nothing else
disagrees**. Anything less certain waits for you, with the evidence shown. You
can also search by text or paste a link. A release you unlink or turn down is
never linked again by itself. Links live in Cantella's database, not your
files.

## Uncatalogued releases

If no catalogue will ever list a Release (your own recording, a custom
remaster, a fan edit, a needle drop, a bootleg), choose **Mark as
uncatalogued…**, say what it is and where it came from. Cantella then stops
looking for its edition. It's kept in Cantella only. You can make it an
ordinary Release again at any time.

## Moving tracks

**Move tracks…** merges this Release into another, splits tracks into a new
Release, or moves some across. Tick tracks (ticking every one is a merge),
optionally limit to one file type, pick an existing Release or a new one, and
preview what's written to each file. It's a Tag Change (the files' album
details change), so it can be undone; it doesn't move files on disk.

## Renaming files

**Rename files…** moves a Release's files to the paths its **Naming Pattern**
gives. Each file is previewed old → new. Nothing is overwritten: a name that's
taken is skipped, and a file that would have to cross disks stays where it is.
The files keep their identity, history and Tag Snapshots. Artwork, cue sheets
and other files in the folder follow when all the audio goes to one new
folder, and folders left empty are removed. Every rename is recorded and can be
undone; see [Rename history](/Cantella/using/files-and-history/#rename-history).

Under **Advanced** you can type a pattern for this Release alone. The pattern
uses MusicBrainz Picard's scripting syntax. `%album%` is replaced by the
Release's value, `/` starts a new folder, and `$num(%tracknumber%,2)` pads the
track number to `01`, `02`… The library pattern is set in
[Metadata rules](/Cantella/settings/metadata-rules/).

## Converting to other formats

**Convert…** makes **Copies**: pick a Storage Root and a format, preview each
Copy (converted, copied as it is, or skipped, and why) against the root's free
space, then convert them together. Lossy files are copied as they are and never
converted to another lossy format; nothing is raised above its source quality.
Originals are never touched, and a Copy is never overwritten. The quality of
each target is set in [Conversion](/Cantella/settings/conversion/).
**Metadata → Copies** shows whether your Copies still match their originals.

## Covers

Choose the cover from one gallery of every picture it could use, grouped by
where it lives (your files, your folder, your edition, found online), with the
folder and the embedded copies picked apart. The change is previewed, recorded
as an **Artwork Change**, and can be undone as a whole.

## Reverting

**Revert tags…** (on a Release, Artist or file) shows its tag history with
*Undo just this*, *Back to before this*, *Undo the last change* and *Back to how
it was found*. Every option is previewed first. Restoring uses the file's Tag
Snapshot and is refused unless the audio is still exactly the same.

## Fixing issues

On a Release page (and on an artist's page or an album) each problem has a fix
right there: waiting tag changes to write or discard, file names, ReplayGain,
artwork, rip checks, links, "is this the same album?", and changed locks.
Anything written is previewed first, and a fix running in the background shows
as such. Viewers can see issues but only Editors can fix them.

## Saving a view

When a search or filter is on, **Save view** (top right of the toolbar) names it
and keeps it. Your saved views are under **Views**, one click each. A view is
the page's own search and filters, so it stays current as the library changes:
"Lossless by Pantera" shows whatever matches today. You can also save a
**Metadata** filter, such as Releases with no MusicBrainz release. Views are
yours alone; other users don't see them. Delete one with the ×.
