# Tags are edited album-first, and SongOrbit never writes on its own

Tag editing works on the catalogue, not on raw tags: an Editor edits a Release (or an Artist's name) in plain fields, and SongOrbit writes the values into every Audio File and Copy involved, each through a per-format profile that decides how each field is stored (for example several genres as separate Vorbis comments, but one `; `-joined MP4 string) and says so in the preview where a format can't hold a value. Every write follows the spec's cycle per file: Tag Snapshot, write to a temporary file, read back, verify, atomic swap. A raw per-file tag editor is a later, advanced addition.

An approved edit is a **Tag Change**. When some of its files can't be written (read-only Storage Root, no Tag Snapshot, missing), the edit still stands in the catalogue and those files carry an **Unwritten Tag Change**, which rescans don't undo. SongOrbit never writes it by itself, even once the file becomes writable: it waits in Needs attention for an Editor to Write or Discard. Edits made in other tools win (the file is the truth) but are recorded as Tag Changes from outside SongOrbit, with a field diff.

Undo and Revert reverse only the fields that changed, as a new previewed Tag Change, so later edits and unrelated tags survive; they work on a file, a Release or an Artist, back to the last change or any chosen point. Only "back to how it was found" restores Baseline Tag Snapshots byte for byte. Nothing in history is ever erased.

**Considered Options**

- *Raw-tag editing first*: closer to the files, but fixing an album means repeating the same edit per file and per format.
- *Retrying unwritten changes automatically*: rejected; files changing without an explicit decision is exactly what SongOrbit exists to prevent.
- *Undo by snapshot restore*: exact, but silently discards any later edits to the same files.
