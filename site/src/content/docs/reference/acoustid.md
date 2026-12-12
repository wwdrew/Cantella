---
title: "AcoustID fingerprinting"
description: Identifying audio by its sound, and what waits for you when it can't be sure.
---

## What it does

When an AcoustID application key is set (`ACOUSTID_KEY`, a secret so it's an environment variable), Cantella **fingerprints** each distinct piece of audio and asks AcoustID which MusicBrainz **recording** it is. It works alone or beside MusicBrainz and Discogs. Nothing in a file changes until an Editor accepts.

Where you see it: **Needs attention** (doubtful matches and unplaced files), the Overview's connection status, and a track's suggested values.

## How it works

- **Fingerprinting** is done on this machine by `fpcalc`, once per audio payload (copies of the same audio share one). Only the lookup goes to AcoustID, one job queue, paced.
- **A sure match** is a score of **0.9 or more** naming **one** recording. The audio is identified: its Tracks join that Recording (so a CD rip and a web download of the same song become one), and the recording and AcoustID IDs become **Suggested values** for the files.
- **Doubtful** (lower score, several recordings): the alternatives wait in Needs attention. An Editor **confirms** one (or **Confirm best** for many at once) or chooses **None of these**, which dismisses them. Confirming re-catalogues the files so their Tracks join the recording.
- **Unknown** audio identifies nothing.
- **Unplaced**: identified audio with no album yet waits for an Editor to pick which MusicBrainz release AcoustID listed; that places tags through a Tag Change.
- **A doubtful answer with nothing to show** isn't asked for again on every start.
- **Key problems**: a refused key is noted and the work waits; at startup the refusal is forgotten (the key may have changed). Admins are told when it's refused, or failing for over an hour.
- **Switched off**: no audio is fingerprinted.
- Acquisition's import check also uses fingerprints to compare a download against its edition.

## Examples

- A track tagged only "Track 04" is a sure match: it joins the Recording, and the title and recording ID are suggested.
- A live version scores 0.7 against two studio recordings: it waits; you pick the live one.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Sure match joins CD and web-download tracks | One Recording | ✅ `acoust_id_test` |
| Doubtful / unknown audio | Identifies nothing | ✅ `acoust_id_test` |
| Editor confirms doubtful match | Track joins that recording | ✅ `acoust_id_test` |
| None of these | Dismissed | ✅ `acoust_id_test` |
| Each audio fingerprinted once, shared by copies | Yes | ✅ `acoust_id_test` |
| IDs suggested per Track and written through the preview | Yes | ✅ `acoust_id_test` |
| Refused key | Noted, work waits | ✅ `acoust_id_test` |
| Doubtful with nothing to show not re-asked | Yes | ✅ `acoust_id_test` |
| Switched off | Nothing fingerprinted | ✅ `acoust_id_test` |
| Unplaced identified audio placed on a listed release | Yes | ✅ `acoust_id_test` |
| fpcalc missing or failing | Reported as a failed job | ◐ |
| Confirm best for many at once | Yes | ◐ |

## Tests

`acoust_id_test`, `fingerprint_editions_test`, and `acoust_id/` tests.

## Gaps

- `fpcalc` absent is not covered by a dedicated test.
- The 0.9 threshold isn't adjustable.
