---
title: Backups and updates
description: Back up, update and roll back an alpha install.
---

:::caution[Alpha]
Cantella is alpha: it works, but expect rough edges, and take backups.
:::

## What to back up

Two things hold your state, and both are needed to restore tags: the database
and the `data` volume, which holds Tag Snapshots and artwork. Your music files
are never in either; Cantella only changes them when you approve a change.

```sh
docker compose exec db pg_dump -U cantella cantella > cantella-$(date +%F).sql
docker run --rm -v cantella_data:/data -v "$PWD":/backup debian:trixie-slim \
  tar czf /backup/cantella-data-$(date +%F).tgz -C /data .
```

The volume is named `<project>_data` (the folder name by default);
`docker volume ls` shows it. The `data` volume must not be inside a Storage
Root. Keep backups private: the database holds your integration credentials.

## Updating

The image is built on your server; nothing is published yet.

```sh
git pull
docker compose up -d --build   # migrations run on start
docker compose logs -f app     # watch it come up; Ctrl-C leaves it running
```

## Rolling back

`git checkout <earlier commit>`, then `docker compose up -d --build`. A
migration that has already run isn't undone, so restore the database dump too
if you go back past one.
