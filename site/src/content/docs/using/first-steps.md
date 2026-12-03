---
title: First steps
description: From an empty install to a catalogued library.
---

Cantella builds its picture of your library from the files you point it at.
It reads what's already in your tags first, then offers to improve on it using
outside sources. It never changes a file until you've seen a preview and
approved it.

## 1. Create the Admin

The first time you open Cantella you'll be asked to create the first user, who
is an **Admin**. See [Users](/Cantella/settings/users/) to add Editors and
Viewers afterwards.

## 2. Add a Storage Root

Go to **Settings → Storage Roots**, choose **Browse…** to pick a folder you
mounted into the container, name it, and save. Say what it holds: lossless
only, lossy only, or any. See [Storage Roots](/Cantella/settings/storage-roots/).

Cantella scans it straight away. Watch the progress in the **Activity** drawer
along the bottom of the page.

## 3. Let it catalogue

After each scan, Cantella reads every file's tags and technical details,
takes a **Tag Snapshot** of it (a complete, restorable copy of everything
except the audio), and groups the files into Artists, Albums (Releases) and
Tracks. The **Artists** and **Albums** counts in the sidebar tick up as it
goes.

## 4. Connect sources (optional)

Each outside source is switched on by a key in `.env`: Discogs, MusicBrainz,
AcoustID, and several for Discover. See
[Integrations](/Cantella/settings/integrations/). They work independently, so
turn on whichever you have.

## 5. Work through what needs you

The **Overview** shows a **Needs attention** count. **Metadata** gathers the
review queues: suggested values, doubtful matches, missing artwork, rip
problems and more. Everything there is a proposal; you decide.
