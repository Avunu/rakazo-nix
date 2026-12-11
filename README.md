# rakazo-nix

Nix packaging for [Rakazo](https://github.com/elie222/rakazo), an AI-agent app whose bots each work on a Linux desktop of their own.

**Documentation:** [docs/](docs/README.md).

One flake, three jobs:

-   **Run a server.** `nixosModules.server` runs the API, worker, web UI and PostgreSQL as native systemd units, with secrets from agenix, daily backups and a `rakazo-check` command. Bot computers run on Docker or Incus.
-   **Connect your own machine.** `nixosModules.desktop` gives bots read-only access to things on a user's machine, and transcribes meetings there.
-   **Develop Rakazo.** `flakeModules.default` is a [devenv](https://devenv.sh/) environment for an upstream checkout.

The server is built from Rakazo's pnpm lock at one pinned commit. A check fails when upstream's Compose file and this packaging drift apart, and everything the host runs lives in `/nix/store`.

## Quick start

```nix
# flake inputs
rakazo-nix.url = "github:Avunu/rakazo-nix/release";

# a host's configuration, with agenix
imports = [ inputs.rakazo-nix.nixosModules.server ];
services.rakazo-nix = {
  enable = true;
  secretsFile = config.age.secrets.rakazo-env.path;
};
```

The secrets file comes first: [Getting started](docs/getting-started.md) writes it. Then rebuild, run `rakazo-check`, open <http://127.0.0.1:5173> and register. The first account owns the install.

## Where to read more

| I want to… | Read |
| --- | --- |
| try it | [Getting started](docs/getting-started.md) |
| run a production instance | [Server](docs/production/server.md), [Computers](docs/production/computers.md), [Connectors](docs/production/connectors.md) |
| use my own machine with it | [Desktop](docs/desktop/README.md) |
| work on Rakazo | [Development](docs/development/README.md) |
| back up, upgrade or roll back | [Operations](docs/reference/operations.md) |
| look up an option or output | [Options](docs/reference/options.md), [Flake outputs](docs/reference/outputs.md) |
| understand what runs | [Architecture](docs/reference/architecture.md) |
| fix an error | [Troubleshooting](docs/reference/troubleshooting.md) |
| work on rakazo-nix itself | [Repository layout](docs/reference/layout.md), [STATUS.md](STATUS.md) |

## License

[MIT](LICENSE) covers this repository's packaging. `lib/manifest.nix` is derived from upstream Rakazo (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)), and the software this repository builds or fetches keeps its own licence. This project is not affiliated with or endorsed by the Rakazo project.
