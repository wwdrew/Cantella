---
title: Metadata
description: The review queues for tags, matches, artwork, rip logs and loudness.
---

**Metadata** is where everything about your tags and catalogue values is
reviewed in one place. Every queue is a set of proposals: nothing is written
until you approve a preview.

## To review

Gathers each queue with a count, linking to the page that works through it.
If a source connection is failing, a banner warns that counts may stall.

### Suggested values

What Discogs and MusicBrainz know that your files don't, or say differently.
Every Release with something waiting is listed; also pairs of Releases a source
lists as one album. See
[Suggested values](/Cantella/using/albums-and-releases/#suggested-values).

### Doubtful matches and editions

Releases whose edition in Discogs or MusicBrainz waits for you. Choose one
after another without leaving the page; each disappears once chosen.

### Link artists to Discogs

Artists with Candidates waiting. See [Artists](/Cantella/using/artists/).

### Identify recordings

If AcoustID is on, every file is **fingerprinted** on your machine (only the
lookup goes to AcoustID). A sure match (score 0.9 or more naming one
MusicBrainz recording) identifies the audio. Anything less is *doubtful*: you
choose the right recording or *None of these*. Files identified but with no
album yet wait for you to pick which MusicBrainz release to place them on;
that places tags through a Tag Change. Nothing changes until you choose.

### Artwork

Every Release whose front cover has a problem, problems first, narrowable by
rule:

- no artwork at all, or a folder image but nothing embedded, or embedded but no
  folder image;
- some tracks (or a disc's folder) missing a cover others have;
- the folder image and embedded covers show different pictures (judged by
  look);
- an embedded picture isn't marked as the front cover.

Two warnings never count towards Needs attention: **Small** (under a pixel size
you set) and **Different from the edition** (not your linked edition's cover).
Set the size and which embedded sizes and folder images are used on the page.
**Preview** a fix per Release, or tick every one-answer fix and approve them
together. *Keep mine* silences a Release until its art changes. Each fix is an
Artwork Change and can be undone. Your edition's other images from the Cover
Art Archive can be added to the folder (never embedded).

### Rip problems

For CD rips with EAC, XLD or whipper logs in the folder. Each log is placed on
the disc whose files it describes, **by its contents, never its name**, so
several discs can share a folder. Lists:

- Releases whose logs show **read errors**, **Test and Copy disagreeing**, or a
  **log edited since** it was signed;
- files whose **audio differs from their log**: bit rot, a bad copy or an edit;
- discs where **no one else's rip agrees**, using AccurateRip and CTDB.

A Release page's **Rip summary** shows per disc and track the Test and Copy
results, AccurateRip results and the other rips. **Verify now** and **Read
logs again** are there. Nothing is changed in the files. How often files are
re-checked is in [Rip verification](/Cantella/settings/rip-verification/).

### Splitting a disc in one file

A disc ripped as **one audio file with a cue sheet** is flagged in the
Release's Issues. An Editor can split it into one FLAC per track: the cue
sheet gives where each starts, every cut is exact, and Cantella proves the
tracks join back into precisely the image before moving the image to the
Recycle Bin. The cue sheet and log stay in the folder. Cue sheets it can't yet
split (a hidden track before track 1, several files, data tracks) are explained,
not guessed at.

### ReplayGain

Each Release is measured in the background (EBU R128 loudness against −18 LUFS,
with true peak). Measuring only reads files. This queue lists Releases whose
files have no ReplayGain, only some, or ReplayGain that's out of date
(ReplayGain 1, or more than 1 dB from what was measured). **Write** one, or
**Write all**. Writing is a Tag Change you can undo.

### Copies

Copies Cantella made by conversion, and whether they're up with their
originals: out of date by tags or cover (**Update Copies**), by audio
(**Convert again**), made with older settings, or with an original that's gone.
Also Copies with missing or stale ReplayGain. Nothing changes by itself.

## Fill where sources agree

Fields your files leave empty or hold differently, **when every linked source
gives the same value**. Each is ticked to start; untick any, then write. One
Tag Change per Release.

## Library health

A score out of 100 for how looked-after the library is, with a row for each
check. A Release passes or fails each check that applies to it; its score is
the share it passes, and the library's is the average.

- **Tags complete**: every Track has a title, artist and number, and the
  Release a date, genre and album artist.
- **Linked to MusicBrainz and Discogs**. Uncatalogued Releases are left out.
- **Artwork without problems**: no art problems that you haven't kept.
- **ReplayGain current**: not shown if you've switched ReplayGain off.
- **Files match their rip log**: only for Releases that have rip logs.

**N to fix** opens Albums on just those Releases, and you can save that as a
[view](/Cantella/using/albums-and-releases/#saving-a-view). Nothing here is
written to your files; it's read from checks Cantella already runs.

## Completeness

How many Releases lack each field, and which hold it differently in their files.
Choose a field to open the Albums list narrowed to those Releases. Edition
details and Links leave out uncatalogued Releases.

## Policies

Standing rules you switch on once (for example *Fill empty fields where sources
agree*). Cantella checks the library on a schedule and **proposes** Tag Changes;
you still write them. A Policy never writes files by itself. Manage them in
[Metadata rules](/Cantella/settings/metadata-rules/).
