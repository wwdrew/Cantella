---
title: "Overview, search and smart views"
description: The home page, the global search, saved views and the sidebar counts.
---

## What it does

The **Overview** is the home page: how much you hold, what needs doing, and what's coming. **Search** finds artists, releases and tracks. **Smart views** save an Albums search and filters under a name.

## How it works

- **Overview** widgets: Library (counts), Formats, Completeness (studio albums held of those listed), Library health (a score with links to what to fix), Added (by week). **Needs attention** is one count that opens the full list ([Issues, stages and Needs attention](/Cantella/reference/issues-and-stages/)). Cover rows: Recently added, New for you, Downloading & wanted, Closest to complete.
- It updates **live** when a scan changes things. A burst of changes reloads **once, then once more after a cool-down**.
- An **empty library** says so and where to start. Before the first attention check finishes it shows the library without a count. With no Releases there's no health score. If you haven't added a Storage Root it tells you where.
- Each problem lists its **first few files, then how many more**. Files in the wrong library say what to do.
- **Sidebar**: every section shows, none disabled. The Albums count reflects Releases held, and a **building pulse** shows while a cataloguing job runs. A count beside Discover shows new albums.
- **Search**: results grouped into **Artists**, **Releases** and **Tracks**.
- **Smart views**: save the current Albums search, Metadata filter or Library-health filter under a name; reopen from **Views**. Private to you. Names must be present and unused; only the Albums page's own parameters are kept; nothing to save until a search or filter is on.

## Examples

- Filter Albums to "Library health: Missing artwork", save as "Needs a cover", and reopen it next week as the library changes.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| Empty library | Says so | ✅ `overview_live_test` |
| Before attention check finishes | Shows library only | ✅ `overview_live_test` |
| No health score before Releases | Right | ✅ `overview_live_test` |
| Health score links to what to fix | Right | ✅ `overview_live_test` |
| First few files then "N more" | Right | ✅ `overview_live_test` |
| Live update, burst coalesced | Right | ✅ `overview_live_test` |
| Sidebar shows all sections | Right | ✅ `overview_live_test` |
| Album count; building pulse | Right | ✅ `library_count_live_test` |
| Save, reopen, delete a view | Right | ✅ `smart_views_live_test` |
| Views private to owner | Right | ✅ `smart_views_test` |
| View name validation | Right | ✅ `smart_views_test` |
| Search: grouped results | Works | ◐ no dedicated test file; check live tests |
| Health score "links" check wants both MusicBrainz and Discogs | **Contradicts ADR-0015** (one source is enough) | ❌ |
| Library-wide stage counts on Overview | Not built | ❌ |

## Tests

`overview_live_test`, `library_count_live_test`, `smart_views_test`, `smart_views_live_test`.

## Gaps

- The health score still counts "linked to both sources", against ADR-0015.
- Library-wide stage counts are not shown on the Overview.
- Global search has no direct test of its grouping or ordering.
