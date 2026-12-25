"""Diff upstream's Compose file against the service manifest.

compose-drift COMPOSE MANIFEST.json LOCK.json REV
compose-drift --passthrough COMPOSE PASSTHROUGH.json

Turns the Compose file into JSON in the manifest's shape and prints every
difference, grouped by service and field. Exits 1 on any drift. Variables
are resolved with upstream's own defaults (the manifest is written with the
same defaults), except the image tags, which come from the lock.

With --passthrough, prints PASSTHROUGH.json (service: variable names) again with the names
COMPOSE has now. A service it does not list stays out, and a listed one that is gone keeps
its names: both are the diff's to report. rakazo-update writes the file from this.
"""

import json
import re
import sys

import yaml

PROJECT = "rakazo"


class Required(Exception):
    """A `${VAR:?message}` reference: the value comes from a secrets file."""


def interpolate(text, overrides):
    out = []
    i = 0
    while i < len(text):
        if not text.startswith("${", i):
            out.append(text[i])
            i += 1
            continue
        depth, j = 1, i + 2
        while depth:
            if text.startswith("${", j):
                depth += 1
                j += 2
                continue
            if text[j] == "}":
                depth -= 1
            j += 1
        reference = re.match(r"(\w+)(:-|:\?)?(.*)$", text[i + 2 : j - 1], re.DOTALL)
        if reference is None:
            raise ValueError(f"not a variable reference: {text[i:j]}")
        name, op, rest = reference.groups()
        if op == ":?":
            raise Required(name)
        value = overrides.get(name)
        if value is None:
            value = interpolate(rest, overrides) if op == ":-" else ""
        out.append(value)
        i = j
    return "".join(out)


def as_list(value):
    return [] if value is None else list(value)


def quote(arg):
    if re.fullmatch(r"[A-Za-z0-9_./:=@%+-]+", arg):
        return arg
    return '"' + arg.replace("\\", "\\\\").replace('"', '\\"') + '"'


def healthcheck(raw, overrides):
    if not raw:
        return None
    test = raw["test"]
    if isinstance(test, str):
        test = ["CMD-SHELL", test]
    if test[0] == "CMD-SHELL":
        text = " ".join(test[1:])
    else:
        text = " ".join(quote(a) for a in test[1:])
    out = {
        "test": interpolate(text, overrides),
        "interval": raw.get("interval"),
        "timeout": raw.get("timeout"),
        "retries": raw.get("retries"),
    }
    if raw.get("start_period") is not None:
        out["startPeriod"] = raw["start_period"]
    return out


def environment(raw, overrides):
    """(environment, passthrough). A variable with no value, or one that
    resolves to empty with upstream's defaults, is passthrough: it reaches the
    container only when it's set. `${VAR:?}` is None: from the secrets file."""
    if isinstance(raw, list):
        raw = dict(item.split("=", 1) if "=" in item else (item, None) for item in raw)
    out, passthrough = {}, []
    for key, value in (raw or {}).items():
        if value is None:
            passthrough.append(key)
            continue
        try:
            value = interpolate(str(value), overrides)
        except Required:
            out[key] = None
            continue
        if value == "":
            passthrough.append(key)
        else:
            out[key] = value
    return out, sorted(passthrough)


def volumes(raw, declared, overrides):
    out = []
    for volume in as_list(raw):
        volume = interpolate(volume, overrides)
        source, _, rest = volume.partition(":")
        if source in declared:
            volume = f"{PROJECT}_{source}:{rest}"
        out.append(volume)
    return out


def command(raw, overrides):
    if raw is None:
        return None
    if isinstance(raw, str):
        raw = raw.split()
    return [interpolate(part, overrides) for part in raw]


def image_key(reference, refs):
    for key, ref in refs.items():
        if reference == ref:
            return key
    return reference


def normalize(compose, manifest, refs, overrides):
    declared = set(compose.get("volumes") or {})
    ignored = set(manifest["ignored"])
    services, skipped = {}, {}
    for name, svc in compose["services"].items():
        image = image_key(interpolate(svc["image"], overrides), refs)
        if name in ignored:
            skipped[name] = {
                "image": image,
                "cmd": command(svc.get("command"), overrides),
                "volumes": volumes(svc.get("volumes"), declared, overrides),
                "networkMode": svc.get("network_mode"),
                "restart": svc.get("restart"),
            }
            continue
        raw_deps = svc.get("depends_on") or {}
        # Compose allows the short list form; every entry then means service_started.
        if isinstance(raw_deps, list):
            raw_deps = {d: {"condition": "service_started"} for d in raw_deps}
        deps = {d: c.get("condition", "service_started") for d, c in raw_deps.items()}
        networks = svc.get("networks") or []
        env, passthrough = environment(svc.get("environment"), overrides)
        services[name] = {
            "image": image,
            "cmd": command(svc.get("command"), overrides),
            "user": svc.get("user"),
            "init": bool(svc.get("init", False)),
            "env_file": bool(svc.get("env_file")),
            "environment": env,
            "passthrough": passthrough,
            "workdir": svc.get("working_dir"),
            "extraHosts": as_list(svc.get("extra_hosts")),
            "restart": svc.get("restart"),
            "volumes": volumes(svc.get("volumes"), declared, overrides),
            "networks": list(networks),
            "ports": [interpolate(p, overrides) for p in as_list(svc.get("ports"))],
            "healthcheck": healthcheck(svc.get("healthcheck"), overrides),
            "dependsOn": {d: c for d, c in deps.items() if d not in ignored},
            "ignoredDependsOn": {d: c for d, c in deps.items() if d in ignored},
            "securityOptions": as_list(svc.get("security_opt")),
            "capDrop": as_list(svc.get("cap_drop")),
            # Upstream writes these with ${VAR:-default}; the manifest records the default.
            "pidsLimit": None
            if "pids_limit" not in svc
            else interpolate(str(svc["pids_limit"]), overrides),
            "memLimit": None
            if "mem_limit" not in svc
            else interpolate(str(svc["mem_limit"]), overrides),
        }
    top = {
        "volumes": sorted(declared),
        "networks": {
            n: {"internal": bool((v or {}).get("internal", False))}
            for n, v in (compose.get("networks") or {}).items()
        },
    }
    return services, skipped, top


MANIFEST_DEFAULTS = {
    "cmd": None,
    "passthrough": [],
    "workdir": None,
    "extraHosts": [],
    "restart": "unless-stopped",
    "user": None,
    "init": False,
    "env_file": False,
    "volumes": [],
    "networks": [],
    "ports": [],
    "healthcheck": None,
    "dependsOn": {},
    "ignoredDependsOn": {},
    "securityOptions": [],
    "capDrop": [],
}


def show(value):
    return json.dumps(value, sort_keys=True)


def diff_value(path, mine, theirs, report):
    if mine == theirs:
        return
    if isinstance(mine, dict) and isinstance(theirs, dict):
        for key in sorted(set(mine) | set(theirs)):
            if key not in theirs:
                report(
                    f"{path}.{key}: the manifest has {show(mine[key])}, upstream doesn't"
                )
            elif key not in mine:
                report(
                    f"{path}.{key}: upstream has {show(theirs[key])}, the manifest doesn't"
                )
            else:
                diff_value(f"{path}.{key}", mine[key], theirs[key], report)
        return
    report(f"{path}: the manifest has {show(mine)}, upstream has {show(theirs)}")


def passthrough(compose_file, current_file):
    with open(compose_file) as f:
        services = yaml.safe_load(f)["services"]
    with open(current_file) as f:
        names = json.load(f)
    for service in names:
        if service in services:
            names[service] = environment(services[service].get("environment"), {})[1]
    print(json.dumps(names, indent=2, sort_keys=True))
    return 0


def main():
    if sys.argv[1] == "--passthrough":
        return passthrough(*sys.argv[2:4])
    compose_file, manifest_file, lock_file, rev = sys.argv[1:5]
    with open(compose_file) as f:
        compose = yaml.safe_load(f)
    with open(manifest_file) as f:
        manifest = json.load(f)
    with open(lock_file) as f:
        lock = json.load(f)

    problems = {}

    def problem(group):
        return lambda line: problems.setdefault(group, []).append(line)

    images = lock["images"]
    refs = {k: f"{v['name']}:{v['tag']}" for k, v in images.items()}
    refs["postgres"] += "@" + images["postgres"]["digest"]
    overrides = {
        "RAKAZO_IMAGE_TAG": images["app"]["tag"],
        "RAKAZO_COMPUTER_IMAGE_TAG": images["computer"]["tag"],
    }

    # The lock against the commit it claims.
    lockproblem = problem("image lock")
    if lock["rev"] != rev:
        lockproblem(f"rev: the lock is at {lock['rev']}, the pinned upstream is {rev}")
    for key in ("app", "computer"):
        if images[key]["tag"] != f"sha-{rev}":
            lockproblem(f"{key}.tag: is {images[key]['tag']}, should be sha-{rev}")

    services, skipped, top = normalize(compose, manifest, refs, overrides)

    mine_services = {
        k: v for k, v in manifest.items() if k not in ("ignored", "topLevel")
    }
    for name in sorted(set(services) | set(mine_services)):
        report = problem(name)
        if name not in mine_services:
            report(
                "new upstream service; add it to the manifest (or to `ignored`, with the reason)"
            )
            report(f"upstream says: {show(services[name])}")
            continue
        if name not in services:
            report("the manifest has this service but upstream no longer does")
            continue
        mine = {**MANIFEST_DEFAULTS, **mine_services[name]}
        for field in sorted(set(mine) | set(services[name])):
            theirs = services[name].get(field)
            ours = mine.get(field)
            if field == "image" and ours in refs and theirs != ours:
                report(
                    f"image: the lock pins {refs[ours]}, upstream uses {theirs}"
                    " (the lock entry has to follow upstream)"
                )
                continue
            diff_value(field, ours, theirs, report)

    mine_ignored = {
        name: {k: v for k, v in entry.items() if k != "reason"}
        for name, entry in manifest["ignored"].items()
    }
    for name in sorted(set(skipped) | set(mine_ignored)):
        report = problem(f"{name} (ignored)")
        if name not in skipped:
            report("listed as ignored, but upstream no longer has it")
        elif name not in mine_ignored:
            report("new upstream service")
        else:
            diff_value("shape", {**mine_ignored[name]}, skipped[name], report)

    diff_value(
        "compose top level", manifest["topLevel"], top, problem("compose top level")
    )

    drift = {group: lines for group, lines in problems.items() if lines}
    if not drift:
        print("compose-drift: the manifest matches upstream's Compose file")
        return 0
    print(
        "compose-drift: upstream's Compose file at the pinned commit differs from lib/manifest.nix\n"
    )
    for group, lines in drift.items():
        print(group)
        for line in lines:
            print(f"  {line}")
    print(
        "\nUpdate lib/manifest.nix (and the module if a new field needs wiring), then run again."
    )
    return 1


sys.exit(main())
