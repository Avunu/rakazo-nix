# Publishes pkgs/computer-image.nix's `.published` and names it in image-lock.json. In this
# order, so the lock only ever names a digest that a host can pull: push, pull it back without
# credentials, write the lock.
{
  lib,
  writeShellApplication,
  coreutils,
  jq,
  nix,
  skopeo,
}:
writeShellApplication {
  name = "computer-image-publish";
  runtimeInputs = [
    coreutils
    jq
    nix
    skopeo
  ];
  text = ''
    usage() {
      cat <<'EOF'
    Usage: computer-image-publish [--flake-dir DIR] [--name IMAGE]

    Run in a checkout of the rakazo-nix repo (default: the current directory).
    Builds the bot computer image with Nix on the image that image-lock.json pins,
    pushes it to a registry and writes its digest to image-lock.json
    (images.computer-nix). Does nothing if the lock already names that build.

    It logs in to the registry with GHCR_USER and GHCR_TOKEN if they are set, and
    otherwise uses the login skopeo finds. It never commits.
    EOF
    }

    flake_dir=.
    name=ghcr.io/avunu/rakazo-nix/computer
    while [ $# -gt 0 ]; do
      case $1 in
        --flake-dir) flake_dir=''${2:?--flake-dir needs a directory}; shift 2 ;;
        --name) name=''${2:?--name needs an image}; shift 2 ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
      esac
    done

    die() {
      echo "computer-image-publish: $*" >&2
      exit 1
    }

    nix_() { nix --extra-experimental-features 'nix-command flakes' "$@"; }

    lockfile=$flake_dir/image-lock.json
    [ -f "$lockfile" ] || die "no image-lock.json in $flake_dir; run this in a checkout of the rakazo-nix repo"
    flake=$(realpath "$flake_dir")
    base=$(jq -re .images.computer.digest "$lockfile")

    # The tag names the upstream release and everything the image is made of, so it is known
    # before anything is built, and is never pushed twice with different content.
    content=$(nix_ eval --raw "$flake#computer-image.published.contentTag")
    tag=$(jq -re '.version // .rev[:12]' "$lockfile")-$content
    if jq -e --arg name "$name" --arg tag "$tag" --arg base "$base" \
      '.images["computer-nix"] | .name == $name and .tag == $tag and .base == $base' "$lockfile" >/dev/null; then
      echo "image-lock.json already names $name:$tag. Nothing to do."
      exit 0
    fi

    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    if [ -n "''${GHCR_TOKEN:-}" ]; then
      export REGISTRY_AUTH_FILE=$work/auth.json
      skopeo login --username "''${GHCR_USER:?GHCR_TOKEN is set, so GHCR_USER must be}" --password-stdin \
        "''${name%%/*}" <<<"$GHCR_TOKEN" >/dev/null
    fi

    # An earlier run may have pushed it and stopped before the lock.
    if digest=$(skopeo inspect --format '{{.Digest}}' "docker://$name:$tag" 2>/dev/null); then
      echo "$name:$tag is already pushed"
    else
      stream=$(nix_ build --no-link --print-out-paths "$flake#computer-image.published")
      echo "pushing $name:$tag" >&2
      "$stream" | skopeo --insecure-policy copy --digestfile "$work/digest" \
        docker-archive:/dev/stdin "docker://$name:$tag"
      digest=$(<"$work/digest")
    fi
    [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || die "the registry gave no digest for $name:$tag"

    # Incus pulls without credentials, and a new GHCR package starts private.
    skopeo inspect --no-creds --raw "docker://$name@$digest" >/dev/null ||
      die "$name@$digest is pushed, but cannot be pulled without credentials, as Incus does.
    Make the package public (on GitHub: the package's settings, Change visibility), then run this again."

    jq --arg name "$name" --arg tag "$tag" --arg digest "$digest" --arg base "$base" \
      '.images["computer-nix"] = {name: $name, tag: $tag, digest: $digest, base: $base}' \
      "$lockfile" >"$work/lock"
    cat "$work/lock" >"$lockfile"
    echo "image-lock.json names $name:$tag@$digest"
  '';
  meta.license = lib.licenses.mit;
}
