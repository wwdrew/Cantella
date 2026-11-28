# Releases discover artists, and lanes share a service's requests

A Release is what Cantella corrects: its files are the thing being fixed. Matching a Release to its Discogs and MusicBrainz release gives it verified metadata, and that fans out: the release's credit names its artist (with the ID), and the artist's identity unlocks the artist's detail (discography, related artists), which unlocks what's derived from it (Completionist, Wanted, artwork). The artist name search is the fallback for when a Release's matching ends with no sure edition and its Artist is still unlinked. It starts by itself and only produces ranked Candidates for an Editor to confirm; it never links.

We reached this from the alternative that came first: searching Discogs for each artist by name, then matching albums. That put the least reliable evidence first. For a common name like Foe, Discogs listed the right artist ninth and offered five, while the album's own credit ("FOE (8) - Bad Dream Hotline") named the artist exactly. It also let slow discography fetches run ahead of the cheap release matches that identify the artist.

Every outside service allows only so many requests, and several kinds of work want them at once. So pacing is one `Cantella.RateLimit` per service, shared by lanes at the level of single requests, not jobs:

- `:interactive`, someone is waiting on the answer, always goes first
- `:identity` finds out what a Release or Artist is (weight 6)
- `:detail` fills in what's known about an Artist (weight 3)
- `:refresh` keeps old data fresh (weight 1)

A lane with nothing waiting gives its share to the others, and one that was idle returns at the present without catching up. A job's lane is set for it when it starts, by what it does; code that names no lane is `:interactive`, so a person clicking is never queued behind a backlog. Because lanes interleave request by request, a long discography fetch can't hold up release matching, and release matching can't starve artists.

`Cantella.RequestCache` sits in front of the Discogs and MusicBrainz reads. Many Releases share an Artist, so many jobs ask for the same page; a question already being asked isn't asked again (the second caller waits for the first's answer), and a good answer, or "doesn't exist", is kept for ten minutes. Failures aren't kept.

A Release's matching ends as linked or *waiting for an Editor*, never as a job that holds a queue until a person decides.
