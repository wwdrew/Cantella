# Licences

Cantella is licensed under the [GNU Affero General Public License v3.0](LICENSE) (AGPL-3.0). Checked 2026-12-28.

## Elixir and Erlang dependencies

All 55 packages in `deps/` are permissive and compatible with AGPL-3.0. Taken from each package's published metadata; `heroicons` has none (it comes from GitHub) and is MIT by its repository.

| Licence | Packages |
|---|---|
| MIT | bandit, bunt, credo, dns_cluster, esbuild, finch, heroicons, idna, phoenix, phoenix_ecto, phoenix_html, phoenix_live_dashboard, phoenix_live_reload, phoenix_live_view, phoenix_pubsub, phoenix_template, saxy, swoosh, tailwind, thousand_island, websock, websock_adapter, yaml_elixir |
| Apache-2.0 | cc_precompiler, db_connection, decimal, dialyxir, ecto, ecto_sql, elixir_make, erlex, expo, file_system, fine, gettext, hpax, jason, lazy_html, mime, mint, nimble_options, nimble_pool, oban, plug, plug_crypto, postgrex, req, sobelow, telemetry, telemetry_metrics, telemetry_poller |
| BSD-3-Clause | comeonin, mix_audit |
| BSD-2-Clause | yamerl |
| BSD-3-Clause, ISC, BSD-4-Clause | bcrypt_elixir |

`bunt`, `credo`, `dialyxir`, `sobelow`, `mix_audit`, `lazy_html` and the watchers are build or test tools and are not in the release.

## Programs the container runs

These are separate programs that Cantella starts as child processes; they aren't linked into it. Versions and licences below were read from the `cantella:check` image (Debian 13 "trixie") on 2026-12-28; recheck if the base image changes.

| Program | Used for | Licence |
|---|---|---|
| mutagen 1.48.1 (Python) | Reading and writing tags | GPL-2.0-or-later |
| FFmpeg 7.1.5 (Debian 13 package) | Probing, conversion | GPL-2.0-or-later as built (`--enable-gpl`, which brings in libx264 and libx265; not `--enable-version3`, not nonfree) |
| Chromaprint `fpcalc` 1.5.1 (Debian 13 package) | Audio fingerprints for AcoustID | MIT (Expat), with a few bundled FFmpeg-derived files under LGPL-2.1+ and test code under BSD-3-Clause |
| PostgreSQL client tools, PostgreSQL | Backups, the database | PostgreSQL Licence |
| Debian base image | Runtime | Various, each package's own |

Because they run as separate programs, the AGPL covers Cantella's code only and these keep their own licences. Mutagen's "or later" clause means it's compatible with AGPL-3.0 even if the two were ever combined.

## If you publish the image

Anyone who receives the container image is entitled to the source of GPL programs inside it. The Debian packages' sources are available from Debian; link to them, and to mutagen's repository, in the release notes.

## Data services

Cantella talks to MusicBrainz, Discogs, AcoustID, Last.fm, ListenBrainz, Deezer, Apple Music and TIDAL. Their API terms are separate from the licence above, and they restrict how data may be used and cached, not whether the code may be open source. Re-read them before any public release.
