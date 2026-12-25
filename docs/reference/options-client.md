---
title: Client options
description: Every services.rakazo.client option of the client module, with its type, default and meaning.
order: 2
tags: [reference, options, nixos]
---

Generated from the module declarations by `nix run .#options-doc`; do not edit by hand.
The module is `nixosModules.client`.

## services\.rakazo\.client\.cli\.enable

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



## services\.rakazo\.client\.cli\.package



The command-line client to install\.



*Type:*
package



*Default:*
the version pinned in ` pins/desktop.json `



## services\.rakazo\.client\.connectors\.beeper\.enable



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



## services\.rakazo\.client\.connectors\.beeper\.desktop\.enable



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



## services\.rakazo\.client\.connectors\.beeper\.desktop\.package



The beeper package to use\.



*Type:*
package



*Default:*

```nix
pkgs.beeper
```



## services\.rakazo\.client\.connectors\.beeper\.desktop\.user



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



## services\.rakazo\.client\.connectors\.beeper\.keyFile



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



## services\.rakazo\.client\.connectors\.beeper\.settings



The bridge’s environment: each key is a variable the bridge reads\. Defaults:
BRIDGE_PORT 23380 and BEEPER_BASE_URL http://127\.0\.0\.1:23373\. BRIDGE_HOST is
always 127\.0\.0\.1, so setting it to anything else is an evaluation error\.



*Type:*
open submodule of attribute set of (boolean or signed integer or string or list of string)



*Default:*

```nix
{ }
```



## services\.rakazo\.client\.connectors\.beeper\.settings\.BEEPER_BASE_URL



Beeper Desktop API on this machine\. Beeper Desktop must be running\.



*Type:*
string



*Default:*

```nix
"http://127.0.0.1:23373"
```



## services\.rakazo\.client\.connectors\.beeper\.settings\.BRIDGE_PORT



Port on 127\.0\.0\.1 the bridge listens on\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
23380
```



## services\.rakazo\.client\.connectors\.beeper\.tailscale\.enable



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



## services\.rakazo\.client\.connectors\.beeper\.tailscale\.port



HTTPS port on the machine’s tailnet address\.



*Type:*
16 bit unsigned integer; between 0 and 65535 (both inclusive)



*Default:*

```nix
8443
```



## services\.rakazo\.client\.connectors\.beeper\.tokenFile



Beeper token with only the ` read ` scope, written by
` sudo beeper-bridge-login <this path> `\. The bridge refuses to start
with any other scope, and waits (doesn’t start) until the file exists\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*
` beeper-token ` in the server’s ` stateDir `, or in /var/lib/rakazo without the server



## services\.rakazo\.client\.desktop\.enable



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



## services\.rakazo\.client\.desktop\.package



The desktop app to install\.



*Type:*
package



*Default:*
the release pinned in ` pins/desktop.json `



## services\.rakazo\.client\.meetings\.enable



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



## services\.rakazo\.client\.meetings\.baseDir



Holds inbox/, audio/, transcripts/ and failed/\.



*Type:*
absolute path (as a string, so the file is not copied into the Nix store)



*Default:*

```nix
"${home}/Meetings"
```



## services\.rakazo\.client\.meetings\.hfTokenFile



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



## services\.rakazo\.client\.meetings\.language



Spoken language; null detects it per recording\.



*Type:*
null or string



*Default:*

```nix
"en"
```



## services\.rakazo\.client\.meetings\.model



Whisper model\. On a laptop CPU, ` small ` runs near real time;
` medium ` is more accurate and several times slower\.



*Type:*
one of “tiny”, “tiny\.en”, “base”, “base\.en”, “small”, “small\.en”, “medium”, “medium\.en”, “large-v2”, “large-v3”



*Default:*

```nix
"small"
```



## services\.rakazo\.client\.meetings\.recorder\.enable



Install ` meeting-record `, which toggles a recording of the default mic
and speakers into the inbox\. Needs PipeWire; bind it to a key, or call
it from a bar button (` meeting-record-status ` gives the state to show)\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo\.client\.meetings\.recorder\.notify\.enable



Run ` meeting-notify ` in the user’s desktop session: a notification
when a transcript is ready (click to open it), and when a recording
can’t be transcribed (with a Try again button)\.



*Type:*
boolean



*Default:*

```nix
true
```



## services\.rakazo\.client\.meetings\.user



Owns the meetings folder; transcription runs as this user\.



*Type:*
string



*Example:*

```nix
"alice"
```



## services\.rakazo\.client\.meetings\.whisperx



Provides bin/whisperx\.



*Type:*
package



*Default:*

```nix
pkgs.whisperx
```


