# MusicBrainz identifies, Discogs pins editions, and neither overwrites silently

Superseded by ADR-0015: one Main source wins, and the other fills gaps.

Cantella uses two external sources with different jobs. MusicBrainz (Phase 2) identifies Recordings, through AcoustID fingerprints and embedded IDs, and suggests titles, dates and artist credits. Discogs pins which edition of a Release Group a Release is (label, catalogue number, barcode) and supplies each artist's Discography for the completionist checklist (#29). Both are stored as generic external links on Artists, Release Groups and Releases, so each source plugs in the same way.

Neither source changes a catalogue value on its own: anything either wants to change is a suggestion a User approves, recorded with its Provenance. An edition is only *confirmed* by hard evidence (a Discogs ID, a barcode, a catalogue number plus label, or a rip log via its MusicBrainz disc ID); a title match is a best guess, which is enough to count a Release Group as owned but is flagged as unconfirmed in completionist mode. Two sources fighting over the same field, or a wrong automatic match overwriting curated metadata, would be worse than asking.
