---
title: Options
description: Every services.rakazo-nix option of the server and desktop modules, with its type, default and meaning.
order: 1
tags: [reference, options, nixos]
---

Generated from the module declarations by `nix run .#options-doc`; do not edit by hand.
The server module is `nixosModules.server`, the desktop module `nixosModules.desktop`.

## services\.rakazo-nix\.enable



Whether to enable Rakazo, run as native services on this host\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.package



Rakazo’s server (api, worker, web and the sandbox supervisor) built from
the upstream pnpm lock\. The flake sets it to ` packages.server `\.



*Type:*
package



## services\.rakazo-nix\.apiPort

Port of the API (used by ` rakazo-check `)\. Always bound to 127\.0\.0\.1 only\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
3100
```



## services\.rakazo-nix\.backup\.enable



Daily local backups of the database (through ` services.postgresqlBackup `) and
the app data\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.backup\.dir



Where backups go, one timestamped root-only folder per run\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
"/var/backups/rakazo"
```



## services\.rakazo-nix\.backup\.keepDays



Backups older than this many days are deleted\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
7
```



## services\.rakazo-nix\.cli\.enable



Whether to enable the Rakazo command-line client, ` @rakazo/cli `\. It is installed as ` rakazo `, or as
` rakazo-cli ` when the server module is enabled on this host too, whose account
tools are ` rakazo `
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.cli\.package



The command-line client to install\.



*Type:*
package



*Default:*
the version pinned in ` pins/desktop.json `



## services\.rakazo-nix\.cloudflare\.enable



Whether to enable a Cloudflare tunnel to Rakazo’s web UI\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.cloudflare\.credentialsFile



The tunnel’s credentials JSON, outside the Nix store\. systemd hands it to
cloudflared, so it can stay readable by root only\.



*Type:*
string



*Example:*

```nix
"/run/secrets/cloudflared.json"
```



## services\.rakazo-nix\.cloudflare\.hostname



The public host name\. Point its DNS record at the tunnel
(` <tunnel>.cfargotunnel.com `)\.



*Type:*
string



*Example:*

```nix
"rakazo.example.com"
```



## services\.rakazo-nix\.cloudflare\.tunnel



The tunnel’s UUID (or name), as ` services.cloudflared.tunnels ` keys it\.



*Type:*
string



*Example:*

```nix
"00000000-0000-0000-0000-000000000000"
```



## services\.rakazo-nix\.computer\.cpus



CPU cores per bot computer (fractions allowed)\. ` none ` removes the cap\.



*Type:*
positive integer, meaning >0, or floating point number or string



*Default:*

```nix
2
```



## services\.rakazo-nix\.computer\.memory



Memory cap per bot computer, which also caps swap\. Upstream’s default
is ` 2g `; this is lower so a few bots leave room on the workstation\.
` none ` removes the cap\.



*Type:*
string



*Default:*

```nix
"1536m"
```



*Example:*

```nix
"2g"
```



## services\.rakazo-nix\.computer\.network\.isolate



Block bot computers from this host and from private networks
(LAN, Tailscale, link-local), while still letting them reach the
internet and DNS\. Bots browse on their own and read untrusted
pages, so without this one could reach anything listening on the
workstation or the LAN\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.computer\.network\.pool



Address range Docker hands out, in /24s, to every network created
without an explicit subnet: the per-bot networks the supervisor
makes\. Isolation matches traffic by this range\. It must not overlap
your LAN\.



*Type:*
string



*Default:*

```nix
"172.30.0.0/16"
```



## services\.rakazo-nix\.computer\.pidsLimit



Process limit per bot computer\. ` none ` removes the cap\.



*Type:*
positive integer, meaning >0, or string



*Default:*

```nix
2048
```



## services\.rakazo-nix\.computers\.incus\.address



Where Incus listens for the provider (https, loopback by default)\.



*Type:*
string



*Default:*

```nix
"127.0.0.1:8443"
```



## services\.rakazo-nix\.computers\.incus\.bridge\.address



The bridge’s IPv4 address and prefix\. Computers get the rest by DHCP\.



*Type:*
string



*Default:*

```nix
"10.77.0.1/24"
```



## services\.rakazo-nix\.computers\.incus\.bridge\.name



The bridge computers attach to\.



*Type:*
string matching the pattern \[a-z]\[a-z0-9]{0,14}



*Default:*

```nix
"rakazo0"
```



## services\.rakazo-nix\.computers\.incus\.homeMount



Mount the server’s copy of each bot’s home into its computer (carried patch 0002)
instead of copying files in and out\. Makes the ` rakazo ` user uid 1000,
which the computer image’s user maps to\. Put /var/lib/rakazo/appdata/homes on a filesystem with a quota,
mounted nosuid and nodev: workspace size limits no longer apply to a mounted home\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.computers\.incus\.image



The bot computer image, which Incus pulls from its https registry for the first
computer\. Defaults to the release the server is pinned to, by digest: the image and the
server must come from the same release\.



*Type:*
string



*Default:*
the pinned computer image of ` image-lock.json `, by digest



*Example:*

```nix
"ghcr.io/example/rakazo/computer:v1"
```



## services\.rakazo-nix\.computers\.incus\.maxComputers



Most computers the project may hold at once\. A ` dir ` pool has no disk quota per
computer, so this and the memory limit are the budget\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
8
```



## services\.rakazo-nix\.computers\.incus\.network\.acl



Name of the network ACL on each computer’s NIC\.



*Type:*
string



*Default:*

```nix
"rakazo-computers"
```



## services\.rakazo-nix\.computers\.incus\.network\.extraBlockedRanges



IPv4 ranges computers may not reach, besides the private, link-local, multicast and
tailnet ranges, which are always blocked\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "203.0.113.0/24"
]
```



## services\.rakazo-nix\.computers\.incus\.project



The restricted Incus project the computers live in\.



*Type:*
string



*Default:*

```nix
"rakazo"
```



## services\.rakazo-nix\.computers\.incus\.storagePool



The ` dir ` storage pool for computers’ root disks, under /var/lib/incus\. Put that on
local storage\. Never give a nested Incus a ZFS device: it exposes the host’s pools\.



*Type:*
string



*Default:*

```nix
"default"
```



## services\.rakazo-nix\.computers\.provider



What runs the bots’ computers\. ` docker ` starts them as containers on this host,
through upstream’s supervisor\. ` incus ` is for an Incus server (modules/incus\.nix)\.
` none ` runs bots without computers\.



*Type:*
one of “docker”, “incus”, “none”



*Default:*

```nix
"docker"
```



## services\.rakazo-nix\.connectors\.beeper\.enable



Whether to enable the read-only Beeper bridge: an MCP server on 127\.0\.0\.1 that lets
bots find and read Beeper chats, with no way to send, edit or delete\.
Get its Beeper token with ` sudo beeper-bridge-login `, then give
Rakazo an HTTPS address for it with ` tailscale serve `
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.connectors\.beeper\.beeperUrl



Beeper Desktop API on this machine\. Beeper Desktop must be running\.



*Type:*
string



*Default:*

```nix
"http://127.0.0.1:23373"
```



## services\.rakazo-nix\.connectors\.beeper\.desktop\.enable



Whether to enable running Beeper Desktop as a user service in ` user `’s graphical
session, restarted if it stops, so the bridge always has something
to read from\. Started by hand from a launcher, Beeper dies with the
desktop shell when a rebuild restarts it, and nothing brings it back\.
To quit it for real, ` systemctl --user stop beeper-desktop `
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.connectors\.beeper\.desktop\.package



The beeper package to use\.



*Type:*
package



*Default:*

```nix
pkgs.beeper
```



## services\.rakazo-nix\.connectors\.beeper\.desktop\.user



The user whose graphical session runs Beeper Desktop\. Required with ` desktop.enable `\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"alice"
```



## services\.rakazo-nix\.connectors\.beeper\.keyFile



Key Rakazo must send to the bridge as ` Authorization: Bearer <key> `:
a root-only file, decrypted by agenix (make one with
` openssl rand -hex 32 `)\. Paste the same key into Rakazo’s MCP
integration as the token\. Required with ` enable `\.



*Type:*
null or absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
null
```



*Example:*

```nix
config.age.secrets.beeper-bridge-key.path
```



## services\.rakazo-nix\.connectors\.beeper\.port



Port on 127\.0\.0\.1 the bridge listens on\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
23380
```



## services\.rakazo-nix\.connectors\.beeper\.tailscale\.enable



Whether to enable publishing the beeper connector to the tailnet with ` tailscale serve `, as
` https://<machine>.<tailnet>.ts.net:<port> `\. Needs MagicDNS and HTTPS
certificates turned on for the tailnet\. Turns on ` services.tailscale `
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.connectors\.beeper\.tailscale\.port



HTTPS port on the machine’s tailnet address\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
8443
```



## services\.rakazo-nix\.connectors\.beeper\.tokenFile



Beeper token with only the ` read ` scope, written by
` sudo beeper-bridge-login <this path> `\. The bridge refuses to start
with any other scope, and waits (doesn’t start) until the file exists\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*
` beeper-token ` in the server’s ` stateDir `, or in /var/lib/rakazo without the server



## services\.rakazo-nix\.connectors\.privateHosts



Exact hostnames of MCP servers that may resolve to private, CGNAT (tailnet) or IPv6
unique-local addresses, over HTTPS only\. Every user of the instance can reach every
port and path on a listed host\. Loopback, link-local and cloud metadata addresses
stay blocked, and nothing but MCP reads the list\. Use the ASCII (punycode) form\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "workstation.example.ts.net"
]
```



## services\.rakazo-nix\.desktop\.enable



Whether to enable the Rakazo desktop app (` rakazo-desktop `), upstream’s AppImage with auto-update off\.
Sign it in to your Rakazo server from its first window
\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.desktop\.package



The desktop app to install\.



*Type:*
package



*Default:*
the release pinned in ` pins/desktop.json `



## services\.rakazo-nix\.dockerUsers



Users added to the ` docker ` group, to run ` docker ` by hand\. The group is
root-equivalent: its members can start privileged containers\. The
supervisor gets the group through its own unit, so it doesn’t need this\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "alice"
]
```



## services\.rakazo-nix\.extraSettings



More non-secret upstream variables, passed to the api and worker
services in full\. A variable a service already sets is overridden there
too, so ` RAKAZO_HOST ` reaches web’s host allowlist and ` BETTER_AUTH_URL `
replaces api’s local default\. They are written to the Nix store, so
never put a key or password here\.



*Type:*
attribute set of string



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  SANDBOX_IDLE_MS = "300000";
}
```



## services\.rakazo-nix\.hostTcpMitigation



Host mitigation for CVE-2026-98432 (the October Linux TCP bug), the
same one upstream added in its \#3025: drop inbound IPv4 TCP packets
that carry IP options (anything but loopback), and turn multipath TCP
off\. Superseded once the host runs a kernel with the fix; turn it off
then if the rule gets in the way\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.images\.computer



The bot computer image tarball, loaded into Docker from the Nix store
for the supervisor to start each bot’s computer from\. Override it with
any image tarball (tests use this to swap in a tiny stand-in)\.



*Type:*
package



*Default:*
the bot computer image pinned in ` image-lock.json `, as a ` dockerTools.pullImage ` of its digest



## services\.rakazo-nix\.localModels



An OpenAI-compatible server you run (Ollama, llama\.cpp, LM Studio…) offered to every user\.



*Type:*
null or (submodule)



*Default:*

```nix
null
```



## services\.rakazo-nix\.localModels\.contextWindow



Context window of the models, in tokens\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
32768
```



## services\.rakazo-nix\.localModels\.maxTokens



Maximum tokens per reply\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
4096
```



## services\.rakazo-nix\.localModels\.models



Model ids the server offers\.



*Type:*
non-empty (list of string)



*Example:*

```nix
[
  "qwen3:4b"
]
```



## services\.rakazo-nix\.localModels\.url



Base URL, as seen from this machine’s services\. 127\.0\.0\.1 is this
machine, so use an address that reaches the model server from here\.



*Type:*
string



*Example:*

```nix
"http://192.168.1.10:11434/v1"
```



## services\.rakazo-nix\.localModels\.visionModels



Model ids from ` models ` that accept images (needed for screenshot tools)\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



## services\.rakazo-nix\.meetings\.enable



Whether to enable meeting transcription into Markdown for agents\.



*Type:*
boolean



*Default:*

```nix
false
```



*Example:*

```nix
true
```



## services\.rakazo-nix\.meetings\.baseDir



Holds inbox/, audio/, transcripts/ and failed/\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
"${home}/Meetings"
```



## services\.rakazo-nix\.meetings\.hfTokenFile



File holding a Hugging Face read token, for speaker labels
(pyannote)\. Accept the terms of pyannote/speaker-diarization-community-1
on huggingface\.co first\. Read as a systemd credential, so it can be
root-only\. Without it, transcripts have no speaker labels\.



*Type:*
null or absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
null
```



*Example:*

```nix
"/var/lib/meetings/hf-token"
```



## services\.rakazo-nix\.meetings\.language



Spoken language; null detects it per recording\.



*Type:*
null or string



*Default:*

```nix
"en"
```



## services\.rakazo-nix\.meetings\.model



Whisper model\. On a laptop CPU, ` small ` runs near real time;
` medium ` is more accurate and several times slower\.



*Type:*
string



*Default:*

```nix
"small"
```



## services\.rakazo-nix\.meetings\.recorder\.enable



Install ` meeting-record `, which toggles a recording of the default mic
and speakers into the inbox\. Needs PipeWire; bind it to a key, or add
the Noctalia bar button it ships (see the README)\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.meetings\.recorder\.notify\.enable



Run ` meeting-notify ` in the user’s desktop session: a notification
when a transcript is ready (click to open it), and when a recording
can’t be transcribed (with a Try again button)\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.meetings\.recorder\.voiceModel



A Piper voice (\.onnx) that says “let everyone know this call is being
recorded” when a recording starts\. Null shows the reminder as a
notification only\.



*Type:*
null or absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
null
```



*Example:*

```nix
"/etc/piper/voice/en_US-amy-medium.onnx"
```



## services\.rakazo-nix\.meetings\.user



Owns the meetings folder; transcription runs as this user\.



*Type:*
string



*Example:*

```nix
"alice"
```



## services\.rakazo-nix\.meetings\.whisperx



Provides bin/whisperx\.



*Type:*
package



*Default:*

```nix
pkgs.whisperx
```



## services\.rakazo-nix\.migrate



Migrating the database when a new build is deployed\.



*Type:*
submodule



*Default:*

```nix
{ }
```



## services\.rakazo-nix\.migrate\.enable



Run the migrations (rakazo-migrate\.service, before the api and worker start, which do not if it fails) when a new build is deployed, behind a verified snapshot\.
Set to false to run migrations by hand\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.migrate\.rollbackOnFailure



Restore the pre-migrate snapshot if the migration fails, returning
the database to its state before it\. No effect without
migrate\.snapshot\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.migrate\.snapshot



Take a snapshot of the database (pg_dump, custom format) immediately before
migrating, and verify it before anything relies on it, so a failed
migration can be rolled back\. Schema changes are DDL, which commits
on its own and cannot be undone in a transaction: a snapshot is the
only way back\. Snapshots are private: their directory is 0700 and
each file 0600\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo-nix\.migrate\.snapshotRetention



How many pre-migrate snapshots to keep in ` <stateDir>/premigrate `, newest first\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
3
```



## services\.rakazo-nix\.migrate\.timeout



TimeoutStartSec for rakazo-migrate\.service\. Killing a migration part-way
also kills the rollback, so by default nothing does\.



*Type:*
string



*Default:*

```nix
"infinity"
```



*Example:*

```nix
"1h"
```



## services\.rakazo-nix\.publicUrl



The origin browsers reach Rakazo at, without a path: sign-in, cookies and
links are made for it, and the web server accepts its host name\. The web
server itself still listens on 127\.0\.0\.1, so anything but the default needs
a reverse proxy or tunnel in front (see ` cloudflare `)\.



*Type:*
string



*Default:*

```nix
"http://127.0.0.1:${toString config.services.rakazo-nix.webPort}"
```



*Example:*

```nix
"https://rakazo.example.com"
```



## services\.rakazo-nix\.secretsFile



The env file every secret comes from: POSTGRES_APP_PASSWORD (hex),
BETTER_AUTH_SECRET, ENCRYPTION_KEY (64 hex), SCREEN_PROXY_SECRET,
SANDBOX_SUPERVISOR_TOKEN, plus any provider key such as
OPENROUTER_API_KEY\. How it gets there is up to you: agenix, sops-nix or a
file you put on the host\. ` rakazo-secrets generate <file> ` writes one\. It
must be outside the Nix store, root-owned, and not readable by group or
others\.

The module never generates a secret\. Each service reads only the names
upstream gives it\. The database logins are made on the host:
DATABASE_URL from POSTGRES_APP_PASSWORD, and the owner (migrations only)
by socket peer authentication, with no password\.
` rakazo-secrets validate ` checks the file before any service starts\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Example:*

```nix
config.age.secrets.rakazo-env.path
```



## services\.rakazo-nix\.signups\.enable



Whether anyone who reaches the web UI may sign up\. Off by default: make
the first account with ` rakazo first-account-link ` or
` rakazo bootstrap-owner `\. Rakazo reads this only on the API’s very first
start and stores it; changing it later has no effect (use the admin
settings in the UI instead)\.



*Type:*
boolean



*Default:*

```nix
false
```



## services\.rakazo-nix\.signups\.allowlist



Emails or ` @domain `s allowed to sign up\. Like ` signups.enable `, it is
only read on the API’s first start\. A non-empty list makes users
verify their email, which needs SMTP, so leave it empty on a
loopback-only install\.



*Type:*
list of string



*Default:*

```nix
[ ]
```



*Example:*

```nix
[
  "you@example.com"
  "@example.com"
]
```



## services\.rakazo-nix\.signups\.firstAccountSetup



Let ` rakazo first-account-link ` print a one-time link (15 minutes) that
creates the first account\. It closes for good once any account exists\.



*Type:*
boolean



*Default:*
true with signups off, password sign-in on, and an https or loopback ` publicUrl `



## services\.rakazo-nix\.startTimeout



Seconds a service waits for its health URL to answer before systemd
marks it failed\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
300
```



## services\.rakazo-nix\.stateDir



Holds the app data (` appdata/ `: bot homes and files, owned by the
` rakazo ` user and only readable by it)\. Secrets come from ` secretsFile `;
the database is the PostgreSQL cluster in /var/lib/postgresql\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
"/var/lib/rakazo"
```



## services\.rakazo-nix\.units\.api\.credentials



Variables for rakazo-api read from files when it starts: each is the
whole content of its file, loaded as a systemd credential, and wins over the
secrets file\. The files must exist before the unit starts\.



*Type:*
attribute set of absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  INCUS_SANDBOX_CLIENT_KEY = "/var/lib/rakazo-incus/client.key";
}
```



## services\.rakazo-nix\.units\.api\.environment



Non-secret variables for rakazo-api, over the module’s own values\.
` extraSettings ` still wins\.



*Type:*
attribute set of string



*Default:*

```nix
{ }
```



## services\.rakazo-nix\.units\.migrate\.credentials



Variables for rakazo-migrate read from files when it starts: each is the
whole content of its file, loaded as a systemd credential, and wins over the
secrets file\. The files must exist before the unit starts\.



*Type:*
attribute set of absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  INCUS_SANDBOX_CLIENT_KEY = "/var/lib/rakazo-incus/client.key";
}
```



## services\.rakazo-nix\.units\.migrate\.environment



Non-secret variables for rakazo-migrate, over the module’s own values\.
` extraSettings ` still wins\.



*Type:*
attribute set of string



*Default:*

```nix
{ }
```



## services\.rakazo-nix\.units\.supervisor\.credentials



Variables for rakazo-supervisor read from files when it starts: each is the
whole content of its file, loaded as a systemd credential, and wins over the
secrets file\. The files must exist before the unit starts\.



*Type:*
attribute set of absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  INCUS_SANDBOX_CLIENT_KEY = "/var/lib/rakazo-incus/client.key";
}
```



## services\.rakazo-nix\.units\.supervisor\.environment



Non-secret variables for rakazo-supervisor, over the module’s own values\.
` extraSettings ` still wins\.



*Type:*
attribute set of string



*Default:*

```nix
{ }
```



## services\.rakazo-nix\.units\.web\.credentials



Variables for rakazo-web read from files when it starts: each is the
whole content of its file, loaded as a systemd credential, and wins over the
secrets file\. The files must exist before the unit starts\.



*Type:*
attribute set of absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  INCUS_SANDBOX_CLIENT_KEY = "/var/lib/rakazo-incus/client.key";
}
```



## services\.rakazo-nix\.units\.web\.environment



Non-secret variables for rakazo-web, over the module’s own values\.
` extraSettings ` still wins\.



*Type:*
attribute set of string



*Default:*

```nix
{ }
```



## services\.rakazo-nix\.units\.worker\.credentials



Variables for rakazo-worker read from files when it starts: each is the
whole content of its file, loaded as a systemd credential, and wins over the
secrets file\. The files must exist before the unit starts\.



*Type:*
attribute set of absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
{ }
```



*Example:*

```nix
{
  INCUS_SANDBOX_CLIENT_KEY = "/var/lib/rakazo-incus/client.key";
}
```



## services\.rakazo-nix\.units\.worker\.environment



Non-secret variables for rakazo-worker, over the module’s own values\.
` extraSettings ` still wins\.



*Type:*
attribute set of string



*Default:*

```nix
{ }
```



## services\.rakazo-nix\.upstream



Upstream Rakazo source at the pinned commit: a flake input with
` outPath ` and ` rev `\. The flake sets it from its ` rakazo ` input\.



*Type:*
attribute set



*Default:*

```nix
{ }
```



## services\.rakazo-nix\.webPort



Port of the web UI\. It is always bound to 127\.0\.0\.1 only\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
5173
```


