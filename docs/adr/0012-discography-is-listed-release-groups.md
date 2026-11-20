# Discography materializes listed Release Groups with External Links

A Discography is every Release Group an artist has published as listed by the outside sources, whether or not the library holds it. An album both Discogs and MusicBrainz list is one entry. External Links live on Release Groups.

On refresh, fetch results are merged and written as catalogue Release Groups marked `listed`, each with External Links for the Discogs Master or release and any MusicBrainz release groups. Sources no longer own shadow item tables; identity matching (Master links, and title+year when Discogs never made a Master) happens at write time. Checklist and Discover read listed Release Groups.

The trade-off: a refresh rewrites the listed set, so a source-only row that no longer appears is unmarked rather than kept in a per-source cache. We accept that, because one catalogue identity per album is the product language, and holding two parallel item lists forced merge on every read.
