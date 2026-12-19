---
title: Beeper connector
description: Read-only access to your Beeper chats for bots, through a bridge on your machine.
nav_title: Beeper
order: 12
tags: [desktop, beeper]
updated: 2026-12-11
---


Lets bots find and read your Beeper chats (WhatsApp, Signal, Telegram, SMS and the rest) without
any way to send, edit, react, archive or delete. It has two locks:

- The bridge offers only read tools: `list_accounts`, `search_chats`, `get_chat`, `list_messages`,
  `search_messages` and `search_contacts`.
- Its Beeper token carries only Beeper's `read` scope, so Beeper itself refuses writes. The bridge
  checks this at every start and stops for good if the token can do more.

Tool results also tell the bot that message text was written by other people and is data, not
instructions. That helps against messages crafted to steer a bot, but it's no guarantee. The two
locks above are the real protection.

The connector is part of `nixosModules.client`, so import that module on the machine that runs
Beeper Desktop. It does not need the server on the same machine.

Setup (Beeper Desktop must be running on this machine, with Remote Access **off**):

1. Make a key for it: a random string in a root-only file outside the store, from agenix,
   sops-nix or by hand. Then turn the connector on and rebuild:
   ```nix
   imports = [ inputs.rakazo-nix.nixosModules.client ];
   services.rakazo.client.connectors.beeper = {
     enable = true;
     keyFile = "/run/secrets/beeper-bridge-key"; # root-only, outside the store
   };
   ```
2. Get a read-only token. This prints a link. Open it, approve in Beeper, and the token is saved
   root-only:
   ```sh
   sudo beeper-bridge-login /var/lib/rakazo/beeper-token
   sudo systemctl start beeper-bridge
   ```
3. Give it an HTTPS address on your tailnet: set
   `services.rakazo.client.connectors.beeper.tailscale.enable = true`. See
   [connectors](connectors.md).
4. In Rakazo, go to **Integrations** and add an MCP server with URL
   `https://<machine>.<tailnet>.ts.net:8443/mcp`. For the token, paste the bridge key from
   the key file (`sudo cat /run/secrets/beeper-bridge-key` above). That key only opens the bridge. It's not your
   Beeper token.

The bridge is only as available as Beeper Desktop. Started from a launcher, Beeper dies when a
rebuild restarts the desktop shell, and nothing brings it back. To keep it running, let the module
run it as a user service in your graphical session, restarted whenever it stops:

```nix
services.rakazo.client.connectors.beeper.desktop = {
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
