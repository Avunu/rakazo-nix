# rakazo-nixos

A NixOS module that runs [Rakazo](https://github.com/elie222/rakazo) on this machine.

Rakazo is an AI-agent app. It has an API, a background worker, a Postgres database, a web UI and a
"supervisor" that starts a Linux desktop (a "computer") for each bot. This module runs those services
as native systemd units on the host, grouped under `rakazo.target`. The server is built from
Rakazo's pnpm lock, and Postgres is NixOS's own PostgreSQL 16. Docker is still needed, but only for
the bot computers: the supervisor starts each one as a Docker container. Nothing else runs in Docker.

- **Real Docker.** Bot computers need Docker Engine 26 or newer. Enabling the module swaps Podman's
  Docker stand-in for real Docker. Podman keeps working for distrobox.
- **Pinned commit.** The server is built from Rakazo's pnpm lock at the commit pinned in `flake.nix`.
  The bot computer image is pinned by its content digest (a hash of the image itself, not a tag that
  can be re-pushed) in `image-lock.json`. Nix fetches it when the system is *built*, so a failed
  download fails the build and never touches the running stack.
- **Rollback from the Nix store.** The server and the bot computer image live in `/nix/store`, so
  going back a generation brings back the previous ones without a registry.
- **Upstream changes can't slip in.** `modules/manifest.nix` records the environment each upstream
  service reads, taken from upstream's Compose file at the pinned commit. `nix flake check` fails if
  that file says something else, and `rakazo-update` refuses to move the pin to a commit that does.
- **Secrets stay out of Nix.** Everything in your NixOS config ends up in `/nix/store`, which any
  user can read. So secrets live in your config *encrypted* (with agenix), and are decrypted at
  boot into a file only root can read. The module never generates a secret itself.
- **Loopback only.** The web UI is at <http://127.0.0.1:5173>. Postgres and every Rakazo service
  listen on loopback only. Nothing is reachable from the network unless you put it on your tailnet
  yourself (see [Reaching it from your tailnet](#reaching-it-from-your-tailnet)).

## Install

Add this flake to `/etc/nixos/flake.nix`. **This repo owns the upstream pin** (the `rakazo` input in
its own `flake.lock`, plus `image-lock.json`), so `/etc/nixos` must *not* have a `rakazo` input or a
`rakazo-nixos.inputs.rakazo.follows` line. Leave `services.rakazo.upstream` and `services.rakazo.package` to the flake. The
module refuses to build if the upstream commit differs from `image-lock.json`.

```nix
inputs = {
  rakazo-nixos.url = "github:<owner>/rakazo-nixos";
  rakazo-nixos.inputs.nixpkgs.follows = "nixpkgs";
};
```

Then import the module and turn it on in `local.nix`:

```nix
imports = [ inputs.rakazo-nixos.nixosModules.rakazo ];

services.rakazo = {
  enable = true;
  dockerUsers = [ "your-user" ]; # may run `docker` without sudo
  secretsFile = config.age.secrets.rakazo-env.path; # see Secrets below
};
```

`secretsFile` is required, so set up [Secrets](#secrets) first. Rebuild (`sudo nixos-rebuild switch`),
then run `rakazo-check`. Open <http://127.0.0.1:5173> and register. **The first person to register
becomes the owner of the whole install**, so do that yourself, right away.

The first build takes a while: it compiles the server from its pnpm lock and fetches the bot computer
image. The first start loads that image into Docker.

### Reaching it from your tailnet

To use Rakazo from your phone or another machine, give the web UI an HTTPS address with
`sudo tailscale serve --bg 5173`, then tell Rakazo that address is its own:

```nix
services.rakazo.extraSettings = {
  BETTER_AUTH_URL = "https://<machine>.<tailnet>.ts.net";
  WEB_ORIGIN = "https://<machine>.<tailnet>.ts.net";
  API_URL = "https://<machine>.<tailnet>.ts.net";
  RAKAZO_HOST = "<machine>.<tailnet>.ts.net";
};
```

After that, **sign in only at the tailnet address**, on this machine too.
<http://127.0.0.1:5173> still loads, because `tailscale serve` reaches the app through that port,
but the login refuses it: Better Auth accepts sign-ins only from the origin in `BETTER_AUTH_URL`,
and the API logs `Invalid origin: http://127.0.0.1:5173` with a 403.

## Everyday commands

| Command | What it does |
| --- | --- |
| `rakazo-check` | Checks Docker, the secrets file, the units, the health URLs, the bot computer image, backups and Beeper, and names the first thing that's wrong. Exits non-zero on failure. |
| `rakazo status` | The state of `rakazo.target` and every `rakazo-*` unit. |
| `sudo rakazo logs [-f] <service>` | A service's log. Services: `migrate`, `api`, `worker`, `web`, `supervisor`. For Postgres, use `journalctl -u postgresql`. |
| `sudo systemctl restart rakazo.target` | Restart the stack. Stopping never deletes data. |

Each service is also its own unit: `rakazo-migrate`, `rakazo-api`, `rakazo-worker`, `rakazo-web`,
`rakazo-supervisor`, and `postgresql`. `journalctl -u rakazo-api` shows why one failed to start.

`rakazo.target` does not wait for its services, so it can report active while one is still starting.
`rakazo-check` is the real test.

### What `rakazo-check` checks

It runs these in order and stops at the first failure:

1. **docker**: Docker is running, speaks API 1.45 (Engine 26) or newer, and the socket is Docker's,
   not Podman's.
2. **secrets**: the secrets file exists and is root-only. With sudo, it also runs
   `rakazo-secrets validate`: every secret is set, the database URLs match the passwords, and the
   two passwords differ.
3. **stack**: `rakazo.target` is active, and `postgresql`, `rakazo-migrate`, `rakazo-api`,
   `rakazo-worker`, `rakazo-web` and `rakazo-supervisor` are active. No Rakazo port (5432, 3100, 5173,
   7091) listens beyond loopback.
4. **health**: the web UI answers, the API's `/health` reports ok, and the web UI reaches the API
   through its own proxy.
5. **images**: the bot computer image is loaded in Docker under the name the supervisor starts bots
   from. The check looks the image up by name; it does not compare digests.
6. **backups**: the newest backup is less than two days old. This one only warns.
7. **beeper** (only with `beeperBridge.enable`): the `beeper-bridge` service is running and Beeper
   Desktop answers. With sudo, the bridge's `/health` also proves the token is active and read-only.
   If `beeperBridge.desktop.enable` is set, a warning says when Beeper Desktop's user service is not
   running.

Each failure prints a `next:` line saying what to try.

## Secrets

Every secret comes from one env file, `services.rakazo.secretsFile`. You keep it in your NixOS
config encrypted with [agenix](https://github.com/ryantm/agenix) (a tool that encrypts files to SSH
keys and decrypts them at boot). It holds:

| Variable | What it is |
| --- | --- |
| `POSTGRES_PASSWORD` | The database owner's password (hex, so it fits in a URL). |
| `POSTGRES_APP_PASSWORD` | The password of `rakazo_app`, the app's own login. Row-level security applies to it, so code in the API or worker can't read another space's rows. |
| `DATABASE_URL` | `postgres://rakazo_app:<POSTGRES_APP_PASSWORD>@127.0.0.1:5432/rakazo`, the app's login. |
| `DATABASE_MIGRATION_URL` | `postgres://rakazo:<POSTGRES_PASSWORD>@127.0.0.1:5432/rakazo`, the owner's login, which only the migration unit gets. |
| `BETTER_AUTH_SECRET`, `SCREEN_PROXY_SECRET`, `SANDBOX_SUPERVISOR_TOKEN` | Random keys for sign-in, the bot screen proxy and the supervisor. |
| `ENCRYPTION_KEY` | 64 hex characters. Encrypts the credentials Rakazo stores. |
| `OPENROUTER_API_KEY`, `TYPESAFE_API_KEY`, ... | Optional provider keys. |

The two URLs are written out because Nix can't build them without putting a password in the store.
`rakazo-secrets generate` writes them for you, and rewrites them if they don't match the passwords.

**Each service gets only what it reads.** `rakazo-env` passes a unit only the names that
`modules/manifest.nix` lists for its service. A name no service lists is never passed to any unit.
So only `rakazo-migrate` gets the owner login, only the owner password step (which runs as
`postgres`) gets `POSTGRES_PASSWORD`, and the worker never sees `BETTER_AUTH_SECRET`.

The module never writes this file. Before the services that read it start, `rakazo-secrets validate`
checks it: owned by root, not readable by group or others, every secret set, `ENCRYPTION_KEY` 64 hex,
both URLs matching their passwords, and the two passwords different. If anything is wrong, the units
that need the file don't start, and the file is left exactly as it was.
`sudo journalctl -u rakazo-secrets-valid` says which secret is the problem.

> **Never lose `ENCRYPTION_KEY`.** It encrypts the credentials Rakazo stores (API keys you connect,
> bot secrets) and, with content encryption on (upstream's default), chat messages, memory and
> uploaded files too. A new key makes them unreadable. The encrypted `rakazo.env.age` in your config is
> one copy; keep another off this machine, such as in a password manager.

### Setting up agenix in `/etc/nixos`

The decrypting key is this machine's SSH host key (`/etc/ssh/ssh_host_ed25519_key`), which is
agenix's default. On a workstation that means nothing new to create or back up. (A machine that is
built somewhere else can use `/etc/agenix/key` instead, because its key has to be shipped to it.)
Your own SSH key is a second recipient, so you can edit the secrets and re-encrypt them if the
machine is ever reinstalled with a new host key.

1. Add the input to `/etc/nixos/flake.nix`. Skip this step and the `imports` line in step 4 if
   your config already imports agenix (many configs do; a second copy fails with
   "`age.identityPaths` is already declared"):

   ```nix
   agenix.url = "github:ryantm/agenix";
   agenix.inputs.nixpkgs.follows = "nixpkgs";
   ```

2. Create `/etc/nixos/secrets/secrets.nix`, which says who can decrypt what:

   ```nix
   let
     host = "ssh-ed25519 AAAA..."; # cat /etc/ssh/ssh_host_ed25519_key.pub
     you = "ssh-ed25519 AAAA..."; # cat ~/.ssh/id_ed25519.pub
     both = [ host you ];
   in
   {
     "rakazo.env.age".publicKeys = both;
     "beeper-bridge-key.age".publicKeys = both;
   }
   ```

3. Write the env file and encrypt it. From a checkout of this repo, `rakazo-secrets generate` fills in
   every missing secret and the database URLs, and never changes a value that's already there:

   ```sh
   cd /etc/nixos/secrets
   # A new install starts from an empty file.
   nix run <checkout>#rakazo-secrets -- generate ~/rakazo.env
   EDITOR="cp $HOME/rakazo.env" nix run github:ryantm/agenix -- -e rakazo.env.age
   shred -u ~/rakazo.env
   # Bridge keys: any random string.
   openssl rand -hex 32 >~/bridge.key
   EDITOR="cp $HOME/bridge.key" nix run github:ryantm/agenix -- -e beeper-bridge-key.age
   shred -u ~/bridge.key
   ```

   Later, `nix run github:ryantm/agenix -- -e rakazo.env.age` opens the decrypted file in your
   editor and re-encrypts it on save.

4. Point the module at the decrypted files in `local.nix`:

   ```nix
   imports = [ inputs.agenix.nixosModules.default ];
   age.secrets.rakazo-env.file = ./secrets/rakazo.env.age;
   age.secrets.beeper-bridge-key.file = ./secrets/beeper-bridge-key.age;
   services.rakazo = {
     secretsFile = config.age.secrets.rakazo-env.path;
     beeperBridge.keyFile = config.age.secrets.beeper-bridge-key.path;
   };
   ```

   agenix decrypts each file to `/run/agenix/<name>`, root-only, while the system activates, so it's
   there before any service starts.

## App data

Bot homes, uploaded files and sessions live in `/var/lib/rakazo/appdata` (under `stateDir`). The
API, worker and supervisor read this folder through `DATA_DIR`. No container mounts it.

The `rakazo` user owns the folder, with mode 0700. Two `systemd.tmpfiles` rules set that: one for the
folder itself, and a `Z` rule that resets the owner of everything inside at boot and on every switch.

Each bot computer still sees only its own home. Upstream's supervisor bind-mounts just
`homes/<bot>` from this folder into that bot's computer.

The database is the PostgreSQL cluster under `/var/lib/postgresql`.

Recent builds' hashed web assets live in `<stateDir>/webassets`. The web unit bind-mounts that folder over
the read-only package path, so open tabs keep working after a deploy.

## Options

All under `services.rakazo`:

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | `false` | Run Rakazo. |
| `dockerUsers` | `[ ]` | Users added to the `docker` group, so they can run `docker` without sudo. The group is root-equivalent. The supervisor gets the group on its own. |
| `secretsFile` | (required) | The decrypted env file with every secret, usually `config.age.secrets.<name>.path`. See [Secrets](#secrets). |
| `stateDir` | `/var/lib/rakazo` | Holds `appdata/` (bot homes, files, sessions) and `webassets/`. |
| `webPort` / `apiPort` | `5173` / `3100` | Ports on 127.0.0.1. |
| `images.computer` | the image in `image-lock.json` | The bot computer image tarball, loaded into Docker for the supervisor. Tests and emergencies can swap it; normally leave it alone. |
| `computer.memory` | `"1536m"` | Memory per bot computer. Upstream uses `2g`. This is lower so a few bots leave room for your own work. |
| `computer.cpus` | `2` | CPU cores per bot computer. |
| `computer.pidsLimit` | `2048` | Process limit per bot computer. |
| `computer.network.isolate` | `true` | Keep bot computers off this machine and private networks. See [Bot network isolation](#bot-network-isolation). |
| `computer.network.pool` | `"172.30.0.0/16"` | Address range for bot networks. Must be a /24 or larger, and must not overlap your LAN. |
| `hostTcpMitigation` | `true` | Drop inbound IPv4 TCP packets carrying IP options and turn multipath TCP off (CVE-2026-98432 host mitigation, same as upstream #3025). Remove once the host kernel has the fix. |
| `beeperBridge.enable` | `false` | The read-only Beeper bridge. See [Read-only Beeper bridge](#read-only-beeper-bridge). |
| `beeperBridge.desktop.enable` | `false` | Run Beeper Desktop as a user service so the bridge always has it. Needs `desktop.user`. |
| `lifeosBridge.enable` | `false` | The read-only LifeOS bridge. See [Read-only LifeOS bridge](#read-only-lifeos-bridge). |
| `localModels` | `null` | An OpenAI-compatible server you run (Ollama, llama.cpp...): `models`, `url`, `contextWindow`, `maxTokens`, `visionModels`. The services run on this machine, so `127.0.0.1` works if the server runs here. Otherwise use an address that reaches it from here. |
| `signups.enable` | `true` | Whether new users may sign up. |
| `signups.allowlist` | `[ ]` | Emails or `@domain`s allowed to sign up. A non-empty list requires email verification, which needs SMTP, so leave it empty here. |
| `extraSettings` | `{ }` | More non-secret upstream variables, such as `SANDBOX_IDLE_MS`. These land in the Nix store. |
| `startTimeout` | `300` | Seconds a service waits for its health URL before its unit fails. |
| `backup.enable` | `true` | Daily backups. |
| `backup.dir` | `/var/backups/rakazo` | Where backups go. |
| `backup.keepDays` | `7` | Backups older than this are deleted. |

**The signup options only count before the API's very first start.** Rakazo copies them into its
database once and ignores them after that. Change signups later in the admin settings in the UI.

A computer limit set to `"none"` removes that limit.

`services.rakazo.upstream` and `services.rakazo.package` are set by the flake. Leave them alone.

Only `images.computer` exists; there is no `images.app` or `images.postgres`.

Example:

```nix
services.rakazo = {
  enable = true;
  dockerUsers = [ "your-user" ];
  secretsFile = config.age.secrets.rakazo-env.path; # OPENROUTER_API_KEY goes in this file too
  computer.memory = "1g";
};
```

### Bot network isolation

Bots run a real browser and decide for themselves what to open. So a web page or message could talk
a bot into poking at other things on your network. Isolation stops that. A bot computer can reach
the internet and DNS, and nothing else: not this machine, not your LAN, not Tailscale, not
link-local addresses.

How it works:

- When isolation is on, the module sets Docker's default address pool to `computer.network.pool`.
  Every network Docker creates without a subnet, which includes the per-bot networks the supervisor
  makes, gets an address from that range.
- The `rakazo-computer-firewall` service loads an nftables table (the kernel's firewall). It drops
  new connections from the pool to this host, and traffic from the pool to any private range. It
  still allows DNS on port 53.
- The services run on the host, not in Docker networks, so there are no stack networks to exempt.
  The API reaches a `localModels` server on your LAN directly.

A bot's workaround won't get past this either. A forwarder inside the bot computer still sends its
traffic from a pool address.

Upstream has its own egress setting, `SANDBOX_COMPUTER_EGRESS`. This module confines computers with
its own nftables table, which upstream can't see, so it sets `open`. The isolation above is what
actually holds.

Bot screens are the exception. The supervisor publishes them on 127.0.0.1 (`SANDBOX_SCREEN_NETWORK=published`), because the web server is a host process and can't join the Docker networks the screens live on. Upstream's Compose setup uses an isolated mode instead. Any process on this machine can reach those ports, not only the web UI.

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

1. Make a key for it as an agenix secret (see [Secrets](#setting-up-agenix-in-etcnixos), step 3),
   then turn it on in `/etc/nixos/local.nix` and rebuild:
   ```nix
   age.secrets.beeper-bridge-key.file = ./secrets/beeper-bridge-key.age;
   services.rakazo.beeperBridge = {
     enable = true;
     keyFile = config.age.secrets.beeper-bridge-key.path;
   };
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
   `sudo cat /run/agenix/beeper-bridge-key`. That key only opens the bridge. It's not your
   Beeper token.

The bridge is only as available as Beeper Desktop. Started from a launcher, Beeper dies when a
rebuild restarts the desktop shell, and nothing brings it back. To keep it running, let the module
run it as a user service in your graphical session, restarted whenever it stops:

```nix
services.rakazo.beeperBridge.desktop = {
  enable = true;
  user = "your-user";
};
```

Quit any Beeper you started by hand before the first rebuild with this on; a second copy exits at
once. To quit Beeper for real, `systemctl --user stop beeper-desktop`.

`rakazo-check` checks the path too. Run with sudo, it asks the bridge's `/health`, which confirms
Beeper Desktop answers and the token is still active and read-only, without reading any chats.
Without sudo it only checks that Beeper Desktop and the bridge answer.

`systemctl status beeper-bridge` shows whether it's running. It keeps retrying while Beeper Desktop
is closed. To cut bots off, `sudo systemctl stop beeper-bridge`, or revoke the "Rakazo read-only
bridge" connection in Beeper's settings.

## Read-only LifeOS bridge

Lets bots read your LifeOS context, so your bots work from your actual mission,
goals and projects. It offers four read tools: `list_documents`, `read_document`, `search_memory`
and `get_memory`. Nothing can be written.

- Bots read only the documents named in `lifeosBridge.documents` (paths under `LIFEOS/USER`).
  The default is your whole context: TELOS, identity, projects, contacts, finances and health.
  Credentials, `SECURITY/` and `CONFIG/` are never on it. Asking for anything else is refused.
- Text inside `<private>…</private>` is never returned, the same rule Cortex follows.
- Memory goes through LifeOS's own Cortex CLI, and only its read commands. Arguments can't
  become Cortex options.
- It runs as your user with your home read-only, plus the Beeper bridge's sandbox.

Everything it returns is sent to Rakazo's model provider. Trim `documents` to share less.

Setup:

1. Make a key for it as an agenix secret `lifeos-bridge-key.age` (add it to `secrets.nix`, then
   step 3 of [Secrets](#setting-up-agenix-in-etcnixos)). Turn it on in `/etc/nixos/local.nix` and
   rebuild:
   ```nix
   age.secrets.lifeos-bridge-key.file = ./secrets/lifeos-bridge-key.age;
   services.rakazo.lifeosBridge = {
     enable = true;
     user = "your-user";
     keyFile = config.age.secrets.lifeos-bridge-key.path;
   };
   ```
2. Give it an HTTPS address on your tailnet:
   ```sh
   sudo tailscale serve --bg --https=8444 23381
   ```
3. In Rakazo, go to **Integrations** and add an MCP server with URL
   `https://<machine>.<tailnet>.ts.net:8444/mcp`. For the token, paste the key from
   `sudo cat /run/agenix/lifeos-bridge-key`.

`curl -H "authorization: Bearer <key>" http://127.0.0.1:23381/health` reports missing documents
and how many memory records Cortex holds.

## Meeting transcripts

A separate module, `nixosModules.meetings`, turns recordings into Markdown transcripts that LifeOS
and the bots can read. It installs `meeting-record`, which records a call with no bot joining it
(your mic plus whatever the speakers play, through PipeWire). It also runs a background service
that transcribes anything you drop in `~/Meetings/inbox` with whisperx. Everything runs on this
machine. The first run downloads the speech models (about 1 GB for `small`) from Hugging Face.

```nix
# /etc/nixos/local.nix
imports = [ inputs.rakazo-nixos.nixosModules.meetings ];
services.meetings = {
  enable = true;
  user = "your-user";
  # Optional, for speaker labels: a Hugging Face read token, after accepting the
  # terms of pyannote/speaker-diarization-community-1 on huggingface.co.
  # hfTokenFile = "/var/lib/meetings/hf-token";   # root-only is fine
};
```

The folder:

- `inbox/`: drop recordings here (audio or video). A new file starts a run within seconds, once
  it has sat unchanged for 30 seconds. Hidden files like `.part` downloads are left until they're
  renamed. A timer also checks every hour.
- `transcripts/`: `2026-10-08-weekly-sync.md`, with YAML frontmatter (title, date, duration,
  speakers, `status: new`) and then one paragraph per speaker turn. Agents read this folder only.
- `audio/`: each recording after it's transcribed.
- `failed/`: anything whisperx couldn't read, or that isn't audio, with a `.log` beside it. Move
  it back to `inbox/` to retry.

A transcript's date is the recording file's modified time. `mv` keeps it, but a plain `cp` makes
it today, so use `cp -p`. `speakers` are voice labels (`SPEAKER_00`), not names. `attendees` starts
empty for you or an agent to fill in. `duration` runs to the last words spoken.

To record a call, click the microphone in the bar (or run `meeting-record`, or bind it to a
key). The button turns red with a timer. Click again to stop, and a box asks for a name: type one
or pick a recent meeting, and Enter or Escape keeps "Meeting Oct 31, 2:15 PM". The recording
lands in `inbox/` under that name and is transcribed from there. When the transcript is
written, a notification says so, and clicking it opens the transcript. A recording that fails
gets a notification with the reason and a **Try again** button. `meeting-record start "Weekly
sync"` names it up front and skips the box. If you plug in a headset mid-call, the recording
follows it.

The bar button is a Noctalia plugin installed with the module. Turn it on once:

```sh
noctalia msg plugins source add meetings path /run/current-system/sw/share/noctalia-plugins
noctalia msg plugins enable rakazo/meeting-recorder
```

Then add it in Settings → Bar, or put `[widget.meetings]` with `type =
"rakazo/meeting-recorder:recorder"` in `~/.local/state/noctalia/settings.toml` and list
`"meetings"` in a bar. Right-click opens the transcripts folder. The notifications come from
`meeting-notify`, a user service in the desktop session (`recorder.notify.enable`,
`journalctl --user -u meeting-notify`). Set `recorder.voiceModel` to a Piper voice to hear "let
everyone know this call is being recorded" when recording starts.

`journalctl -u meeting-transcribe` shows each run. Transcription runs at idle priority, so it
won't slow a call down. On a laptop CPU, `small` takes roughly as long as the recording. Set
`model = "medium"` for better accuracy at several times the time. The service can write only the
meetings folder and can't see the rest of `/home`.

Some places require everyone on a call to agree to be recorded. Say so at the start.

## Backups

A timer runs `rakazo-backup` once a day. Each run makes a folder like
`/var/backups/rakazo/20260924T031500Z/`, readable only by root, containing:

- `rakazo.dump`: the database, made with `pg_dump --format=custom --no-owner --no-privileges` as
  the Postgres superuser over its socket. The backup checks it can list its contents.
- `appdata.tgz`: the app data folder, `/var/lib/rakazo/appdata` (bot homes, files, sessions). Bots
  may write while it's archived, so tar's "file changed as we read it" warnings are expected.
- `SHA256SUMS`: checksums for both.

A backup is written under a temporary name and renamed only once it's complete, so a failed run
leaves nothing behind. Folders older than `backup.keepDays` are deleted. Take one now with
`sudo systemctl start rakazo-backup`, and see when the next one runs with
`systemctl list-timers rakazo-backup`.

The backup doesn't include the secrets file. Keep `ENCRYPTION_KEY` safe separately (see above).

### Restoring

This replaces the current database and app data with a backup. Run everything in a root shell
(`sudo -i`). The restore below has **not been rehearsed on the native module**. Read each step's
output before you go on.

```sh
b=/var/backups/rakazo/20260924T031500Z   # the backup to restore
(cd "$b" && sha256sum -c SHA256SUMS)       # both files should say OK

systemctl stop rakazo.target               # stops the services; Postgres keeps running
systemctl start postgresql.service

# Recreate the empty database the module makes, then load the dump into it.
runuser -u postgres -- dropdb --force rakazo
runuser -u postgres -- createdb -O rakazo rakazo
runuser -u postgres -- pg_restore --no-owner --no-privileges -d rakazo <"$b/rakazo.dump"

# Replace the app data.
v=/var/lib/rakazo/appdata
find "$v" -mindepth 1 -delete
tar -xzf "$b/appdata.tgz" --numeric-owner -C "$v"

systemctl start rakazo.target
rakazo-check
```

`--no-owner` makes the restored tables belong to `postgres`, the user that runs the restore. The
migration runs as `rakazo`, so check who owns the tables before you start the stack. This step is
not verified.

On a new machine, use the same encrypted `rakazo.env.age` (re-encrypt it to the new host key with
`nix run github:ryantm/agenix -- -r` after updating `secrets.nix`) **before** the first start.
Without the old `ENCRYPTION_KEY`, the restored credentials can't be decrypted.

## Upgrading

Upgrading is done in a checkout of this repo, not on `/etc/nixos`. Upstream publishes images for
each commit on main about 5 to 10 minutes after it merges, and a cancelled build never publishes
any. `rakazo-update` only moves you to a commit whose images exist.

1. **Back up first.** `sudo systemctl start rakazo-backup`. Database migrations run forward in the
   `rakazo-migrate` unit before the API starts, and are one-way: going back a generation restores
   the old server and images but *not* the old database schema, so the backup is your way back from
   a bad migration.
2. **Run the update** in your checkout of this repo (it needs no root):

   ```sh
   rakazo-update                 # newest commit on main with published images
   rakazo-update 64c9b64         # or a specific commit; refused if its images are missing
   rakazo-update --dry-run       # just show what it would pick
   ```

   It checks that both the app and the bot computer images are published, moves the `rakazo` input
   in `flake.lock`, writes `image-lock.json` (the commit, the digests, and the bot computer image's
   Nix hash), and then builds the drift check. The app and Postgres digests are references for the
   drift check only: the server is built from source, and Postgres comes from nixpkgs. The bot
   computer image is the only image the module fetches. The first run can take a while if that
   image changed. It never commits, pushes or rebuilds. If anything goes wrong, both files are put
   back exactly as they were.
3. **Review, commit and push.** `git diff` shows the new commit, digests and hashes.
4. **Rebuild the host** (`sudo nixos-rebuild switch --flake /etc/nixos`, or your usual route). The
   build compiles the new server from the pinned commit and fetches the bot computer image first. The
   switch restarts the units whose definitions changed.
5. Run `rakazo-check`. It confirms the bot computer image is loaded under the name the supervisor
   uses.

### When `rakazo-update` refuses because of drift

If upstream changed its Compose file (a new variable, a new service, a changed health check...), the
pin doesn't move. `rakazo-update` prints a diff grouped by service and field, and leaves your files
as they were. That diff is your to-do list: change `modules/manifest.nix` to match (and
`modules/rakazo.nix` if a new field needs wiring up), run `nix flake check` until `compose-drift`
agrees, and run `rakazo-update` again. The drift check itself also runs in `nix flake check`, so a
manifest that has fallen behind never goes unnoticed.

## Rolling back

`sudo nixos-rebuild switch --rollback` (or pick the previous generation at boot) brings back the
previous server and bot computer image from the Nix store, with no registry access, even after
Docker's cache has been pruned. In the repo, `git revert` the update commit so the next build agrees.

A rollback restores code, not the database schema (see step 1 above). If an upgrade went badly,
restoring the backup taken before it is the safer route.

## Disk use, generations and Docker pruning

The server and the bot computer image are kept in `/nix/store`. Docker holds the bot computer image
only for the running version. The `rakazo-computer-image` unit loads it from the store.

- **Docker prunes by itself.** The module turns on `virtualisation.docker.autoPrune` (weekly, with
  `--all`, never touching volumes), so Docker keeps only images in use. Rollback doesn't need
  Docker's cache because the store has the images. After a prune, `rakazo-computer-image` runs
  again and reloads the image, so the stack still starts.
- **Old generations keep their store paths alive.** Deleting old generations and then running garbage
  collection (`nix-collect-garbage -d`, or `nix-collect-garbage --delete-older-than 30d`) frees the
  store copies. It also removes those rollback points.
- **Cap generations in your host config.** The module doesn't set this, because a service module
  shouldn't decide how your machine collects garbage:

  ```nix
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };
  boot.loader.systemd-boot.configurationLimit = 10; # or your boot loader's equivalent
  ```

## What runs at boot

The module creates these units. `rakazo.target` wants the four Rakazo services.

| Unit | When | What it does |
| --- | --- | --- |
| `postgresql.service` | boot | PostgreSQL 16 on 127.0.0.1 and ::1, with password logins on loopback. Creates database `rakazo` and owner role `rakazo`. |
| `rakazo-secrets-valid` | each stack start | Runs `rakazo-secrets validate` on the secrets file. Changes nothing. |
| `rakazo-db-password` | each stack start | Sets the owner's password from the secrets file, as `postgres`. |
| `rakazo-migrate` | each stack start | Applies migrations as the owner and creates or updates the `rakazo_app` login. Stays active after it exits. |
| `rakazo-api` | after the migration | The API on 127.0.0.1:3100. |
| `rakazo-worker` | after the migration | The background worker. |
| `rakazo-web` | after the API | The web UI on 127.0.0.1:5173. It proxies to the API. |
| `rakazo-supervisor` | after Docker and the image | Starts bot computers as Docker containers. Listens on 127.0.0.1:7091. |
| `rakazo-computer-image` | before the supervisor, and after `docker-prune` | Loads the pinned bot computer image into Docker under the name the supervisor uses. |
| `rakazo-computer-firewall` | before Docker, if `computer.network.isolate` | Loads the nftables table that keeps bot computers off this host and private networks. |
| `rakazo-tcp-mitigation` | early boot, if `hostTcpMitigation` | Loads the nftables rule that drops inbound IPv4 TCP packets with IP options. |
| `rakazo-backup` | daily timer | Writes a backup of the database and app data. |
| `beeper-bridge`, `lifeos-bridge` | boot, if enabled | The read-only bridges, on loopback. |
| `beeper-desktop` | graphical session, if enabled | Beeper Desktop, for the Beeper bridge. |

Two helpers run inside units and are not units themselves: `rakazo-env` passes each service only
the secrets it reads, and `rakazo-wait-http` is the health wait after a service starts.

These are run by hand: `rakazo`, `rakazo-check`, `rakazo-update`, `rakazo-secrets generate` (from a
checkout) and `beeper-bridge-login`.

The Compose-only settings `EMAIL_COPY_DIR`, `INGRESS_UPSTREAM_URL` and `RAKAZO_LOOPBACK_HOST` are not set. A model server on this machine is reached at `127.0.0.1`, and upstream's personal local CLI model providers are not blocked here (upstream blocks them only inside containers).

## Troubleshooting

- **`rakazo-check` says the socket is Podman's.** The module isn't enabled, or something turned
  Podman's Docker socket back on. The build should have failed in that case; check `local.nix`.
- **The stack failed to start.** `systemctl status rakazo.target` lists the state, but it doesn't wait
  for its services (see [Everyday commands](#everyday-commands)). `rakazo status` lists each unit.
  `sudo journalctl -u rakazo-<name>` shows a unit's story, where `<name>` is `migrate`, `api`,
  `worker`, `web` or `supervisor`. `sudo rakazo logs <name>` is the same log. For Postgres, use
  `sudo journalctl -u postgresql`.
- **`rakazo-check` says the secrets file is wrong.** `sudo journalctl -u rakazo-secrets-valid` names
  the secret. Fix the encrypted file, rebuild, then `sudo systemctl restart rakazo.target`.
- **`rakazo-check` says the bot computer image isn't loaded.** Run
  `sudo systemctl restart rakazo-computer-image`, then `sudo systemctl restart rakazo-supervisor`.
- **Prisma prints a warning about libssl.** Prisma may log that it failed to detect libssl and
  defaulted to openssl-1.1.x. It was seen on this setup and does not break migrations or queries.
- **Automatic upgrades stopped updating.** If `/etc/nixos` takes this flake from a local checkout
  (`git+file:`), uncommitted changes in that checkout make `nix flake update` refuse to write the
  lock file. That skips every update, nixpkgs included. Commit or stash, and the next run catches up.
- **The password is right but sign-in fails.** If you set `BETTER_AUTH_URL` to a tailnet address,
  you are probably on <http://127.0.0.1:5173>. `sudo rakazo logs api` shows `Invalid origin`. Sign
  in at the tailnet address instead (see
  [Reaching it from your tailnet](#reaching-it-from-your-tailnet)).

## Development

`nix flake check` runs these checks (see `flake.nix`):

- `eval` evaluates NixOS systems with the module enabled and its options set several ways, and
  forces every assertion.
- `rakazo-check` and `rakazo-secrets` run against fakes: a fake Docker socket and fake web and API
  servers for `rakazo-check`.
- `compose-drift` compares upstream's pinned Compose file with `modules/manifest.nix`.
  `compose-drift-detects` feeds the check modified copies and expects it to fail.
- `computer-isolation` boots a VM with real Docker next to a "LAN" VM, and checks that bot networks
  reach the internet and DNS but not the host or the LAN.
- `native-stack` boots the native services in a VM with a stand-in bot computer image, and runs
  `rakazo-check` against the live systemd units.
- The Beeper and LifeOS bridges have unit tests and VM tests.
- For meetings, it runs `meeting-transcribe` against a fake whisperx, boots a VM where a file dropped
  in the inbox comes out as a transcript under the service's sandbox, and builds `meeting-record`.

The checks use stand-in images and never download the real bot computer image. Building the host's
toplevel does download it, which proves the fetch. For the real stack, run `rakazo-check` on the
machine.
