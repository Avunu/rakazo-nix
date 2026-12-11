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



Daily local backups of the database and app data\.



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



## services\.rakazo-nix\.connectors\.beeper\.tokenFile



Beeper token with only the ` read ` scope, written by
` sudo beeper-bridge-login <this path> `\. The bridge refuses to start
with any other scope, and waits (doesn’t start) until the file exists\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*
` beeper-token ` in the server’s ` stateDir `, or in /var/lib/rakazo without the server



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



## services\.rakazo-nix\.secretsFile



The env file every secret comes from, decrypted at boot by agenix
(or sops-nix): POSTGRES_PASSWORD, POSTGRES_APP_PASSWORD, DATABASE_URL,
DATABASE_MIGRATION_URL, BETTER_AUTH_SECRET, ENCRYPTION_KEY (64 hex),
SCREEN_PROXY_SECRET, SANDBOX_SUPERVISOR_TOKEN, plus any provider key
such as OPENROUTER_API_KEY\. Write it once with
` rakazo-secrets generate <file> `, then encrypt it\. It must be
root-owned and not readable by group or others\.

The module never generates or derives anything\. Each service reads only
the names upstream gives it, and the database owner’s logins only in the
steps that need them\. ` rakazo-secrets validate ` checks the file before
any service starts\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Example:*

```nix
config.age.secrets.rakazo-env.path
```



## services\.rakazo-nix\.signups\.enable



Whether new users may sign up\. The first user to register becomes
the deployment owner\. Rakazo reads this only on the API’s very first
start and stores it; changing it later has no effect (use the admin
settings in the UI instead)\.



*Type:*
boolean



*Default:*

```nix
true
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


