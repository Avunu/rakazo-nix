---
title: Server options
description: Every services.rakazo.server option of the server module, with its type, default and meaning.
order: 1
tags: [reference, options, nixos]
---

Generated from the module declarations by `nix run .#options-doc`; do not edit by hand.
The module is `nixosModules.server`.

## services\.rakazo\.server\.enable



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



## services\.rakazo\.server\.package



Rakazo’s server (api, worker, web and the sandbox supervisor) built from
the upstream pnpm lock\. The flake sets it to ` packages.server `\.



*Type:*
package



## services\.rakazo\.server\.backup\.enable



Daily local backups of the database (through ` services.postgresqlBackup `) and
the app data\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo\.server\.backup\.dir

Where backups go, one timestamped root-only folder per run\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
"/var/backups/rakazo"
```



## services\.rakazo\.server\.cloudflare\.enable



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



## services\.rakazo\.server\.cloudflare\.credentialsFile



The tunnel’s credentials JSON, outside the Nix store\. systemd hands it to
cloudflared, so it can stay readable by root only\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Example:*

```nix
"/run/secrets/cloudflared.json"
```



## services\.rakazo\.server\.cloudflare\.hostname



The public host name\. Point its DNS record at the tunnel
(` <tunnel>.cfargotunnel.com `)\.



*Type:*
string



*Example:*

```nix
"rakazo.example.com"
```



## services\.rakazo\.server\.cloudflare\.tunnel



The tunnel’s UUID (or name), as ` services.cloudflared.tunnels ` keys it\.



*Type:*
string



*Example:*

```nix
"00000000-0000-0000-0000-000000000000"
```



## services\.rakazo\.server\.computer\.cpus



CPU cores per bot computer: a whole number, or a decimal string such as “1\.5” for a fraction\. ` null ` removes the cap\.



*Type:*
null or positive integer, meaning >0, or string matching the pattern \[0-9]+(\[\.]\[0-9]+)?



*Default:*

```nix
2
```



## services\.rakazo\.server\.computer\.memory



Memory cap per bot computer, which also caps swap\. Upstream’s default
is ` 2g `; this is lower so a few bots leave room on the workstation\.
` null ` removes the cap\.



*Type:*
null or string



*Default:*

```nix
"1536m"
```



*Example:*

```nix
"2g"
```



## services\.rakazo\.server\.computer\.network\.isolate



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



## services\.rakazo\.server\.computer\.network\.pool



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



## services\.rakazo\.server\.computer\.pidsLimit



Process limit per bot computer\. ` null ` removes the cap\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
2048
```



## services\.rakazo\.server\.computers\.incus\.address



Where Incus listens for the provider (https, loopback by default)\.



*Type:*
string



*Default:*

```nix
"127.0.0.1:8443"
```



## services\.rakazo\.server\.computers\.incus\.bridge\.address



The bridge’s IPv4 address and prefix\. Computers get the rest by DHCP\.



*Type:*
string



*Default:*

```nix
"10.77.0.1/24"
```



## services\.rakazo\.server\.computers\.incus\.homeMount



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



## services\.rakazo\.server\.computers\.incus\.image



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



## services\.rakazo\.server\.computers\.incus\.network\.extraBlockedRanges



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



## services\.rakazo\.server\.computers\.incus\.settings



Config keys of the restricted Incus project the computers live in, by Incus’s
names\. The module sets the keys that keep the computers isolated, so a conflicting
value for one of those is an evaluation error\. ` limits.containers ` is the budget
and defaults to 8\.



*Type:*
open submodule of attribute set of (boolean or signed integer or string)



*Default:*

```nix
{ }
```



## services\.rakazo\.server\.computers\.incus\.settings\."limits\.containers"



Most computers the project may hold at once\. A ` dir ` pool has no disk limit per
computer, so there this and the memory limit are the budget\.



*Type:*
positive integer, meaning >0



## services\.rakazo\.server\.computers\.incus\.storage\.computerDiskSize



Disk limit of one computer’s root disk, with ` driver = "zfs" `\. ` null ` is no limit but
the dataset’s quota\. A bot’s home is not on it\.



*Type:*
null or string



*Default:*

```nix
"20GiB"
```



## services\.rakazo\.server\.computers\.incus\.storage\.dataset



The ZFS dataset for ` driver = "zfs" `, which must exist and be used for nothing
else\. The module makes two children: ` pool `, the storage pool, and ` state `,
mounted at /var/lib/incus\. It holds the image and the root disks of running
computers, and nothing that a sleep would not delete: it needs no backup and no
replication, and an empty one is filled again\. Put a quota on it\.



*Type:*
null or string



*Default:*

```nix
null
```



*Example:*

```nix
"tank/rakazo"
```



## services\.rakazo\.server\.computers\.incus\.storage\.driver



What the storage pool is\. ` dir ` keeps computers as directories under /var/lib/incus,
on whatever local filesystem that is: every computer is a full copy of the image,
with no disk limit\. ` zfs ` gives Incus ` storage.dataset ` to drive: a computer is a
clone of the image, with a disk limit of its own\.

In a container, ` zfs ` needs ` userNamespace ` and a dataset the host has delegated to
that namespace\. Without a user namespace, never give a nested Incus /dev/zfs: it
then controls every pool of the host\.



*Type:*
one of “dir”, “zfs”



*Default:*

```nix
"dir"
```



## services\.rakazo\.server\.computers\.incus\.storage\.zfsPackage



The ZFS tools Incus uses\. Take the ones that match the host’s kernel module\.



*Type:*
package



*Default:*

```nix
pkgs.zfs
```



## services\.rakazo\.server\.computers\.incus\.storagePool



The name of the storage pool for computers’ root disks\. What it is on is
` storage.driver `\.



*Type:*
string



*Default:*

```nix
"default"
```



## services\.rakazo\.server\.computers\.incus\.userNamespace\.enable



Whether this system is a container that its host runs in a user namespace of its own
(systemd-nspawn’s ` --private-users `), so that root here is nobody on the host\. Then
Incus cannot use a cgroup BPF program and does not need ` CAP_BPF `, and the host has to
mount an unmasked proc and sysfs in this container, which its root may not do itself
(docs/production/computers\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```



## services\.rakazo\.server\.computers\.incus\.userNamespace\.idCount



How many ids the namespace has (the second number of ` --private-users `)\. The
computers’ ids are taken from 65536 up to it\.



*Type:*
integer between 131072 and 2147483647 (both inclusive)



*Default:*

```nix
1048576
```



## services\.rakazo\.server\.computers\.nix\.enable



Nix, direnv and devenv in every bot’s computer, with flakes on and Avunu’s public binary
caches trusted\. Computers then start from the image rakazo-nix publishes, which is the
pinned computer image with these added, unless ` computers.incus.image ` names another\.
Needs ` computers.provider = "incus" `\. Raise ` computer.memory ` too: a dev shell needs more
than the default (docs/production/computers\.md)\.



*Type:*
boolean



*Default:*

```nix
false
```



## services\.rakazo\.server\.computers\.provider



What runs the bots’ computers\. ` docker ` starts them as containers on this host,
through upstream’s supervisor\. ` incus ` is for an Incus server (modules/incus\.nix)\.
` none ` runs bots without computers\.



*Type:*
one of “docker”, “incus”, “none”



*Default:*

```nix
"docker"
```



## services\.rakazo\.server\.connectors\.privateHosts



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



## services\.rakazo\.server\.dockerUsers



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



## services\.rakazo\.server\.hostTcpMitigation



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



## services\.rakazo\.server\.localModels



An OpenAI-compatible server you run (Ollama, llama\.cpp, LM Studio…) offered to every user\.



*Type:*
null or (submodule)



*Default:*

```nix
null
```



## services\.rakazo\.server\.localModels\.contextWindow



Context window of the models, in tokens\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
32768
```



## services\.rakazo\.server\.localModels\.models



Model ids the server offers\.



*Type:*
non-empty (list of string)



*Example:*

```nix
[
  "qwen3:4b"
]
```



## services\.rakazo\.server\.localModels\.url



Base URL, as seen from this machine’s services\. 127\.0\.0\.1 is this
machine, so use an address that reaches the model server from here\.



*Type:*
string



*Example:*

```nix
"http://192.168.1.10:11434/v1"
```



## services\.rakazo\.server\.migrate



Migrating the database when a new build is deployed\.



*Type:*
submodule



*Default:*

```nix
{ }
```



## services\.rakazo\.server\.migrate\.enable



Run the migrations (rakazo-migrate\.service, before the api and worker start, which do not if it fails) when a new build is deployed, behind a verified snapshot\.
Set to false to run migrations by hand\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo\.server\.migrate\.rollbackOnFailure



Restore the pre-migrate snapshot if the migration fails, returning
the database to its state before it\. No effect without
migrate\.snapshot\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo\.server\.migrate\.snapshot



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



## services\.rakazo\.server\.migrate\.snapshotRetention



How many pre-migrate snapshots to keep in ` <stateDir>/premigrate `, newest first\.



*Type:*
positive integer, meaning >0



*Default:*

```nix
3
```



## services\.rakazo\.server\.oidc



Sign users in through an OpenID Connect provider (single sign-on)\. Register
` <publicUrl>/api/auth/callback/oidc ` there as the redirect URI\.



*Type:*
null or (submodule)



*Default:*

```nix
null
```



## services\.rakazo\.server\.oidc\.clientId



The client id the provider knows this server by\.



*Type:*
non-empty string



*Example:*

```nix
"rakazo"
```



## services\.rakazo\.server\.oidc\.clientSecretFile



A file that holds the client secret and nothing else, outside the Nix
store\. The API gets it as a systemd credential, so root may own it\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Example:*

```nix
"/run/secrets/rakazo-oidc"
```



## services\.rakazo\.server\.oidc\.issuer



The provider’s issuer, exactly as its discovery document
(` <issuer>/.well-known/openid-configuration `) names it, with or
without the trailing slash: the server compares the two\.



*Type:*
string matching the pattern https://\[^?\#\[:space:]]+



*Example:*

```nix
"https://auth.example.com/application/o/rakazo/"
```



## services\.rakazo\.server\.oidc\.name



What the sign-in button calls the provider\.



*Type:*
non-empty string



*Default:*

```nix
"SSO"
```



## services\.rakazo\.server\.oidc\.only



Allow no other sign-in: passwords are off, for sign-up and reset too\.
The server makes an account at a user’s first sign-in only while
signups are on, so this turns ` signups.enable ` on, and the provider
decides who gets an account\. Limit it there: with a provider anyone can
join, anyone can sign up\. ` false ` keeps passwords beside it, and leaves
signups off, so only users who have an account can link it\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo\.server\.publicUrl



The origin browsers reach Rakazo at, without a path: sign-in, cookies and
links are made for it, and the web server accepts its host name\. The web
server listens only on this host (a 127\.0\.0\.1 port, or the socket in
` webSocketPath `), so anything but the default needs a reverse proxy or
tunnel in front (see ` cloudflare `)\.



*Type:*
string



*Default:*

```nix
"http://127.0.0.1:${toString config.services.rakazo.server.webPort}"
```



*Example:*

```nix
"https://rakazo.example.com"
```



## services\.rakazo\.server\.secretsFile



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



## services\.rakazo\.server\.settings



More non-secret upstream variables, by upstream’s names\. The api and
worker services get all of them, and web gets the ones it already reads\.
Each value becomes an environment variable: ` true ` and ` false ` as they
are, a list joined with commas, and ` null ` is left out\. A variable a
service already sets is overridden there too, so ` RAKAZO_HOST ` reaches
web’s host allowlist and ` BETTER_AUTH_URL ` replaces api’s local default\.
They are written to the Nix store, so never put a key or password here\.



*Type:*
open submodule of attribute set of (boolean or signed integer or string or list of string)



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



## services\.rakazo\.server\.settings\.API_PORT



Port of the API (used by ` rakazo-check `)\. Always bound to 127\.0\.0\.1 only\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
3100
```



## services\.rakazo\.server\.settings\.AUTH_PASSWORD_ENABLED



Whether users may sign in with a password\. Unset leaves upstream’s
default in place, which ` signups.firstAccountSetup ` takes to be on\.



*Type:*
null or boolean



*Default:*

```nix
null
```



## services\.rakazo\.server\.settings\.RAKAZO_LOCAL_MAX_TOKENS



Maximum tokens per reply from the ` localModels `\. When ` localModels `
is set and this is unset, the module uses 4096\.



*Type:*
null or (positive integer, meaning >0)



*Default:*

```nix
null
```



## services\.rakazo\.server\.settings\.RAKAZO_LOCAL_VISION_MODELS



Model ids from ` localModels.models ` that accept images (needed for
screenshot tools)\.



*Type:*
null or (list of string)



*Default:*

```nix
null
```



*Example:*

```nix
[
  "qwen2.5-vl"
]
```



## services\.rakazo\.server\.signups\.enable



Whether anyone who reaches the web UI may sign up\. Off by default: make
the first account with ` rakazo first-account-link ` or
` rakazo bootstrap-owner `\. The server takes this from its environment on
every start; the UI cannot change it\. Accounts that exist keep signing in
when it is off\.



*Type:*
boolean



*Default:*
false; true with ` oidc.only `, where only the provider’s users can sign up



## services\.rakazo\.server\.signups\.allowlist



Emails or ` @domain `s allowed to sign up, taken from here on every start,
like ` signups.enable `\. A non-empty list makes users verify their email,
which needs SMTP, so leave it empty on a loopback-only install\. With
` oidc `, it refuses users whose provider does not say ` email_verified `\.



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



## services\.rakazo\.server\.signups\.firstAccountSetup



Let ` rakazo first-account-link ` print a one-time link (15 minutes) that
creates the first account\. It closes for good once any account exists\.



*Type:*
boolean



*Default:*
true with signups off, password sign-in on, and an https or loopback ` publicUrl `



## services\.rakazo\.server\.stateDir



Holds the app data (` appdata/ `: bot homes and files, owned by the
` rakazo ` user and only readable by it)\. Secrets come from ` secretsFile `;
the database is the PostgreSQL cluster in /var/lib/postgresql\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
"/var/lib/rakazo"
```



## services\.rakazo\.server\.units\.api\.credentials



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



## services\.rakazo\.server\.units\.worker\.credentials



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



## services\.rakazo\.server\.webPort



Port of the web UI, bound to 127\.0\.0\.1 only\. With ` webSocketPath ` set, nothing listens on it, but it still sets the default ` publicUrl `\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
5173
```



## services\.rakazo\.server\.webSocketPath



Serve the web UI on this unix socket instead of a TCP port\. systemd creates the
socket (` rakazo-web.socket `), owned by the web user and its group, mode 0660, and
the web unit listens on it, so nothing binds a web port\. ` cloudflare ` connects to
the socket\. The socket must be in its own directory, not directly in /run, and
shorter than 108 bytes (the kernel’s limit)\. The API stays on 127\.0\.0\.1, where the
web server reaches it\.



*Type:*
string



*Default:*

```nix
""
```



*Example:*

```nix
"/run/rakazo-web/web.sock"
```


