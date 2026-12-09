# rakazo-nixos

A NixOS module that runs [Rakazo](https://github.com/elie222/rakazo) on this machine.

Rakazo is an AI-agent app. It has an API, a background worker, a Postgres database, a web UI and a
"supervisor" that starts a Linux desktop (a "computer") in its own container for each bot. Upstream
ships it as a Docker Compose stack: one file that describes all those containers and how they
connect. This module runs the same services as NixOS containers (`virtualisation.oci-containers`
on real Docker), one systemd unit each, all grouped under `rakazo.target`:

- **Real Docker.** Rakazo needs Docker Engine 26 or newer. Enabling the module swaps Podman's
  Docker stand-in for real Docker. Podman keeps working for distrobox.
- **Pinned bytes.** Every image is pinned by its content digest (a hash of the image itself, not a
  tag that can be re-pushed) in `image-lock.json` in this repo. Nix downloads the images when the
  system is *built*, so a failed download fails the build and never touches the running stack.
- **Rollback from the Nix store.** The images live in `/nix/store`, so going back a generation
  brings back the previous images without a registry.
- **Upstream changes can't slip in.** The translation from upstream's Compose file to Nix is one
  file, `modules/manifest.nix`. `nix flake check` fails if the pinned upstream Compose file says
  something else, and `rakazo-update` refuses to move the pin to a commit that does.
- **Secrets stay out of Nix.** Everything in your NixOS config ends up in `/nix/store`, which any
  user can read. So secrets live in your config *encrypted* (with agenix), and are decrypted at
  boot into a file only root can read. The module never generates a secret itself.
- **Loopback only.** The web UI is at <http://127.0.0.1:5173>. Nothing is reachable from the
  network unless you put it on your tailnet yourself (see
  [Reaching it from your tailnet](#reaching-it-from-your-tailnet)).

## Install

Add this flake to `/etc/nixos/flake.nix`. **This repo owns the upstream pin** (the `rakazo` input
in its own `flake.lock`, plus `image-lock.json`), so `/etc/nixos` must *not* have a `rakazo` input
or a `rakazo-nixos.inputs.rakazo.follows` line. If you have them from an older version of this
module, delete both.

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
  dockerUsers = [ "alice" ]; # may run `docker` without sudo
  secretsFile = config.age.secrets.rakazo-env.path; # see Secrets below
};
```

`secretsFile` is required, so set up [Secrets](#secrets) first. Rebuild (`sudo nixos-rebuild switch`), then run `rakazo-check`. Open <http://127.0.0.1:5173> and
register. **The first person to register becomes the owner of the whole install**, so do that
yourself, right away.

The build downloads several GB of images into the Nix store, and the first start loads them into
Docker, so allow a few minutes.

If you are moving from the older Compose-based module: the first switch stops the old stack
(without deleting volumes) and starts the new containers on the same `rakazo_pgdata` volume. App data
now lives in a folder instead of the `rakazo_appdata` volume; move it once as
[Moving app data to a host folder](#moving-app-data-to-a-host-folder) says.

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
| `rakazo-check` | Checks every layer and names the first thing that's wrong. Exits non-zero on failure. |
| `systemctl status rakazo.target` | Whether the stack started. It is active only once every container is healthy and the web UI answers. |
| `sudo rakazo ps` | The stack's containers and their status. |
| `sudo rakazo logs -f api` | Follow one service's logs (`api`, `worker`, `web`, `supervisor`, `postgres`). |
| `sudo rakazo exec postgres pg_isready` | Run a command inside a service's container. Add `-i` to pipe input in, `-it` for a shell. |
| `sudo systemctl restart rakazo.target` | Stop and start the stack. Stopping never deletes data. |

Each service is also its own unit, `docker-rakazo-<service>.service`, so
`journalctl -u docker-rakazo-api` shows why one failed to start. `rakazo` needs sudo because it
talks to Docker with the stack's powers.

### What `rakazo-check` checks

It runs these in order and stops at the first failure:

1. **docker**: Docker is running and speaks API 1.45 or newer (not Podman).
2. **secrets**: the decrypted secrets file exists, belongs to root, and nobody else can read it.
   With sudo, it also runs `rakazo-secrets validate`: every secret is set and `DATABASE_URL` matches
   the Postgres password.
3. **stack**: `rakazo.target` is active; `postgres`, `supervisor`, `api`, `worker` and `web` are
   running and healthy; and no port is open beyond 127.0.0.1.
4. **health**: the web UI answers, and the API's `/health` reports ok.
5. **images**: each container, and the computer image the supervisor starts bots from, runs the
   bytes the lock pins. It compares the image's layers with the ones in the locked tarball, so a
   re-pushed tag can't pass. On a mismatch it names the container and suggests
   `systemctl restart rakazo.target`.
6. **backups**: the newest backup is less than two days old. This one only warns.
7. **beeper** (only with `beeperBridge.enable`): the bridge service is running and Beeper Desktop
   answers. With sudo, the bridge's `/health` also proves the token is active and read-only.

Each failure prints a `next:` line saying what to try.

## Secrets

Every secret comes from one env file, `services.rakazo.secretsFile`. You keep it in your NixOS
config encrypted with [agenix](https://github.com/ryantm/agenix) (a tool that encrypts files to SSH
keys and decrypts them at boot), the same way another-server does. It holds:

| Variable | What it is |
| --- | --- |
| `POSTGRES_PASSWORD` | The database owner's password (hex, so it fits in a URL). |
| `POSTGRES_APP_PASSWORD` | The password of `rakazo_app`, the app's own login. Row-level security applies to it, so code in the API or worker can't read another space's rows. |
| `DATABASE_URL` | `postgres://rakazo_app:<POSTGRES_APP_PASSWORD>@postgres:5432/rakazo`, the app's login. |
| `DATABASE_MIGRATION_URL` | `postgres://rakazo:<POSTGRES_PASSWORD>@postgres:5432/rakazo`, the owner's login, which only the one-shot `migrate` container gets. |
| `BETTER_AUTH_SECRET`, `SCREEN_PROXY_SECRET`, `SANDBOX_SUPERVISOR_TOKEN` | Random keys for sign-in, the bot screen proxy and the supervisor. |
| `ENCRYPTION_KEY` | 64 hex characters. Encrypts the credentials Rakazo stores. |
| `OPENROUTER_API_KEY`, `TYPESAFE_API_KEY`, ... | Optional provider keys. (This replaces the old `openrouterKeyFile` option.) |

The two URLs are written out because Nix can't build them without putting a password in the store.
`rakazo-secrets generate` writes them for you.

**Each container gets only what upstream gives it.** The one file goes to every container, but any
secret a container doesn't read is set to empty there. So only `migrate` sees the owner login,
only `postgres` sees `POSTGRES_PASSWORD`, and the worker never sees `BETTER_AUTH_SECRET`. This
works from upstream's variable names: a key upstream doesn't list anywhere reaches every container,
so don't put unrelated secrets in this file.

The module never writes this file. Before each container starts, `rakazo-secrets validate` checks
it: owned by root, not readable by group or others, every secret set, `ENCRYPTION_KEY` 64 hex,
both URLs matching their passwords, and the two passwords different. If anything is wrong the container doesn't start, and the
file is left exactly as it was. `journalctl -u docker-rakazo-api` says which secret is the problem.

> **Never lose `ENCRYPTION_KEY`.** It encrypts the credentials Rakazo stores (API keys you connect,
> bot secrets) and, with content encryption on (upstream's default), chat messages, memory and
> uploaded files too. A new key makes them unreadable. The encrypted `rakazo.env.age` in your config is
> one copy; keep another off this machine, such as in a password manager.

### Setting up agenix in `/etc/nixos`

The decrypting key is this machine's SSH host key (`/etc/ssh/ssh_host_ed25519_key`), which is
agenix's default. On a workstation that means nothing new to create or back up. (another-server uses
`/etc/agenix/key` instead, because its key has to be shipped to a server built somewhere else.) Your
own SSH key is a second recipient, so you can edit the secrets and re-encrypt them if the machine is
ever reinstalled with a new host key.

1. Add the input to `/etc/nixos/flake.nix`. Skip this step and the `imports` line in step 4 if
   your config already imports agenix (`my-workstation-module` does; a second copy fails with
   "`age.identityPaths` is already declared"):

   ```nix
   agenix.url = "github:ryantm/agenix";
   agenix.inputs.nixpkgs.follows = "nixpkgs";
   ```

2. Create `/etc/nixos/secrets/secrets.nix`, which says who can decrypt what:

   ```nix
   let
     host = "ssh-ed25519 AAAA..."; # cat /etc/ssh/ssh_host_ed25519_key.pub
     alice = "ssh-ed25519 AAAA..."; # cat ~/.ssh/id_ed25519.pub
     both = [ host alice ];
   in
   {
     "rakazo.env.age".publicKeys = both;
     "beeper-bridge-key.age".publicKeys = both;
   }
   ```

3. Write the env file and encrypt it. `rakazo-secrets generate` fills in every missing secret and
   the `DATABASE_URL`, and never changes a value that's already there:

   ```sh
   cd /etc/nixos/secrets
   # A brand-new install starts from an empty file. To move a running host, start from
   # its current secrets instead (see the next section), so nothing changes.
   nix run ~/Dev/rakazo-nixos#rakazo-secrets -- generate ~/rakazo.env
   EDITOR="cp $HOME/rakazo.env" nix run github:ryantm/agenix -- -e rakazo.env.age
   shred -u ~/rakazo.env
   # Bridge keys: any random string. Keep the old one if Rakazo already uses it.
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
   there before any container starts.

### Moving a running host to agenix

The old module generated `/var/lib/rakazo/secrets.env` and the bridge keys on the machine. **Carry
those exact values over.** A new `ENCRYPTION_KEY` makes stored credentials unreadable, and a new
`POSTGRES_PASSWORD` doesn't match the password already inside the database.

```sh
sudo systemctl start rakazo-backup                              # a backup first
sudo install -m 600 -o "$USER" /var/lib/rakazo/secrets.env ~/rakazo.env
nix run ~/Dev/rakazo-nixos#rakazo-secrets -- generate ~/rakazo.env   # adds POSTGRES_APP_PASSWORD and the URLs
sudo install -m 600 -o "$USER" /var/lib/rakazo/beeper-bridge.key ~/bridge.key
```

If you used `openrouterKeyFile`, add its key as a line `OPENROUTER_API_KEY=<key>` to
`~/rakazo.env`. Then encrypt both files as in step 3 (skipping the `generate` and `openssl` lines),
do step 4, rebuild and run `sudo rakazo-check`. Once it passes, delete the old copies:
`sudo rm /var/lib/rakazo/secrets.env /var/lib/rakazo/*.key`.

## App data

Bot homes, uploaded files and sessions live in `/var/lib/rakazo/appdata` (under `stateDir`), bind
mounted at `/data` in the supervisor, api and worker. The config owns that folder: two
`systemd.tmpfiles` rules make it owned by uid 1000 (the app's user), mode 0700, and reset the owner
of everything inside to 1000 at boot and on every switch. That replaces upstream's `data-init`
container, which ran `chown -R` before each start.

Each bot computer still sees only its own home. When `/data` is a plain folder, upstream's
supervisor bind-mounts just `homes/<bot>` into that bot's computer.

The database stays in the Docker volume `rakazo_pgdata`.

### Moving app data to a host folder

Older versions kept app data in the Docker volume `rakazo_appdata`. Move it once, with the stack
stopped. Until you do, the supervisor refuses to start and says so (it checks; it never moves data
itself).

```sh
sudo systemctl start rakazo-backup     # first, while postgres runs
sudo systemctl stop rakazo.target
# Bot computers write into the old volume and keep it mounted, and the supervisor
# would reuse them as they are. Remove them first; it recreates each one on next use.
sudo docker rm -f $(sudo docker ps -aq --filter label=rakazo.managed=true)
v=$(sudo docker volume inspect rakazo_appdata --format '{{.Mountpoint}}')
sudo install -d -m 700 -o 1000 -g 1000 /var/lib/rakazo/appdata
sudo cp -a "$v"/. /var/lib/rakazo/appdata/
sudo docker volume rm rakazo_appdata   # only once the copy is there
sudo systemd-tmpfiles --create         # owner and mode, now rather than at next boot
sudo systemctl start rakazo.target
sudo rakazo-check
```

## Options

All under `services.rakazo`:

| Option | Default | Meaning |
| --- | --- | --- |
| `enable` | `false` | Run Rakazo. |
| `dockerUsers` | `[ ]` | Users added to the `docker` group. That group has root-level power over the machine. |
| `webPort` / `apiPort` | `5173` / `3100` | Ports on 127.0.0.1. |
| `images.<app\|computer\|postgres>` | the image in `image-lock.json` | The image tarball for each image. Tests and emergencies can swap one; normally leave it alone. |
| `computer.memory` | `"1536m"` | Memory per bot computer. Upstream uses `2g`. This is lower so a few bots leave room for your own work. |
| `computer.cpus` | `2` | CPU cores per bot computer. |
| `computer.pidsLimit` | `2048` | Process limit per bot computer. |
| `computer.network.isolate` | `true` | Keep bot computers off this machine and private networks. See [Bot network isolation](#bot-network-isolation). |
| `computer.network.pool` | `"172.30.0.0/16"` | Address range for bot networks. It must not overlap your LAN or `172.29.0.0/23`. |
| `hostTcpMitigation` | `true` | Drop inbound IPv4 TCP packets carrying IP options and turn multipath TCP off (CVE-2026-98432 host mitigation, same as upstream #3025). Remove once the host kernel has the fix. |
| `beeperBridge.enable` | `false` | The read-only Beeper bridge. See [Read-only Beeper bridge](#read-only-beeper-bridge). |
| `beeperBridge.desktop.enable` | `false` | Run Beeper Desktop as a user service so the bridge always has it. Needs `desktop.user`. |
| `localModels` | `null` | An OpenAI-compatible server you run (Ollama, llama.cpp...): `models`, `url`, `contextWindow`, `maxTokens`, `visionModels`. The URL has to be reachable from inside the containers, so use this machine's LAN IP, not 127.0.0.1. |
| `signups.enable` | `true` | Whether new users may sign up. |
| `signups.allowlist` | `[ ]` | Emails or `@domain`s allowed to sign up. A non-empty list requires email verification, which needs SMTP, so leave it empty here. |
| `extraSettings` | `{ }` | More non-secret upstream variables, such as `SANDBOX_IDLE_MS`. These land in the Nix store. |
| `secretsFile` | (required) | The decrypted env file with every secret, usually `config.age.secrets.<name>.path`. See [Secrets](#secrets). |
| `startTimeout` | `300` | Seconds to wait for the stack to become healthy before the unit fails. |
| `backup.enable` | `true` | Daily backups. |
| `backup.dir` | `/var/backups/rakazo` | Where backups go. |
| `backup.keepDays` | `7` | Backups older than this are deleted. |

**The signup options only count before the API's very first start.** Rakazo copies them into its
database once and ignores them after that. Change signups later in the admin settings in the UI.

A computer limit set to `"none"` removes that limit.

`composeFile`, `imageTag` and `computerImageTag` no longer exist. Setting one fails the build with
a message pointing to `images` and the lock. `openrouterKeyFile` is gone too: put
`OPENROUTER_API_KEY` in the secrets file.

Example:

```nix
services.rakazo = {
  enable = true;
  dockerUsers = [ "alice" ];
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

- Docker gives every network created without a fixed subnet an address from `computer.network.pool`.
  In practice, those are the per-bot networks the supervisor creates.
- The stack's own networks get fixed subnets (`172.29.0.0/24` and `172.29.1.0/24`) outside the pool.
  So the API can still reach `localModels` on your LAN.
- The `rakazo-computer-firewall` service loads an nftables table (the kernel's firewall) that drops
  traffic from the pool to this host or any private address. It still allows DNS on port 53.

A bot's workaround won't get past this either. A forwarder inside the bot computer still sends its
traffic from a pool address.

Upstream has its own egress setting, `SANDBOX_COMPUTER_EGRESS`, whose default `auto` looks for an
iptables ruleset from upstream's `restrict-computer-egress.sh`. This module confines computers with
its own nftables table instead, which upstream can't see, so it sets `open`. The isolation above is
what actually holds.

**Once, after the first rebuild with isolation**, recreate the bot networks that already exist.
They keep their old addresses until you do. Bot homes live in `/var/lib/rakazo/appdata`, so nothing
is lost:

```sh
sudo systemctl stop rakazo.target
sudo docker rm -f $(sudo docker ps -aq --filter name=rakazo-bot-)
sudo docker network rm $(sudo docker network ls -q --filter name=rakazo-computer-)
sudo systemctl start rakazo.target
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
  user = "alice";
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
     user = "alice";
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
that transcribes anything you drop in `~/Meetings/inbox` with whisperx. Everything runs on this machine. The first run downloads the
speech models (about 1 GB for `small`) from Hugging Face.

```nix
# /etc/nixos/local.nix
imports = [ inputs.rakazo-nixos.nixosModules.meetings ];
services.meetings = {
  enable = true;
  user = "alice";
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

- `rakazo.dump`: the database, in Postgres's own format. The backup checks it can list its contents.
- `appdata.tgz`: the app data folder, `/var/lib/rakazo/appdata` (bot homes, files, sessions).
- `SHA256SUMS`: checksums for both.

A backup is written under a temporary name and renamed only once it's complete, so a failed run
leaves nothing behind. Folders older than `backup.keepDays` are deleted. Take one now with
`sudo systemctl start rakazo-backup`, and see when the next one runs with
`systemctl list-timers rakazo-backup`.

The backup doesn't include the secrets file. Keep `ENCRYPTION_KEY` safe separately (see above).

### Restoring

This replaces the current database and app data with a backup. Run everything in a root shell
(`sudo -i`). These steps were rehearsed on a throwaway copy of the older Compose-based stack: a user and a bot
were backed up, restored into a brand-new stack, and were both there afterwards. That rehearsal ran the
app-data step inside a container rather than as root, so the first restore on the real install is
still worth watching.

```sh
b=/var/backups/rakazo/20260924T031500Z   # the backup to restore
(cd "$b" && sha256sum -c SHA256SUMS)       # both files should say OK

systemctl stop rakazo.target               # takes the containers down; volumes stay
systemctl start docker-rakazo-postgres     # just the database

# Replace the database with the one in the backup.
rakazo exec postgres sh -c 'dropdb -U "$POSTGRES_USER" --force "$POSTGRES_DB" && createdb -U "$POSTGRES_USER" "$POSTGRES_DB"'
rakazo exec -i postgres sh -c 'pg_restore --no-owner --no-privileges -U "$POSTGRES_USER" -d "$POSTGRES_DB"' <"$b/rakazo.dump"

# Replace the app data.
v=/var/lib/rakazo/appdata
find "$v" -mindepth 1 -delete
tar -xzf "$b/appdata.tgz" --numeric-owner -C "$v"

systemctl start rakazo.target
rakazo-check
```

The dump leaves out grants (`--no-privileges`). That's fine: starting the stack runs `migrate`
first, which grants the `rakazo_app` login its access again before the API connects.

On a new machine, use the same encrypted `rakazo.env.age` (re-encrypt it to the new host key with
`nix run github:ryantm/agenix -- -r` after updating `secrets.nix`) **before** the first start.
Without the old `ENCRYPTION_KEY`, the restored credentials can't be decrypted.

## Upgrading

Upgrading is done in a checkout of this repo, not on `/etc/nixos`. Upstream publishes images for
each commit on main about 5 to 10 minutes after it merges, and a cancelled build never publishes
any. `rakazo-update` only moves you to a commit whose images exist.

1. **Back up first.** `sudo systemctl start rakazo-backup`. Database migrations run forward in the
   one-shot `migrate` container before the API starts, and are one-way: going back a generation restores the old images but *not* the old
   database schema, so the backup is your way back from a bad migration.
2. **Run the update** in your checkout of this repo (it needs no root):

   ```sh
   rakazo-update                 # newest commit on main with published images
   rakazo-update 64c9b64         # or a specific commit; refused if its images are missing
   rakazo-update --dry-run       # just show what it would pick
   ```

   It looks up each image's digest in the registry, computes the Nix hashes (this downloads any
   image that changed, so the first run can take a while), writes `image-lock.json`, moves the
   `rakazo` input in `flake.lock`, and then builds the drift check. It never commits, pushes or
   rebuilds. If anything goes wrong, both files are put back exactly as they were.
3. **Review, commit and push.** `git diff` shows the new commit, digests and hashes.
4. **Rebuild the host** (`sudo nixos-rebuild switch --flake /etc/nixos`, or your usual route; the
   hourly `system-upgrade` brings in whatever this repo has pinned). The build fetches the new
   images first. On the switch, only the containers whose definition changed restart (the app
   containers); Postgres keeps running.
5. Run `rakazo-check`. It confirms the new digests are the ones running.

### When `rakazo-update` refuses because of drift

If upstream changed its Compose file (a new variable, a new service, a changed health check, a
different Postgres digest...), the pin doesn't move. `rakazo-update` prints a diff grouped by
service and field, and leaves your files as they were. That diff is your to-do list: change
`modules/manifest.nix` to match (and `modules/rakazo.nix` if a new field needs wiring up), run
`nix flake check` until `compose-drift` agrees, and run `rakazo-update` again. The drift check
itself also runs in `nix flake check`, so a manifest that has fallen behind never goes unnoticed.

## Rolling back

`sudo nixos-rebuild switch --rollback` (or pick the previous generation at boot) brings back the
previous images from the Nix store, with no registry access, even after Docker's cache has been
pruned. `rakazo-check` then passes against the previous lock. In the repo, `git revert` the update
commit so the next build agrees.

A rollback restores code, not the database schema (see step 1 above). If an upgrade went badly,
restoring the backup taken before it is the safer route.

## Disk use, generations and Docker pruning

Every image is kept in the Nix store *and*, for the running version, unpacked in Docker. That
duplicates the running version's images, about 6.7 GB at the time of writing. Older versions live
only in the store, one full tarball per image per generation.

- **Docker prunes by itself.** The module turns on `virtualisation.docker.autoPrune` (weekly, with
  `--all`, never touching volumes), so Docker keeps only images in use. Rollback doesn't need
  Docker's cache because the store has the images. After a prune, the stack still starts: the
  images load from the store again, including the computer image.
- **Old generations keep their images alive.** Deleting old generations and then running garbage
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

## Things that work differently from before

- **`live-restore` no longer keeps containers up across a Docker restart.** Each container's unit
  runs a foreground `docker run`. If `dockerd` restarts, that command exits and systemd starts the
  container again, so there is a short outage. Ordinary rebuilds rarely restart Docker.
- **Start order follows health.** Postgres, the supervisor, the API and the worker each count as
  started only once Docker reports them healthy, and the web unit only once the UI answers on
  loopback.
- **Migrations run in their own container.** `docker-rakazo-migrate` is a one-shot: it applies
  migrations as the owner, creates or updates the `rakazo_app` login and its grants, and exits. The
  API requires it, so a failed migration stops the API from starting (read
  `journalctl -u docker-rakazo-migrate`). It runs again on every start of the stack, and isn't
  retried on its own.
  Everything is bounded by `startTimeout`; a container that turns unhealthy or runs out of time
  fails its unit instead of hanging the switch.

## What runs at boot

The rule (from code review): **config describes the state; scripts are only for things a person
runs, or for checking live state.** Secrets come from agenix, folders and owners from
`systemd.tmpfiles`, images from oci-containers' `imageFile`. These are the only scripts left that run
on their own, and why each is allowed:

| Script | When | Why it's allowed |
| --- | --- | --- |
| `rakazo-secrets validate` | before each container starts | Checks only: fails and changes nothing. |
| `rakazo-appdata-moved` | before the supervisor starts | Checks only: refuses to start while app data is still in the old Docker volume. |
| `rakazo-wait-healthy`, `rakazo-wait-web` | after a container starts | Checks only. Docker can't tell systemd "healthy" (Podman's `--sdnotify=healthy` can), so the unit waits for it. |
| `rakazo-ready` | when `rakazo.target` starts | Checks only: every container's unit is active. |
| `rakazo-networks` | before the stack | **Exception.** NixOS has no option for Docker networks. Creates `rakazo_app`/`rakazo_data` if missing, reuses them if they match, and fails (changing nothing) if one has the wrong subnet. |
| `rakazo-computer-image` | before the supervisor, and after every `docker-prune` | **Exception.** The supervisor starts bot computers itself; they aren't oci-containers, so no `imageFile` loads their image. |
| `rakazo-computer-firewall` (`nft -f`) | before Docker | Loads a ruleset file from the store, the way NixOS's own `networking.nftables` does. |
| `rakazo-backup` | daily timer | A tool a person would otherwise run; it only reads the stack. |
| `meeting-transcribe` (meetings module) | when a recording lands | A job that does work on files, not a builder of system state. |

`rakazo`, `rakazo-check`, `rakazo-update`, `rakazo-secrets generate` and `beeper-bridge-login` are
tools you run by hand. `docker-rakazo-migrate` runs upstream's own migration command, as a
container like the others.

## Moving workstation-01 to this version

This version needs three one-time steps on a running host, and they land together: until
`secretsFile` is set, the host's config doesn't evaluate, so the hourly upgrade can't switch to it
on its own. Do them in this order, in one sitting:

1. **Back up**: `sudo systemctl start rakazo-backup`. The new `migrate` container changes the
   database (it adds the `rakazo_app` login), and migrations are one-way.
2. **Secrets**: [Moving a running host to agenix](#moving-a-running-host-to-agenix), up to and
   including the `local.nix` lines. Don't rebuild yet.
3. **App data**: stop the stack and move the data, as in
   [Moving app data to a host folder](#moving-app-data-to-a-host-folder), up to and including
   `docker volume rm`. Skip its backup line (you just took one) and its last three lines: the old
   module would recreate an empty `rakazo_appdata` volume, and step 4 starts the stack anyway.
4. **Rebuild**: `sudo nixos-rebuild switch --flake /etc/nixos`. The build downloads the new
   images first; if it fails, nothing running changes.
5. **Check**: `sudo rakazo-check`, then open the UI and ask your bots something.
   `journalctl -u docker-rakazo-migrate` shows the migration ran.
6. **Clean up** once that passes: `sudo rm /var/lib/rakazo/secrets.env /var/lib/rakazo/*.key`.

If step 4 or 5 goes wrong, `sudo nixos-rebuild switch --rollback` brings the old images back, but
not the old database schema, and the old module expects app data in the `rakazo_appdata` volume
you removed in step 3. So a rollback is a restore: stop the stack, roll back, then restore the
backup from step 1 ([Restoring](#restoring)), copying `appdata.tgz` into the volume's mountpoint
(`docker volume inspect rakazo_appdata`) instead of `/var/lib/rakazo/appdata`.

## Troubleshooting

- **`rakazo-check` says the socket is Podman's.** The module isn't enabled, or something turned
  Podman's Docker socket back on. The build should have failed in that case; check `local.nix`.
- **The stack failed to start.** `systemctl status rakazo.target` shows which unit failed.
  `sudo rakazo ps` shows which container is unhealthy, `journalctl -u docker-rakazo-<service>`
  shows the unit's story, and `sudo rakazo logs <service>` shows the container's own output.
- **`rakazo-check` says an image doesn't match the lock.** The container is running older bytes
  than the system you built. `sudo systemctl restart rakazo.target` reloads them from the store.
- **The hourly system upgrade stopped updating.** While `/etc/nixos` takes this flake from a local
  checkout (`git+file:`), uncommitted changes in that checkout make `nix flake update` refuse to
  write the lock file. That skips every update, nixpkgs included. Commit or stash, and the next
  hourly run catches up.
- **The password is right but sign-in fails.** If you set `BETTER_AUTH_URL` to a tailnet address,
  you are probably on <http://127.0.0.1:5173>. `sudo rakazo logs api` shows `Invalid origin`. Sign
  in at the tailnet address instead (see
  [Reaching it from your tailnet](#reaching-it-from-your-tailnet)).

## Development

`nix flake check` evaluates a NixOS system with the module on and off, boots a VM that runs the
whole container stack with tiny stand-in images (start order, health waits, networks, volumes,
secrets, pruning), runs `rakazo-check` and `rakazo-secrets` against fakes, and runs the drift check
against upstream's pinned Compose file (plus a companion test that feeds it modified copies and
expects it to fail). For meetings, it runs `meeting-transcribe` against a fake whisperx, boots a VM
where a file dropped in the inbox comes out as a transcript under the service's sandbox, and builds
`meeting-record`. It never downloads the real multi-GB images. Building the host's toplevel
does, which proves the fetch. For the real stack, run `rakazo-check` on the machine.
