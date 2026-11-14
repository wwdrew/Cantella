# Albums without an album artist are credited by their folder's majority

When a file has no album artist tag and no MusicBrainz release ID, its album is credited to the artist on at least half of the album's tracks, counting the files in the same folder (disc folders such as `CD1` count as one) with the same album title and year. Ties go to the artist of the earlier track; if no artist reaches half, the album is by Various Artists and marked as a Compilation. Releases are then grouped by that credit, album and year, as for tagged albums.

**Considered Options**

- *Credit the track artist* (the original rule): one "feat." track split an album into several Releases.
- *Group by folder*: fixes that, but splits parallel trees such as `flac/Low/` and `mp3/Low/` into two Releases, so the same album held twice stops being a Duplicate.

The folder only decides the credit, never the grouping, so both cases work. A change to this rule re-catalogues every file.
