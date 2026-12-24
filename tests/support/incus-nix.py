# ruff: noqa: F821 - runs after incus-scenario.py, with its names
# Nix in a bot's computer, on the image pkgs/computer-image.nix makes. The test script defines
# NIX_CACHE (a binary cache holding PostgreSQL) and POSTGRES (its store path).
with subtest("a bot uses Nix: substitutes, builds, and runs PostgreSQL"):
    status = rpc("computer/boot", {"botId": bot_id})
    assert status["state"] == "running", status
    [third] = instances()
    # No internet here, so the cache is in the bot's home.
    sh(f"cp -r --no-preserve=mode {NIX_CACHE} {home}/cache")
    sh(f"chown -R 1000:1000 {home}/cache")

    ran = bot_sh(
        third["name"],
        owner,
        f"""set -e
nix --version
direnv version
devenv version
test "$(stat -c %u:%g /nix /nix/store /nix/var/nix/db | sort -u)" = 1000:1000
nix config show | grep -x 'sandbox = false'
# Every path of the image is in its database, and as it was registered.
nix-store --verify --check-contents
nix path-info -r /nix/var/nix/profiles/default >/dev/null

# One cache, unsigned: the public ones cannot be reached.
export NIX_CONFIG="substituters = file://$HOME/cache
require-sigs = false"
test ! -e {POSTGRES}
nix build --no-link {POSTGRES}

built=$(nix build --impure --no-link --print-out-paths --expr 'derivation {{
  name = "built-here"; system = "x86_64-linux"; builder = "/bin/bash";
  args = [ "-c" "echo built by $UID > $out" ];
}}')
cat "$built"

data=$(mktemp -d)
{POSTGRES}/bin/initdb -D "$data/db" -U postgres --auth=trust >/dev/null
{POSTGRES}/bin/pg_ctl -w -D "$data/db" -l "$data/log" \\
  -o "-k $data -c listen_addresses=" start >/dev/null </dev/null
{POSTGRES}/bin/psql -h "$data" -U postgres -Atc "select 'postgres says ' || 40 + 2"
{POSTGRES}/bin/pg_ctl -w -D "$data/db" stop >/dev/null
echo "preload: ${{LD_PRELOAD:-none}}"
""",
    )
    note(ran)
    assert ran["code"] == 0, ran
    assert "built by 1000" in ran["output"], ran
    assert "postgres says 42" in ran["output"], ran

with subtest("the next computer has the image's store, not the last one's"):
    rpc("computer/stop", {"botId": bot_id})
    rpc("computer/boot", {"botId": bot_id})
    [fourth] = instances()
    gone = bot_sh(
        fourth["name"], owner, f"test ! -e {POSTGRES} && nix-store --verify && echo ok"
    )
    assert gone["code"] == 0, gone
    rpc("computer/stop", {"botId": bot_id})
    assert instances() == []
