---
title: "Artwork"
description: Checking covers in folders and files, finding better ones from your links and the stores, and fixing them with undo.
---

## What it does

Cantella checks each Release's **front cover** in its folder images and embedded in its files, tells you what's wrong, **finds better covers** (from the linked MusicBrainz and Discogs editions, the album, and the stores),
and lets an Editor fix the cover in one previewed, undoable step. Checking and searching only read; fixing writes through the same Tag Change machinery as tags (with the folder image kept for undo).

Where you see it: an album's art section, **Albums → Artwork** (`/releases/artwork`), the **fix** page (`/releases/:id/artwork/fix`), a card's cover zoom on the Issues tab, and Needs attention. Admin settings (minimum size, embedded sizes, image types) are on the Artwork pages.

## How it works

### Checking

Art is judged **per folder** (a multi-disc album can have a different folder for each disc). Folder images Cantella reads: `cover`, `folder`, `front`, `album`, `artwork` (any letter case, any image extension), in that priority, as Kodi, Jellyfin and Plex do.

| Problem | Meaning |
|---|---|
| `no_artwork` | No folder image and nothing embedded |
| `folder_only` | A folder image, but no file embeds a cover |
| `embedded_only` | Files embed a cover, but there's no folder image |
| `missing_from_some` | Some tracks carry no cover while others do, or one disc's folder has none while another's does |
| `disagrees` | Folder images and embedded covers show different pictures, **judged by look** (a 64-bit difference hash, so the same picture at another size or compression is the same) |
| `not_front` | An embedded picture isn't marked as the front cover |

Two **warnings** never count towards Needs attention: **Small** (the largest copy is under the minimum on its short side, default **1000 px**, Admin setting) and **Different from the edition** (it shows another picture than the linked edition's front cover).
**Keep mine** on a Release silences all problems and warnings until its art changes. A Release is checked when first seen, and again after its files or folder images change.

### Where better covers come from

- **Edition covers**: from the **Cover Art Archive** for the linked MusicBrainz release, and the linked Discogs release, only from a hard edition link. Fetched when checked, kept in the image store, fetched again when the link changes or a month has passed.
- **Album covers** (no edition link): the Cover Art Archive's cover for the release group, or the Discogs Master's main image. **Offered, never chosen for you.**
- **Search**: Cover Art Archive for MusicBrainz releases of the album, Discogs' for its releases, and **Apple Music** and **Deezer** by artist and title. Each cover is tiered: **edition** (barcode or catalogue number is the Release's own), **album** (another release of it), **store** (as sold). A source that is down or unconfigured is skipped.
- The Cover Art Archive also lists an edition's **other images** (back, booklet…), which the **Image types** setting (Front only unless an Admin asks for more) can add to the folder, named as Picard names them, downloaded only when written, never embedded.

The best pick (when nobody chooses): a picture specific to this Release first (its own, its edition's, a found edition's), then the album's, then the stores'; the largest within each; anything under the minimum size last.

### Fixing

A fix is an **Artwork Change**, planned for preview, then recorded and written like a Tag Change. The cover used is the Release's own picture (when every image shows the same one, its largest copy; when they disagree, the one the Editor picks) or a picked candidate. Then, folder by folder:

- a folder with no folder image gets **`cover.<ext>`**, the image exactly as it is; a picked cover replaces a `cover.*` showing another picture, keeping its name and letter case;
- a file with **no picture** gets the cover **embedded, shrunk to its format's size**;
- a file whose cover is the same picture but **not marked front** is re-marked (same bytes);
- a file whose cover is **another picture** gets the picked one instead.

Other pictures and other folder images are **never touched**. You can choose the **files' picture and the folder's picture apart**. Whatever a folder step replaces is **kept** in the store before it's written, so **undo** is the same steps reversed, and every file's Tag Snapshot is taken first. A folder image changed after the preview is left alone.

**Embedded sizes** (Admin, per format, each 100–10,000 px) say how large an embedded cover may be: by default **1000 px** for FLAC and ALAC, **600 px** for MP3, AAC, Ogg Vorbis and Opus, since a cover is a bigger share of a small lossy file. Covers are served at full size to signed-in people only.

## Examples

- **Horrorscope: no art anywhere.** The edition cover from the Cover Art Archive (linked via the disc ID) fills it: `cover.jpg` in the folder and a 1000 px embed in each FLAC, one Tag Change, undoable.
- **A 500 px embedded cover with a 1400 px folder image of the same picture.** Not a disagreement (same picture); Small applies to the folder copy's largest size, so no warning; the fix embeds the larger one, shrunk to the format's size.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Problems and warnings per folder | Yes | ✅ `artwork_test` |
| Same picture at another size recognised; different isn't | Yes | ✅ `artwork_test` |
| Keep mine until art changes | Yes | ✅ `artwork_test` |
| Small follows the setting; filters | Yes | ✅ `artwork_test` |
| Embedded front cover used; folder cover beside files scaled to 600 px | Yes | ✅ `catalogue/artwork_test` |
| A Release with no art has none | Yes | ✅ `catalogue/artwork_test` |
| Embed folder image in every file, shrunk | Yes | ✅ `artwork_fix_test` |
| A Release's own `cover.jpg` offered as itself | Yes | ✅ `artwork_fix_test` |
| Lone picture re-marked front; undo restores | Yes | ✅ `artwork_fix_test` |
| Folder and files chosen apart; each undoes | Yes | ✅ `artwork_fix_test` |
| Disagreeing art: Editor picks; old cover kept | Yes | ✅ `artwork_fix_test` |
| Folder image changed after the preview | Left alone | ✅ `artwork_fix_test` |
| Viewers can't fix | Enforced | ✅ `artwork_fix_test`, live tests |
| No art, edition linked: filled | Yes | ✅ `artwork_sources_test` |
| Small cover upgraded when picked | Yes | ✅ `artwork_sources_test` |
| Art differs from the edition's | Warning | ✅ `artwork_sources_test` |
| No art and no link waits | Yes | ✅ `artwork_sources_test` |
| Edition without a front cover | Release unchanged | ✅ `artwork_sources_test` |
| Album cover offered, never chosen | Yes | ✅ `artwork_fallback_test` |
| Other images by type, named as Picard | Yes | ✅ `artwork_fallback_test` |
| Search tiers: edition best even if a store's is bigger | Yes | ✅ `artwork/search_test` |
| Nothing chosen without asking | Yes | ✅ `artwork/search_test` |
| Works through problems from Needs attention | Yes | ✅ `artwork_live_test` |
| Sets Small / embedded sizes | Yes | ✅ `artwork_live_test`, `artwork_fix_live_test` |
| One fix previewed and written; several together | Yes | ✅ `artwork_fix_live_test` |
| Covers served full size to signed-in people only | Yes | ✅ `issues_artwork_live_test` |
| Cover chosen, zoomed, written from a card | Yes (this test is flaky: see Gaps) | ◐ `issues_artwork_live_test` |
| PNG, WebP, progressive JPEG, CMYK, corrupt images | Measured or rejected | ❌ |
| Cover bigger than 10 MB | Not specified | ❌ |
| Source down mid-search | Skipped | ❌ |
| Month-old edition covers refetched | Yes | ❌ |
| Multi-disc albums with per-disc folder art | Per folder | ◐ in "problems per folder" |
| Art for Releases in read-only roots | Fix skipped/unwritable | ❌ |
| Non-embeddable formats (WAV without tags) | Not specified | ❌ |

## Tests

`artwork_test`, `artwork_fix_test`, `artwork_sources_test`, `artwork_fallback_test`, `artwork/search_test`, `catalogue/artwork_test`, `cantella_web/live/artwork_live_test`, `artwork_fix_live_test`, `issues_artwork_live_test`.

## Fetching limits

Image addresses come from other services, so Cantella only fetches them over http or https from a public host, redirects included, and stops at 50 MB (`public_fetch_test`).

## Gaps

1. **`issues_artwork_live_test` "a Release's cover is found, chosen, zoomed and written from its card" fails intermittently** (also on `main`); it is the one known flaky test and hides whether the cover flow itself is stable.
2. **Image formats and oddities** (PNG, WebP, CMYK JPEG, truncated files, huge images) aren't tested.
3. **Refetch after a month**, **source outages** and **read-only roots** during a fix aren't tested.
4. **Back and booklet images** are only tested for naming, not for which types an Admin allows.
