---
title: Connectors
description: Let a Rakazo server reach MCP servers on your own machine.
nav_title: Connectors
order: 11
tags: [desktop, connectors]
updated: 2026-12-11
---

A connector is an MCP server on your own machine that bots call. Beeper is the only one so
far. It listens on 127.0.0.1 and wants a key on every request. `tailscale serve` gives it
an HTTPS address that only your tailnet can reach, `https://<machine>.<tailnet>.ts.net`,
and the Rakazo server is told to accept that one name although it resolves to a private
address.

## 1. The tailnet

In the Tailscale admin console, under **DNS**, turn on **MagicDNS** and **HTTPS
certificates**. A certificate puts the machine's name in public certificate transparency
logs, so rename the machine first if its name says too much.

## 2. Your machine

```nix
{ config, ... }:
{
  imports = [ inputs.rakazo-nix.nixosModules.desktop ];

  age.secrets.beeper-bridge-key.file = ./secrets/beeper-bridge-key.age;
  services.rakazo-nix.connectors.beeper = {
    enable = true;
    keyFile = config.age.secrets.beeper-bridge-key.path;
    tailscale.enable = true;
    # tailscale.port = 8443;
  };
}
```

```sh
sudo tailscale up                                        # once
sudo beeper-bridge-login /var/lib/rakazo/beeper-token    # once
sudo systemctl start beeper-bridge
tailscale serve status                                   # shows the address
```

`rakazo-tailscale-beeper.service` runs `tailscale serve` once the machine is logged in,
and takes the address down again when you turn the option off. If HTTPS certificates are
off, its journal says so; turn them on and it gets there by itself. No firewall port is opened: the bridge
stays on loopback, and `tailscaled` answers on the tailnet address.

## 3. Tailnet grants

A new tailnet lets every device reach every other. To limit a connector to the Rakazo
server, tag the server's node `tag:rakazo` and replace the allow-all rule in the policy
file with grants for what you want. For example, with `alice@example.com` owning the
machine:

```json
{
  "tagOwners": { "tag:rakazo": ["autogroup:admin"] },
  "grants": [
    { "src": ["tag:rakazo"], "dst": ["alice@example.com"], "ip": ["tcp:8443"] },
    { "src": ["autogroup:member"], "dst": ["autogroup:self"], "ip": ["*"] }
  ]
}
```

The second grant keeps your own devices reaching each other. Removing the allow-all rule
affects the whole tailnet, so add grants for whatever else relied on it. Nothing here
grants `tag:rakazo` anything but that port.

## 4. The server

The server needs three things. See also [production connectors](../production/connectors.md).

- `tailscaled` on the server's network, logged in with `tag:rakazo`, with MagicDNS
  resolving `*.ts.net` there.
- The machine's full name, and only that, in the list of private hosts MCP may use. This
  flake carries an upstream patch that reads it from `MCP_PRIVATE_HOSTS` (comma-separated
  exact names, lowercase, no port or wildcard) on the API and worker:

  ```nix
  services.rakazo-nix.units = {
    api.environment.MCP_PRIVATE_HOSTS = "workstation.example.ts.net";
    worker.environment.MCP_PRIVATE_HOSTS = "workstation.example.ts.net";
  };
  ```

- `MCP_ALLOW_PRIVATE_ENDPOINT` left unset. It would open every private and loopback
  address to every member.

Every member of the instance can then reach every port and path on that name that the
grants allow, which is why they allow one port. Bot computers must not reach the tailnet
at all.

## 5. Add it in Rakazo

Under **Integrations**, add an MCP server with the URL
`https://workstation.example.ts.net:8443/mcp` and, as its token, the bridge key
(the contents of its `keyFile`). That key opens only the bridge; it is not your
Beeper token.
