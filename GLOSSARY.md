# Cantella

Self-hosted management of a personal music library: identifying, tagging, organising and keeping the history of audio files that other players then use.

## Language

### Catalogue

**Recording**:
A distinct piece of recorded audio, such as one performance or mix. Remasters, live versions, alternate edits and re-recordings are different Recordings.
_Avoid_: Song, tune

**Release**:
A specific published edition of a set of Tracks, such as the 2010 CD or a 2024 web release. Albums of a box set stay separate Releases even when their files carry the box's one MusicBrainz release ID and their tracks would share a place.
_Avoid_: Album (when meaning a specific edition)

**Edition details**:
What tells one Release apart from other editions: label, catalogue number, barcode, media and country, such as Indie Recordings INDIE045CD for the Blackjazz CD. Kept in the files' standard tags. Outside sources can confirm them but never replace them.
_Avoid_: Pressing info, release info

**Box set**:
One boxed product holding several albums with their own names, such as Oh By The Way (511 2672). Its albums stay separate Releases, and it is its folder: everything inside belongs to it. One long title over several discs is a Release, not a box set.
_Avoid_: Box, collection, compilation

**Release Group**:
An album, EP or single across all of its editions, such as Blackjazz whatever the label, country or format. Each Release belongs to one Release Group. A Release Group may be listed in the Discography with none of its Releases held.
_Avoid_: Master, album (when meaning a specific edition)

**Discography**:
Every Release Group an artist has published, as listed by the outside sources (Discogs, MusicBrainz), whether or not the library holds it. An album both sources list is one entry.

**New album**:
An album that newly appeared in an artist's Discography: one a refresh found that the lists didn't have before, such as a new Shining album the week Discogs lists it. Shown in Discover until a User Wants it, marks it Not interested, or marks it Seen; each User's Seen are their own. An album some list had from the first fetch is never new.
_Avoid_: Recent release, latest

**Related artist**:
An artist not in the library that a source relates to one that is: a band member, a group they're in, an alias, a subgroup or a collaborator, such as Jørgen Munkeby, a member of Shining, or an artist a source finds similar. Shown in Discover's Artists tab, grouped under the artist of yours they come from (those several of yours point to go on top), until a User wants them or marks them Not interested.
_Avoid_: Recommendation, similar artist (that's one kind)

**External Link**:
An Artist, Release Group or Release's entry in an outside source, such as Shining's page on Discogs. It records where it came from: the tags, a confirmed Candidate, added by hand, matched from its Edition details, or linked through the other source. An unlinked one is remembered, so it's never linked again without someone choosing it.
_Avoid_: Match, mapping

**Candidate**:
An entry in an outside source that might be the same Artist, waiting for an Editor to confirm it or choose "None of these". A Candidate is never linked by itself.
_Avoid_: Suggestion, match

**Completionist**:
A User's choice to track every edition of a Release Group rather than just the Release Group. Set for the whole library, an artist or a Release Group; the most specific setting wins.

**Fingerprint**:
A compact description of a Recording's sound, made from an Audio File on this machine. Copies of the same audio share one. Looked up in AcoustID, a sure match names the MusicBrainz Recording; anything less keeps the alternatives for an Editor to confirm or dismiss.
_Avoid_: Hash (that's the Audio Payload's identity, not its sound)

**Track**:
A Recording's position on a Release: disc number, track number and the title as printed there.
_Avoid_: Song, file

**Compilation**:
A Release whose Tracks are by different artists, such as a soundtrack or a various-artists collection. Without an album artist it is credited to Various Artists.

**Collaboration credit**:
An artist credit naming more than one artist, such as "Korn & The Dust Brothers" on a soundtrack. It's split into the artists in it, each of whom lists the track as one they appear on, while the track keeps the credit as written. A real artist whose name joins others, such as Simon & Garfunkel, isn't one.
_Avoid_: Featured artist (that's one way a credit joins artists)

**Uncatalogued Release**:
A Release no catalogue will ever list: your own recording, a custom remaster, fan edit, needle drop or bootleg, such as *Cowboys from Hell (Custom Remaster)*. An Editor marks it, with its kind and where it came from; it may be a version of a real album, or of none. An official release that only looks like a bootleg, such as a band's own soundboard recording, is an ordinary Release.
_Avoid_: Unofficial release (an own recording isn't unofficial), bootleg (one kind of it), unmatched release

**Provenance**:
Where a catalogue value came from: imported from embedded tags, supplied by a metadata provider, or edited by a User.
_Avoid_: Source (alone)

**Locked field**:
A field of a Release, or of one of its Tracks, that an Editor has locked so Cantella never suggests or changes it, such as the genre of an album you've curated by hand. Locking a whole Release locks each of its fields. Editing it means unlocking it first. If another tool changes it, Cantella flags it to put back or keep, and writes nothing by itself. Kept in Cantella only, never in files.
_Avoid_: Protected field, override

**Suggested value**:
A value outside sources hold for a field that a Release leaves empty or holds differently, such as Discogs and MusicBrainz both giving Indie Recordings as the Blackjazz CD's label. One per field, naming every source that holds it; when sources disagree with each other, the Main source's value is suggested and the other is shown under Sources differ (ADR-0015). Never written until a User accepts it. Keeping the file's own value instead is remembered for every source.
_Avoid_: Candidate (that's a possible External Link), correction

**Main source**:
The outside source whose values win, set once for the whole library: MusicBrainz by default, or Discogs. The other source fills gaps the Main source leaves, and stands in as the Main source for a Release the Main source can't be linked to, such as a bootleg only Discogs lists (ADR-0015).
_Avoid_: Primary source, source of truth

**Stage**:
One of the three groups a Release's issues are worked in, in order: Shape (the right files, grouped correctly, rips checked), Tags, then Finishing (names, artwork, ReplayGain). A later Stage's issues wait for the earlier one. A Release is done when no Stage has an issue (ADR-0015).
_Avoid_: Phase (that's the spec's development phases), step

**Policy**:
A standing rule an Editor switches on once, such as "Fill empty fields where sources agree". Cantella checks the library on a schedule and proposes Tag Changes (or Artwork Changes) that still wait for an Editor to write. A Policy never writes files by itself.
_Avoid_: Rule engine, auto-tagger, Bliss rule

**Duplicate**:
Two or more Audio Files holding the same Track in the same format and quality, such as an accidental second copy of a FLAC. Something to tidy up. A Recording appearing on several Releases is not a Duplicate.
_Avoid_: Shared recording (as a synonym)

**Copy**:
An Audio File holding a Track that is also held in a different format or quality, such as an M4A converted for a phone alongside the FLAC, or a hi-res download alongside a CD rip. Usually deliberate, so shown but not flagged as a problem.
_Avoid_: Duplicate (for a different format)

### Files and history

**Audio File**:
A physical file in a Storage Root, with a stable identity that survives renames, moves and tag edits.
_Avoid_: Track, song, file path

**Audio Payload**:
The encoded audio inside an Audio File, excluding tags, artwork and container metadata. Tag edits never change it.
_Avoid_: Audio stream, audio data

**Tag Snapshot**:
A complete, recoverable copy of everything in an Audio File except its Audio Payload, taken at one point in time.
_Avoid_: Backup, tag copy

**Baseline**:
The first Tag Snapshot of an Audio File, taken when Cantella first reads it. Never replaced, so the file as it was found can always be restored.

**Tag Change**:
One approved edit to embedded tags across a set of Audio Files, such as setting *Blackjazz*'s album artist on all its files, or an edit noticed from another tool. Can be undone; undoing is itself a Tag Change.
_Avoid_: Edit, change set

**Unwritten Tag Change**:
A Tag Change that Cantella holds but hasn't written to a particular Audio File yet, because the file couldn't be written. Waits for an Editor to Write or Discard it.
_Avoid_: Pending write, queued change

**Track Move**:
A Tag Change that puts Tracks into another Release by writing that Release's album details into their files: merging a Release into another (every Track), splitting Tracks off into a new Release, or moving some across. Not an Audio File moved on disk (see Possible Move).
_Avoid_: Regroup, reassign

**Naming Pattern**:
The rule that turns a Track's catalogue values into a file path, such as `%albumartist%/%date% - %album%/$num(%tracknumber%,2) %title%`, written in MusicBrainz Picard's script syntax. There's one for the library, which a Storage Root can override.
_Avoid_: Template, format string

**Rename**:
One approved renaming of a Release's Audio Files to the paths their Naming Pattern gives. A folder's other files (artwork, cue sheets) go too when all of its audio goes to one new folder. Never overwrites anything, and can be undone.
_Avoid_: Organise, reorganise

**Conversion**:
One approved making of Copies of a Release's Audio Files in another format, such as AAC Copies of *Blackjazz* in a "Phone" Storage Root, named by that root's Naming Pattern. Lossy files are copied as they are, never converted to another lossy format. Never overwrites anything; the originals aren't touched.
_Avoid_: Transcode, export

**Rip Log**:
The log a CD ripper (EAC, XLD, whipper or dBpoweramp) wrote when it ripped one disc, kept in the Release's folder, such as `Shining - Blackjazz [IOGMAR 016] (1).log`. It belongs to the disc whose files fit its contents, whatever it's named. It says how the rip went and what each track's checksums were.
_Avoid_: Rip report, EAC log (for all of them)

**Rip Problem**:
Something a Rip Log says went wrong: read errors, Test and Copy disagreeing, or the log edited since its ripper signed it.

**Artwork Change**:
One approved fix to a Release's front cover, such as embedding Cowboys from Hell's folder image into its files or replacing Blackjazz's cover with its edition's. Its embedded part is a Tag Change; its folder part keeps whatever image it replaced. Can be undone as a whole.
_Avoid_: Art fix, cover update

**Audio File Version**:
One recorded change to an Audio File: first seen, moved, tags changed, audio changed, gone missing or found again. Together they are the file's history.
_Avoid_: Revision, event

**Possible Move**:
An Audio File that may be a missing Audio File moved elsewhere, but where Cantella can't tell which, for example because there are copies. An Editor decides; joining keeps the missing file's history.

**Scan**:
One pass over a Storage Root that records which Audio Files are in it. A file a complete Scan no longer finds is marked missing, never forgotten.
_Avoid_: Import, sync

**Scan Problem**:
Something a Scan couldn't read or chose not to follow, such as an unreadable folder or a symbolic link. Recorded, never fatal.

**Storage Root**:
A configured top-level directory whose Audio Files Cantella manages. Each holds lossless audio (FLAC, ALAC), lossy audio, or any: a Lossless library keeps the masters Copies are made from, a Lossy library what couldn't be found lossless. Imports go to the library for their kind.
_Avoid_: Library folder, music directory

### Acquisition

**Wanted**:
A Discography entry, or a Completionist's edition, that Cantella should download: it searches for it, grabs the best result that fits the Download Rules, and keeps trying until the library holds it at the cutoff. Wanting something approves downloading it.
_Avoid_: Monitored

**Indexer**:
A torrent or Usenet site that can be searched for releases, reached through Prowlarr or added directly by its Torznab or Newznab address.
_Avoid_: Tracker, provider

**Download Client**:
The program that fetches a grabbed result: qBittorrent, Transmission or Deluge for torrents, SABnzbd or NZBGet for Usenet, or slskd for Soulseek. slskd is also searched, alongside the Indexers: on Soulseek a result is one user's folder.

**Download Rules**:
What a result must be to be grabbed: a Quality Profile (formats in order of preference, and a cutoff where Cantella stops looking for better), a Release Profile (words required, refused or preferred) and a Metadata Profile (which kinds of release count). Set for the library or an artist; the most specific wins.
_Avoid_: Quality settings

**Download**:
One grabbed result, from being sent to a Download Client to being imported or failing.

**Import**:
Bringing a finished Download's files into a Storage Root: checking them against what was Wanted, then tagging and naming them like the rest of the library. One that isn't a sure match waits for an Editor. The downloaded files themselves are never changed.
_Avoid_: Scan (that finds files already in a Storage Root)

**Upgrade**:
A better version of an album held below its cutoff, downloaded because it's still Wanted. It's imported alongside what was held, which stays until an Editor keeps both or moves the lossy files to the Recycle Bin.
_Avoid_: Replacement

**Recycle Bin**:
The one folder, outside every Storage Root, that files Cantella removes are moved to, keeping their place in their Storage Root. Nothing in it is deleted until someone empties it.
_Avoid_: Trash

**Blocklist**:
Results that failed or were turned down, never grabbed again unless taken off it.
_Avoid_: Blacklist

### People

**User**:
A person with a login. All Users share one library; each has their own dashboard layout.
_Avoid_: Account, member

**Admin**:
A User who manages settings, Storage Roots, integrations and other Users.

**Editor**:
A User who may change the library: approve metadata, write tags, move or rename Audio Files and restore Tag Snapshots.
_Avoid_: Curator

**Viewer**:
A User who may browse and search but change nothing.

## Disc Image

A disc ripped as one audio file with a cue sheet beside it, such as Overkill's Horrorscope as one FLAC with its cue. Flagged in a Release's Issues as a disc in one file. An Editor can split it into one FLAC per track: the cue sheet gives where each starts, every cut is exact, Cantella proves the tracks join back into precisely the image, and only then moves the image to the Recycle Bin. The cue sheet and any log stay in the folder. Cue sheets Cantella can't split yet (a hidden track before track 1, several files, data tracks) are explained, not guessed at.
