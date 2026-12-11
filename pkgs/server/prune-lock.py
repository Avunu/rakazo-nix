#!/usr/bin/env python3
"""Prune a pnpm lock (lockfile v9) to the workspace projects some roots run.

usage: prune-lock.py <pnpm-lock.yaml> <out-dir> <root>...

Writes <out-dir>/pnpm-lock.yaml and <out-dir>/importers.json (the kept importer
paths, sorted). A root is an importer path, such as "apps/api", or "." for the
workspace root. A workspace project a kept importer links with `link:` is kept
too, with everything it lists: a package it links needs its dependencies at
runtime, and pnpm checks the lock against each package.json, so no importer
loses a dependency field. A package is kept when a kept importer reaches it
through a dependency, a devDependency or an optional dependency.

Only the project document is read: pnpm 11+ writes an "env" document before it
when package.json pins pnpm, and that document is not part of the install.
"""

import json
import os
import posixpath
import re
import sys

import yaml

FIELDS = ("dependencies", "devDependencies", "optionalDependencies")


def base(key):
    # A snapshot key carries its peer suffix: "react-dom@19.3.1(react@19.3.1)".
    return re.sub(r"\(.*\)$", "", str(key))


def key_for(name, version):
    """The packages/snapshots key a dependency names, or None for a link or file."""
    version = base(version)
    if version.startswith(("link:", "file:")):
        return None
    # An alias (string-width-cjs: string-width@4.2.3) names the package in full.
    if re.match(r"^@?[^@]+@", version):
        return version
    return f"{name}@{version}"


def link_target(importer, spec):
    version = str(spec.get("version", "")) if isinstance(spec, dict) else ""
    if not version.startswith("link:"):
        return None
    return posixpath.normpath(posixpath.join(importer, version[len("link:") :]))


def dependency_versions(importer, importers):
    for field in FIELDS:
        for name, spec in (importers[importer].get(field) or {}).items():
            if link_target(importer, spec) is None:
                version = spec.get("version") if isinstance(spec, dict) else spec
                yield name, str(version)


def main(lock_path, out, roots):
    with open(lock_path, encoding="utf-8") as f:
        text = f.read()
    if "\n---\n" in text:
        text = text.split("\n---\n")[-1]
    lock = yaml.safe_load(text)
    importers = lock["importers"]
    snapshots = lock.get("snapshots") or {}
    packages = lock.get("packages") or {}

    missing = [r for r in roots if r not in importers]
    if missing:
        sys.exit(f"prune-lock: not importers in the lock: {', '.join(missing)}")

    kept = set(roots)
    queue = list(roots)
    while queue:
        importer = queue.pop()
        for field in FIELDS:
            for spec in (importers[importer].get(field) or {}).values():
                target = link_target(importer, spec)
                if target is None:
                    continue
                if target not in importers:
                    sys.exit(
                        f"prune-lock: {importer} links {target}, which the lock does not list"
                    )
                if target not in kept:
                    kept.add(target)
                    queue.append(target)

    index = {}
    for key in snapshots:
        index.setdefault(base(key), []).append(key)

    reached = set()
    stack = []
    for importer in kept:
        for name, version in dependency_versions(importer, importers):
            candidate = key_for(name, version)
            if candidate is not None:
                stack.extend(index.get(base(candidate), []))
    while stack:
        key = stack.pop()
        if key in reached:
            continue
        reached.add(key)
        for field in ("dependencies", "optionalDependencies"):
            for name, version in (snapshots[key].get(field) or {}).items():
                candidate = key_for(name, str(version))
                if candidate is not None:
                    stack.extend(index.get(base(candidate), []))

    pruned = {
        k: v for k, v in lock.items() if k not in ("importers", "packages", "snapshots")
    }
    pruned["importers"] = {k: v for k, v in importers.items() if k in kept}
    reached_packages = {base(k) for k in reached}
    pruned["packages"] = {k: v for k, v in packages.items() if k in reached_packages}
    pruned["snapshots"] = {k: v for k, v in snapshots.items() if k in reached}

    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "pnpm-lock.yaml"), "w", encoding="utf-8") as f:
        yaml.safe_dump(pruned, f, sort_keys=False, width=10000, allow_unicode=True)
    with open(os.path.join(out, "importers.json"), "w", encoding="utf-8") as f:
        json.dump(sorted(kept), f, indent=2)
        f.write("\n")

    print(
        f"prune-lock: {len(kept)} of {len(importers)} importers, "
        f"{len(reached)} of {len(snapshots)} snapshots, "
        f"{len(pruned['packages'])} of {len(packages)} packages"
    )


if __name__ == "__main__":
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2], sys.argv[3:])
