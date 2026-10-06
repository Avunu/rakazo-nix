{
  writeShellApplication,
  coreutils,
  curl,
  gnugrep,
  gnused,
  git,
  jq,
  nix,
}:
writeShellApplication {
  name = "rakazo-update";
  runtimeInputs = [
    coreutils
    curl
    gnugrep
    gnused
    git
    jq
    nix
  ];
  text = ''
    usage() {
      cat <<'EOF'
    Usage: rakazo-update [--flake-dir DIR] [--dry-run] [COMMIT]

    Run in a checkout of the rakazo-nixos repo (default: the current directory).
    Moves the pinned upstream Rakazo commit: picks the newest commit on upstream
    main whose app and computer images are both published (or checks COMMIT),
    then writes image-lock.json (digests and Nix hashes) and flake.lock and
    builds the drift check against upstream's Compose file.

    If upstream's Compose file no longer matches modules/manifest.nix it refuses,
    prints the difference and puts both files back byte for byte. Any other
    failure does the same. It never commits, pushes or rebuilds, and needs no root.
    EOF
    }

    repo=elie222/rakazo
    registry=ghcr.io
    flake_dir=.
    dry_run=0
    target=""
    system=x86_64-linux

    while [ $# -gt 0 ]; do
      case $1 in
        --flake-dir) flake_dir=''${2:?--flake-dir needs a directory}; shift 2 ;;
        --dry-run) dry_run=1; shift ;;
        -h | --help) usage; exit 0 ;;
        -*) usage >&2; exit 2 ;;
        *) target=$1; shift ;;
      esac
    done

    die() {
      echo "rakazo-update: $*" >&2
      exit 1
    }

    nix_() { nix --extra-experimental-features 'nix-command flakes' "$@"; }

    # registry_digest <app|computer> <rev>: the digest the tag points at, or
    # nothing (exit 1) if the image isn't published. Dies on anything else.
    registry_digest() {
      local token headers code
      token=$(curl -fsS "https://$registry/token?scope=repository:$repo/$1:pull" | jq -r .token) ||
        die "could not reach $registry to check images; check the network and try again"
      headers=$(curl -sS --head \
        -H "Authorization: Bearer $token" \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
        -w 'status: %{http_code}\n' -o /dev/null -D - \
        "https://$registry/v2/$repo/$1/manifests/sha-$2") ||
        die "could not reach $registry to check images; check the network and try again"
      code=$(sed -n 's/^status: //p' <<<"$headers")
      case $code in
        200) tr -d '\r' <<<"$headers" | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: //p' ;;
        404) return 1 ;;
        *) die "$registry answered HTTP $code when checking $1:sha-$2" ;;
      esac
    }

    both_published() {
      registry_digest app "$1" >/dev/null && registry_digest computer "$1" >/dev/null
    }

    github() {
      curl -fsS -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$repo/$1"
    }

    lockfile=$flake_dir/image-lock.json
    flakelock=$flake_dir/flake.lock
    [ -f "$lockfile" ] && [ -f "$flakelock" ] && [ -f "$flake_dir/flake.nix" ] ||
      die "no flake.nix, flake.lock and image-lock.json in $flake_dir; run this in a checkout of the rakazo-nixos repo"
    current=$(jq -re .rev "$lockfile") || die "$lockfile has no rev"

    if [ -n "$target" ]; then
      # Accept a short commit, but always write the full one.
      full=$(github "commits/$target" 2>/dev/null | jq -re .sha) ||
        die "can't find commit $target in $repo on GitHub (or GitHub is unreachable)"
      target=$full
      if ! both_published "$target"; then
        die "the images for $target aren't published yet (app:sha-$target and computer:sha-$target).
    Upstream publishes them 5 to 10 minutes after a merge, and a cancelled build never does.
    Try again in about 10 minutes, or run rakazo-update without a commit to pick the newest published one."
      fi
    else
      revs=$(github "commits?sha=main&per_page=30" | jq -r '.[].sha') ||
        die "could not reach GitHub to list $repo commits"
      for rev in $revs; do
        # Newest first: reaching the current pin means nothing newer is
        # published, and going on would move the pin backwards.
        if [ "$rev" = "$current" ]; then
          target=$current
          break
        fi
        if both_published "$rev"; then
          target=$rev
          break
        fi
        echo "rakazo-update: skipping $rev, its images aren't published (yet)" >&2
      done
      [ -n "$target" ] || die "none of the 30 newest main commits has published images; try again later"
    fi

    if [ "$target" = "$current" ]; then
      echo "Already at $current. Nothing to do."
      exit 0
    fi

    echo "current: $current"
    echo "new:     $target  (images published)"
    if [ "$dry_run" = 1 ]; then
      echo "Dry run: nothing changed."
      exit 0
    fi

    # Put both files back, byte for byte, unless we reach the end. Written in
    # place so a read-only directory with writable files still works.
    snapshot=$(mktemp -d)
    cp -p "$lockfile" "$snapshot/image-lock.json"
    cp -p "$flakelock" "$snapshot/flake.lock"
    finished=0
    cleanup() {
      if [ "$finished" = 0 ]; then
        cat "$snapshot/image-lock.json" >"$lockfile"
        cat "$snapshot/flake.lock" >"$flakelock"
        echo "rakazo-update: failed; $lockfile and $flakelock are back as they were" >&2
      fi
      rm -rf "$snapshot"
    }
    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP

    # 1. Move the flake.lock entry for the rakazo input to the new commit.
    #    flake.nix keeps naming the input without a commit, so the lock is
    #    what pins it.
    fetched=$(nix_ flake prefetch "github:$repo/$target" --json) ||
      die "could not fetch $repo at $target"
    jq -S --argjson f "$fetched" '
      .nodes[.nodes.root.inputs.rakazo].locked = ($f.locked + {narHash: $f.hash})' \
      "$snapshot/flake.lock" >"$flakelock"
    src=$(jq -r .storePath <<<"$fetched")

    # 2. The image lock: digests from the registry (app, computer) and from
    #    upstream's Compose file (Postgres is pinned there), then each new
    #    image's Nix hash. Busybox only chowns a volume and upstream doesn't
    #    pin it, so it keeps its entry.
    compose=$src/infra/compose/docker-compose.images.yml
    pg=$(grep -oE 'postgres:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}' "$compose" | head -n 1) ||
      die "found no digest-pinned postgres image in upstream's Compose file at $target"
    pg_tag=''${pg%%@*}; pg_tag=''${pg_tag#postgres:}
    pg_digest=''${pg#*@}

    # image_hash <name> <digest> <tag>: the hash of the tarball pullImage
    # fetches (this downloads the image), taken from the mismatch error.
    image_hash() {
      local out
      # shellcheck disable=SC2016  # the quoted text is a Nix expression
      out=$(RU_NAME=$1 RU_DIGEST=$2 RU_TAG=$3 RU_DIR=$(realpath "$flake_dir") \
        nix_ build --impure --no-link --expr '
          let
            e = n: builtins.getEnv n;
            flake = builtins.getFlake (e "RU_DIR");
            pkgs = flake.inputs.nixpkgs.legacyPackages.''${builtins.currentSystem};
          in
          pkgs.dockerTools.pullImage {
            imageName = e "RU_NAME";
            imageDigest = e "RU_DIGEST";
            finalImageTag = e "RU_TAG";
            hash = pkgs.lib.fakeHash;
          }' 2>&1) && die "expected a hash mismatch fetching $1, got a build"
      grep -oE 'got: +sha256-[A-Za-z0-9+/=]+' <<<"$out" | grep -oE 'sha256-.*' ||
        die "could not fetch image $1@$2: $(tail -n 5 <<<"$out")"
    }

    app_digest=$(registry_digest app "$target")
    computer_digest=$(registry_digest computer "$target")
    # write_lock <app hash> <computer hash> <postgres hash>
    write_lock() {
      jq --arg rev "$target" \
        --arg ad "$app_digest" --arg ah "$1" \
        --arg cd "$computer_digest" --arg ch "$2" \
        --arg pt "$pg_tag" --arg pd "$pg_digest" --arg ph "$3" '
        .rev = $rev
        | .images.app |= (.tag = "sha-" + $rev | .digest = $ad | .hash = $ah)
        | .images.computer |= (.tag = "sha-" + $rev | .digest = $cd | .hash = $ch)
        | .images.postgres |= (.tag = $pt | .digest = $pd | .hash = $ph)' \
        "$snapshot/image-lock.json" >"$lockfile"
    }
    # Digests first, with the old hashes standing in: the drift check needs
    # only tags and digests, and a refusal shouldn't cost a multi-GB download.
    write_lock "" "" ""

    # 3. The drift check: upstream's Compose file at the new commit against
    #    the service manifest.
    if ! drift=$(nix_ build -L --no-link "$(realpath "$flake_dir")#checks.$system.compose-drift" 2>&1); then
      if grep -q 'compose-drift> ' <<<"$drift"; then
        sed -n 's/^[^>]*> //p' <<<"$drift" | grep -v '^structuredAttrs' >&2
      else
        echo "$drift" >&2
      fi
      die "refusing to move to $target: its Compose file no longer matches modules/manifest.nix (above).
    Update the manifest, then run rakazo-update again."
    fi

    # 4. Hash each image whose digest moved (this downloads it).
    hash_for() { # <key> <name> <tag> <digest>
      local old
      old=$(jq -c --arg k "$1" '.images[$k]' "$snapshot/image-lock.json")
      if [ "$(jq -r .digest <<<"$old")" = "$4" ] && [ "$(jq -r .name <<<"$old")" = "$2" ]; then
        jq -r .hash <<<"$old"
      else
        echo "rakazo-update: fetching $2@$4 to hash it (this can take a while)" >&2
        image_hash "$2" "$4" "$3"
      fi
    }
    write_lock \
      "$(hash_for app ghcr.io/elie222/rakazo/app "sha-$target" "$app_digest")" \
      "$(hash_for computer ghcr.io/elie222/rakazo/computer "sha-$target" "$computer_digest")" \
      "$(hash_for postgres postgres "$pg_tag" "$pg_digest")"

    finished=1
    cat <<EOF

    Moved rakazo from $current
                   to $target
    Changed: image-lock.json and flake.lock (nothing is committed or rebuilt).

    Next:
      git diff                    # review the new digests
      back up the database ('sudo systemctl start rakazo-backup'): migrations are one-way
      git commit, push, then rebuild the host
      rakazo-check

    To undo before committing: git checkout image-lock.json flake.lock
    After rebuilding, 'sudo nixos-rebuild switch --rollback' returns to the old images.
    EOF
  '';
}
