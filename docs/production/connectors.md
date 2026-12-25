---
title: Connectors from a private network
description: Let the server reach connectors on a user machine through Tailscale.
nav_title: Server connectors
order: 16
tags: [production, connectors]
updated: 2026-12-25
---

A connector is an MCP server that runs on a user's own machine, such as the Beeper bridge. The
production server has to reach it over the user's tailnet (or a LAN), and upstream refuses
every private address by default. This page covers the one option that opens exactly the hosts
you name, and the patch this flake carries for it (`patches/`).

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

## The carried patch: `MCP_PRIVATE_HOSTS`

It applies to the pinned release with `-p1`, changes no dependency, and carries its tests.
`checks.patches-vitest` runs upstream's own tests for `packages/adapters`, `packages/db`, `apps/api` and
`apps/worker` before and after, and `patches-mcp-vm` runs the server on a tailnet-range address.
It stays a patch because the address check has no place to plug into; what does is in
[the harness](../reference/architecture.md#the-harness).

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
