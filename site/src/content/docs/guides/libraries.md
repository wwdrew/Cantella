---
title: Libraries
description: Mount your music folders and add them as Storage Roots.
---

Each library is a **Storage Root**, and you can have as many as you like. A
common setup keeps lossless and lossy apart.

## Mounting

Mount them in `compose.yml` under the app's `volumes`, either one line per
library:

```yaml
- /srv/music/lossless:/music/lossless
- /srv/music/lossy:/music/lossy
```

or one parent folder whose subfolders you add separately:

```yaml
- /srv/music:/music
```

Cantella only sees paths inside the container, so it doesn't matter what's
behind them on the host: a local disk, or an NFS or SMB share the host has
mounted.

Then add each folder in **Settings → Storage Roots**.

## Downloads

If you use Acquisition, also bind-mount the Download Client's finished-downloads
folder (see the commented line in `compose.yml`). If the client reports paths
that differ from where they appear in Cantella, add a Remote Path Mapping in
**Settings → Acquisition**.
