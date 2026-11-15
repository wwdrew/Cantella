# File naming uses Picard's script syntax, and files are renamed only on request

Files stay where they are until an Editor asks to rename them. Renaming works per Release: SongOrbit works out each file's new path from a **Naming Pattern**, previews old → new, and moves the files inside their own Storage Root, keeping each Audio File's history and Tag Snapshots. Nothing is ever overwritten: paths that collide, or that already exist, are left out. Other files in a folder (covers, scans, logs, cue sheets) follow only when all the folder's audio moves to one new folder. A Rename can be undone, and an interrupted one waits in Needs attention.

Naming Patterns are written in MusicBrainz Picard's file naming script syntax (`%albumartist%/%album%/$num(%tracknumber%,2) %title%`): SongOrbit already follows Picard for tag names, people can paste the script they use in Picard, and its documentation applies. SongOrbit supports the variables and functions naming scripts commonly use; anything else is reported as an error in the preview, never silently dropped. Values come from the catalogue, so names follow edits not yet written. There's a library default, which a Storage Root can override, and a pattern can be changed for one rename without saving it.

**Considered Options**

- *foobar2000 title formatting* (`[%discnumber%-]`): tidier optional sections, but only foobar2000 uses it.
- *beets path formats*: smaller, but tied to beets.
- *SongOrbit's own syntax*: simplest to implement, but one more thing to learn, and saved patterns would be hard to migrate away from.
- *Organising files automatically after every tag change*: rejected; files moving without an explicit decision is what SongOrbit exists to prevent.
