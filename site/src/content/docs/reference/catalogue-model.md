---
title: "The catalogue: artists, albums, tracks and grouping"
description: How files become Artists, Releases, Tracks and Recordings, and how editions group into albums.
---

## What it does

After files are read, Cantella **catalogues** them: it builds Artists, Releases (a specific edition of an album), Tracks,
Recordings and Release Groups (an album across all its editions) **from the tags in the files**. The catalogue is a view of
your files, rebuilt whenever they change. Outside sources (MusicBrainz, Discogs) can confirm or add details, but files decide
what you hold (ADR-0011).

Where you see it: **Artists**, **Albums** (`/releases`), an album's page, an artist's page, and everywhere a release is named.

## How it works

### Releases

A file's Release is decided by:

1. its **MusicBrainz release ID**, if the tags carry one; otherwise
2. its **album artist, album title and year**.

A compilation with no album artist belongs to **Various Artists**. Discs are part of one Release, so a two-disc album is one
Release with Disc 1 and Disc 2.

**Mixed years in one folder.** A compilation is often tagged with each song's own year, and a deluxe edition's bonus disc with the
year it was added. In one album folder those are still one Release, dated by the latest year, unless two tracks claim the same disc
and track number or the catalogue numbers, barcodes or media differ.

**Catalogue numbers stuck in the title.** A title ending in a catalogue-number bracket, such as `Blackjazz (INFECT 10CD)` or a folder
named `Blackjazz [IOGMAR 016]`, has the number peeled out into the catalogue-number field so each edition is its own Release,
not several FLAC "copies" of one. Brackets that aren't catalogue numbers, such as `(Live)`, `(2024 Remaster)`, years and small numbers,
stay in the title.

**One MusicBrainz ID, several albums.** Box-set rips can carry one release ID on different albums. When two albums share an ID and
clash on the same disc and track number, the album with most files keeps the Release and the others each get their own. Discs
with their own names under one ID stay together.

### Albums without an album artist

When a file has no album artist and no MusicBrainz release ID, its album is credited to the artist on **at least half** of the album's
tracks, counting files in the same folder (disc folders such as `CD1` count as one) with the same title and year (ADR-0007).
A tie goes to the artist of the earlier track. If nobody reaches half, the album is by Various Artists. The folder only decides the
credit, never the grouping, so `flac/Low/` and `mp3/Low/` are still one album held twice.

### A disc ripped as one file

A disc ripped to one file often has no tags. Its cue sheet's title, performer, date and genre place it; a file's own tags win over the
cue. This is what lets a disc image be listed and offered for splitting (see Splitting).

### Tracks and Recordings

- A **Track** is a position on a Release: disc and track number, or the title when there's no number. A retitled file keeps its Track
  (matched by title case-insensitively).
- Two files on one Track are a **Duplicate** (same file type) or **Copies** (different types).
- A **Recording** is one per Track, unless Tracks carry the same **MusicBrainz recording ID**. Recordings are never merged on tag text
  (ADR-0003). Files with no album get a Recording but no Track.
- Re-cataloguing after a tag change moves the file to its new place without leaving duplicates, and removes anything left with no files.

### Artists

- An Artist is made from the album artist or track artist. Names compare Unicode-normalised, lower-case, with single spaces.
- **Sort name**: "The Cult" sorts under **C** by default (as MusicBrainz and most players do), or under T with one library-wide setting.
- Two Artists made for one person (same name, one with a MusicBrainz ID and one without) are **folded** together: a file carrying the ID
  brings in the same-named Artist that lacks it; **Artists → Duplicates** lists the rest for an Editor to merge. Merging moves releases, tracks,
  recordings, release groups, tag changes and downloads to the kept artist, which keeps its ID, keeps what an outside source said only
  where the kept artist has nothing, and never touches files.
- An Editor's "not a duplicate" decision is remembered.

### Split credits

A credit like "Korn & The Dust Brothers" or "The Young Gods and Dälek" is **not one artist**. Cantella decides, in order:

1. the files' own separate-artists tags (Picard's `ARTISTS`);
2. MusicBrainz: is the whole credit an artist (Simon & Garfunkel stays whole)? If not, is every part one?
3. otherwise it's left **unsure** for an Editor to split by hand (or declare whole).

A split credit keeps its name on its tracks. Each artist in it lists the track under *appears on*, and the credit itself isn't listed as an
artist. Nothing is written to files. Discogs and MusicBrainz connect pages skip split credits and look for the artists inside.

### Release Groups (albums across editions)

Releases are grouped into one album when their tags share a **MusicBrainz release group ID** or **Discogs Master ID**, when they are editions
split from one Release by their Edition details (including reissues whose years differ), or when an Editor says **Same album as…**.
**Never by title alone** (ADR-0011). **Not the same album** keeps two Releases apart whatever their tags say.

Where tags and an Editor disagree, the Editor's choice stands and the pair waits in **Needs attention** until they **keep** their choice or
**follow the tags**. Tags that disagree among themselves (one Master, two release groups) don't group either, and wait the same way.
Regrouping runs after every cataloguing and every choice, and keeps a group's id while most of its Releases stay in it. One held edition opens
that Release; several open an album overview listing each.

### Edition details

What tells one edition from another is its **label, catalogue number, barcode, media and country** (see the glossary). A missing detail never
splits editions; differing details do. A catalogue number written in a path or comment, however spaced, counts as a mention and can make an edition
agree (see Matching).

### Releases that no catalogue will list

An Editor can mark a Release **uncatalogued**: your own recordings, custom remasters, fan edits, needle drops, bootlegs. Marking removes its
edition searches and links and none are made until it's unmarked. It can still be a version of a real album through "same album", and the
Discography checklist shows it there without counting it. Cantella only **suggests** the mark, from a folder name such as "(Custom Remaster)", a
`RELEASESTATUS=bootleg` tag, or every connected source having looked and found nothing; the hint can be dismissed.

### Albums split by two release IDs

If an album got two release IDs in its files and was catalogued as two Releases, **Merge** gives the smaller Release's files the larger one's ID
as a single Tag Change an Editor previews and can undo.

## Examples

- **Blackjazz with 2 discs in `CD1`/`CD2` folders**: one Release, two discs. The folder majority gives it Shining as album artist if every file lacks one.
- **A "feat." track on an album with no album artist**: the album stays one Release credited to the artist on at least half the tracks.
- **`Low (INFECT 10CD)` and `Low (INFECT 10LP)`**: two editions, one album.
- **"The Young Gods And Dälek"**: split by MusicBrainz into two artists. Dälek, who has no album under their own name, still appears in Artists.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Multi-disc album | One Release | ✅ `catalogue_test` "across discs" |
| Compilation, no album artist | Various Artists | ✅ `catalogue_test` |
| No album artist, one artist | By its track artist | ✅ `catalogue_test` |
| A guest on one track | Doesn't split the album | ✅ `catalogue_test` |
| Half the tracks have no artist | Various Artists | ✅ `catalogue_test` |
| Disc folders `CD1`/`CD2` | Count as one folder | ✅ `catalogue_test` |
| Tie for the credit | The artist of the earlier track | ✅ `catalogue_test` |
| Same title, different folder and artist | Stay apart | ✅ `catalogue_test` |
| Same MusicBrainz recording ID | Share a Recording | ✅ `catalogue_test` |
| Two files of one Track | A Duplicate | ✅ `catalogue_test` |
| Tag change | Moves file, no duplicates | ✅ `catalogue_test` |
| No album tag | Recording, no Track | ✅ `catalogue_test` |
| Retitled file (case change) | Keeps its Track | ✅ `catalogue_test` |
| Nothing uses a Track any more | Removed | ✅ `catalogue_test` |
| Catalogue number in title | Peeled out | ✅ `names_test` (several cases); `grouping_test` |
| `(Live)`, `(2024 Remaster)`, years | Kept in title | ✅ `names_test` |
| Digits-only catalogue number | Peeled | ✅ `names_test` |
| Box set sharing one release ID | Separate albums; the largest keeps the Release | ✅ `shared_release_id_test` |
| A split album's title is edited | Keeps its Release | ✅ `shared_release_id_test` |
| Discs with own names under one ID | One Release | ✅ `shared_release_id_test` |
| Same-named artists, one with MBID | Folded | ✅ `artist_merge_test` |
| Merging two artists | All releases end on the kept one | ✅ `artist_merge_test` |
| Sort name "The …" | C by default; T if asked | ✅ `sort_name_test` |
| Editions group by IDs, never title | Yes | ✅ `grouping_test` |
| Differing edition details | Separate editions; missing never splits | ✅ `grouping_test` |
| Catalogue numbers in folder names | Editions, not FLAC copies | ✅ `grouping_test` |
| One folder, a different year on each song | One album, dated by the latest | ✅ `mixed_years_test` |
| Editing an edition's catalogue number | Keeps its Release | ✅ `grouping_test` |
| One Master, two release groups | Waits for an Editor | ✅ `grouping_test` |
| "Not the same album" | Apart until tags followed | ✅ `grouping_test` |
| Reissues with different years | One album | ✅ `grouping_test` |
| "Same album as…" | Groups; keeping settles it | ✅ `grouping_test` |
| Collaboration split by tags, then MusicBrainz | Real names stay whole | ✅ `collaborations_test` |
| Editor splits / unsplits by hand | Yes | ✅ `collaborations_test`, `artist_split_live_test` |
| An artist in a split stays while its credit does | Yes | ✅ `collaborations_test` |
| Credit joined by "and", "&", "feat." etc. | Parts found | ◐ `collaborations_test` "a name's parts" |
| Uncatalogued hint (folder, tag, nothing found) | Suggested until dismissed | ✅ `uncatalogued_test` |
| Marking uncatalogued | Links and searches go | ✅ `uncatalogued_test` |
| Two release IDs, one album | Merge into one | ✅ `release_merge_test` |
| Merge with no ID to share | Refused | ✅ `release_merge_test` |
| Cue sheet places an untagged disc | Album from cue | ✅ `files_outside_catalogue_test` |
| Artist merge when both have a Discogs link | Kept's wins; other's dropped | ◐ implied by `artist_merge_test`; not isolated |
| Release Group id kept while most Releases stay | Yes | ❌ |
| Unicode names (ä, ß, case folding) comparing equal | Yes | ❌ |
| A very large box set (50+ discs) | Not specified | ❌ |
| "Not a duplicate" decision survives a re-scan | Yes | ❌ |
| Two creates at once of the same artist | Serialised by a database lock | ❌ |

## Tests

`catalogue_test`, `catalogue/grouping_test`, `catalogue/names_test`, `catalogue/shared_release_id_test`, `catalogue/artist_merge_test`,
`catalogue/release_merge_test`, `catalogue/sort_name_test`, `collaborations_test`, `uncatalogued_test`, `files_outside_catalogue_test`,
`cantella_web/live/artist_split_live_test`, `cantella_web/live/release_groups_live_test`.

## Gaps

1. **Unicode name comparison** is the basis of artist identity and has no direct tests for accents and case folding.
2. **Release Group id stability**, which keeps links and history on regroup, is described in code but untested.
3. **"Not a duplicate"** persistence and **merge precedence** between two Discogs/MusicBrainz links aren't isolated in tests.
4. **Very large or odd albums** (box sets of many discs, hidden tracks, track 0) have no tests.
5. **The lock** that keeps overlapping cataloguing jobs from creating the same artist twice has no concurrency test.
