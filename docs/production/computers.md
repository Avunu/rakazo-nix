---
title: Bot computers on Incus
description: Run each bot computer as a NixOS system in an unprivileged Incus container.
nav_title: Computers
order: 15
tags: [production, incus]
updated: 2026-12-25
---

`services.rakazo.server.computers.provider = "incus"` runs each bot's computer as an unprivileged
[Incus](https://linuxcontainers.org/incus/) container on the same host. The computer is a NixOS
system that this flake builds, with the desktop Rakazo drives and Nix for development. Nothing needs Docker or the supervisor. This page covers what the
module sets up, what the host must provide, and what it does not protect against.

```nix
{
  services.rakazo.server = {
    enable = true;
    computers.provider = "incus";
    # Optional, with their defaults:
    # computers.incus.settings."limits.containers" = 8;
    # computers.incus.bridge.address = "10.77.0.1/24";
    computer.memory = "6g"; # per computer; the default is too little for a dev shell
  };
}
```

## What the module sets up

| Piece | What |
| --- | --- |
| Incus | `virtualisation.incus` with a `dir` storage pool (or ZFS, [below](#in-a-user-namespace-with-zfs)) and the bridge `rakazo0` (IPv4 NAT, `ipv6.address = none`), listening on `127.0.0.1:8443` |
| Project | `rakazo`, restricted, with its own default profile, `limits.containers`, and no image server allowed |
| Computer image | imported from the host's Nix store before the API and worker start, under an alias that names its content (`nixos-<hash>`); the setup deletes the earlier ones it imported |
| Network ACL | `rakazo-computers` on every computer's NIC: egress to private, link-local, multicast, cloud-metadata and tailnet ranges is rejected (v4 and v6); ingress only on the screen port from the bridge's own address |
| Certificate | made on first start in `/var/lib/rakazo-incus`, trusted by Incus as restricted to the project; it cannot touch other projects, networks, ACLs or the project's own restrictions |
| API and worker | `INCUS_SANDBOX_*` in `settings`; certificate, key and the server's certificate in `units.{api,worker}.credentials`; `rakazo-incus-setup.service` runs before both |
| Firewall | UDP 53 and 67 and TCP 53 open on the bridge only: without DHCP a computer gets no address. Incus runs the DHCP client for the computer from the host, so the image's user (uid 1000, `no-new-privs`) does not need network privileges |
| Home mount | `INCUS_SANDBOX_HOME_MOUNT=true`, the `rakazo` user is uid 1000, root's subuid and subgid ranges gain `1000:1`, and the project allows a disk device only for `<stateDir>/appdata/homes` |

`computer.memory`, `computer.cpus` and `computer.pidsLimit` become the Incus limits.
`computer.memory = null` and `computer.pidsLimit = null` are refused: upstream's provider
would fall back to its own defaults.

### The home mount

Docker computers work on the server's own copy of a bot's home. Upstream's Incus provider
copies files in and out over exec instead, which loses symbolic links, empty folders and
permissions, leaves out `.venv` and `node_modules`, and fails every save when one file is over
64 MiB. With `computers.incus.homeMount = true` (the default), the [harness](../reference/architecture.md#the-harness) mounts
`<stateDir>/appdata/homes/<key>` at `/home/rakazo` instead, as Docker does, so nothing is
copied. This needs:

- The `rakazo` user to be uid and group 1000, the computer image's user. The module sets it;
  another module that sets a different uid is a conflict.
- Incus to see that path where the API does, which holds when Incus runs on the same host.
- Putting `<stateDir>/appdata/homes` on a filesystem with a quota, mounted `nosuid,nodev`.
  Workspace size limits no longer bound a mounted home, so the quota is the only limit on disk.
  Not JuiceFS.

Incus refuses the disk device's `shift` option in a project that restricts disk paths, so the
harness maps host uid and gid 1000 to the instance's 1000 with `raw.idmap` instead.

## The computer

`pkgs/computer` is a NixOS system made of two things:

- Avunu's development machine, from [nixos-common](https://github.com/Avunu/nixos-common):
  Determinate Nix, the public caches of odoo-nix, frappe-nix, nix-devops, rakazo-nix, wordpress-nix and
  devenv, direnv with nix-direnv, devenv, git, gh, Node, Python, and nix-ld with the libraries
  that downloaded toolchains and browsers need.
- What Rakazo needs: its scripts, from the same pinned source as the server, so the two always
  match; an X server with fluxbox, x11vnc and noVNC; and Chromium. Rakazo names paths of its own
  Debian image, such as `/usr/local/bin`, and those are links.

systemd is its init. The bot is uid 1000, with no sudo and no way to become root. Nix works
through its daemon, which does not trust the bot: a cache that only a project's `nixConfig` names is
not used, so add it with `computers.incus.modules`:

```nix
{
  services.rakazo.server.computers.incus.modules = [
    ({ pkgs, ... }: {
      environment.systemPackages = [ pkgs.go ];
      nix.settings.extra-substituters = [ "https://cache.example.com" ];
      nix.settings.extra-trusted-public-keys = [ "cache.example.com-1:..." ];
    })
  ];
}
```

These apply to every bot, since Rakazo uses one image for all, and the host then builds the image
itself. The machine that builds it should trust Determinate's cache, `https://install.determinate.systems`,
or it compiles Determinate Nix, which cache.nixos.org does not have. This repository's `flake.nix` and the
workspace template name it, with its key, for whoever builds from them. For NixOS' own Nix in the
computers instead, add `nixosCommon.nix.determinate.enable = false;` to these modules. A bot can also run a tool on its own, with `nix shell nixpkgs#go`.

**Updates** come with the server. A newer rakazo-nix brings a newer computer, and the next
computer that starts uses it. There is nothing to update inside one, because a computer is
deleted when it sleeps.

**Know the limits:**

- `/nix` goes with the computer when it sleeps, and only the home stays. The next computer
  downloads a project's shell again. Links from the home into the old store (`result`, `.direnv`)
  dangle until the shell is opened again; nix-direnv notices and renews its own. Do not
  `nix profile install`: the profile would be such a link.
- `sandbox = false`, because Rakazo starts computers with `security.nesting = false`. A build that
  no cache holds therefore sees the network. A package whose tests expect no network can fail here
  and build elsewhere, so keep what a project's shell needs in a cache.
- A shell command that a bot runs is not interactive, so direnv's hook does nothing: use
  `nix develop -c <command>` or `direnv exec . <command>`.
- NixOS VM tests cannot run in a computer: it has no KVM.

Opening the dev shell of an Odoo addons repository (edi-addons) for the first time downloaded
2.9 GB, left 12 GB in `/nix`, and used up to 2.9 GB of memory besides the page cache.

**Another image.** `computers.incus.image` names one in an https registry, which Incus pulls for
the first computer. It must be from the same Rakazo release as the server, as upstream's is by the
digest in `image-lock.json`.

## Host requirements

On a plain NixOS host the module covers them (NixOS's Incus module loads the kernel modules and
sets Incus's sysctls). In a container, such as an app container on a cluster, they must come from
the host that runs the container. A container cannot load modules or write most sysctls.

| Requirement | Why |
| --- | --- |
| Kernel modules `fuse`, `veth`, `bridge`, `nft_masq`, `nft_chain_nat`, plus `nf_nat`, `nf_conntrack` and the `nft_*` modules the firewall uses | Instances' lxcfs, their network devices, the bridge and NAT. A container's `modprobe` fails |
| `br_netfilter` not loaded, or `net.bridge.bridge-nf-call-iptables = 0` | With it on, the host's firewall sees a computer's DHCP request as invalid and drops it. The module sets this on a host; in a container it is the host's setting |
| `net.ipv4.ip_forward = 1` | Computers reach the internet through the bridge's NAT |
| Incus's own sysctls (`fs.inotify.max_user_instances`, `fs.aio-max-nr`, `kernel.keys.maxkeys` and the rest of [Incus's list](https://linuxcontainers.org/incus/docs/main/reference/server_settings/)) | Many instances; NixOS's Incus module sets them on a host |
| `/dev/fuse` in the container, allowed (`rwm`) and bound | lxcfs. Without it instances do not start |
| `CAP_BPF` in the container's bounding set | Incus applies each instance's device limits with a cgroup BPF program. systemd-nspawn's seccomp filter blocks `bpf()` without it |
| A proc and a sysfs that the container's root mounts unmasked, before `incus.service` | The kernel only allows a user namespace to mount proc and sysfs where a fully visible pair exists, and nspawn masks `/proc` and mounts `/sys` read-only. `boot.isContainer` makes this module add `incus-nesting-mounts.service` |
| `nftables` as the firewall (`networking.nftables.enable`) | Incus's ACLs and its NixOS module need it. The module defaults it on |
| Root's subuid and subgid ranges: NixOS's Incus module's `1000000:1000000000`, and `1000:1` from this module | Instances' isolated id maps, and the home mount |
| A local filesystem for `/var/lib/incus` with space for the image (several GB) and each computer's root disk | The `dir` pool has no quota per computer |

In a container without a user namespace of its own, never pass `/dev/zfs` in: it exposes the
node's whole storage pool. Use the `dir` pool on a path of the container's own, and know that the
container's root is in effect the host's.

Not available on this setup: the protected sign-in browser and compute GPUs. AppArmor does not
confine instances inside a container, so the boundary for what a bot's code does is the
unprivileged instance and the kernel.

## In a user namespace, with ZFS

Root in a container without a user namespace is the host's root with some things hidden from it.
To run bots for people you do not trust with the host, give the container a user namespace of its
own (systemd-nspawn's `--private-users`), and tell the module:

```nix
{
  services.rakazo.server.computers.incus = {
    userNamespace.enable = true;
    storage = {
      driver = "zfs";
      dataset = "tank/rakazo"; # exists, delegated to the namespace, with a quota
      computerDiskSize = "20GiB";
    };
  };
}
```

A ZFS dataset can be delegated to a user namespace (`zfs zone`, OpenZFS 2.2 and later), so Incus
can drive ZFS there and reach no other dataset. A computer is then a clone of the image, made in
an instant, with a disk limit of its own. The module puts Incus's own state (`/var/lib/incus`) on
the same dataset, because its database and its pool are no use without each other. Nothing on it
needs a backup or has to move with the server: a computer lasts until it sleeps, its home is in
the server's state directory, and an empty dataset is filled again. At each boot the module
deletes the computers it finds, which are from before it.

What the host does for such a container, besides the kernel modules, sysctls and `/dev/fuse` above:

| What | Why |
| --- | --- |
| `--private-users=<first id>:1048576`, `--private-users-ownership=map`, and `:idmap` on each bind mount | The namespace, with enough ids for the computers' own (`userNamespace.idCount`), and files on disk that keep their owners |
| An unmasked proc and sysfs mounted somewhere in the container | A nested namespace may mount either only where one is fully visible, and here the container's root may not make them. `incus-nesting-mounts.service` waits for them |
| Every file named in `/sys/kernel/cgroup/delegate` owned by the container's root, in its top cgroup | systemd-nspawn hands over only some. LXC takes a cgroup without all of them for one it may not use, and then **sets no memory or process limit on any computer**. The same service waits for this |
| `/dev/zfs` bound and allowed (`rw`), `/sys/module/zfs` bound read-only | The ZFS tools |
| The dataset with `zoned=on`, and `zfs zone <the container's user namespace> <dataset>` after each start, a reboot of the container included | The delegation. `rakazo-incus-storage.service` waits for it |
| The Nix daemon's socket hidden (`--inaccessible=`) | The container's root could otherwise fill the host's store |

`CAP_BPF` is not needed. `tests/support/container-delegate.py` is a host's half of the third to the
fifth row, as the test runs it.

lxcfs cannot start in such a container as upstream ships it, so the module runs it with a two-word
patch (`MS_REC` on two bind mounts).

What this does not contain: the kernel is shared, and root in the container may give it ZFS send
streams of its own making to receive, nftables rules and mounts. A computer sees `/dev/zfs`,
because Incus binds it into every one; ZFS shows a computer's namespace no dataset and no pool.

## What is and is not blocked

The ACL sits on each computer's NIC, so it also keeps computers off each other and off the
bridge. It blocks: `0.0.0.0/8`, `10/8`, `100.64/10` (the CGNAT range, so the tailnet),
`127/8`, `169.254/16` (cloud metadata), `172.16/12`, `192.0.0/24`, `192.168/16`,
`198.18/15` and `224/3`, and for IPv6 `::1`, `fc00::/7` (which holds the tailnet's
`fd7a:115c:a1e0::/48`), `fe80::/10` and multicast. Add ranges with
`computers.incus.network.extraBlockedRanges`.

Know what it does not cover:

- **The host's other addresses.** A computer that connects to the host's public address does not
  match any ACL rule. Only the host's firewall stands in the way, so do not open ports to the
  bridge, and do not add the bridge to `networking.firewall.trustedInterfaces`.
- **Public destinations.** Everything else is allowed, including the services you run on public
  addresses.
- With tailscaled in the same network namespace as Incus, the tailnet's addresses are
  `100.64.0.0/10`, which the ACL rejects for computers. Only the API and worker, which are not
  computers, reach a tailnet host (see [connectors](connectors.md)).

## Sleeping and waking

A computer is an ephemeral instance: stopping it (the API's stop, or the worker's idle sleep)
deletes it, and the next start makes a new one. With the home mount the home is the server's
copy and stays: a venv, symbolic links, empty folders, modes and big files are there for the
next computer. `tests/incus-computers.nix` shows that with a 100 MiB file and a venv.

## Tests

| Check | What it proves |
| --- | --- |
| `incus-eval` | The module's values: environment, credentials, ACL ranges, project restrictions, uid and subuid, firewall ports, `boot.isContainer`, and the refusals |
| `incus-computers` | A VM with the whole stack and the module's Incus: a person signs up and starts a bot's computer through the API; upstream's provider code runs a command in it with the restricted certificate; the screen port answers; a venv, a symlink, an empty folder and a 100 MiB file survive sleep and wake; the computer cannot reach private, tailnet, link-local or host addresses (and can with the ACL removed). A computer's older images are dropped, an operator's own kept |
| `computer-boot` | The computer's image alone, in an Incus with the settings Rakazo gives an instance: nothing fails to start, the desktop and browser answer, and a bot, as uid 1000, uses Nix (a binary cache, a build, PostgreSQL) and runs a program that was not built for NixOS |
| `incus-nspawn` | The same scenario with the stack and its Incus inside a systemd-nspawn container configured as above |
| `incus-userns` | The same scenario again, in a container with a user namespace and a delegated dataset, as [above](#in-a-user-namespace-with-zfs). Then: a computer is a clone with a disk limit; the container's root tries for other datasets (mounted ones and a replica nobody has mounted), the pool, its own quota, the kernel's settings, the host's store and Nix daemon, and a computer's root does the same, and nothing of the host's has changed; the quota holds; computers from before a restart, a reboot or a kill are swept, and one that goes in the middle of a DNS query does not hold up the restart; and an empty dataset, as on a machine the server never ran on, is filled again |

They need no network. The scenarios with upstream's published image, fetched by the digest in
`image-lock.json`:

```sh
nix build .#checks.x86_64-linux.incus-computers.upstream --max-jobs 2
nix build .#checks.x86_64-linux.incus-nspawn.upstream --max-jobs 2
```
