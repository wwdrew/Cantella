---
title: "Box sets"
description: Several albums sold as one product, kept together.
---

## What it does

A **box set** holds albums with their own names, such as *Oh By The Way*. One long title over several discs is an ordinary album.

- **Suggested** for a folder of two or more differently named albums sharing one catalogue number. Nothing happens until you say yes; **No** stops it being suggested.
- **By hand:** on Albums, choose **Select**, tick the albums, name the box and press **Make a box set**.
- **The folder decides.** Anything catalogued wholly inside it joins the box, whatever its tags say.
- **Shown once**, on the artist page, the Albums page and **Box sets**. Open it to see what's inside.
- An album you have **only** in a box counts as owned but isn't in the albums list. One you also have on its own is listed, and both pages point to each other.
- **Renaming** keeps boxed albums inside the box's folder.
- **Not a box set** ungroups it. Files are never touched.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| A general folder of unrelated albums | Not suggested | ✅ `box_sets_test` |
| One compilation over several discs | Not suggested | ✅ `box_sets_test` |
| Dismissed or ungrouped | Not suggested again | ✅ `box_sets_test` |
| Album added to the folder later | Joins the box | ✅ `box_sets_test` |
| Viewers | Can look, not change | ✅ `box_sets_test` |
| Two boxes of one product in different folders | Two boxes | ❌ |

## Gaps

- A box isn't yet matched to Discogs or MusicBrainz as one, so its albums still ask to be linked one by one and it isn't checked for missing albums.
- Confirming a box doesn't yet offer to write the Grouping and Catalogue number tags.
- Two discs of one album whose MusicBrainz IDs disagree show as two albums.
