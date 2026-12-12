---
title: "Discover and Gaps"
description: Finding music you don't have yet, from the music you do.
---

## What it does

**Discover** works out from your own library. It has three tabs: **Artists** (similar artists you don't hold), **New albums** (an inbox of releases that newly appeared in your artists' Discographies) and **Gaps** (artists you hold but are missing albums by). A count of new albums sits beside its sidebar item.

## How it works

- **Artists** come from the sources you switch on in Settings → Integrations: **ListenBrainz**, **Last.fm**, **Deezer**, **TIDAL** and **Apple Music**, plus the artist relationships Discogs and MusicBrainz list. Each source only answers "who is similar to this artist?"; none reads anyone's listening history.
  - Suggestions are grouped under the artist of yours they come from (*Because you have…*). Artists that two or more of yours point to go on top (*Several of your artists point to these*). Each artist appears once, however many sources name them.
  - An artist already in the library is never suggested. **Not interested** removes an artist for you, from every source.
  - A source that is off isn't asked and its artists aren't shown. A source that can't answer keeps its previous results. A refused key or credentials is flagged to Admins and not asked again until fixed. Last.fm is asked by MusicBrainz ID, else by name; Deezer, TIDAL and Apple Music are found through MusicBrainz's link, else (Deezer, Apple) by exact name match. TIDAL needs a two-letter catalogue country, set by an Admin.
  - Artists fetched before related artists existed get them later, behind other work.
- **New albums**: anything a refresh found that the Discography lists didn't have before. What the first fetch found is never "new", nor is it after another refresh. An album stays until you **Want** it, mark it **Not interested**, or mark it **Seen** (yours alone; **Mark all seen** clears the inbox). An album you hold doesn't show.
- **Gaps**: every artist you hold missing something, **closest to complete first**. Entries not held, not Uncatalogued, not *Not interested*; ones already Wanted say so. What counts follows your Metadata Profile. It works through every checklist, so it loads in the background on a big library.
- **Completeness** (used by the Overview) counts **studio albums only**, since singles, live albums and compilations would swamp it.
- **Discography albums and editions**: opening an album you don't own shows cover, year, kind, tracks (fetched when first looked at), how you own it, and its editions; **Want**, **Manual search** or **Not interested** from there. **Completionist mode** (Your settings) tracks every edition instead of one per album; an edition is owned only when a Release is linked to exactly it. Set it library-wide, then per artist or album; the most specific wins.

## Examples

- You hold three Swans albums. Last.fm and ListenBrainz both name Godflesh, so it appears under *Several of your artists point to these*. You click Want and Cantella adds the artist and searches.
- A refresh finds a new Dälek EP: it shows in New albums, the sidebar count goes up, and it leaves when you Want it.

## Corner cases

| Case | What happens | Test |
|---|---|---|
| First fetch isn't new, nor a re-refresh | Right | ✅ `discover_test` |
| New until held | Right | ✅ `discover_test` |
| Seen is per user | Right | ✅ `discover_test` |
| Mark all seen | Clears New | ✅ `discover_test` |
| Want / Not interested removes from New | Right | ✅ `discover_test` |
| Gaps lists missing, Not interested left out, Wanted marked | Right | ✅ `discover_test` |
| Completeness counts studio albums, nearest first | Right | ✅ `discover_test` |
| Each source's related artists, each once | Right | ✅ `discover_related_test` |
| Source off → not asked, not shown | Right | ✅ `discover_related_test` |
| Source not answering → last results stay | Right | ✅ `discover_related_test` |
| Artist in the library not suggested | Right | ✅ `discover_related_test` |
| Not interested is per user | Right | ✅ `discover_related_test` |
| Last.fm by MBID, by name, refused key | Right | ✅ `discover_related_test` |
| Deezer / TIDAL / Apple linked or by name; refused credentials | Right | ✅ `discover_related_test` |
| TIDAL country is two letters, Admin only | Right | ✅ `discover_related_test` |
| Completionist mode scopes (library / artist / album) | Right | ✅ `discogs_completionist_test` |
| Discover pages in the browser | Rendered | ◐ via LiveView tests only |

## Tests

`discover_test`, `discover_related_test`, `discogs_completionist_test`, `discogs_checklist_test`.

## Gaps

- No test of the sidebar count staying in step with the inbox.
- Gaps is slow on a very big library (loaded in the background, but not paged).
