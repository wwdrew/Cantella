---
title: "Linking to MusicBrainz and Discogs"
description: How Cantella identifies your albums and artists in outside sources, when it links by itself, and when it waits for you.
---

## What it does

A **link** ties one of your Releases or Artists to the same thing in **MusicBrainz** or **Discogs**. Links are the basis for suggested values,
discography checklists and artwork. They live in the **database only**: linking never changes a file. Either source works alone or beside the other
(ADR-0011).

There are four kinds of release link, in order of precision:

| Source name | What it names | Gives |
|---|---|---|
| `musicbrainz` | One MusicBrainz release (an edition) | Everything: title, artist, date, label, catalogue number, barcode, country, media, tracklist |
| `discogs` | One Discogs release (an edition) | The same, from Discogs |
| `musicbrainz_album` | A MusicBrainz release group (the album) | Only what's true of the album: title, artist, original date, type |
| `discogs_master` | A Discogs Master (the album) | Title, artist, year, genres, tracklist when its length matches |

An **album** link is made when the edition can't be told; it stands aside once an edition is linked. Which of MusicBrainz and Discogs leads is the
**main source** (see Suggested values).

Where you see it: **Albums → Needs linking** pages (`/releases/musicbrainz`, `/releases/discogs`), an album's links section, the **Match N artists to
Discogs** button on Artists (`/artists/discogs`), and Needs attention.

## How it works

### Link status and origin

Each link has a **status**: `linked`, `rejected` (turned down; never made again by itself), `conflict` (something disagrees; waits for you) or
`not_found` (looked and found nothing). And an **origin**: `tags` (an ID in the files), `confirmed` (an Editor), `added`, `candidate` (chosen from a
list), `matched` (Cantella decided), `crossed` (the other source named it), or `disc_id` (from a rip log).

Rules that always hold: a link **never replaces another by itself**; a **rejected link is never made again by itself**; an Artist is **never linked
from a name search alone**.

### 1. From tags

If a Release's files carry a **MusicBrainz release ID** or a **Discogs release ID**, it links from them (Discogs accepts a plain number in
`DISCOGS_RELEASE_ID` or `DISCOGS`, or a `discogs.com/release/…` URL in a URL tag; free-text notes don't count). If files disagree with each
other, nothing links and the Artist gets candidates instead. A tag ID whose link you removed leaves a note and is **not** linked again.
If a different link is already in place, it's kept and the clash waits in Needs attention.

### 2. Finding the edition when tags have no ID

Cantella asks each source for candidates and **compares** each with what your Release says about itself:

- MusicBrainz: first the **rip log's disc ID** (see below); then, if AcoustID identified the audio, the releases holding all of its recordings with the
  same track count; otherwise a search by **barcode**, then **catalogue number** (with the label, or else the artist), then **title and artist**.
- Discogs: **barcode**, then **catalogue number** (with the label, or the artist), then the **versions of its Master** when the tags give one, then **title and
  artist**.

Comparing produces, per candidate, the details that **agree** and **disagree**: disc ID, recordings, disc layout, barcode, catalogue number, tracklist
titles, track lengths, label, track count, media, country, year. A detail either side lacks counts as neither. Spacing and case are ignored and country
names and codes are understood. Track lengths agree within **5 seconds** and never veto (Discogs times are rough).

The **match score** (0–100) weights what agrees against what disagrees: disc ID 10, recordings 8, barcode 6, catalogue number 6, tracklist 5, disc layout 4,
lengths 3, label 2, track count 2, media 1, country 1, year 1; a disagreement counts one and a half times. It's a guide for sorting, not a probability.
80 and over is **likely**, 50 and over **possible**, else **unlikely**.

### 3. When Cantella links by itself

Only when it is **sure**:

1. A single candidate agrees on the **disc ID** and nothing blocks → link (several pressings share a disc: a **barcode or catalogue number** must pick exactly one).
2. Otherwise exactly one candidate matches on a **barcode or catalogue number** and nothing else disagrees (track lengths aside).
3. Otherwise exactly one candidate holds the Release's **fingerprinted recordings** and nothing disagrees.

Anything less certain **waits for an Editor** with the evidence shown. Nothing found waits too, so you can free-text search or paste a link. A release
you've turned down stays marked and is listed last.

### 4. Choosing, turning down, pasting

An Editor can **choose** a candidate, say **None of these** (turned down; Cantella won't suggest them again, but *Search again* shows them marked), **paste a
link** (named from the source), or run a **free-text search**. **Search again** re-asks, showing turned-down releases too.

### 5. Albums when the edition can't be told

If every viable candidate belongs to one MusicBrainz release group (or one Discogs Master), and the album is a likely match, the **album** is linked and gives
album-level facts. If the candidates are of several albums, you choose from the albums. When an edition link is removed, the album it belonged to stays.
A Master that lists a different number of tracks than the Release has has its tracklist left out, so a suggestion never numbers the wrong track.

### 6. Disc IDs from rip logs (#207)

The rip log's table of contents gives a **MusicBrainz disc ID** that names one pressing's exact track layout. An exact match makes those releases the
candidates; when nobody has added this disc ID, MusicBrainz is asked for releases with nearly the same layout (**near**, not proof). Multi-disc sets must
agree on one release. For a Release **already linked** by anything but its disc ID, the log is checked once: if the disc is exactly one other release, it's offered as a
**conflict from the rip log** to settle (use the log's, or keep yours), unless turned down before. Never relinks by itself.

### 7. Artists

Artists link from IDs in tags, from the album's credit when no edition is sure (the credit's artist, by the name the source gives, must match yours), or by
an Editor confirming a **candidate** found by name. Discogs names compare without the "(2)" disambiguation and ignoring punctuation ("Shining (2)" is "Shining").
Artists with no Discogs link have their albums matched first. Split credits are never searched; the artists inside are (see the catalogue page).

### 8. Cross links

When MusicBrainz knows the Discogs release for a release it linked, Cantella can learn the Discogs release (origin `crossed`).

### 9. Searching again

Searches that are still waiting (or found nothing) and weren't turned down are tried again quietly in the background at upgrades, and again for an album after its files
change in a way that disagrees on track count (for example a disc image split into tracks). Searches are paced by rate limits (see Activity).

## Examples

- **Blackjazz with a barcode in its tags.** One Discogs release matches the barcode and nothing disagrees → linked by itself, origin `matched`.
- **Horrorscope, a rip with a log.** The log's disc ID names the Japanese AMCY-287 pressing; its catalogue number agrees → linked, origin `disc_id`.
- **Two pressings share a catalogue number.** Waits for an Editor, both candidates shown with the evidence.
- **A bootleg.** Mark it uncatalogued and it's never searched.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Release ID in tags (MusicBrainz) | Links with its Artist | ✅ `music_brainz_test` |
| Discogs ID as number or URL | Read | ✅ `discogs_test` |
| Files disagree on the ID | Nothing links; Artist gets candidates | ✅ `discogs_test` |
| Artist offered by matching credits, however far down | Yes | ✅ `discogs_test` |
| A different link already in place | Kept; clash needs attention | ✅ `discogs_test` |
| Candidates never linked by themselves | Wait in Needs attention | ✅ `discogs_test` |
| "None of these" | Remembered; shown in Search again | ✅ `discogs_test` |
| Pasted link, unlinked, chosen again | Works | ✅ `discogs_test` |
| Viewers can't change links | Enforced | ✅ `discogs_test` |
| Unlinked tag ID | Note; not relinked | ✅ `discogs_test` |
| Refused token | Pauses jobs; tells Admins | ✅ `discogs_test` |
| Discogs not answering | Reported after an hour | ✅ `discogs_test` |
| No token | Nothing queued | ✅ `discogs_test` |
| Token from environment, not Settings | Yes | ✅ `discogs_test` |
| Compilation format / Various artist | Sets compilation fact | ✅ `discogs_test`, `music_brainz_test` |
| Composed-by/Written-by extras | Track composers | ✅ `discogs_test` |
| Ellipsis vs "…" in names | Equal | ✅ `discogs_test` |
| Unique barcode/catno match | Links by itself | ✅ `discogs_editions_test`, `music_brainz_test` |
| Doubt; nothing found | Waits, with evidence | ✅ `discogs_editions_test` |
| Free text search; choose; turn down; paste | Yes | ✅ `discogs_editions_test`, `music_brainz_test` |
| Unlinked match never relinked | Yes | ✅ `discogs_editions_test`, `music_brainz_test` |
| Catalogue number with label, else artist | Yes | ✅ `discogs_editions_test` |
| Spacing, country codes | Ignored/understood | ✅ `discogs_editions_test` |
| Score weights | Strong evidence counts most | ✅ `discogs_editions_test` |
| Titled tracklists agree by disc, number, title | Yes | ✅ `discogs_editions_test` |
| Lengths within 5 s | Agree; never veto | ✅ `discogs_editions_test` |
| Two pressings share a catalogue number or title only | Waits | ✅ `music_brainz_test` |
| MusicBrainz not answering | Noted; work waits | ✅ `music_brainz_test` |
| MusicBrainz switched off | Nothing asked | ✅ `music_brainz_test` |
| Language/script, composer/ISRC facts | Recorded | ✅ `music_brainz_test` |
| Barcode link learns its Discogs release | Yes | ✅ `music_brainz_test` |
| Fingerprints pick the album, details the edition | Yes | ✅ `fingerprint_editions_test` |
| Editions details can't separate | Wait, marked same recordings | ✅ `fingerprint_editions_test` |
| Indistinguishable editions of one album | Album linked | ✅ `fingerprint_editions_test` |
| Album link stands aside for an edition | Yes | ✅ `fingerprint_editions_test` |
| Audio AcoustID doesn't know | Falls back to searching | ✅ `fingerprint_editions_test` |
| Credit's artist links the Artist | Yes; differently named doesn't | ✅ `discogs_agreed_artist_test` |
| Artists with no link matched first | Yes | ✅ `discogs_agreed_artist_test` |
| Master agreed or named in tags | Linked; track count mismatch drops tracklist | ✅ `discogs_masters_test` |
| Disc ID exact / near / unknown / not answering | As described | ✅ `music_brainz_disc_ids_test` |
| Disc ID links by itself; catno picks among pressings | Yes | ✅ `music_brainz_disc_id_editions_test` |
| Linked release's disc elsewhere | Conflict | ✅ `music_brainz_disc_id_editions_test` |
| Disc release turned down earlier | Not offered again | ✅ `music_brainz_disc_id_editions_test` |
| Waiting searches re-run after a split | Yes | ✅ `discogs_masters_test` |
| Two searches of one release at once | Take turns (no doubled candidates) | ❌ (cannot be reproduced reliably) |
| Rate-limit pacing of requests | See Activity | ◐ `rate_limit_test` |
| Discogs "Unofficial Release", Cassette etc. candidates | Ranked; shown | ◐ implied |
| Cross link Discogs from MusicBrainz | Learned | ◐ `music_brainz_test` "barcode alone" |
| A source returns a malformed answer | Not specified | ❌ |
| Link to a release later deleted on the source | Not specified | ❌ |

## Tests

`discogs_test`, `discogs_editions_test`, `discogs_masters_test`, `discogs_agreed_artist_test`, `music_brainz_test`, `fingerprint_editions_test`,
`music_brainz_disc_ids_test`, `music_brainz_disc_id_editions_test`, `merged_editions_test`.

## Gaps

1. **Source errors beyond "not answering"**: malformed answers and releases deleted or merged on the source side aren't tested.
2. **Concurrent searches** of one release rely on a lock with no automated test.
3. **Cross links** (MusicBrainz naming a Discogs release) are exercised only inside one barcode test.
4. **Artist linking by name** has tests for candidates but not for unusual names (diacritics, "The …", numbers).
5. **Score thresholds** (80/50) are documented in code but tested only through the weights.
