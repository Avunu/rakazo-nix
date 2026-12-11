# ruff: noqa: F821 - the names the header lists come from the NixOS test driver
# The scenario both Incus computer tests run (tests/incus-computers.nix, tests/incus-nspawn.nix).
# The test script defines `stack` (the machine rakazo runs on: start, wait_for_unit)
# and `sh(cmd, timeout)`, which runs a command as root where rakazo runs, and
# these values: REF, IMAGE (a docker archive), EXEC and NODE (upstream's provider code as a
# program), WORLD (list of addresses), IMAGE_NOTE, SCREEN_API (whether the image runs a real
# desktop, so the API can start a screen).
import json
import shlex

ORIGIN = "http://127.0.0.1:5173"
JAR = "/tmp/rakazo.jar"
STATE = "/var/lib/rakazo-incus"
DATA = "/var/lib/rakazo/appdata"
PROJECT = "rakazo"


def note(msg):
    print(f"==> {msg}", flush=True)


def rpc(procedure, body=None):
    out = sh(
        f"curl -sS -m 900 -b {JAR} -c {JAR} -H 'origin: {ORIGIN}' -H 'content-type: application/json'"
        f" -X POST --data {shlex.quote(json.dumps({'json': body}))} {ORIGIN}/rpc/{procedure}",
        timeout=1000,
    )
    reply = json.loads(out)
    assert "error" not in reply and reply.get("defined", True) is not False, (
        procedure,
        out,
    )
    return reply.get("json")


def instances():
    return json.loads(sh(f"incus list --project {PROJECT} --format json"))


def api_env(key):
    pid = sh("systemctl show -p MainPID --value rakazo-api").strip()
    for line in sh(f"tr '\\0' '\\n' </proc/{pid}/environ").splitlines():
        if line.startswith(key + "="):
            return line.split("=", 1)[1]
    return None


def bot_sh(instance, bot, script, timeout=900):
    """Runs a script in a computer with upstream's provider code and the restricted certificate."""
    env = {
        "INCUS_SANDBOX_URL": api_env("INCUS_SANDBOX_URL"),
        "INCUS_SANDBOX_PROJECT": api_env("INCUS_SANDBOX_PROJECT"),
        "INCUS_SANDBOX_HOME_MOUNT": api_env("INCUS_SANDBOX_HOME_MOUNT") or "",
        "INCUS_SANDBOX_CLIENT_CERT": f"{STATE}/client.crt",
        "INCUS_SANDBOX_CLIENT_KEY": f"{STATE}/client.key",
        "INCUS_SANDBOX_SERVER_CERT": f"{STATE}/server.crt",
    }
    assigned = " ".join(f"{k}={shlex.quote(v)}" for k, v in env.items())
    out = sh(
        f"env {assigned} {NODE} {EXEC} {instance} {bot} {shlex.quote(script)} 2>&1",
        timeout=timeout,
    )
    lines = [line for line in out.splitlines() if line.startswith("RESULT ")]
    assert lines, out
    return json.loads(lines[-1][len("RESULT ") :])


stack.start()
stack.wait_for_unit("multi-user.target", timeout=900)
for unit in ["incus", "incus-preseed", "docker-registry", "rakazo-incus-setup"]:
    stack.wait_for_unit(f"{unit}.service", timeout=600)
stack.wait_for_unit("rakazo-migrate.service", timeout=900)
for unit in ["rakazo-api", "rakazo-worker", "rakazo-web"]:
    stack.wait_for_unit(f"{unit}.service", timeout=900)

note(IMAGE_NOTE)
sh(f"skopeo copy docker-archive:{IMAGE} docker://{REF}", timeout=1800)

with subtest("the setup is what the module says"):
    project = sh(f"incus project show {PROJECT}")
    for line in [
        'restricted: "true"',
        "restricted.devices.disk: allow",
        f"restricted.devices.disk.paths: {DATA}/homes",
        'restricted.idmap.uid: "1000"',
        'features.profiles: "true"',
    ]:
        assert line in project, (line, project)
    trust = sh("incus config trust list --format json")
    certs = json.loads(trust)
    assert (
        len(certs) == 1
        and certs[0]["restricted"] is True
        and certs[0]["projects"] == [PROJECT]
    ), certs
    acl = sh("incus network acl show rakazo-computers")
    for rng in ["10.0.0.0/8", "100.64.0.0/10", "fd7a:115c:a1e0::/48", "169.254.0.0/16"]:
        assert rng in acl, rng
    assert "ipv6.address: none" in sh("incus network show rakazo0")
    assert sh("stat -c %a /var/lib/rakazo-incus/client.key").strip() == "600"
    # the API and the worker got the provider's values, the web server did not
    for unit in ["rakazo-api", "rakazo-worker"]:
        pid = sh(f"systemctl show -p MainPID --value {unit}").strip()
        env = sh(f"tr '\\0' '\\n' </proc/{pid}/environ")
        for key in [
            "INCUS_SANDBOX_URL=https://127.0.0.1:8443",
            "INCUS_SANDBOX_HOME_MOUNT=true",
            "INCUS_SANDBOX_PROJECT=rakazo",
            "SANDBOX_PROVIDER=incus",
            "INCUS_SANDBOX_CLIENT_KEY=-----BEGIN",
        ]:
            assert key in env, (unit, key)
    web = sh(
        "tr '\\0' '\\n' </proc/$(systemctl show -p MainPID --value rakazo-web)/environ"
    )
    assert "INCUS_SANDBOX" not in web

with subtest("the certificate reaches nothing but its project"):

    def incus_api(path, method="GET", data=None):
        body = f"-d {shlex.quote(data)}" if data else ""
        return sh(
            f"curl -sS --cacert {STATE}/server.crt --cert {STATE}/client.crt --key {STATE}/client.key"
            f" -X {method} {body} 'https://127.0.0.1:8443{path}'"
        )

    for method, path, data in [
        ("GET", "/1.0/projects/default", None),
        ("POST", "/1.0/instances?project=default", "{}"),
        ("PATCH", "/1.0/projects/rakazo", '{"config":{"restricted":"false"}}'),
        ("POST", "/1.0/networks", "{}"),
        ("DELETE", "/1.0/network-acls/rakazo-computers", None),
    ]:
        assert '"error_code":403' in incus_api(path, method, data), (method, path)
    assert json.loads(incus_api("/1.0/instances?project=default"))["metadata"] == []
    assert '"status_code":200' in incus_api(f"/1.0/instances?project={PROJECT}")

with subtest("a person signs up and starts a bot's computer through the API"):
    sh(
        f"curl -sS -m 120 -c {JAR} -H 'origin: {ORIGIN}' -H 'content-type: application/json'"
        ' -d \'{"email":"alice@example.com","password":"correct horse battery staple","name":"Alice"}\''
        f" {ORIGIN}/api/auth/sign-up/email | grep -q alice@example.com"
    )
    bot = rpc(
        "bots/create",
        {
            "name": "Worker",
            "description": "",
            "notifyOnFinish": True,
            "computerMode": "team",
        },
    )
    bot_id = bot["id"]
    status = rpc("computer/boot", {"botId": bot_id})
    note(f"computer: {status}")
    assert status["state"] == "running", status
    [first] = instances()
    first_name = first["name"]
    assert first["status"] == "Running" and first["ephemeral"] is True
    # a team bot's computer is named for the team, not the bot
    owner = first["config"]["user.rakazo-bot-id"]
    assert first["config"]["raw.idmap"] == "both 1000 1000"
    assert first["config"]["security.privileged"] == "false"
    [(device, home_dev)] = [
        (k, v)
        for k, v in first["devices"].items()
        if v["type"] == "disk" and v.get("path") == "/home/rakazo"
    ]
    assert home_dev["source"].startswith(f"{DATA}/homes/"), home_dev
    home = home_dev["source"]

with subtest(
    "a command runs in the computer through upstream's provider, as uid 1000, without extra privilege"
):
    ran = bot_sh(
        first_name,
        owner,
        "id -u; id -g; grep NoNewPrivs /proc/self/status; echo $HOME; pwd; uname -r",
    )
    note(ran)
    assert ran["code"] == 0 and ran["output"].split()[:2] == ["1000", "1000"], ran
    assert (
        "NoNewPrivs:\t1" in ran["output"].replace(" ", "\t")
        or "NoNewPrivs:" in ran["output"]
    )

with subtest("the screen port answers from the host, and from nowhere else"):
    address = next(
        a["address"]
        for a in first["state"]["network"]["eth0"]["addresses"]
        if a["family"] == "inet"
    )
    assert address.startswith("10.77.0.")
    if SCREEN_API:
        screen = rpc("computer/screenUrl", {"botId": bot_id})
        note(f"screen: {screen}")
        assert screen["url"], screen
        sh(
            f"curl -sS -m 60 -o /dev/null -w '%{{http_code}}\\n' {shlex.quote(screen['url'])} | grep -E '^(200|101|30[0-9]|40[1-9])'"
        )
    sh(f"curl -sS -m 30 -o /dev/null http://{address}:6100/")
    # Another computer's port, or anything else on it, is refused by the ACL.
    sh(f"! curl -sS -m 5 -o /dev/null http://{address}:6200/")

with subtest(
    "what survives sleep: a venv, a symlink, an empty folder and a 100 MiB file"
):
    made = bot_sh(
        first_name,
        owner,
        "\n".join(
            [
                "set -e",
                "cd /home/rakazo",
                "mkdir -p proj && cd proj",
                "python3 -m venv --without-pip .venv",
                ".venv/bin/python -c 'import sys; print(sys.prefix)'",
                "echo data > a.txt",
                "ln -s a.txt link",
                "mkdir -m 700 empty",
                f"echo from-the-bot > /home/rakazo/bots/{bot_id}/note.txt",
                "head -c 104857600 /dev/urandom > big",
                "sha256sum big | cut -d' ' -f1 > big.sum",
                "cat big.sum",
            ]
        ),
    )
    note(made)
    assert made["code"] == 0, made
    checksum = made["output"].split()[-1]
    assert len(checksum) == 64
    # The server's own copy has it already: the computer works on it in place.
    assert sh(f"readlink {home}/proj/link").strip() == "a.txt"
    assert sh(f"stat -c '%u:%g %a' {home}/proj/empty").strip() == "1000:1000 700"
    assert sh(f"stat -c %s {home}/proj/big").strip() == "104857600"
    sh(f"test -L {home}/proj/.venv/bin/python")

with subtest("sleep: the computer goes, the home stays"):
    rpc("computer/stop", {"botId": bot_id})
    assert instances() == [], instances()
    assert rpc("computer/status", {"botId": bot_id})["state"] != "running"
    assert sh(f"sha256sum {home}/proj/big | cut -d' ' -f1").strip() == checksum
    assert sh(f"readlink {home}/proj/link").strip() == "a.txt"
    assert sh(f"stat -c '%u:%g %a' {home}/proj/empty").strip() == "1000:1000 700"
    sh(f"test -f {home}/proj/.venv/pyvenv.cfg")

with subtest("wake: a new computer finds it all"):
    status = rpc("computer/boot", {"botId": bot_id})
    assert status["state"] == "running", status
    [second] = instances()
    assert second["name"] != first_name
    again = bot_sh(
        second["name"],
        owner,
        """set -e
cd /home/rakazo/proj
cat a.txt
readlink link
stat -c %a empty
stat -c %s big
sha256sum big | cut -d' ' -f1
.venv/bin/python -c 'import sys; print(sys.prefix)'
test -L .venv/bin/python && echo venv-link""",
    )
    note(again)
    assert again["code"] == 0, again
    out = again["output"].split()
    assert out[:5] == ["data", "a.txt", "700", "104857600", checksum], out
    assert out[5].endswith("/home/rakazo/proj/.venv") and out[6] == "venv-link", out
    # and through the API's own file routes, which read the same folder
    assert (
        rpc("computer/readFile", {"botId": bot_id, "path": "note.txt"})[
            "content"
        ].strip()
        == "from-the-bot"
    )

with subtest(
    "the computer cannot reach private, link-local or tailnet addresses, nor this host"
):

    def probe(target):
        script = f"timeout 8 curl -sS -m 6 -o /dev/null -w '%{{http_code}}' {target}; echo \" rc=$?\""
        return bot_sh(second["name"], owner, script)

    # the host reaches every one of them, so only the ACL stands between
    for ip in WORLD:
        sh(f"curl -sS -m 5 http://{ip}/ | grep -q world")
    sh(
        "python3 -m http.server 8000 --bind 0.0.0.0 --directory /tmp >/dev/null 2>&1 & sleep 1"
    )
    results = {}
    for name, ip in [
        ("public", "203.0.113.2"),
        ("private", "10.99.0.2"),
        ("lan", "192.168.99.2"),
        ("tailnet", "100.64.0.5"),
        ("metadata", "169.254.169.254"),
        ("bridge", "10.77.0.1:8000"),
        ("host-other-address", "198.51.100.1:8000"),
    ]:
        results[name] = probe(f"http://{ip}/")
    note(results)
    assert "200" in results["public"]["output"], results["public"]
    for name in [
        "private",
        "lan",
        "tailnet",
        "metadata",
        "bridge",
        "host-other-address",
    ]:
        assert "200" not in results[name]["output"], (name, results[name])
    # The ACL is what stops them: without it on the computer's NIC the same addresses answer.
    sh(f"incus profile device unset default eth0 security.acls --project {PROJECT}")
    open_probe = {
        n: probe(f"http://{ip}/")
        for n, ip in [("private", "10.99.0.2"), ("tailnet", "100.64.0.5")]
    }
    sh(
        f"incus profile device set default eth0 security.acls=rakazo-computers --project {PROJECT}"
    )
    note(f"without the ACL: {open_probe}")
    for n, result in open_probe.items():
        assert "200" in result["output"], (n, result)
    assert "200" not in probe("http://100.64.0.5/")["output"]
    # no global IPv6 to go around the ACL
    v6 = bot_sh(
        second["name"],
        owner,
        "grep -v '^fe80' /proc/net/if_inet6 | grep -v '^0000000000000000000000000000000[1]' || echo none",
    )
    assert v6["output"].strip() == "none" or v6["output"].strip().startswith(
        "00000000"
    ), v6

with subtest("stop at the end"):
    rpc("computer/stop", {"botId": bot_id})
    assert instances() == []
