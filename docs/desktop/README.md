---
title: Apps and connectors on your machine
description: Install the Rakazo desktop apps and connect your own machine to a server.
nav_title: Desktop
order: 10
tags: [desktop, connectors]
updated: 2026-12-24
---

`nixosModules.client` is for the machine you sit at. It works with or without the server
module on the same host, and starts no server.

```nix
{
  imports = [ inputs.rakazo-nix.nixosModules.client ];

  services.rakazo.client = {
    desktop.enable = true;
    cli.enable = true;
  };
}
```

| Option under `services.rakazo.client` | What it adds |
| --- | --- |
| `desktop.enable` | Upstream's desktop app, `rakazo-desktop` |
| `cli.enable` | Upstream's command-line client, `@rakazo/cli` |
| `connectors.beeper.enable` | The read-only Beeper bridge: [Beeper](beeper.md) |
| `connectors.beeper.tailscale.enable` | Publishes the bridge to your tailnet: [connectors](connectors.md) |
| `meetings.enable` | Local meeting recording and transcription: [Meetings](meetings.md) |

Both come from the release that `image-lock.json` names. The desktop app is x86_64-linux
only.

## Desktop app

The app is upstream's release AppImage, run in an FHS environment. A first
launch opens Rakazo Cloud, upstream's own service: switch the server, choose **Existing
instance** and give your server's HTTPS address. (The **This computer** choice is upstream's own Docker Compose install, which this module does
not manage.)

Auto-update is off, since the app cannot replace itself in the Nix store. It moves when
this flake's pin does.

## Command-line client

Create a key in Rakazo under **Settings → API keys**, then:

```sh
rakazo login
rakazo bots
```

The key is saved in `~/.config/rakazo/config.json`, readable only by you. On a host that
also has the server module enabled, the client is `rakazo-cli`, because the server's
account tools are `rakazo`.

## Updating the pins

`pins/desktop.json` holds the app's and the client's versions and hashes.
`rakazo-update` rewrites it through `update-hooks/desktop`, and a check fails when it
disagrees with `image-lock.json`. When the pin is a plain commit and not a release, the
apps stay at the last release.
