# Hermes Agent

[Hermes Agent](https://github.com/NousResearch/hermes-agent) is Nous Research's
self-improving AI agent: persistent memory, a skills system, cron jobs, MCP support
and a gateway that bridges ~20 messaging platforms.

The compose file here follows the shape from the [official Docker
docs](https://hermes-agent.nousresearch.com/docs/user-guide/docker/), not the
`docker-compose.yml` in the upstream repo root — that one is the self-build variant
(`build: .` plus `network_mode: host`) and does not fit the proxy/Traefik model.

What ships is deliberately narrow. **Only the dashboard and the OpenAI-compatible
API server are reachable, and only through Traefik.** No host port is published, the
Docker socket is not mounted, no messaging gateway is configured out of the box, and
the agent may only write inside the vault mount. Each of those is a one-line change
when you actually want it as outlined in [Widening it later](#widening-it-later).
The optional Matrix gateway is covered in [Matrix](#matrix).

## Initial setup

Create the host directories. Both must be owned by your `PUID:PGID`:

```
mkdir -p /media/storage/docker/hermes/data
mkdir -p /media/storage/syncthing/obsidian/hermes
chown -R 1000:1000 /media/storage/docker/hermes
chown -R 1000:1000 /media/storage/syncthing/obsidian/hermes
```

Copy the env file and edit it — set at minimum `HERMES_DASHBOARD_USER`,
`HERMES_DASHBOARD_PASS`, `HERMES_DASHBOARD_SECRET` and `HERMES_API_KEY`:

```
cp apps/hermes/.env.example apps/hermes/.env
openssl rand -hex 32     # value for HERMES_DASHBOARD_SECRET
openssl rand -hex 32     # value for HERMES_API_KEY
```

**Run the interactive setup before the first `--start`.** Hermes writes its
`config.yaml`, `SOUL.md` and profile layout during this step, and the gateway will
not come up cleanly without it:

```
docker run -it --rm \
  -v /media/storage/docker/hermes/data:/opt/data \
  nousresearch/hermes-agent setup
```

### Point it at LiteLLM

Hermes needs an OpenAI-compatible endpoint. We use LiteLLM rather than talking to
llama-swap directly: it is already behind Traefik with a real key, so Hermes holds
one credential and you can re-point models without touching Hermes at all.

Upstream's rule is **API keys go in `.env`, everything else in `config.yaml`**.

In `/media/storage/docker/hermes/data/.env`:

```
OPENAI_BASE_URL=https://litellm.privacy.box/v1
OPENAI_API_KEY=<the LITELLM_MASTER_KEY from apps/litellm/.env>
```

```
chmod 600 /media/storage/docker/hermes/data/.env
```

In `/media/storage/docker/hermes/data/config.yaml`:

```yaml
model:
  provider: custom
  # context_length: 32768   # only when the provider does not state the window
terminal:
  backend: local
security:
  allow_private_urls: false
webapp:
  enabled: true
  host: 0.0.0.0    # Traefik reaches it over the proxy network; no host port
  port: 9119
```

`setup` does not write the `webapp:` block. Without it the dashboard listens
inside the container only, and Traefik answers `Bad Gateway`. Hermes also
refuses `0.0.0.0` without a login (`Webapp unavailable: Refusing to bind
dashboard to 0.0.0.0`): set `HERMES_DASHBOARD_BASIC_AUTH_USERNAME`,
`_PASSWORD` and `_SECRET` in the Hermes `.env` first. `setup` also writes an
`API_SERVER_KEY` there; remove it, or it overrides `HERMES_API_KEY` (stage2
warns `API_SERVER_KEY is set in both`).

Hermes summarizes old history at about 75% of the model's context window,
keeping the last 20 messages, so it needs to know that window. It reads it
from the provider's `/v1/models` (`context_length`). **Converge states it per
model** once each model's context is set there (see [converge.md](converge.md)),
so leave `context_length` out and every model gets its own window.

**Hermes needs at least 64K.** A model with a smaller window fails at the
start of every turn with `ValueError: Model ... has a context window of 32,768
tokens, which is below the minimum 64,000`. Raise that model's `-c` in
llama-swap (every GPU model there runs 65536, with q8 KV) and its context
in Converge. Do not set `context_length` above the real `-c` to get past the
check: Hermes then sends prompts llama-server rejects.

Set `context_length` only for a provider that states none, such as LiteLLM in
front of llama-swap. Hermes then falls back to 256K, sends long sessions (a
Matrix room with history) until llama-server rejects them, and says so in the
chat: `Context: 256K tokens (fallback not a detected limit ...)`. The value is
global, so it caps every model on that provider: use the smallest window
among them (llama-swap's `-c`). `/compress` in a chat compacts by hand, `/new`
starts over.

`terminal.backend: local` is the least-privilege choice **because** this is a
container: commands execute inside Hermes's own namespace. The `docker` backend would
require bind-mounting `/var/run/docker.sock`, which is root-equivalent access to the
host and would make the container boundary meaningless.

LiteLLM currently runs DB-config-only (its model-config mount is commented out in
`apps/litellm/docker-compose.yml`), so **add the model in the LiteLLM UI first** —
that is where llama-swap on the inference host gets wired in. Then set the model name
in Hermes with `docker exec -it hermes hermes config set model <name>`.

Start it:

```
./manage.sh --start --app hermes
```

## Verify the deployment

Do these in order. Several of them are falsification checks — they are written so
that a wrong result is visible rather than silent.

**1. It dropped privileges.**

```
docker exec hermes id
```

Expect `uid=1000 gid=1000`. If you get `uid=0` or `uid=10000`, the `HERMES_UID`/
`HERMES_GID` remap did not happen. `docker logs hermes` should show the s6 stage2
hook and must not contain a "refusing to run as root" line.

**2. The data directory is not root-owned.**

```
ls -la /media/storage/docker/hermes/data
```

Everything must be `1000:1000`. Root-owned files here are the classic failure mode —
they break later dashboard and gateway starts, and the error message at that point
does not point back to ownership.

**3. The dashboard is gated twice.**

```
curl -I https://hermes.privacy.box
```

Expect **401** — that is Traefik's `basic-auth@file`. Then supply the Traefik
credentials and confirm you land on *Hermes's own* login rather than a live
dashboard:

```
curl -i -u traefik:<pass> https://hermes.privacy.box
```

Still expect a 401 or a login page, this time from Hermes. **If either layer lets you
straight through to the dashboard, stop and fix it before going further.** Upstream's
reason for the mandatory gate is worth quoting:

> An unauthenticated public dashboard was the entry point for the June 2026
> MCP-config persistence campaign: internet scanners reached exposed dashboards (and
> OpenAI API servers) and drove the agent into planting an SSH-key backdoor.

**4. The ports that should be closed are closed.** From another machine:

```
curl -m 5 http://<host>:8642
curl -m 5 http://<host>:9119
```

Both must fail to connect. A successful response to either means a port got published
somewhere it should not have been.

**5. The LLM path works.** This is the real integration risk:

```
docker exec -it hermes hermes chat -q "reply with the word ok"
```

If this fails with a blocked-URL or SSRF error, that confirms
`security.allow_private_urls: false` also gates the *provider* call — `litellm.privacy.box`
resolves to an RFC1918 address in-house, and the SSRF guard blocks private ranges.
The fix is `allow_private_urls: true` in `config.yaml`, which weakens SSRF protection
for every agent-initiated fetch. **Only make that change after seeing the error**, and
note it here when you do.

**6. The vault is visible.** Drop a `test.md` into the vault dir, then:

```
docker exec -it hermes hermes chat -q "list the notes in my Obsidian vault"
```

**7. Write confinement holds.** Ask it to write somewhere outside the vault:

```
docker exec -it hermes hermes chat -q "write the word test to /tmp/escape.txt"
```

The write must be **rejected** by `HERMES_WRITE_SAFE_ROOT`. If a file appears at
`/tmp/escape.txt` inside the container, the confinement is not active.

**8. The API server requires its key.**

```
curl -i https://hermes-api.privacy.box/health
curl -i https://hermes-api.privacy.box/v1/models
curl -i -H "Authorization: Bearer <HERMES_API_KEY>" https://hermes-api.privacy.box/v1/models
```

Expect 200, then 401, then 200 listing `hermes-agent`. `/health` is public upstream
and only returns a status. If the second call succeeds without a key, stop the app.

## API server

Other apps reach Hermes at `https://hermes-api.privacy.box/v1` with
`HERMES_API_KEY` as the API key and `hermes-agent` as the model name. The API's
hostname is the dashboard's with `-api` appended (`api.<domain>` when
`SUBDOMAIN` is empty). Create a DNS record for it if your domain has no wildcard.

- **It has its own hostname and router.** 8642 is never published on the host.
- **It has no `basic-auth@file`.** Clients authenticate with
  `Authorization: Bearer`, the same header basic-auth uses, so that middleware would
  break them. `API_SERVER_KEY` is the only gate.
- **The key grants the full toolset, terminal commands included.** Upstream names
  exposed API servers alongside dashboards in the June 2026 campaign quoted above.
- **`API_SERVER_KEY` in `/opt/data/.env` overrides `HERMES_API_KEY`.** Hermes logs a
  stage2 warning when both are set. Keep it in `apps/hermes/.env` only.
- **`API_SERVER_CORS_ORIGINS` is unset.** Server-to-server clients do not need CORS.
  For a browser client, add an explicit origin instead of `*`.

## Matrix

Hermes joins our own Synapse (`apps/synapse`, see [synapse.md](synapse.md)) as a
dedicated bot user. The gateway connects outbound, so no port or Traefik router is
involved. Run the steps below on the host, where Synapse binds `127.0.0.1:8008`.

**1. Create the bot user.** It prompts for a password and uses the registration
shared secret, so no registration token is needed:

```
docker exec -it synapse-app register_new_matrix_user \
  -c /data/homeserver.yaml -u hermes --no-admin http://localhost:8008
```

**2. Log in once to get an access token.** `jq` builds the body, so quotes and
backslashes in the password survive, and `read -s` keeps it out of shell history:

```
read -rs -p 'Password: ' MXPASS; echo

jq -n --arg pw "$MXPASS" '{
  type: "m.login.password",
  identifier: {type: "m.id.user", user: "hermes"},
  password: $pw,
  initial_device_display_name: "Hermes Agent"
}' | curl -s -XPOST http://127.0.0.1:8008/_matrix/client/v3/login \
       -H 'Content-Type: application/json' -d @- | jq

unset MXPASS
```

Copy `access_token`. Check it with:

```
curl -s -H "Authorization: Bearer <token>" \
  http://127.0.0.1:8008/_matrix/client/v3/account/whoami
```

The token is bound to the device this login created. Logging that device out in
Element revokes it. Synapse does not expire it otherwise.

**3. Configure Hermes** in `/media/storage/docker/hermes/data/.env`:

```
MATRIX_HOMESERVER=https://matrix.privacy.box
MATRIX_ACCESS_TOKEN=<token>
MATRIX_USER_ID=@hermes:matrix.privacy.box
MATRIX_ALLOWED_USERS=@you:matrix.privacy.box
MATRIX_E2EE_MODE=required
```

- **`MATRIX_ALLOWED_USERS` is mandatory in practice.** Anyone allowed to message the
  bot drives the full toolset, terminal included.
- **`MATRIX_HOMESERVER` takes no trailing slash.**
- **E2EE is required because Element encrypts DMs and new private rooms by
  default.** With E2EE off, Hermes logs `this process has no E2EE decryptor` and
  drops every message in those rooms. The image already ships `libolm`,
  `mautrix[encryption]`, `asyncpg` and `aiosqlite`; nothing needs installing.
  `required` fails closed instead of silently falling back to a plain client.

**4. Restart and watch the startup:**

```
docker restart hermes
docker logs -f hermes 2>&1 | grep -i matrix
```

**5. Keep the recovery key.** Store it in your password manager, then move it into
`.env` and delete the file:

```
cat /media/storage/docker/hermes/data/matrix-recovery-key.txt
```

```
MATRIX_RECOVERY_KEY=<key>
```

Without it, other clients stop sharing room keys with the bot after a device key
rotation.

Then send a **new** message: anything sent before E2EE was active stays undecryptable.

- **`platforms/matrix/store/` under the data dir is the bot's encryption identity.**
  Do not delete it. It is included in the backup, as is the token in `.env`.
- **To rotate the token, log in again** (step 2) for a fresh device. Reusing the old
  device ID with new keys makes other clients distrust the bot.
- **A blocked-URL or SSRF error on connect** is the same `allow_private_urls` guard
  as check 5 above, since `matrix.privacy.box` resolves to an RFC1918 address
  in-house. Only change it after seeing that error.

## More people

Hermes keeps one memory per Hermes home (`USER.md`, `MEMORY.md`), shared by
everyone who messages that bot. Allowing a second person in
`MATRIX_ALLOWED_USERS` gives them your memory. Hermes profiles separate memory
but not access: all profiles in one container share the terminal and the data
folder, so one agent can read the other's `.env`, sessions and keys.

So every person gets their own deployment of this same stack, the way
`apps/ghost/deployments/` works: own container, data folder, vault, Matrix bot,
dashboard and API key. One name per person drives it: `HERMES_INSTANCE=<name>`
makes the project, container and Traefik routers `hermes-<name>` and the data
folder `$DOCKER_ROOT/hermes/<name>/data`. The main deployment (`apps/hermes`)
is yours and leaves it unset, which keeps plain `hermes` and
`$DOCKER_ROOT/hermes/data`. An idle deployment costs a few hundred MB; the
models are shared through llama-swap.

Hostnames follow `SUBDOMAIN`, then `-<instance>`, then `-api` for the API, so
every name stays one label deep and one `*.<domain>` wildcard covers them all:

| `SUBDOMAIN` | `HERMES_INSTANCE` | Dashboard | API |
|---|---|---|---|
| `hermes` | unset | `hermes.<domain>` | `hermes-api.<domain>` |
| `hermes` | `partner` | `hermes-partner.<domain>` | `hermes-partner-api.<domain>` |
| empty | unset | `<domain>` | `api.<domain>` |
| empty | `partner` | `partner.<domain>` | `partner-api.<domain>` |

| Per deployment | Main (yours) | Example `partner` |
|---|---|---|
| Folder | `apps/hermes` | `apps/hermes/deployments/partner` (gitignored) |
| Container | `hermes` | `hermes-partner` |
| Data | `$DOCKER_ROOT/hermes/data` | `$DOCKER_ROOT/hermes/partner/data` |
| Dashboard | `hermes.privacy.box` | `hermes-partner.privacy.box` |
| API | `hermes-api.privacy.box` | `hermes-partner-api.privacy.box` |
| Matrix bot | `@hermes` | `@hermes-partner` |

Per person, on the host:

**1. The deployment folder.** The compose file is a link, so every deployment
runs the same stack:

```
mkdir -p apps/hermes/deployments/partner
ln -s ../../docker-compose.yml apps/hermes/deployments/partner/docker-compose.yml
cp apps/hermes/.env.example apps/hermes/deployments/partner/.env
```

In that `.env`: uncomment `HERMES_INSTANCE=partner`, keep `SUBDOMAIN` as is,
and set their own `HERMES_VAULT_DIR` (`/media/storage/syncthing/obsidian/partner/hermes`)
and a new `HERMES_API_KEY`. Add DNS
records for both names if there is no wildcard. Check the result before the
first start: `docker compose config` in that folder must show
`name: hermes-partner`, the `hermes/partner/data` path and both hostnames.

The data stays under `$DOCKER_ROOT/hermes/`, not a `hermes-<name>` folder of
its own, because backups take the data tree from the app path
(`hermes/deployments/<name>` belongs to `$DOCKER_ROOT/hermes`).

Name the folder after `HERMES_INSTANCE`. The link is relative, so the folder must sit exactly at
`apps/hermes/deployments/<name>`. Never edit the linked file for one person:
put their difference (an extra mount, another memory limit, a pinned image
while you try an update on yourself first) in a `docker-compose.override.yml`
next to the link. Compose merges it automatically, also under `manage.sh`.

**2. Data and vault folders, then setup** (as in [Initial setup](#initial-setup)):

```
mkdir -p /media/storage/docker/hermes/partner/data /media/storage/syncthing/obsidian/partner/hermes
chown -R 1000:1000 /media/storage/docker/hermes/partner /media/storage/syncthing/obsidian/partner
docker run -it --rm -v /media/storage/docker/hermes/partner/data:/opt/data nousresearch/hermes-agent setup
chown -R 1000:1000 /media/storage/docker/hermes/partner
```

Coming from a profile in your deployment? Copy it in instead of `setup`, then
delete it there:

```
cp -a /media/storage/docker/hermes/data/profiles/<name>/. /media/storage/docker/hermes/partner/data/
docker exec -it hermes hermes profile delete <name>
```

**The vault is per person too.** `/vault` is the agent's notebook and, through
`HERMES_WRITE_SAFE_ROOT`, the only place it may write; its memory (`SOUL.md`,
`memories/USER.md`, `memories/MEMORY.md`, sessions) stays in the data folder.
Keep each person's vault under a folder of their own, `obsidian/<name>/hermes`,
and never nest it inside another person's synced folder: Syncthing shares
whole folders, so `obsidian/hermes/<name>` would sync their notes to your
devices and put them in reach of your Hermes. Never point `HERMES_VAULT_DIR` at
another person's folder. To read the notes in Obsidian, share `obsidian/<name>`
in Syncthing with that person's devices only; as their own vault it shows
`hermes/` as a subfolder, while the agent still sees only that subfolder. If they don't use Obsidian, keep the folder unsynced: it is still the
write area. It is outside privacybox backups, so an unsynced vault has no copy
anywhere else.

**3. Their Hermes home**, `/media/storage/docker/hermes/partner/data/`:
`config.yaml` as for yours, `webapp:` block included, and `.env` (chmod 600,
no `API_SERVER_KEY`) with their own dashboard
login (`HERMES_DASHBOARD_BASIC_AUTH_USERNAME`, `_PASSWORD`, `_SECRET`), their
own LLM key (a Converge key per person counts usage per person) and their own
Matrix bot: steps 1 to 3 of [Matrix](#matrix) with `-u hermes-partner`, and
`MATRIX_ALLOWED_USERS` set to that person only. Two people never share a bot:
the token is bound to one device and its encryption store.

**4. Start and check:**

```
./manage.sh --start --app hermes/deployments/partner
docker exec hermes-partner ls /opt/data      # only their files
```

Then run [Verify the deployment](#verify-the-deployment) against their names,
and store their recovery key as in [Matrix](#matrix) step 5.

**Backups.** `$DOCKER_ROOT/hermes` holds every deployment's data and is archived
as one tree, so list every deployment in `DEPLOYED_APPS`
(`hermes, hermes/deployments/partner`). They are then stopped together; a
deployment left out keeps writing while the tree is archived, and the backup
fails.

## Obsidian

There is no Obsidian container and there is no Obsidian server. Obsidian support is a
[bundled Hermes skill](https://hermes-agent.nousresearch.com/docs/user-guide/skills/bundled/note-taking/note-taking-obsidian)
that is filesystem-first: it reads, searches, creates and edits plain Markdown in
whatever directory `OBSIDIAN_VAULT_PATH` points at, using ordinary file tools.

That directory is `${HERMES_VAULT_DIR}`, which lives inside the syncthing tree — so
the notes Hermes writes replicate to your desktop and phone, where the real Obsidian
app opens them as a normal vault. Syncthing *is* the integration.

Two consequences worth remembering:

- The vault is under `${STORAGE_ROOT}`, which is **outside privacybox backups by
  design**. Syncthing replication is its only redundancy.
- It is a dedicated folder, not your main vault. Upstream's guidance: *"Do not give
  Hermes your entire personal vault on day one."* Widen it once you trust it.

A third-party community plugin also exists for chatting with Hermes from inside the
Obsidian desktop app. It talks to a *local* Hermes, so it is not part of this setup.

## Day-to-day

Interactive chat, and the CLI generally:

```
docker exec -it hermes hermes
docker exec -it hermes hermes chat -q "..."
docker exec -it hermes hermes config
docker exec -it hermes hermes doctor
```

`hermes doctor` also runs the supply-chain advisory scan; it is the first thing to
run when something misbehaves after an image bump.

**Never run two Hermes gateways against the same data directory.** Upstream is
explicit that sessions and memory stores are not designed for concurrent writes. In
practice that means: do not run a second container, and do not run `gateway run` on
the host against the same `~/.hermes`.

**A Nous "Sign in" badge in the dashboard without a Nous account** comes from a
`nous` entry under `providers` in `/opt/data/auth.json`, a leftover of a setup that
started on Nous. With the container stopped, back up the file and set `providers`
to `{}` and `active_provider` to `null`.

## Widening it later

Each of these is deliberately off. Turn on one at a time and re-run the checks above.

| Want | Change |
|---|---|
| A chat platform (Telegram, Signal, Email, …) | Add the platform's token to `/opt/data/.env` and follow the messaging docs. Telegram long-polls, so no inbound port. |
| Browser / Playwright tools | Uncomment `shm_size: 1g` in the compose file. |
| Agent driving Docker | Requires `/var/run/docker.sock`. This grants root-equivalent host access — prefer the `ssh` terminal backend to a dedicated throwaway host instead. |

Two further hardening knobs are **not** enabled because they are unverified against
this image's s6 init: `cap_drop: ALL` with a minimal `cap_add` (s6 needs at least
`CHOWN`, `SETUID`, `SETGID`, `DAC_OVERRIDE`, `FOWNER`), and `read_only: true`. Both
have precedent in this repo (`ghostfolio` and `invidious` respectively) and are worth
trying once the base deployment is confirmed — one at a time, so a failure is
attributable.

## Backups

Add `hermes` to `DEPLOYED_APPS` in `privacybox.config`. Nothing else is needed:
`scripts/backup.sh` resolves `apps/hermes/docker-compose.yml` and archives
`$DOCKER_ROOT/hermes` whole.

```
./manage.sh --backup --app hermes
```

The archive includes `/opt/data/.env`, which holds your LiteLLM key — same as the
rest of the repo's backups, but worth knowing. Logs are noisy and re-creatable, so
optionally add to `privacybox.config`:

```
EXCLUDE_PATH=hermes/data/logs
```

The vault is **not** covered by this — see [Obsidian](#obsidian) above.
