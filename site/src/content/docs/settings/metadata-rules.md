---
title: Metadata rules
description: Capitalisation, the Naming Pattern and Policies.
---

**Settings → Metadata rules** (Admin). Nothing in a file changes by itself; a
difference is a Suggested value or a Tag Change you approve.

## Capitalisation

How titles are written when sources suggest them: **as the source has them**, or
in **Title Case** (*Cowboys from Hell*: small words such as *from*, *of* and *the* stay lower case unless they start or end the title). A live sample shows the effect. **Exceptions** are spellings
kept as written, one per line (`deadmau5`, `k.d. lang`). The style applies to
suggested album titles, track titles and disc subtitles.

## Naming Pattern

The rule that turns a track's catalogue values into a file path, in MusicBrainz
Picard's script syntax, for example
`%albumartist%/%date% - %album%/$num(%tracknumber%,2) %title%`. Set one for the
library (or start from Picard's default), and optionally one **per Storage
Root**; leave it blank to use the library's. A live example from your own music
shows what a file would be called. Names are made safe: a `/` in a value
becomes `_`, characters that aren't allowed on common systems become `_`,
and a path can never leave its Storage Root. Pattern use is covered in
[Albums and releases](/Cantella/using/albums-and-releases/#renaming-files).

## Policies

Standing rules, each with an on/off switch, *last ran* time, and **Run now**.
For example, *Fill empty fields where sources agree*. They run on a schedule and
propose Tag Changes (or Artwork Changes) that wait for an Editor.
