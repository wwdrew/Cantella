---
title: Rip verification
description: How often files are checked against their rip logs.
---

**Settings → Rip verification** (Admin). Files with a rip log are checked
against it when the log is found, and again on a schedule, because bit rot
doesn't change a file's size or date, so a scan can't see it.

- **Every N days**: how often every checked file is checked again (0 never).
  The page shows when the oldest check was. **Check everything now** decodes and
  checks every file with a rip log immediately.
- **Other people's rips**: also compare against others' rips of the same
  pressing (AccurateRip and CTDB). Each disc is looked up by its table of
  contents, never its audio or file names.
- **Checks at once**: how many Releases are checked in parallel.
