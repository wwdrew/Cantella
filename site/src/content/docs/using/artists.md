---
title: Artists
description: Browse artists, open an artist, and add or fix them.
---

## The Artists screen

Every artist Cantella found in your tags, as round portraits taken from their
latest cover (or their initials on a colour of their own). A ring around each
shows how many of their **studio albums** you hold, against their Discography.

- **Search** the artists, and **sort** or **narrow** them from the toolbar.
- Switch between **grid** and **list**.
- Use the **A–Z rail** to jump to a letter. More load as you scroll.
- Hover (or focus) an artist for a menu: **Rename**, **Split artist…**,
  **Revert tags…**, **Discography**, **Related artists**.
- *On compilations* marks artists who only appear on various-artists releases.

**Add Artist** at the top opens [Add artist](#add-an-artist).

## An artist's page

A header with their portrait, how many studio albums you hold, and where
they're linked (Discogs, MusicBrainz). Anything that needs a choice sits above
the tabs. The tabs are:

- **Albums**: what you hold.
- **Discography**: everything they've published according to Discogs and
  MusicBrainz, with what you're missing in grey. You can select several and
  Want them together. Open one to see its tracks, editions and your copies;
  see [Discography albums](/Cantella/using/discover/#discography-albums).
- **Related artists**: artists the sources connect to them.
- **Links**: the sources they're linked to.

The artist's menu offers **Rename…**, **Split artist…**, **Revert tags…**,
**Convert…** (make lossy Copies of all their Releases) and **Remove artist**.
There is also **Wanting & downloads**, where you can give this artist their
own Download Rules instead of the library's.

### Linking an artist to Discogs

Cantella links an artist by itself when your albums show who they are, for
example through a release ID in the files or an identified edition. It never
links one from a name search alone. When a name is all it has, it finds
**Candidates** and waits for you. An Editor can press **Match N artists to
Discogs** on the Artists page, then open each artist in turn and choose **Yes,
this is them** or **None of these are right**.

### Renaming an artist everywhere

**Rename…** takes the new name, then **previews every file** it reaches (it
changes the artist and album-artist tags that say exactly the old name), then
asks for approval. Nothing is written before that.

### Splitting a collaboration credit

A credit like *Korn & The Dust Brothers* can be split into the artists in it.
**Split artist…** asks you to name them (prefilled from the parts the credit
joins). The track keeps the credit as written; each artist lists it under
*Appears on*. **Nothing is written to your files.**

## Add an artist

**Artists → Add Artist** finds an artist you hold nothing by yet, searching
Discogs and MusicBrainz by name. Choose what of theirs is **Wanted**: every missing album, new releases from
now on, the latest album, or nothing yet so you choose. Then add them. Their Discography is
fetched and what you chose is searched for as it arrives. The kinds of release
that count come from the Metadata Profile in
[Download Rules](/Cantella/settings/download-rules/).
