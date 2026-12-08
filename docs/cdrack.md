# Special instructions cdrack

Our own music server: it scans the household's ripped library and plays it
in the browser like Spotify, gapless and in original quality. Our own
project, [cdrack-server](https://github.com/xblackbytesx/cdrack-server)
(the full operator guide is its `deploy/README.md`). The app folder and
its data live under `cdrack`; the image and containers keep the project
name. Containers:
`cdrack-server-app`, `cdrack-server-db` (Postgres).

## First run

```
cp .env.example .env                       # then fill in the blanks
openssl rand -hex 24                       # paste as DB_PASSWORD
mkdir -p $DOCKER_ROOT/cdrack/database $DOCKER_ROOT/cdrack/cache
sudo chown $PUID:$PGID $DOCKER_ROOT/cdrack/cache
```

`CDRACK_MUSIC_DIR` is the music folder on the NAS. It is mounted read-only:
CDRack never writes to it. CDRack runs as `PUID:PGID` (like navidrome), so
set them to a user that can read the music folder; "reading folder /music:
Permission denied" means it cannot. The cache holds thumbnails and transcodes, is
capped by `CDRACK_TRANSCODE_CACHE` and can be deleted any time (it needs
no backup). Without the `chown` the app refuses to start: it checks the
cache takes a write as `PUID:PGID`.

Add `cdrack` to `DEPLOYED_APPS` in `privacybox.config`, start it,
then create the first admin. It prints a passphrase once; change it under
Settings:

```
./manage.sh --start --app cdrack
docker exec cdrack-server-app cdrack-server user add you --admin
```

Sign in at `https://${SUBDOMAIN}.${DOMAIN}`. Under **Libraries** create a
library with the folder `/music`, set yourself as owner and press **Scan
now**. Only owners and readers see a library, admins included. Create the
other accounts under **Accounts** and add them as readers.

The first scan reads every file once: about 10 minutes for 12,000 files
when the music sits on NFS, much faster on local disks. Later scans compare
sizes and dates only and run every `CDRACK_SCAN_INTERVAL`.

## Traefik (docker-compose.yml)

The router leaves out `gzip-compress@file` on purpose. Audio is compressed
already, and the player asks for exact byte ranges that a compressing proxy
breaks. CDRack compresses its own pages. `CDRACK_BEHIND_PROXY` is on so
login throttling sees the real address in Traefik's `X-Forwarded-For`.

## Nginx Proxy Manager (docker-compose-alt.yml)

The app is published on port 8200. Point an NPM proxy host at it with SSL
on. Keep NPM's default of passing the `Host` header through: CDRack refuses
form posts whose `Origin` does not match it. Leave "Cache Assets" and
gzip off for this host, for the same range reason as above.

Port 8200 is reachable on the LAN too. With `CDRACK_BEHIND_PROXY=on` a
client that skips NPM could send its own `X-Forwarded-For` and dodge the
login throttle; firewall 8200 to the NPM host, or set it `off` when
nothing proxies the app.

## Verify

```
docker exec cdrack-server-app curl -fsS http://localhost:8080/healthz   # ok
docker logs cdrack-server-app 2>&1 | grep -E "ffmpeg found|writing to library files|ReplayGain measuring|LRCLIB"
```

Then play an album: the bar takes the cover's color and the next track
follows without a gap.

## Writing to files

Edits stay in CDRack's database until the library owner writes them into
the files (Edits, Write to files; also the leftover tag cleanup). That
needs both switches in `.env`, then a redeploy:

```
CDRACK_MUSIC_READ_ONLY=false
CDRACK_ALLOW_FILE_WRITES=true
```

and `PUID:PGID` must be able to write the music folders. Take a ZFS
snapshot of the music dataset before the first large write. Every write is
checked before it reaches the disk and can be undone from the same page;
flip both back when done, if you like. Since 0.9.2 writes, the cleanup and
undo run in the background: the Files tab shows progress and a Stop
button and saves every 25 songs, so a proxy timeout or leaving the page no
longer cuts a large write short. The next Write picks up files an earlier
cut-off write left behind. Since 0.9.3 a file that fails its check is
skipped with the reason instead of stopping the write.

## Background work

ReplayGain is measured for every track without its own, one album at a
time at the lowest CPU priority (`CDRACK_JOB_WORKERS`, `0` turns it off);
after the first deploy of 0.2.0 that takes hours. Lyrics lookups at
lrclib.net stay off unless `CDRACK_LRCLIB=on`: they send the artist,
title, album and duration of tracks without lyrics there.

## Stats and Last.fm

The stats dashboard counts days and hours in `TIMEZONE`, and Wrapped (0.6.0)
the year a listen counts in. Changing it later recounts the history at the
next start. The first start of 0.4.0 also builds the stats from the listens
logged so far; that is quick.

Scrobbling is off until `.env` has a Last.fm API account's key and shared
secret. Create the account at https://www.last.fm/api/account/create; the
callback URL there can be anything, because CDRack sends its own
(`https://${SUBDOMAIN}.${DOMAIN}`). Then redeploy. Each person connects
under Settings, Last.fm. CDRack keeps only the session key Last.fm returns
and sends listens in the background; `docker logs cdrack-server-app 2>&1 |
grep -i last.fm` shows failures.

## Phones (0.5.0 and later)

The Android app is [cdrack](https://github.com/xblackbytesx/cdrack):
add that URL to Obtainium, which installs the signed APK from the latest
release and offers updates. No Google services needed.

Pair: open the app, type the address used on the web
(`https://${SUBDOMAIN}.${DOMAIN}`), then type the code it shows under
Settings, Devices on the web and approve. Over NetBird the phone reaches
the server like the browser does, as long as NetBird runs on the phone;
without it the app says the server cannot be reached and plays what is
downloaded. Nothing extra for Traefik or NPM: the phone uses the same
host and paths (`/api/v1`, a token per phone).

Remove a lost phone under Settings, Devices; disabling an account or
resetting its passphrase removes all its phones. Listens made offline
reach the log and Last.fm when the phone is back online. The first phone
sync after upgrading to 0.5.0 prepares the catalog for phones once and
takes longer than later ones.

## Backups and upgrades

The backup scripts cover `$DOCKER_ROOT/cdrack`; only `database/`
matters (it also holds the edits, uploaded covers and the write journal
that undoes writes). To upgrade, keep `CDRACK_VERSION=latest` (or pin a release, such as `0.9.3`, no `v`) and
run `./manage.sh --update --app cdrack`. Migrations run at start.
