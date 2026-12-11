# One main source wins, the other fills gaps, and a Release is finished in three Stages

Supersedes ADR-0008.

ADR-0008 gave MusicBrainz and Discogs separate jobs but equal weight over values: when they disagreed about a field, the Suggested value became a conflict for a User to settle. In practice that made correct tagging a moving target. Every new way of linking (an edition, an album, a Discogs Master) added states where the two sources could disagree or leave gaps, and a Release could sit "not done" with nothing wrong in its files, only because the sources differed. A Release counted as unlinked unless both sources were linked, so pinning the exact edition on Discogs left it looking worse than a vaguer MusicBrainz album link.

## One main source

One global setting names the **Main source**: MusicBrainz by default, or Discogs. There is no per-Artist or per-Release choice.

- The Main source's value wins. Where both sources hold a value for a field and they differ, the Suggested value is the Main source's. The other value is shown on the Release page under **Sources differ**, for reference. It is not an issue.
- The other source **fills gaps**: a field the Main source has no value for takes the other source's value as its Suggested value. This includes edition details: a MusicBrainz album link (edition unknown) with a Discogs edition link gets its label, catalogue number and barcode from Discogs.
- When a Release can't be linked to the Main source, the other source **stands in** as its Main source. "Sources not linked yet" is an issue only when no source is linked.
- A **Locked field** beats both sources, as before, and is shown as the User's own value rather than only a padlock. A full date is never replaced by a vaguer one from a source.

Nothing is written without a User accepting it; that part of ADR-0008 stands.

## Three Stages

A Release is **done** when its page raises no issues. The issues are grouped into three Stages, worked in order, because each depends on the one before:

1. **Shape**: are these the right files, grouped correctly? Files not in any Release, disc images to split, Releases that may be the same album, rip check problems.
2. **Tags**: not linked, links that disagree with the tags, track tags to fill or change, Locked fields changed, Tag Changes waiting to be written.
3. **Finishing**: file names, files that can't be named, artwork, ReplayGain.

A later Stage's issues are still listed, marked as waiting for the earlier Stage, and aren't put forward as the next thing to do. Rip checks are in Shape because they don't depend on tags, and a bad rip means re-ripping before any tagging is worth doing. Every Stage counts towards done: Finishing isn't optional, it's last. Adding a new check later adds work to its Stage; it doesn't move a Release's Tags Stage back.

## Considered

- **Equal weight with conflicts settled by a User** (ADR-0008). Rejected for the reasons above.
- **Needing both sources linked.** Doubles the matching work for every Release, including the hard cases, for little gain once one source fills the tags.
- **Done means Tags only, with the rest optional.** Rejected: Cantella is for library maintenance, and the Finishing checks are part of the job.
