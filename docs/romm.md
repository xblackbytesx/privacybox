# Special instructions RomM

Game library manager with metadata scraping and in-browser play. The stack runs
two containers: `romm-app` (which bundles its own Valkey) and `romm-db`
(Postgres). Traefik terminates TLS and routes to port 8080 in the container, no
host port is published.

## Coming from the pre-3.0 stack

The old compose file targeted RomM 2.x/3.x on MariaDB. These settings are gone
upstream and were silently ignored by any newer image:

| Old | Now |
|---|---|
| `ROMM_HOST` | `ROMM_BASE_URL` |
| `ROMM_AUTH_USERNAME`, `ROMM_AUTH_PASSWORD` | setup wizard on first boot |
| `ROMM_DB_DRIVER=mariadb` | `ROMM_DB_DRIVER=postgresql` |
| `ENABLE_SCHEDULED_UPDATE_MAME_XML` | removed, LaunchBox metadata replaces it |
| `MYSQL_*` on the db container | `POSTGRES_*` |
| `DB_ROOT_PASS` | gone, Postgres has no separate root password here |

Also new: a `/redis-data` volume so the bundled Valkey keeps its queue across
recreates, and a `/romm/config` mount for `config.yml`.

This is a fresh start, not an upgrade. There is no cross-engine migration path,
so an old MariaDB volume cannot be reused. ROM files and anything under
`/romm/assets` survive untouched, but user accounts, collections, ratings, play
sessions, paired devices and the saves/states metadata rows do not, and scraped
artwork gets fetched again on the first scan. To keep an old database instead,
stay on `mariadb:11` with `ROMM_DB_DRIVER=mariadb` and `MARIADB_*` env vars.

Upstream still treats MariaDB as the reference driver, so Postgres-specific
migration bugs do surface on version bumps. All the ones filed so far are fixed,
and the worst of them ([#3519](https://github.com/rommapp/romm/issues/3519))
only hit shared external Postgres servers where the RomM user is not a
superuser. Here the app owns its own instance, so that class of failure does not
apply. Take the database backup before a major version jump anyway.

## Configuration

1. `cp .env.example .env` in `apps/romm` and fill in the blanks.
2. `openssl rand -hex 32` for `SECRET_KEY`. Changing it later logs everyone out.
3. Create the data directories, the bind volumes do not create them:
   `mkdir -p $DOCKER_ROOT/romm/{database,resources,assets,config,valkey}`
4. Optional: `cp config.example.yml $DOCKER_ROOT/romm/config/config.yml`.
5. Add `romm` to `DEPLOYED_APPS` in `privacybox.config`.
6. Point `romm.DOMAIN.TLD` at the host, same as every other app in the stack.

Metadata providers are all optional. Hasheous is enabled in the compose file
and needs no account, it matches on file hashes. ScreenScraper is worth the
free account for retro coverage, IGDB for anything modern. PlayMatch is a
second hash matcher and is off on purpose: manually matching a ROM forwards its
hashes, filename and filesize to a community hosted server as a suggestion.

If you reach RomM on more than one hostname, a Tailscale name or the LAN IP for
example, add each one to `ROMM_CORS_ALLOWED_ORIGINS` in `docker-compose.yml`,
comma separated. Otherwise the browser blocks the API calls from the extra
hostname and the UI loads empty.

## First start

```
./manage.sh --start --app romm
```

Open `https://romm.DOMAIN.TLD` and complete the setup wizard, which creates the
admin account. There is no default login anymore. The app creates its schema on
first boot, so give it a minute and watch `docker logs -f romm-app` before
assuming something is wrong.

Use the real hostname for this, not the host IP and port. Session and CSRF
cookies are issued with the Secure flag, a browser on plain HTTP drops them, and
the wizard's Finish button then posts without a CSRF token and fails silently.

Then point the scanner at the library and run a full scan from Settings. Sort
the collection before that first scan rather than after, see below.

## Postgres notes

The image is `postgres:17-alpine`, matching the rest of this stack. Upstream
documents `postgres:16`, the driver is the same either way.

`DB_USER` owns the database and is a superuser on this instance, which is what
the migrations expect. The image tag is pinned on purpose: Postgres will not
read a data dir written by an older major, so a jump from 17 to 18 means
`pg_dump` on the old container, then restore into the new one. Take the dump
before bumping the tag, not after.

```
docker exec romm-db pg_dump -U romm -d romm > romm-$(date +%F).sql
```

## Verification

```
curl -s https://romm.DOMAIN.TLD/api/heartbeat
docker logs --tail 50 romm-app
docker exec romm-db pg_isready -U romm -d romm
```

The heartbeat endpoint needs no auth and reports the running version plus which
metadata providers are configured. Websockets carry scan progress and pass
through Traefik without extra middleware.

## Library layout

`LIBRARY_ROOT` is mounted at `/romm/library` read-write, so uploads, firmware
management and server-side ROM patching all work. RomM expects:

```
$LIBRARY_ROOT/
  roms/
    snes/
      Super Mario World (Europe).sfc
    psx/
      Final Fantasy VII (USA)/
        Final Fantasy VII (USA) (Disc 1)/
        Final Fantasy VII (USA) (Disc 2)/
        Final Fantasy VII (USA).m3u
  bios/
    psx/
      scph5501.bin
```

A folder holding several files is one game, and RomM tags known sub-folder names
(`dlc`, `hack`, `manual`, `mod`, `patch`, `update`, `demo`, `translation`,
`prototype`, `soundtrack`). Multi-disc games need an `.m3u` next to the disc
folders, listing each disc's playable file in order.

## Platform folder names

The folder name has to be the platform slug. Case sensitive, no spaces. The ones
that trip people up:

| Platform | Slug |
|---|---|
| PlayStation | `psx` |
| GameCube | `ngc` |
| Mega Drive / Genesis | `genesis` |
| Master System | `sms` |
| Sega 32X | `sega32` |
| Virtual Boy | `virtualboy` |
| TurboGrafx-16 / PC Engine | `tg16` |
| Super Famicom | `sfam` |

The obvious ones are what you would guess: `nes`, `snes`, `n64`, `gb`, `gbc`,
`gba`, `nds`, `3ds`, `wii`, `wiiu`, `switch`, `ps2`, `ps3`, `psp`, `psvita`,
`saturn`, `dc`, `segacd`, `gamegear`, `arcade`, `dos`, `scummvm`, `amiga`,
`c64`, `msx`, `atari2600`, `lynx`, `jaguar`, `3do`, `wonderswan`, `zxs`.

Full list: https://docs.romm.app/latest/platforms/supported-platforms/. If
renaming folders is not an option, map them in `config.yml` under
`system.platforms` instead, for example `gc: ngc`.

## File names

RomM reads tags in `()` or `[]` and ignores the rest of the name for matching:

- Region and language: `(Europe)`, `(USA)`, `[En]`, `(En,Fr,De)`
- Revision: `[rev v1.1]`
- Forced match: `(igdb-1234)` pins a game to one metadata entry
- Anything else in brackets is kept verbatim as a tag, for example `[HACK]`

This is exactly the No-Intro and Redump convention, which is why DAT-verified
names scrape cleanly and hand-renamed ones do not.

## Sorting a collection into that taxonomy

[Igir](https://igir.io/) matches files against No-Intro and Redump DATs,
renames them to the catalogue name, and writes them into folders named after
RomM slugs via its `{romm}` output token. Run it on a duplicate, not on the
library itself: `move` empties its input as it goes.

```
mkdir -p dats roms-unverified
cp -r roms/ roms-unverified/
```

DATs: [No-Intro daily](https://datomatic.no-intro.org/index.php?page=download&op=daily)
for cartridge systems, [Redump](http://redump.org/downloads/) per platform for
disc systems. Drop them in `dats/`.

Scout first. `report` on its own writes nothing but a CSV of what each DAT
matched and what is missing, which is the cheapest way to find out whether your
DAT coverage is right before moving a single file:

```
npx -y igir@latest report -d dats/ -i roms-unverified/ --only-retail
```

Once that looks right, the real pass:

```
npx -y igir@latest move extract playlist report test \
  -d dats/ -i roms-unverified/ -o "roms-verified/{romm}/" \
  --input-checksum-quick false --input-checksum-min CRC32 \
  --input-checksum-max SHA256 --only-retail --merge-discs
```

`--only-retail` drops hacks, betas and homebrew, `--merge-discs` groups discs of
one game back into a single folder, and `playlist` writes the `.m3u`. What is
left in `roms-unverified/` after this is what no DAT knows about. Move it over
with `--dir-mirror` to keep its shape:

```
npx -y igir@latest move -i roms-unverified/ -o roms-verified/ --dir-mirror
```

Igir only ever writes zip archives. To end up with one `.7z` per dump instead,
run `apps/romm/split-archives.sh <input-dir> <output-dir>`, which rewrites
multi-dump archives into one archive per ROM without touching the input. It
needs a 7-Zip binary, and the `romm-app` container already has one at
`/usr/bin/7zz`.

Two caveats. `extract` unpacks CHDs into cue/bin, so if you want to keep CHDs
run the job in two passes, excluding `*.chd` from the extracting one. And some
TOSEC-catalogued discs will not merge, because their pressing codes cannot be
told apart programmatically.

Then set `LIBRARY_ROOT` to the parent of `roms-verified/`, renamed to `roms/`, and
scan. Do this before the first scan rather than after, and keep Igir off any
path RomM is already watching: `ENABLE_RESCAN_ON_FILESYSTEM_CHANGE` is on in the
compose file, and a sorting run that renames thousands of files will trigger a
scan on every event. Upstream calls this out as a scan loop risk. Hash-based
providers (Hasheous, RetroAchievements) resolve nearly everything on a DAT
verified library, which is why the scan priority in `config.example.yml` puts
Hasheous first.

Upstream notes: https://docs.romm.app/latest/ecosystem/igir/

## Converting the library (rom-converto)

`ROM_CONVERTO_ENABLED=true` in `.env` turns on two things: title ids read during scans,
and the manual **Convert library** task (Settings, Tasks). The task converts
each matched game on every platform listed under `converto.platform_formats`
(config.yml or Settings > Conversion) and **deletes the original** once RomM
points at the new file. Saves, states and collections move with the game.

1. Back up first, outside `roms/`, and compare hashes before trusting it:
   `cp -a roms/3ds vault/` then `sha1sum` both trees and `diff` the lists.
   A `vault` folder inside the library is skipped by the scanner and watcher
   (see `exclude` in `config.example.yml`), but a separate disk is better.
2. Match the games first. Unmatched games are skipped.
3. Set targets only for the platforms you mean to convert.

Limits in 5.5.2 (the `latest` image as of 2026-12-21):

- Files inside `.7z`/`.zip` are **not** converted, they count as unsupported.
  Reading the game file inside an archive is on upstream `master`, unreleased.
  `apps/romm/unpack-archives.sh <dir> -n` unpacks single-game archives in
  place and deletes them, after a dry run.
- 3DS: `ctr compress` runs without `--decrypt`, so encrypted ROMs fail and
  stay untouched. Decrypted ones need no keys. `ctr convert` (the `cci` pass)
  keeps the encryption, so an encrypted CIA becomes an encrypted CCI. Decrypt
  and compress those outside RomM with the official CLI, whose normal builds
  embed the keys: `rom-converto ctr compress -R <dir> --decrypt --output-dir
  <staging>`, then swap the `.zcci` files in and rescan.
- 3DS from `.cia` takes two runs: target `cci`, run, then `z3ds`, run. One
  `z3ds` run gives `.zcia`, which Azahar can only install, not boot. The `cci`
  pass needs free space for the uncompressed images (up to 4 GB each).

Verification: the task log ends with converted, failed, unsupported and
unmatched counts. Play one converted game and check its save is still listed.
