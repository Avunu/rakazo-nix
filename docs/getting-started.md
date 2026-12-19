---
title: Getting started
description: Add rakazo-nix to a NixOS host, write its secrets, start Rakazo and make the first account.
order: 2
tags: [quick-start, nixos, secrets, agenix]
updated: 2026-12-11
---

This page takes a NixOS host to a running Rakazo, reachable on that host only. It assumes an x86_64 machine, flakes enabled, and a system configuration in `/etc/nixos`.

## 1. Add the flake

**rakazo-nix owns the upstream pin** (its `rakazo` input and `image-lock.json`), so your configuration must not have a `rakazo` input or a `rakazo-nix.inputs.rakazo.follows` line. The `release` branch carries every release.

```nix
inputs = {
  rakazo-nix.url = "github:Avunu/rakazo-nix/release";
  rakazo-nix.inputs.nixpkgs.follows = "nixpkgs";
  agenix.url = "github:ryantm/agenix";
  agenix.inputs.nixpkgs.follows = "nixpkgs";
};
```

Skip the `agenix` lines, and its import below, if your configuration already imports agenix: a second copy fails with "`age.identityPaths` is already declared".

## 2. Write the secrets

Everything in a NixOS configuration ends up in `/nix/store`, which every user can read. So every secret comes from one env file outside the store that only root can read. This page uses [agenix](https://github.com/ryantm/agenix); sops-nix or a file you manage work the same way, because `secretsFile` is just a path. The module never generates a secret itself.

| Variable | What it is |
| --- | --- |
| `POSTGRES_APP_PASSWORD` | The password of `rakazo_app`, the app's own login. Row-level security applies to it. The module builds `DATABASE_URL` from it. The database owner has no password. |
| `BETTER_AUTH_SECRET`, `SCREEN_PROXY_SECRET`, `SANDBOX_SUPERVISOR_TOKEN` | Random keys for sign-in, the bot screen proxy and the supervisor. |
| `ENCRYPTION_KEY` | 64 hex characters. Encrypts the credentials Rakazo stores. |
| `OPENROUTER_API_KEY`, ... | Optional provider keys. |

> [!WARNING]
> Never lose `ENCRYPTION_KEY`. It encrypts the credentials Rakazo stores and, with content encryption on (upstream's default), chat messages, memory and uploaded files. A new key makes them unreadable. Keep a copy off this machine, such as in a password manager.

The decrypting key is the host's SSH key, `/etc/ssh/ssh_host_ed25519_key`. Add your own key as a second recipient, so you can edit the file and re-encrypt it after a reinstall. Create `/etc/nixos/secrets/secrets.nix`:

```nix
let
  host = "ssh-ed25519 AAAA..."; # cat /etc/ssh/ssh_host_ed25519_key.pub
  alice = "ssh-ed25519 AAAA..."; # cat ~/.ssh/id_ed25519.pub
in
{
  "rakazo.env.age".publicKeys = [ host alice ];
}
```

Then fill in the file and encrypt it. `rakazo-secrets generate` writes every missing secret and never changes a value that is already there:

```sh
cd /etc/nixos/secrets
nix run github:Avunu/rakazo-nix/release#rakazo-secrets -- generate ~/rakazo.env
EDITOR="cp $HOME/rakazo.env" nix run github:ryantm/agenix -- -e rakazo.env.age
shred -u ~/rakazo.env
```

Later, `nix run github:ryantm/agenix -- -e rakazo.env.age` opens the decrypted file in your editor and re-encrypts it on save.

## 3. Turn it on

```nix
imports = [
  inputs.agenix.nixosModules.default
  inputs.rakazo-nix.nixosModules.server
];

age.secrets.rakazo-env.file = ./secrets/rakazo.env.age;

services.rakazo.server = {
  enable = true;
  secretsFile = config.age.secrets.rakazo-env.path;
  dockerUsers = [ "alice" ]; # may run `docker` without sudo; the group is root-equivalent
};
```

Enabling the module with Docker computers (the default) replaces Podman's Docker stand-in with real Docker. Podman keeps working for distrobox.

Rebuild with `sudo nixos-rebuild switch`, then run:

```sh
rakazo-check
```

Signups are closed by default. Make the first account, which owns the whole install, from the host:

```sh
sudo rakazo first-account-link        # a link valid for 15 minutes
# or, without a browser (the password comes from stdin):
echo 'a password of 16 or more characters' | sudo rakazo bootstrap-owner alice@example.com
```

Then open <http://127.0.0.1:5173> and sign in. The link closes for good once an account exists. [Server](production/server.md) has the details, and `signups.enable` opens registration to everyone.

The first build takes a while: it compiles the server and fetches the bot computer image.

## 4. Give it a public address

To use Rakazo from another device, give the web UI an HTTPS address, such as `sudo tailscale serve --bg 5173`, then tell Rakazo that the address is its own:

```nix
services.rakazo.server.publicUrl = "https://<machine>.<tailnet>.ts.net";
```

`publicUrl` sets `WEB_ORIGIN`, `BETTER_AUTH_URL`, `API_URL` and the web server's accepted host. After that, **sign in only at that address**, on the host too: sign-ins from `http://127.0.0.1:5173` are refused with a 403. For a Cloudflare tunnel, use `services.rakazo.server.cloudflare` instead ([Server](production/server.md)).

## Next

- [Server options](reference/options-server.md) and [client options](reference/options-client.md), for ports, computer limits, backups, local model servers and the desktop connectors.
- [Operations](reference/operations.md), for backups, upgrades and rollback.
- [Server](production/server.md), for a production instance, with [Computers](production/computers.md) and [Connectors](production/connectors.md).
- [Desktop](desktop/README.md), to connect your own machine, and [Development](development/README.md), to work on Rakazo.
