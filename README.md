# rakazo-nixos

A NixOS module that runs [Rakazo](https://github.com/elie222/rakazo) on this machine.

Rakazo is an AI-agent app. It has an API, a background worker, a Postgres database, and a
"supervisor" that starts a Linux desktop (a "computer") in its own container for each bot. Upstream
ships it as a Docker Compose stack: one file that describes all those containers and how they
connect. This module runs that exact file as a systemd service, with a few changes:

- **Real Docker.** Rakazo needs Docker Engine 26 or newer. Enabling the module swaps Podman's
  Docker stand-in for real Docker. Podman keeps working for distrobox.
- **Pinned code.** The Compose file, the image tags and the Docker daemon settings all come from
  one upstream commit, recorded in `/etc/nixos/flake.lock`. A restart never changes what runs.
- **Secrets stay out of Nix.** Everything in your NixOS config ends up in `/nix/store`, which any
  user can read. So secrets are generated on the machine, in a file only root can read.
- **Loopback only.** The web UI is at <http://127.0.0.1:5173>. Nothing is reachable from the
  network.

## Install

Add two inputs to `/etc/nixos/flake.nix`: this flake, and upstream Rakazo pinned to a commit.

```nix
inputs = {
  rakazo-nixos.url = "github:<owner>/rakazo-nixos";
  rakazo-nixos.inputs.nixpkgs.follows = "nixpkgs";
  rakazo-nixos.inputs.rakazo.follows = "rakazo";
  # The commit is part of the URL on purpose: the hourly system-upgrade runs
  # `nix flake update`, which can't move a commit written into the URL.
  # Change it only with `rakazo-update`.
  rakazo.url = "github:elie222/rakazo/<40-character commit>";
  rakazo.flake = false;
};
```

Then import the module and turn it on in `local.nix`:

```nix
imports = [ inputs.rakazo-nixos.nixosModules.rakazo ];

services.rakazo = {
  enable = true;
  dockerUsers = [ "alice" ]; # may run `docker` without sudo
};
```

Rebuild (`sudo nixos-rebuild switch`), then run `rakazo-check`. Open <http://127.0.0.1:5173> and
register. **The first person to register becomes the owner of the whole install**, so do that
yourself, right away.

The first start downloads several GB of images, so it can take a few minutes.

## Everyday commands

| Command | What it does |
| --- | --- |
| `rakazo-check` | Checks every layer and names the first thing that's wrong. Exits non-zero on failure. |
| `systemctl status rakazo` | Whether the stack started. `journalctl -u rakazo` has the details. |
| `sudo rakazo ps` | `docker compose ps` for this stack. `rakazo` passes any arguments to `docker compose` with the right project, Compose file and env files. |
| `sudo rakazo logs -f api` | Follow one service's logs (`api`, `worker`, `web`, `supervisor`, `postgres`). |
| `sudo systemctl restart rakazo` | Stop and start the stack. Stopping never deletes data. |

`rakazo` needs sudo because Compose reads the secrets file.

### What `rakazo-check` checks

It runs these in order and stops at the first failure:

1. **docker**: Docker is running and speaks API 1.45 or newer (not Podman).
2. **secrets**: the secrets file exists, belongs to root, and is mode 600. With sudo, it also checks
   that every secret is set.
3. **stack**: `postgres`, `supervisor`, `api`, `worker` and `web` are running and healthy, and no
   port is open beyond 127.0.0.1.
4. **health**: the web UI answers, and the API's `/health` reports ok.
5. **images**: the containers run the configured `sha-<commit>` tags.
6. **backups**: the newest backup is less than two days old. This one only warns.

Each failure prints a `next:` line saying what to try.

## Secrets

On first start the module creates `/var/lib/rakazo/secrets.env` (root only, mode 600) with five
random values: `POSTGRES_PASSWORD`, `BETTER_AUTH_SECRET`, `ENCRYPTION_KEY`, `SCREEN_PROXY_SECRET`
and `SANDBOX_SUPERVISOR_TOKEN`. After that it never changes a value that's already there. It only
fills in a missing one. The service refuses to start if the file is readable by anyone but root, or
if a secret is missing or empty.

> **Back up `ENCRYPTION_KEY` somewhere off this machine, such as a password manager.**
> It encrypts the credentials Rakazo stores (API keys you connect, bot secrets). If it's lost, those
> can't be decrypted, and the local backups below don't help because they sit on the same disk.
> `sudo grep ENCRYPTION_KEY /var/lib/rakazo/secrets.env` shows it.

To manage secrets yourself, for example with sops-nix or agenix (tools that keep encrypted secrets
in your NixOS config and decrypt them at boot), point `secretsFile` at your file.
The module then only checks it and never writes to it.

## Options

All under `services.rakazo`:

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | `false` | Run Rakazo. |
| `dockerUsers` | `[ ]` | Users added to the `docker` group. That group has root-level power over the machine. |
| `webPort` / `apiPort` | `5173` / `3100` | Ports on 127.0.0.1. |
| `imageTag` | `sha-<locked commit>` | App image tag. `edge` is refused because it changes with every upstream merge. |
| `computerImageTag` | same as `imageTag` | Bot desktop image tag. |
| `computer.memory` | `"1536m"` | Memory per bot computer. Upstream uses `2g`. This is lower so a few bots leave room for your own work. |
| `computer.cpus` | `2` | CPU cores per bot computer. |
| `computer.pidsLimit` | `2048` | Process limit per bot computer. |
| `computer.network.isolate` | `true` | Keep bot computers off this machine and private networks. See [Bot network isolation](#bot-network-isolation). |
| `computer.network.pool` | `"172.30.0.0/16"` | Address range for bot networks. It must not overlap your LAN or `172.29.0.0/23`. |
| `beeperBridge.enable` | `false` | The read-only Beeper bridge. See [Read-only Beeper bridge](#read-only-beeper-bridge). |
| `openrouterKeyFile` | `null` | A file holding an OpenRouter key. It becomes every bot's default model. The file is read at start and never copied into the Nix store. |
| `localModels` | `null` | An OpenAI-compatible server you run (Ollama, llama.cpp...): `models`, `url`, `contextWindow`, `maxTokens`, `visionModels`. The URL has to be reachable from inside the containers, so use this machine's LAN IP, not 127.0.0.1. |
| `signups.enable` | `true` | Whether new users may sign up. |
| `signups.allowlist` | `[ ]` | Emails or `@domain`s allowed to sign up. A non-empty list requires email verification, which needs SMTP, so leave it empty here. |
| `extraSettings` | `{ }` | More non-secret upstream variables, such as `SANDBOX_IDLE_MS`. These land in the Nix store. |
| `secretsFile` | `null` | Your own secrets file instead of the generated one. |
| `startTimeout` | `300` | Seconds to wait for the stack to become healthy before the unit fails. |
| `backup.enable` | `true` | Daily backups. |
| `backup.dir` | `/var/backups/rakazo` | Where backups go. |
| `backup.keepDays` | `7` | Backups older than this are deleted. |

**The signup options only count before the API's very first start.** Rakazo copies them into its
database once and ignores them after that. Change signups later in the admin settings in the UI.

A computer limit set to `"none"` removes that limit.

Example:

```nix
services.rakazo = {
  enable = true;
  dockerUsers = [ "alice" ];
  openrouterKeyFile = "/var/lib/rakazo/openrouter-key"; # sudo install -m 600 /dev/stdin /var/lib/rakazo/openrouter-key
  computer.memory = "1g";
};
```

### Bot network isolation

Bots run a real browser and decide for themselves what to open. So a web page or message could talk
a bot into poking at other things on your network. Isolation stops that. A bot computer can reach
the internet and DNS, and nothing else: not this machine, not your LAN, not Tailscale, not
link-local addresses.

How it works:

- Docker gives every network created without a fixed subnet an address from `computer.network.pool`.
  In practice, those are the per-bot networks the supervisor creates.
- The stack's own networks get fixed subnets (`172.29.0.0/24` and `172.29.1.0/24`) outside the pool.
  So the API can still reach `localModels` on your LAN.
- The `rakazo-computer-firewall` service loads an nftables table (the kernel's firewall) that drops
  traffic from the pool to this host or any private address. It still allows DNS on port 53.

A bot's workaround won't get past this either. A forwarder inside the bot computer still sends its
traffic from a pool address.

**Once, after the first rebuild with isolation**, recreate the bot networks that already exist.
They keep their old addresses until you do. Bot homes live on the `rakazo_appdata` volume, so nothing
is lost:

```sh
sudo systemctl stop rakazo
sudo docker rm -f $(sudo docker ps -aq --filter name=rakazo-bot-)
sudo docker network rm $(sudo docker network ls -q --filter name=rakazo-computer-)
sudo systemctl start rakazo
```

The supervisor creates the bot computers again, from the pool, the next time a bot needs one.

## Read-only Beeper bridge

Lets bots find and read your Beeper chats (WhatsApp, Signal, Telegram, SMS and the rest) without
any way to send, edit, react, archive or delete. It has two locks:

- The bridge offers only read tools: `list_accounts`, `search_chats`, `get_chat`, `list_messages`,
  `search_messages` and `search_contacts`.
- Its Beeper token carries only Beeper's `read` scope, so Beeper itself refuses writes. The bridge
  checks this at every start and stops for good if the token can do more.

Tool results also tell the bot that message text was written by other people and is data, not
instructions. That helps against messages crafted to steer a bot, but it's no guarantee. The two
locks above are the real protection.

Setup (Beeper Desktop must be running on this machine, with Remote Access **off**):

1. In `/etc/nixos/local.nix`, turn it on and rebuild:
   ```nix
   services.rakazo.beeperBridge.enable = true;
   ```
2. Get a read-only token. This prints a link. Open it, approve in Beeper, and the token is saved
   root-only:
   ```sh
   sudo beeper-bridge-login /var/lib/rakazo/beeper-token
   sudo systemctl start beeper-bridge
   ```
3. Give it an HTTPS address on your tailnet (needs Tailscale with HTTPS certificates on):
   ```sh
   sudo tailscale serve --bg --https=8443 23380
   ```
4. In Rakazo, go to **Integrations** and add an MCP server with URL
   `https://<machine>.<tailnet>.ts.net:8443/mcp`. For the token, paste the bridge key from
   `sudo cat /var/lib/rakazo/beeper-bridge.key`. That key only opens the bridge. It's not your
   Beeper token.

`systemctl status beeper-bridge` shows whether it's running. It keeps retrying while Beeper Desktop
is closed. To cut bots off, `sudo systemctl stop beeper-bridge`, or revoke the "Rakazo read-only
bridge" connection in Beeper's settings.

## Backups

A timer runs `rakazo-backup` once a day. Each run makes a folder like
`/var/backups/rakazo/20260924T031500Z/`, readable only by root, containing:

- `rakazo.dump`: the database, in Postgres's own format. The backup checks it can list its contents.
- `appdata.tgz`: the app data volume (bot homes, files, sessions).
- `SHA256SUMS`: checksums for both.

A backup is written under a temporary name and renamed only once it's complete, so a failed run
leaves nothing behind. Folders older than `backup.keepDays` are deleted. Take one now with
`sudo systemctl start rakazo-backup`, and see when the next one runs with
`systemctl list-timers rakazo-backup`.

The backup doesn't include the secrets file. Keep `ENCRYPTION_KEY` safe separately (see above).

### Restoring

This replaces the current database and app data with a backup. Run everything in a root shell
(`sudo -i`). These steps were rehearsed on a throwaway copy of the stack: a user and a bot were
backed up, restored into a brand-new stack, and were both there afterwards. That rehearsal ran the
app-data step inside a container rather than as root, so the first restore on the real install is
still worth watching.

```sh
b=/var/backups/rakazo/20260924T031500Z   # the backup to restore
(cd "$b" && sha256sum -c SHA256SUMS)       # both files should say OK

systemctl stop rakazo                      # takes the containers down; volumes stay
rakazo up --detach --wait postgres         # just the database

# Replace the database with the one in the backup.
rakazo exec -T postgres sh -c 'dropdb -U "$POSTGRES_USER" --force "$POSTGRES_DB" && createdb -U "$POSTGRES_USER" "$POSTGRES_DB"'
rakazo exec -T postgres sh -c 'pg_restore --no-owner --no-privileges -U "$POSTGRES_USER" -d "$POSTGRES_DB"' <"$b/rakazo.dump"

# Replace the app data.
v=$(docker volume inspect rakazo_appdata --format '{{.Mountpoint}}')
find "$v" -mindepth 1 -delete
tar -xzf "$b/appdata.tgz" --numeric-owner -C "$v"

systemctl start rakazo
rakazo-check
```

On a new machine, put the old `secrets.env` back in `/var/lib/rakazo/` (root only, mode 600)
**before** the first start. Without the old `ENCRYPTION_KEY`, the restored credentials can't be
decrypted.

## Upgrading

Upstream publishes images for each commit on main about 5 to 10 minutes after it merges, and a
cancelled build never publishes any. `rakazo-update` only moves you to a commit whose images exist.

```sh
sudo rakazo-update                 # newest commit on main with published images
sudo rakazo-update 64c9b64         # or a specific commit; refused if its images are missing
sudo rakazo-update --dry-run       # just show what it would pick
```

It writes the commit into the `rakazo.url` line of `/etc/nixos/flake.nix`, runs `nix flake lock`,
and keeps copies of both files in `/var/lib/rakazo/update-backups/<time>/`. If anything fails, it
puts both files back. It never rebuilds on its own. It prints the next steps:

```sh
sudo nixos-rebuild switch
rakazo-check
```

On the rebuild, the `rakazo` service **reloads** instead of restarting. A reload downloads the new
images first, then recreates only the containers whose image changed (api, worker, web, supervisor)
and waits for them to become healthy. Postgres is pinned separately in upstream's Compose file, so
it's left alone. If the download fails, the old containers keep running and the service reports
the error.

The hourly `system-upgrade` job won't upgrade Rakazo for you. The commit is written into the URL,
and `nix flake update` can't move that.

## Rolling back

Either:

- `sudo nixos-rebuild switch --rollback` (or pick the previous generation at boot), or
- copy `flake.nix` and `flake.lock` back from `/var/lib/rakazo/update-backups/<time>/` into
  `/etc/nixos` and rebuild.

Both bring back the old image tags and Docker settings. The old images are still on disk, because
nothing here prunes them, so a rollback doesn't need to download anything.

One caveat: when the API starts it applies database migrations. A rollback puts back the old code
but not the old database schema. If an upgrade went badly, restoring the backup taken before it is
the safer route.

## Troubleshooting

- **`rakazo-check` says the socket is Podman's.** The module isn't enabled, or something turned
  Podman's Docker socket back on. The build should have failed in that case; check `local.nix`.
- **The unit failed to start.** `journalctl -u rakazo -n 50` shows the Compose output.
  `sudo rakazo ps` shows which container is unhealthy, and `sudo rakazo logs <service>` explains why.
- **The hourly system upgrade stopped updating.** While `/etc/nixos` takes this flake from a local
  checkout (`git+file:`), uncommitted changes in that checkout make `nix flake update` refuse to
  write the lock file. That skips every update, nixpkgs included. Commit or stash, and the next
  hourly run catches up.

## Development

`nix flake check` evaluates a NixOS system with the module on and off, checks the options reach
the settings file, and runs `rakazo-check` and `rakazo-secrets` against fakes. It can't run the
real stack, because the Nix build sandbox has no network to pull images. For that, run
`rakazo-check` on the machine.
