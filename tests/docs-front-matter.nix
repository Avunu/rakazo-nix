# Every docs page starts with front matter that parses as YAML. The shared docs check refuses a
# page that does not, and only the site build, not this repository's own checks, ran that.
{ runCommand, python3 }:
runCommand "docs-front-matter"
  {
    nativeBuildInputs = [ (python3.withPackages (p: [ p.pyyaml ])) ];
    docs = ../docs;
  }
  ''
    python3 - <<'PY'
    import os, pathlib, sys, yaml
    bad = []
    for page in sorted(pathlib.Path(os.environ["docs"]).rglob("*.md")):
        text = page.read_text()
        if not text.startswith("---\n"):
            bad.append(f"{page}: no front matter")
            continue
        try:
            meta = yaml.safe_load(text.split("\n---\n", 1)[0][4:])
        except yaml.YAMLError as err:
            bad.append(f"{page}: {str(err).splitlines()[0]}")
            continue
        if not isinstance(meta, dict) or not meta.get("title") or not meta.get("description"):
            bad.append(f"{page}: needs a title and a description")
    if bad:
        sys.exit("\n".join(bad))
    PY
    touch $out
  ''
