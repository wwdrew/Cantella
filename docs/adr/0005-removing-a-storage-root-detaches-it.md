# Removing a Storage Root detaches it; only Forget deletes history

Removing a Storage Root keeps everything SongOrbit knows about its files: scanning stops, its Audio Files are marked missing and leave the catalogue, and their history, Tag Snapshots and Recordings stay. Adding the same folder again re-attaches the root, and adding the library under a new path matches each file back by its Audio Payload (ADR-0006). Deleting that history is a separate **Forget** action, offered only for removed roots and confirmed by typing the root's name; it deletes Tag Snapshot data only when no other Audio File uses it.

We chose this over deleting on removal because the Baseline Tag Snapshot is the only way back to a file as it was found (ADR-0001), and a single wrong click, or moving a library to a new mount, must not lose it. Removed roots keep their path (so re-adding re-attaches) but free their name. Their files don't count as missing in Needs attention: removing them was deliberate.
