# rakazo-nix

Nix packaging for [Rakazo](https://github.com/elie222/rakazo), an AI-agent app whose bots each work on a Linux desktop of their own.

**Documentation:** [docs/](docs/README.md).

One flake, three jobs:

-   **Run a server.** `nixosModules.server` runs the API, worker, web UI and PostgreSQL as native systemd units, with hardened units, a database that has no owner password, snapshots before each migration, daily backups and a `rakazo-check` command. Bot computers run on Docker or Incus. A Cloudflare tunnel can publish it (`cloudflare`, `publicUrl`).
-   **Connect your own machine.** `nixosModules.desktop` gives bots read-only access to things on a user's machine (a Beeper bridge, published on your tailnet with `connectors.beeper.tailscale`), transcribes meetings there, and installs the desktop app and command-line client. [Connectors](docs/desktop/connectors.md) covers letting a server reach it; `connectors.privateHosts` on the server allows those hosts ([Connectors from a private network](docs/production/connectors.md)).
-   **Develop Rakazo.** `flakeModules.default` is a [devenv](https://devenv.sh/) environment for an upstream checkout, and the `workspace` template sets one up: `nix flake new --template github:Avunu/rakazo-nix#workspace rakazo-workspace` ([Workspace](docs/development/workspace.md)).

The server is built from Rakazo's pnpm lock at one pinned commit. A check fails when upstream's Compose file and this packaging drift apart, and everything the host runs lives in `/nix/store`.

## Quick start

```nix
# flake inputs
rakazo-nix.url = "github:Avunu/rakazo-nix/release";

# a host's configuration; the secrets file is any root-only file outside the store
imports = [ inputs.rakazo-nix.nixosModules.server ];
services.rakazo-nix = {
  enable = true;
  secretsFile = config.age.secrets.rakazo-env.path; # agenix, sops-nix or a file you manage
  publicUrl = "https://rakazo.example.com"; # the origin browsers use
};
```

The secrets file needs five secrets (`POSTGRES_APP_PASSWORD`, `BETTER_AUTH_SECRET`, `ENCRYPTION_KEY`, `SCREEN_PROXY_SECRET`, `SANDBOX_SUPERVISOR_TOKEN`), and `rakazo-secrets generate` writes them: [Getting started](docs/getting-started.md). Signups are closed. Rebuild, run `rakazo-check`, then make the owner with `sudo rakazo first-account-link` or `sudo rakazo bootstrap-owner <email>`. Units run as `rakazo`, `rakazo-web` and `rakazo-migrate`; PostgreSQL is 18.

## Where to read more

| I want to… | Read |
| --- | --- |
| try it | [Getting started](docs/getting-started.md) |
| run a production instance | [Server](docs/production/server.md), [Computers](docs/production/computers.md), [Connectors](docs/production/connectors.md) |
| use my own machine with it | [Desktop](docs/desktop/README.md), [Beeper](docs/desktop/beeper.md), [Meetings](docs/desktop/meetings.md), [Connectors](docs/desktop/connectors.md) |
| work on Rakazo | [Development](docs/development/README.md) |
| back up, upgrade or roll back | [Operations](docs/reference/operations.md) |
| look up an option or output | [Options](docs/reference/options.md), [Flake outputs](docs/reference/outputs.md) |
| understand what runs | [Architecture](docs/reference/architecture.md) |
| fix an error | [Troubleshooting](docs/reference/troubleshooting.md) |
| work on rakazo-nix itself | [Repository layout](docs/reference/layout.md), [STATUS.md](STATUS.md) |

## License

[MIT](LICENSE) covers this repository's packaging. `lib/manifest.nix` is derived from upstream Rakazo (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)), and the software this repository builds or fetches keeps its own licence. This project is not affiliated with or endorsed by the Rakazo project.
