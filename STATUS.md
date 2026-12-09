# Status: finishing the proof of concept

Origin: Gideon Abror's `<owner>/rakazo-nixos` (history kept; 47 commits as cloned, shallow).
Local project only, no remote yet. Plan: publish as `Avunu/rakazo-nix` once approved.

## Done in this branch (`avunu/finish-poc`)

- Closes issue #1 item 1: `services.rakazo.hostTcpMitigation` (default on). A oneshot unit
  `rakazo-tcp-mitigation` loads an nft table that drops non-loopback inbound TCP with IP options,
  and `net.mptcp.enabled = 0`. Loaded for real in an unprivileged netns; eval test added.
- Closes issue #1 item 2 (partly): pin moved from `5636383` (2026-11-01 00:52Z) to `a0fb9c1`,
  the merge commit of upstream #3027 (RLS bypass now needs a key) which also contains #3025.
  `compose-drift`, `compose-drift-detects` and `eval` pass.
- `compose-drift` now understands the short list form of `depends_on` (needed by newer upstream
  Compose files; it crashed before).

## Not done / needs a human

1. Upstream HEAD (`8dcadaa`, about 3600 commits ahead) fails drift. `modules/manifest.nix` needs:
   new `tailscale`, `tailscale-ingress` and `updater` services (ignore with a reason, or wire up),
   worker `--max-semi-space-size=64`, `EMAIL_COPY_DIR`, `RAKAZO_LOOPBACK_HOST`, `WEB_ORIGIN`,
   `RAKAZO_WORKER_MEMORY_LIMIT`, new web passthroughs (`RAKAZO_ALLOWED_HOSTS`, `RAKAZO_THEME`),
   new `data-init` command, `control` network and extra volumes. Do this in a maintenance window.
2. Real-host steps need sudo on the machine: backup, `nixos-rebuild switch`, `rakazo-check`.
   Not run: these change a live system.
3. Kernel upgrade item (supersedes the mitigation) depends on nixpkgs.
4. Issue #1 item 3: pin the Whisper model revision in `meeting-transcribe` (still unpinned).
5. Ownership/hosting questions: see `a local note`.
