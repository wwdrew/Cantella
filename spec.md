# Music Library Management Platform — Master Project Specification

## 1. Project Vision

Build a self-hosted, subscription-free, all-in-one music library management platform.

The application should bring together the most useful functionality currently spread across tools such as Lidarr, Bliss, MusicBrainz Picard, Prowlarr and other music acquisition, identification, tagging and organisation applications.

The objective is not simply to create another music player or a frontend for existing applications. It is to create a central system that manages the entire music library lifecycle.

The application should own the workflow, metadata, decisions, file organisation, automation and history.

External services and applications should provide capabilities where appropriate, but the user should have one coherent interface and workflow.

### Core objectives

- Discover and acquire music.
- Identify audio recordings accurately.
- Retrieve and reconcile metadata.
- Manage embedded tags and artwork.
- Organise files and folders.
- Monitor artists and wanted releases.
- Detect duplicates and library problems.
- Automate routine maintenance.
- Preserve user-curated metadata.
- Maintain complete tag history and rollback capability.
- Work alongside existing playback applications.
- Eventually provide its own playback-compatible API.

**Important product principle: Manage once, play anywhere.**

Users should be able to use this application to manage their music without being forced to abandon their existing playback software.

Playback is not a priority for the initial release.

---

## 2. Product Principles

1. Self-hosted and subscription-free.
2. Designed for homelab and Docker environments.
3. One application, one interface, one database and one coherent workflow.
4. Attractive, polished and practical UI.
5. Safe file operations, with previews and explicit confirmation.
6. No silent overwriting of carefully curated metadata.
7. Full audit history and recoverable tag changes.
8. Metadata provenance and user overrides.
9. Extensible provider integrations without premature framework complexity.
10. Existing playback applications remain first-class consumers of the library.
11. PostgreSQL is the only initially supported database.
12. Prioritise reliability and data integrity over aggressive automation.

---

## 3. Technology Stack

Use the following technology stack:

- Elixir
- Phoenix Framework
- Phoenix LiveView
- PostgreSQL
- Ecto
- Oban for background jobs
- PostgreSQL full-text search and pg_trgm
- JSONB for flexible provider-specific metadata
- Chromaprint for audio fingerprinting
- AcoustID for fingerprint lookup
- MusicBrainz for catalogue metadata
- Local filesystem for music storage
- Filesystem storage for artwork, with database references

### Database requirements

PostgreSQL is the sole supported database engine initially.

Do not introduce unnecessary database abstraction or compatibility work for MySQL, SQLite or other engines.

The application should have its own dedicated PostgreSQL database and credentials. Users should be able to reuse an existing PostgreSQL installation or optionally deploy a PostgreSQL container.

Do not introduce Redis, MongoDB or Elasticsearch initially.

Audio files must never be stored as database blobs.

---

## 4. Core Domain Model

Keep the distinction between a physical audio file, a recording, a track and a release.

### Main entities

**Artist**

- MusicBrainz ID
- Name and sort name
- Aliases
- Artist type
- Country
- Disambiguation
- Artwork
- Relationships

**Release**

- Release title
- Release group
- Release date
- Country
- Label
- Catalogue number
- Barcode
- Release type
- Format and edition
- MusicBrainz ID
- Artwork

**Recording**

- Actual musical recording
- Title
- Duration
- MusicBrainz recording ID
- AcoustID associations
- Artist relationships
- Version and recording information

**Track**

- Release membership
- Disc number
- Track number
- Track title as listed on the release
- Associated recording

**AudioFile**

- Stable internal UUID
- Current and historical file paths
- Filename
- File size
- Format and codec
- Bitrate
- Sample rate
- Bit depth
- Channels
- Duration
- Whole-file cryptographic hash
- Audio fingerprint
- Embedded metadata
- Associated recording, release and track
- Import and scan status
- File identity and version history

A recording may exist as multiple physical files and appear on multiple releases. Remasters, live recordings, alternate edits, compilations and rerecordings must not be incorrectly collapsed into one identity.

### Additional entities

- MetadataSource
- MetadataFieldProvenance
- Fingerprint
- TagChangeSet
- TagSnapshot
- TagFieldChange
- AudioFileVersion
- TagRestoreEvent
- FileOperation
- ImportJob
- ScanJob
- AcquisitionRequest
- Download
- Provider
- StorageLocation
- Artwork
- OrganisationRule
- UserCollection
- AuditEvent
- PlaybackIntegration
- PlaybackLibrary
- ExternalLibrarySync

---

## 5. Metadata Identification and Reconciliation

The application must identify music using audio fingerprints and metadata sources.

### Identification workflow

1. Scan music directories.
2. Extract embedded tags and technical information.
3. Generate Chromaprint fingerprints.
4. Query AcoustID.
5. Retrieve candidate MusicBrainz recording IDs.
6. Retrieve relevant recording, release and artist metadata.
7. Compare existing embedded metadata against suggested metadata.
8. Present uncertain matches for review.
9. Apply approved changes.
10. Update the database and file metadata.
11. Record provenance and history.

Fingerprint matching must not be treated as definitive release or edition identification.

A fingerprint may identify a recording without establishing whether the file belongs to a particular remaster, release, compilation or edition.

### Metadata review inbox

Provide a unified review interface displaying:

- Current embedded metadata.
- Suggested provider metadata.
- Fingerprint evidence.
- Technical audio information.
- Matching alternatives.
- Conflicting metadata.
- Confidence and uncertainty explanations.

Allow decisions at field level:

- Keep existing value.
- Use provider value.
- Enter manual value.
- Reconcile or merge values.

Bulk changes should be available where safe.

Never overwrite manually curated metadata simply because a provider has supplied a different value.

### Metadata provenance

For important metadata fields, record:

- Source.
- Whether imported, provider-supplied, generated or manually edited.
- Timestamp.
- Previous value.
- Current value.
- Whether the field is protected by a user override.

Support field-level and metadata-group protection against automatic modification.

---

## 6. Tag History, Versioning and Recovery

This is a core architectural requirement, not an optional enhancement.

The application must protect carefully curated embedded metadata against accidental or automated overwrites.

### Tag write lifecycle

Every tag-writing operation must:

1. Read the original embedded metadata.
2. Capture a recoverable snapshot of the complete original tag state.
3. Preview the proposed changes.
4. Obtain required user approval.
5. Write the updated tags.
6. Read the tags back from the file.
7. Verify the result.
8. Record the new state and audit event.

If a recoverable snapshot cannot be created, the application must not modify the tags.

### Snapshot completeness

Do not limit snapshots to the fields understood by the application.

Preserve, where supported:

- Standard tags.
- Unknown and custom tags.
- ReplayGain.
- Comments.
- Lyrics.
- MusicBrainz identifiers.
- Embedded artwork.
- Format-specific metadata.
- Original tag format and version.
- Other non-standard metadata.

Investigate preserving the original embedded tag block or an exact recoverable file copy where necessary.

Consider configurable retention and storage management, but never sacrifice the ability to recover a previous tag state.

### History entities

Implement:

- TagChangeSet
- TagSnapshot
- TagFieldChange
- AudioFileVersion
- TagRestoreEvent

Record operation type, timestamp, initiating user or process, metadata source, before and after states, file identity and verification status.

Operation types must include:

- Manual edit
- MusicBrainz enrichment
- Automatic reconciliation
- Bulk tagging
- Import
- Restore

### File identity

Every managed AudioFile must have a stable UUID.

Maintain historical file paths, hashes, sizes and modification information.

Whole-file hashes will change when tags change. Therefore, maintain historical hashes and associate snapshots with their corresponding file versions.

Use audio fingerprints as supporting evidence, not as the sole basis for identifying a file.

If a file has been externally replaced or its audio content has changed, do not blindly restore old tags.

Require review when file identity cannot be verified.

Renaming and moving files through the application must preserve the AudioFile UUID and its version associations.

### Rollback functionality

Users must be able to:

- Restore the immediately preceding tag version.
- Restore any historical tag version.
- Compare two versions.
- Restore individual fields.
- Restore a complete tag set.
- Perform bulk restoration.
- Preview the proposed restoration.

A restoration is itself a new event and snapshot. Never erase previous history.

Rollback must restore tags, not an older audio recording or remaster. It must not reverse unrelated changes to the audio stream.

### Safe writes

Where practical:

- Write to a temporary file.
- Verify the resulting tags.
- Perform an atomic replacement.
- Preserve permissions and relevant file attributes.
- Record the new hash.
- Retain a recovery path if an operation fails.

Account for differences between supported audio formats and tagging systems.

### User interface

Provide tag history on individual track/file detail pages and a global history view.

Show:

- Before/after differences.
- Source and operation type.
- Timestamp.
- User or process.
- Verification status.
- Restore controls.
- Field-level restoration.
- Warnings if file identity is uncertain.

---

## 7. File Organisation

Support configurable storage roots and organisation rules.

Example:

Music/
Artist/
Album (Year)/
01 - Track.flac

Support configurable patterns for:

- Artist directories.
- Album directories.
- Track filenames.
- Disc numbering.
- Compilations.
- Various Artists.
- Artwork.
- Quality and format rules.

Provide:

- Rename previews.
- Move previews.
- Collision detection.
- Duplicate detection.
- Safe operation confirmation.
- File operation history.
- Rollback where feasible.

File paths must never be treated as file identity.

File organisation operations must preserve embedded metadata and tag history.

---

## 8. Playback Application Compatibility

The application must coexist with existing music playback applications.

It must not force users to migrate to a new player.

### Core compatibility principle

The management application owns music acquisition, identification, metadata, tagging, organisation and file history.

External playback applications consume the resulting music library.

The application must manage its own database independently of external player databases.

### Shared filesystem compatibility

Store music in conventional filesystem structures that other applications can access.

Support:

- Standard directory and filename structures.
- Docker volume mappings.
- Network-mounted libraries.
- Read-only access for external playback applications.
- Configurable music storage roots.

External playback applications should be able to scan and play the files without depending on the management application's internal database.

### Metadata compatibility

Use widely supported embedded metadata standards.

Support appropriate fields for:

- Artist.
- Album artist.
- Album.
- Track title.
- Track and disc numbers.
- Release date.
- Original release date.
- Genre.
- Compilation status.
- Embedded artwork.
- MusicBrainz identifiers.
- ReplayGain.
- Lyrics and other supported metadata.

Preserve unknown and custom tags wherever possible.

Consider compatibility differences between playback applications when writing metadata.

### Initial playback integrations

Investigate and progressively support:

- Plex
- Jellyfin
- Navidrome
- Roon

Also ensure compatibility with desktop players such as:

- MusicBee
- foobar2000
- Other standard filesystem-based music players.

Integrations should be modular.

Where supported, connect to external playback server APIs to:

- Discover existing music libraries.
- Configure or validate library paths.
- Trigger library refreshes after changes.
- Check synchronisation status.
- Report integration errors.

Do not require external playback applications to use our internal database.

### External modifications

The application must detect when files have been modified outside its own workflows.

On detecting external modifications:

1. Identify the affected file.
2. Compare the current file against recorded versions.
3. Determine whether embedded tags, artwork or audio content changed.
4. Preserve the existing tag history.
5. Present conflicts for review where appropriate.
6. Never silently overwrite external modifications.

External changes must not invalidate the ability to recover previous tag versions.

### Playlist support

Support standard playlist export and management, including M3U.

Consider path compatibility for different playback environments.

### Future: Subsonic/OpenSubsonic API

Design the architecture so that the application can eventually implement a Subsonic/OpenSubsonic-compatible API.

This would allow compatible playback clients to:

- Authenticate.
- Browse artists, albums and tracks.
- Search the library.
- Retrieve artwork.
- Stream audio.
- Access playlists where supported.

This is a future capability, not a first-release requirement.

Keep the API modular and independent of the core management workflows.

The application should eventually be usable as both a music management platform and an optional music server.

---

## 9. Acquisition

Acquisition is a later development phase, after the library and metadata foundations are reliable.

Long-term functionality should include:

- Wanted artists and releases.
- Release monitoring.
- Search configured providers.
- Compare editions, formats and quality.
- Download monitoring.
- Automated import.
- Identification, tagging and organisation after acquisition.

Potential integrations:

- Prowlarr.
- Indexers.
- qBittorrent.
- Transmission.
- SABnzbd.
- Other download clients.

Prowlarr should be optional infrastructure. The application should own the user-facing search and acquisition workflow.

Avoid blindly cloning every feature of the \*arr ecosystem.

---

## 10. Navigation and Information Architecture

Use a persistent left-hand navigation sidebar.

### Workspace

- Overview
- Library
- Artists
- Releases
- Discover

### Management

- Acquisition
- Metadata
- Organisation
- Tag History
- Activity & Jobs

### Integrations and configuration

- Integrations
- Settings

Include global search and a command palette accessible through Ctrl+K / Cmd+K.

Search should cover artists, albums, releases, tracks and files.

It should also support navigation to review queues and common operations.

Playback integrations should be configured under Integrations rather than creating separate disconnected application areas.

---

## 11. Dashboard

Create a balanced control-centre dashboard.

It must answer:

1. What do I have?
2. What's happening?
3. What needs my attention?

### Customisation

Dashboard panels must support:

- Moving.
- Resizing.
- Hiding and restoring.
- Adding widgets.
- Reordering.
- Named layouts.
- Restoring defaults.

Persist dashboard configuration per user.

Use a responsive 12-column desktop grid.

### Proposed panels

- Library statistics: tracks, albums, artists, storage.
- Needs attention: unmatched tracks, metadata conflicts, possible duplicates, failed operations.
- Activity summary: downloads, scans, fingerprinting, tagging and imports.
- Recently added releases with artwork.
- Wanted releases and recently found items.
- Library health: metadata completeness, artwork, missing files and duplicates.

### Unified attention inbox

Aggregate actionable problems from across the application:

- Identification.
- Metadata.
- Acquisition.
- Organisation.
- Library health.
- Playback integration errors.
- External file changes.
- Tag history and recovery warnings.

Each item should explain what happened, why it matters, the associated file or record, and the recommended action.

Provide safe bulk resolution where appropriate.

### Activity drawer

Provide a persistent expandable bottom drawer.

Collapsed state shows active job count and status.

Expanded state shows:

- Jobs.
- Progress.
- Job type.
- Errors.
- Retry controls.
- History.

Users should be able to inspect job details without losing their current page context.

---

## 12. User Interface Design

The interface should be modern, polished and practical.

Use BookOrbit as inspiration for multi-panel layouts and dashboard customisation, not as a direct visual clone.

Design characteristics:

- Clean, modern interface.
- Dark-mode friendly.
- Medium information density.
- Strong use of album artwork.
- Useful compact panels.
- Clear information hierarchy.
- Responsive layouts.
- Configurable dashboard.

Avoid:

- Generic administration UI appearance.
- Oversized typography.
- Excessively rounded containers.
- Large empty cards.
- Excessive table-based layouts.
- Unnecessary decorative elements.

The application should feel like a dedicated music management product.

---

## 13. Background Jobs and Automation

Use Oban and PostgreSQL-backed job processing.

Jobs should include:

- Directory scanning.
- Audio metadata extraction.
- Fingerprinting.
- AcoustID lookup.
- MusicBrainz metadata retrieval.
- Metadata reconciliation.
- Tag writing.
- Tag verification.
- Tag restoration.
- Artwork retrieval.
- File organisation.
- External playback library refresh.
- Acquisition and download monitoring.
- Library health checks.

Jobs must expose progress, status, errors, retry behaviour and history.

Operations that affect embedded metadata or files must respect the safety and recovery requirements.

---

## 14. Development Phases

### Phase 1 — Foundation and Library

Build:

- Phoenix application.
- PostgreSQL database.
- Ecto schemas and migrations.
- Authentication if required.
- Storage root configuration.
- Filesystem scanner.
- Audio metadata extraction.
- Technical file information.
- Core domain model.
- Library browser.
- Dashboard foundation.
- Activity drawer.
- Oban background jobs.
- Stable AudioFile identity.

Initial MVP must allow a user to point the application at an existing music directory, scan files, extract metadata and browse the resulting catalogue.

Do not start with acquisition or playback.

### Phase 2 — Identification and Metadata

Build:

- Chromaprint integration.
- AcoustID lookup.
- MusicBrainz integration.
- Matching and ambiguity handling.
- Metadata review inbox.
- Provenance tracking.
- Protected metadata fields.
- Reconciliation workflows.

### Phase 3 — Tagging, History and Organisation

Build:

- Embedded tag reading and writing.
- Complete recoverable tag snapshots.
- Tag history and versioning.
- Individual and bulk rollback.
- Artwork management.
- Bulk metadata editing.
- Organisation rules.
- Rename and move previews.
- Collision detection.
- File operation history.

Tag recovery and protection must be implemented as part of the first tag-writing functionality, not postponed until later.

### Phase 4 — Playback Compatibility

Build:

- Shared filesystem compatibility.
- Standard metadata compatibility checks.
- Playlist support.
- External file change detection.
- Playback integration framework.
- Initial Jellyfin, Plex and Navidrome integrations.
- Library refresh notifications.
- Integration status and error reporting.

Investigate Roon integration separately based on available supported interfaces.

### Phase 5 — Acquisition

Build:

- Wanted artists and releases.
- Provider configuration.
- Search.
- Edition and quality comparison.
- Download client integrations.
- Download monitoring.
- Automated import and identification.
- Automatic tagging and organisation.

### Phase 6 — Advanced Capabilities

Build:

- Library health and quality tools.
- Advanced duplicate detection.
- More providers and integrations.
- Automation rules.
- Collections.
- Advanced metadata management.
- Subsonic/OpenSubsonic API.
- Optional playback functionality if justified.

---

## 15. Initial Implementation Priorities

Do not attempt to implement the entire product in one development pass.

Start with a solid foundation.

The first working version should:

1. Start reliably in a self-hosted environment.
2. Connect to PostgreSQL.
3. Configure one or more music directories.
4. Scan an existing music library.
5. Extract embedded metadata and technical audio information.
6. Maintain stable file identities.
7. Store a structured music catalogue.
8. Display artists, albums, tracks and files.
9. Provide the initial dashboard.
10. Show background jobs and their status.
11. Detect missing or problematic files.
12. Establish the architecture for metadata provenance, tag history and external playback compatibility.

Do not implement actual tag writing until recoverable snapshots and safe file operations are ready.

Do not implement acquisition or playback APIs in the initial MVP.

---

## 16. Instructions for Claude Code

Before implementing:

1. Review the complete specification.
2. Propose an architecture and module structure.
3. Identify the core domain boundaries.
4. Propose the initial PostgreSQL schema.
5. Identify risks around file identity, tag preservation and external file modifications.
6. Explain the approach to recoverable tag snapshots.
7. Explain how playback compatibility will be maintained without coupling the application to individual players.
8. Produce a phased implementation plan.
9. Identify dependencies and external services.
10. Identify assumptions requiring confirmation.

Do not immediately generate a large amount of code.

Work incrementally, with working tests and migrations.

Use clear module boundaries and avoid premature abstractions.

Prioritise correctness, reliability, data safety and a good user experience over feature count.

Where requirements are ambiguous, explain the options and recommend an approach before committing to an irreversible design decision.

The architecture must preserve the ability to implement all specified future capabilities without requiring a fundamental rewrite.
