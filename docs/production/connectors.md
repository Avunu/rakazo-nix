---
title: Connectors from a private network
description: Let the server reach connectors on a user machine through Tailscale.
nav_title: Server connectors
order: 16
tags: [production, connectors]
updated: 2026-12-24
---

A connector is an MCP server that runs on a user's own machine, such as the Beeper bridge. The
production server has to reach it over the user's tailnet (or a LAN), and upstream refuses
every private address by default. This page covers the one option that opens exactly the hosts
you name, and the two patches this flake carries (`patches/`).

## Allow a connector host

On the user's machine, serve the connector over HTTPS on the tailnet (`tailscale serve`, see the
client module). On the server:

```nix
services.rakazo.server.connectors.privateHosts = [ "workstation.example.ts.net" ];
```

This sets `MCP_PRIVATE_HOSTS` for the API and the worker. `MCP_ALLOW_PRIVATE_ENDPOINT` stays
off. The server must resolve the name (MagicDNS, or a hosts entry) and reach the address, which
means `tailscaled` in the same network namespace as the API and worker.

What a listed name gets, and what it does not:

| Case | Result |
| --- | --- |
| Answers in RFC 1918, 100.64.0.0/10, fc00::/7, over HTTPS | allowed |
| Answers all public, over HTTPS | allowed, as for any name |
| A mix of private and public answers | refused |
| Loopback, link-local (169.254/16, fe80::/10), cloud metadata, multicast | refused |
| `::ffff:10.0.0.1`, NAT64 forms, `0.0.0.0` | refused |
| `http://` | refused |
| A redirect | followed only where upstream follows one (the same origin, or to and from its `www.` name), and checked against the list again; anywhere else is refused |
| The name's answer changes after the first check | checked again on every connection |
| `a.workstation.example.ts.net`, a trailing dot, another case or port | the name is compared as the URL parser spells it: case and IDN are folded, subdomains and trailing-dot spellings are not the listed name |
| IP literals, wildcards, `host:port`, URLs in the list | refused at evaluation (and by the server at startup) |
| API and GraphQL connectors, model endpoints, secret requests, voice | unchanged: they do not read the list |

The list reaches saving and probing an MCP server, the `add_mcp_server` tool, runs, routine
events, OAuth discovery and token requests, and MCP tool installs.

Know before you list a host:

- Every user of the instance can reach every port and path on a listed host, with the API's
  network position. List only hosts that expect that, and use tailnet ACLs for the rest.
- An OAuth document served by any MCP server can name a listed host as its token endpoint, so a
  token request can be sent there.
- With `HTTP(S)_PROXY` set, add the listed hosts to `NO_PROXY`: otherwise the proxy is asked to
  connect to the checked private address.
- Bot computers (Docker or Incus) are separate: keep them off the tailnet with the network rules
  in `computers.md`. Nothing here gives a bot a route.

## The carried patches

Both apply to upstream release v0.42.0 with `-p1`, change no dependency, and carry their
tests. `checks.patches-vitest` runs upstream's own tests for `packages/adapters`, `apps/api` and
`apps/worker` before and after, `patches-mcp-vm` runs the first against the real server on a
tailnet-range address, and `patches-incus-vm` runs the second against a real Incus.

### 0001: `MCP_PRIVATE_HOSTS`

Upstream description (also the patch header):

> Self-hosted instances often need one or two MCP servers on a private network. The only way
> today is `MCP_ALLOW_PRIVATE_ENDPOINT`, which opens every private and loopback address to every
> member, for MCP, API and GraphQL connectors, secret requests and model endpoints alike.
> `MCP_PRIVATE_HOSTS` is a comma-separated list of exact DNS names. With the flag off, an MCP URL
> whose hostname is listed may resolve to private, CGNAT or unique-local addresses over HTTPS.
> Loopback, link-local and metadata addresses and mixed answers stay refused, a followed redirect
> is checked against the list again, and the answer is checked again at connect time. It applies to MCP only.

Touches `remote-mcp.ts` (policy and parser), `mcp-transport.ts`, `mcp-connector.ts`,
`mcp/oauth/` and `mcp/sessions/`, `events/event-client.ts`, `mcp-server-tool.ts`, `installed-connectors.ts`
(MCP installs only), the run runtime and the API's environment, router and two call sites.
Unset, `mcpPrivateHosts` is `undefined` and every policy object is as before.

### 0002: `INCUS_SANDBOX_HOME_MOUNT`

> An Incus computer saves its home by copying regular files out over exec: symbolic links, empty
> folders and permissions are lost, `.venv` and `node_modules` are left out, and one file over
> the transfer limit makes every save fail. With `INCUS_SANDBOX_HOME_MOUNT=true` the provider
> bind-mounts the server's copy of the home at `/home/rakazo`, as the Docker provider does, and
> reports it as mounted (`hasMountedHome`, `persistentHome`, as the Kubernetes provider does), so
> nothing is imported or exported.

Requirements, all checked by `patches-incus-vm`:

- Incus sees `DATA_DIR/homes` at the same path as the API and worker, and they run as uid and
  gid 1000 (`users.users.rakazo.uid`), the computer image's user.
- A restricted project sets `restricted.devices.disk=allow`,
  `restricted.devices.disk.paths=<DATA_DIR>/homes`, `restricted.idmap.uid=1000` and
  `restricted.idmap.gid=1000`; root's `/etc/subuid` and `/etc/subgid` contain `1000:1`.
  The patch maps the id with `raw.idmap: both 1000 1000`: Incus rejects the disk device's
  `shift` when the project restricts source paths, and rejects a source outside the allowed
  folder whatever the provider sends.
- Workspace save limits no longer bound a mounted home: put a quota on the dataset under
  `DATA_DIR`. Mount that filesystem `nosuid,nodev`.
- It is meant for the local filesystem home store. With an object-backed store the server still
  copies, as for a mounted Kubernetes home.
- Flag off, instances are created as before. The one difference is a read: whether an instance
  mounts its home is asked of the instance, so turning the flag off while computers run never
  exports over a live mount.
- The provider's `serverHomeMount` capability becomes `optional` (as Kubernetes), and upstream's
  pinned-capability test says so.
