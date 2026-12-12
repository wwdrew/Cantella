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
- **Each album folder is one album**, so discs whose tags name different releases stay together.
- **Matched once**, on the box's page: pick a release its files already name, or paste a Discogs or MusicBrainz release link. Then:
  - its albums stop asking to be linked one by one
  - it's checked for **missing tracks and whole albums**, listed on the box's page
  - label, catalogue number, barcode, media, country and date are suggested from the box; titles and original dates stay each album's own
- **Named in the files, when you approve it.** Saying yes to a box takes you to its page. **See what would change** previews writing the box's name as the **Grouping** tag, and its catalogue number. Nothing is written until you press **Write tags**; album titles and disc numbers stay, and each change can be undone like any other.
- **Not a box set** ungroups it. Files keep the tags they have.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| A general folder of unrelated albums | Not suggested | ✅ `box_sets_test` |
| One compilation over several discs | Not suggested | ✅ `box_sets_test` |
| Dismissed or ungrouped | Not suggested again | ✅ `box_sets_test` |
| Album added to the folder later | Joins the box | ✅ `box_sets_test` |
| Viewers | Can look, not change | ✅ `box_sets_test` |
| One album's discs named differently by their IDs | One album | ✅ `box_match_test` |
| Missing track, or a whole disc | Listed on the box | ✅ `box_match_test` |
| Writing the box into the tags | Previewed first; titles unchanged | ✅ `box_match_test` |
| Two boxes of one product in different folders | Two boxes | ❌ |

## Gaps

- A disc of the box is taken to be the album holding most of its titles, so an album whose titles all differ from the source's shows as missing.
