# Special instructions tabidachi

Our own trip planner: trips end in an itinerary to print or share, planned
with an AI agent we bring ourselves (llama-swap or Hermes). Our own project,
[tabidachi](https://github.com/xblackbytesx/tabidachi) (the full operator
guide is its `deploy/README.md`). Containers: `tabidachi-app`,
`tabidachi-db` (Postgres).

`apps/tabidachi-legacy` is Tabidachi 1.x (Go), kept until its trips are
moved across. The two have separate databases; 1.x trips come over by
export and import.

## First run

```
cp .env.example .env                       # then fill in the blanks
openssl rand -hex 24                       # paste as DB_PASSWORD
openssl rand -base64 32                    # paste as TABIDACHI_SECRET_KEY
mkdir -p $DOCKER_ROOT/tabidachi/database $DOCKER_ROOT/tabidachi/data
sudo chown $PUID:$PGID $DOCKER_ROOT/tabidachi/data
```

Keep `TABIDACHI_SECRET_KEY` with the backups: without it, agent keys and
private trip details (booking references and the like) cannot be read.

Add `tabidachi` to `DEPLOYED_APPS` in `privacybox.config`, start it, then
create the first account and set its password:

```
./manage.sh --start --app tabidachi
docker exec tabidachi-app tabidachi create-admin you@example.com
docker exec -i tabidachi-app tabidachi set-password you@example.com
```

`set-password` reads one line: type the password and press Enter.

Sign in at `https://${SUBDOMAIN}.${DOMAIN}` and invite the others under
**People**. Agents are added under **Agents**, by their FQDN under `privacy.box` (llama-swap's
`/v1` address, or the Hermes API address), never by container name.

The router has no `gzip-compress`: Traefik would also compress the agent's
streamed answers, and they stall. Tabidachi compresses its own pages.

## Moving from 1.x (once)

Until now `apps/tabidachi` was 1.x with its data in
`$DOCKER_ROOT/tabidachi`. Move it aside first, or the new app would start
on 1.x's database. On the NAS, after pulling:

```
./manage.sh --stop --app tabidachi                 # still 1.x at this point
mv apps/tabidachi/.env apps/tabidachi-legacy/.env  # .env is not tracked
sudo mv $DOCKER_ROOT/tabidachi $DOCKER_ROOT/tabidachi-legacy
```

In `apps/tabidachi-legacy/.env` set `SUBDOMAIN=tabidachi-legacy`,
`APP_BASE_URL=https://tabidachi-legacy.privacy.box` and
`TABIDACHI_VERSION=1.12.4` (1.x now comes from its own image,
`tabidachi-legacy`). In
`privacybox.config` list `tabidachi-legacy` in `DEPLOYED_APPS`, then start
it with `./manage.sh --start --app tabidachi-legacy` and set up the new app
as above.

Per trip: in 1.x, export it as JSON; in the new app, **Import a trip**. The
import report says what did not fit. When every trip is across, stop
`tabidachi-legacy`, drop it from `DEPLOYED_APPS` and keep
`$DOCKER_ROOT/tabidachi-legacy` with a backup for as long as you like.
