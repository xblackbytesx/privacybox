# Special instructions slopsearch

Self-hosted metasearch engine with a cited AI answer above the results.
Our own project, [slopsearch](https://github.com/xblackbytesx/slopsearch-server),
built to replace SearXNG. Containers: `slopsearch-app`, `slopsearch-db`
(Postgres).

It runs next to SearXNG on its own subdomain (`slopsearch`). Nothing is
shared between the two, so people move over at their own pace; swap the
subdomains once SearXNG is no longer used.

## First run

```
cp .env.example .env                       # then fill in the blanks
head -c 32 /dev/urandom | base64           # paste as SLOPSEARCH_SECRET_KEY
mkdir -p $DOCKER_ROOT/slopsearch/database
```

`SLOPSEARCH_SECRET_KEY` encrypts provider keys, proxy addresses and the AI
connection key. It can never be changed once one is saved; `.env` is in the
repo archive that every backup mode writes, so keep it there.

Add `slopsearch` to `DEPLOYED_APPS` in `privacybox.config`, start it, then
create the first admin. The CLI is the only way to make one.

```
./manage.sh --start --app slopsearch
docker exec slopsearch-app slopsearch create-admin you@example.com
docker exec -i slopsearch-app slopsearch set-password you@example.com
```

`set-password` reads one line from stdin. `SLOPSEARCH_ACCESS=open` lets
anyone search without an account; `closed` needs one, and people join by
invite under Admin, People.

## Providers

Admin, Providers. Wikipedia, Mwmbl and Marginalia are on from the start and
need no key. The rest:

| Provider | Class | Key | Notes |
|---|---|---|---|
| Brave | independent | yes, $5 free credit a month | keeps query logs 90 days |
| Mojeek | independent, paid | yes, pay as you go | |
| Marginalia | independent | optional, free by email | the shared key is often busy |
| Bing | scraped | none | off by default; answered only the first word in testing |
| DuckDuckGo | scraped | none | off by default; bot check after a few quick searches |

Scraped sources are against those sites' terms and rest on their own after
a bot check (15 minutes, doubling up to 6 hours). To keep that traffic off
the home address, give them an egress proxy on their card that leaves
through a VPN (`socks5h://`, `socks5://`, `http://` or `https://`, by FQDN,
credentials allowed). gost on this box exits through the home line, so it
does not help here. A proxy that fails is a failure, never a direct
fallback.

Site icons are off by default (Providers, top): when on, the server fetches
them and each results page tells up to 20 sites someone searched.

## AI answers

Admin, AI answers, Add a connection. Wire it to Converge by FQDN:

| Field | Value |
|---|---|
| Base URL | `https://converge.DOMAIN.TLD/v1` |
| API key | a Converge key (`cvg_...`) for a person or service account |
| Wait for the first text | 30 s; raise it for slow local models |

It imports the models the key can see. Pick a default (and which others
people may choose), then set the limits: 10 fresh answers an hour per
anonymous address and 300 a day by default. Cached answers are free;
signed-in people are not limited per address.

Answers are cached in Postgres up to 30 days, keyed by a salted hash. The
search words are never stored.

## Sites and bangs

Admin, Sites and bangs. Site rules raise, lower or block a site for
everyone (people can override with their own). Add your own bangs there
(https only, `{q}` for the search words), for example for an app on this
box.

## Ports

| Port | Where | Purpose |
|---|---|---|
| 8080 | Traefik | website, `/healthz` |
| 5432 | internal only | Postgres |

The router leaves out `gzip-compress`: Traefik's compression holds back the
streamed AI answer. slopsearch compresses its own pages.

## Verification

```
docker compose ps                                                  # both healthy
curl -fsS https://slopsearch.DOMAIN.TLD/healthz                    # ok
curl -fsS https://slopsearch.DOMAIN.TLD/opensearch.xml | head -3
docker logs slopsearch-app 2>&1 | tail -20
```

Then search for a question ("why is the sky blue"): results first, the AI
card streams in word by word. If it appears all at once at the end,
something in front of it is buffering. Admin, Providers, Test checks each
source on its own.

## Moving off SearXNG

Each browser: open `https://slopsearch.DOMAIN.TLD`, then add it as a search
engine (Firefox and Zen: the address bar's search menu; Chromium-based
browsers: Settings, Search engine). Preferences live in a cookie unless people sign in. When nobody uses
SearXNG any more, stop it and give slopsearch the `search` subdomain.

## Backups and updates

Everything lives in Postgres plus `SLOPSEARCH_SECRET_KEY`; the result cache
is memory only. Migrations run at start. `./manage.sh --update --app
slopsearch` pulls `SLOPSEARCH_VERSION`; pin it to a release (`0.1` or
`0.1.0`) to stay on a series.
