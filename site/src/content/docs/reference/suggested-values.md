---
title: "Suggested values, the main source and policies"
description: How outside sources fill and correct your tags, which source wins, and how Keep mine, Fill and Policies work.
---

## What it does

Once a Release is linked, MusicBrainz and Discogs hold values for its **edition details and IDs** that your files leave empty (a **gap**) or hold
differently (a **difference**). Cantella shows each as a **Suggested value**. Nothing is written until an Editor accepts it through the usual preview, and the
file's value always stands until then. A suggestion disappears by itself once the files agree, because suggestions are worked out fresh from the sources'
last answers each time.

Where you see it: the album's page and **Edit** page (tick suggestions and preview), **Albums → Suggested values** (`/releases/suggestions`),
**Metadata → Fill**, **Settings → Metadata rules** (Main source, Title Case, naming patterns, Policies), and Needs attention.

## How it works

### Fields that can be suggested

Album, album artist and its sort name, date, original date, genre, compilation, release type and status, language, script, label, catalogue number, barcode,
media, country, Discogs release and Master IDs, and MusicBrainz release, release-group and album-artist IDs. Per Track: title, artist and number.
An **ID is only suggested where the files carry none**. Track numbers are only ever filled in.

### The main source

One library-wide setting (**Settings → Metadata rules → Main source**, Admin) names the **Main source**: MusicBrainz by default, or Discogs (ADR-0015).
For each field, links rank as:

1. the Main source's **edition** link,
2. the Main source's **album** link (release group or Master),
3. the other source's **edition**,
4. the other source's **album**.

The first that holds a value **decides** the field; the rest **fill** what it leaves empty. So when the Main source isn't linked for a Release, the other
source **stands in**. Sources that agree on a value are named together as one suggestion. What the losing source holds instead is shown on the album page under **Sources
differ**, for reading. It is not an issue. A **locked field** beats both sources. There is no per-artist or per-release main source.

A full date is **never replaced by a vaguer one** ("1990-08-28" is not swapped for "1990"), and sources giving one date to different precision count as one option;
genuinely different dates remain a conflict for you to pick.

### Accepting, keeping and filling

- **Accept**: tick a suggestion (or pick a source's value for a conflict) and preview; accepting writes standard tags through a Tag Change, noting the sources in Tag history.
- **Keep mine**: the Release's value stays and isn't flagged again **while the values stay as they were**. It covers the field for every source.
- **Fill gaps** (**Metadata → Fill**): accepts in bulk, by kind of tag, where linked sources agree with each other.
  - **Empty tags** come first, all ticked. Each line says how many albums lack that tag, with a few examples. One button writes the ticked kinds.
  - **Tags that differ** are opened one kind at a time, album by album, with **nothing ticked**, since writing replaces your value.
  - **Albums by** narrows either to one artist, to try it on a few albums first.
  - It runs in the background, one album at a time, so one that fails doesn't stop the rest.
  - **Undo this run** reverses everything a run wrote, keeping anything you've changed since.
- **Grouping suggestions**: Releases the sources put in one album (one Discogs Master, one MusicBrainz release group) but that sit in different Release Groups with no Editor's choice
  between them. Accepting groups them; declining keeps them apart.

### Track details

Each Track's title, artist and number from the Main source, matched by disc and number; where files have no numbers, by title (whatever the order), then by the number
the file name starts with, never by sort order. In **Title Case** mode the sources' spellings agree and exceptions are kept. Accepted Track details go through the preview.

### Title Case

An Editor's choice (Settings → Metadata rules) of whether titles are written in Title Case: every word capitalised. It leaves alone words already in capitals ("MTV", "II", "AC/DC"),
words with a capital inside ("deadmau5", "McCartney", "iTunes"), words starting with a digit ("3rd", "1990s"), a bracketed "(feat. X)", and anything in your **exceptions**.
A try box previews a title.

### Naming patterns

Set here too: the library's file naming pattern (Picard syntax), with a live preview as you type, and an optional pattern per Storage Root. See the Renaming page.

### Policies

A **Policy** is a built-in rule an Admin switches on once; Cantella then checks the library on a schedule and **proposes** Tag Changes that wait for an Editor to write. Policies start
off. Today there is one: **Fill empty fields where sources agree**. A Policy proposes only for **empty gaps**, never for differences, and never writes by itself. **Run now** proposes immediately.

## Examples

- **Blackjazz, linked to MusicBrainz (edition) and Discogs (edition).** MusicBrainz says label "Indie Recordings"; Discogs says "Indie Recordings Ltd". MusicBrainz decides; Discogs' wording is listed under *Sources differ*.
- **MusicBrainz album only, Discogs edition linked.** Label, catalogue number and barcode come from Discogs, because the MusicBrainz album link has no edition facts to offer.
- **The Main source is Discogs.** The order flips; MusicBrainz now fills gaps and its differing values are listed.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Gap vs difference vs agreeing | Gaps and differs suggested; agreeing values and IDs already there aren't | ✅ `suggestions_test` |
| Catalogue number the folder also gives | A source can't replace it | ✅ `suggestions_test` |
| Library-wide list | Reads all at once, not per Release | ✅ `suggestions_test` |
| Accepting | Writes through a Tag Change; suggestion goes | ✅ `suggestions_test` |
| Keep mine | Not flagged again | ✅ `suggestions_test` |
| One Master across Releases | Suggested as one album until chosen | ✅ `suggestions_test` |
| Sources agree | One suggestion naming both; each adds its IDs | ✅ `suggestions_sources_test` |
| Sources disagree | Main decides; other listed | ✅ `suggestions_sources_test` |
| A pair both sources call one album | One suggestion | ✅ `suggestions_sources_test` |
| Compilation release group | Suggests compilation | ✅ `suggestions_sources_test` |
| Full date vs vaguer | Never swapped | ✅ `suggestions/dates_test` |
| Different precision of one date | One option | ✅ `suggestions/dates_test` |
| Different dates | Conflict | ✅ `suggestions/dates_test` |
| Track title/artist/number by place | Yes | ✅ `track_suggestions_test` |
| Title Case spellings | Agree; exceptions kept | ✅ `track_suggestions_test` |
| Accepted Track details | Previewed, written | ✅ `track_suggestions_test` |
| Keep mine on a Track | Yes | ✅ `track_suggestions_test`, `track_suggestions_live_test` |
| Fill includes agreed Track gaps | Yes | ✅ `track_suggestions_test` |
| Unnumbered Tracks | By title; else file-name number; never sort order | ✅ `unnumbered_track_suggestions_test` |
| Locked field | Never suggested or filled | ✅ `suggested_values_live_test` |
| Gaps ticked, previewed, written | Yes | ✅ `suggested_values_live_test` |
| Filling empty tags | Never overwrites a value | ✅ `suggested_values_live_test` |
| Writing differing tags | Ticked by hand, per album | ✅ `suggested_values_live_test` |
| Undoing a whole run | Every tag back | ✅ `suggested_values_live_test` |
| Keep mine and grouping from Needs attention | Yes | ✅ `suggested_values_live_test` |
| Viewers | See no suggestions | ✅ `suggested_values_live_test` |
| Main source choice | MusicBrainz unless Discogs picked | ✅ `metadata_rules_live_test` |
| Title Case and exceptions; try a title | Yes | ✅ `metadata_rules_live_test` |
| Naming pattern preview; per-root pattern | Yes | ✅ `metadata_rules_live_test` |
| Policies start off; Admin switches on | Yes | ✅ `policies_test` |
| Policy proposes, never writes | Yes | ✅ `policies_test` |
| Scheduled run: enabled only | Yes | ✅ `policies_test` |
| Policy only empty gaps | Yes | ✅ `policies_test` |
| Only Admins on rules | Enforced | ✅ `metadata_rules_live_test` |
| Neither source linked | No suggestions | ◐ implied |
| Main source not linked: other stands in | Yes | ◐ `suggestions_sources_test` partly |
| Locked field shown as "your value" in Sources differ | Yes | ✅ `suggested_values_sources_live_test` |
| Genre lists (several genres) differing in order | Not specified | ❌ |
| Switching the Main source after suggestions were kept | "Keep mine" persists | ❌ |
| Language/script from MusicBrainz text representation | Recorded | ✅ `music_brainz_test` |

## Tests

`suggestions_test`, `suggestions_sources_test`, `suggestions/dates_test`, `track_suggestions_test`, `unnumbered_track_suggestions_test`, `policies_test`, `title_case_test`,
`cantella_web/live/suggested_values_live_test`, `suggested_values_sources_live_test`, `track_suggestions_live_test`, `settings/metadata_rules_live_test`.

## Gaps

1. **Genres** (multi-valued) comparison across sources has no test for order or duplicates.
2. **Switching the Main source** with kept values, or with a Release linked to neither, isn't tested end to end.
3. **Only one Policy exists.** The Policy framework supports more; decide which others would be worth having.
4. **Title Case** has no test for non-English words, apostrophes, or hyphenated words beyond its unit test.
