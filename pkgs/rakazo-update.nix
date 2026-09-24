{
  writeShellApplication,
  coreutils,
  curl,
  gnugrep,
  gnused,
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
    jq
    nix
  ];
  text = ''
    usage() {
      cat <<'EOF'
    Usage: rakazo-update [--flake-dir DIR] [--dry-run] [COMMIT]

    Moves the pinned upstream Rakazo commit in DIR/flake.nix (default /etc/nixos)
    and relocks it. Without COMMIT, picks the newest commit on upstream main whose
    app and computer images are both published. With COMMIT, checks that one.
    It never rebuilds; it prints the command to run next. On any failure it puts
    flake.nix and flake.lock back.
    EOF
    }

    repo=elie222/rakazo
    registry=ghcr.io
    flake_dir=/etc/nixos
    dry_run=0
    target=""
    backup_root=''${RAKAZO_UPDATE_BACKUP_DIR:-/var/lib/rakazo/update-backups}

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

    # image_published <app|computer> <rev>
    image_published() {
      local token code
      token=$(curl -fsS "https://$registry/token?scope=repository:$repo/$1:pull" | jq -r .token) ||
        die "could not reach $registry to check images; check the network and try again"
      code=$(curl -sS -o /dev/null -w '%{http_code}' --head \
        -H "Authorization: Bearer $token" \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
        "https://$registry/v2/$repo/$1/manifests/sha-$2") ||
        die "could not reach $registry to check images; check the network and try again"
      case $code in
        200) return 0 ;;
        404) return 1 ;;
        *) die "$registry answered HTTP $code when checking $1:sha-$2" ;;
      esac
    }

    both_published() {
      image_published app "$1" && image_published computer "$1"
    }

    github() {
      curl -fsS -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$repo/$1"
    }

    flake=$flake_dir/flake.nix
    lock=$flake_dir/flake.lock
    [ -f "$flake" ] && [ -f "$lock" ] || die "no flake.nix and flake.lock in $flake_dir"

    # The input must name its commit in the URL, so `nix flake update` (run
    # hourly by system-upgrade) can't move it.
    url_pattern='^\s*rakazo\.url\s*=\s*"github:elie222/rakazo/[0-9a-f]{40}";'
    [ "$(grep -cE "$url_pattern" "$flake")" = 1 ] ||
      die "$flake needs exactly one line like: rakazo.url = \"github:elie222/rakazo/<40-character commit>\";"
    current=$(grep -E "$url_pattern" "$flake" | grep -oE '[0-9a-f]{40}')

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
      echo "Dry run: $flake not changed."
      exit 0
    fi

    backup=$backup_root/$(date -u +%Y%m%dT%H%M%SZ)
    mkdir -p "$backup" 2>/dev/null ||
      die "can't create $backup; run with sudo (or set RAKAZO_UPDATE_BACKUP_DIR)"
    cp -p "$flake" "$lock" "$backup/"

    # Put both files back unless we reach the end. Written in place, since
    # /etc/nixos itself may not be writable even when the files are.
    restore() {
      cat "$backup/flake.nix" >"$flake"
      cat "$backup/flake.lock" >"$lock"
      echo "rakazo-update: failed; put $flake and $lock back from $backup" >&2
    }
    trap restore EXIT

    new_flake=$(sed -E "s|(rakazo\.url\s*=\s*\"github:elie222/rakazo/)[0-9a-f]{40}|\1$target|" "$flake")
    printf '%s\n' "$new_flake" >"$flake"
    nix --extra-experimental-features 'nix-command flakes' flake lock "$flake_dir"
    locked=$(jq -r '.nodes[.nodes.root.inputs.rakazo].locked.rev' "$lock")
    [ "$locked" = "$target" ] || die "the lock has rakazo at $locked, expected $target"
    trap - EXIT

    cat <<EOF

    Moved rakazo from $current
                   to $target
    Copies of the previous flake.nix and flake.lock: $backup

    Next:
      sudo nixos-rebuild switch --flake $flake_dir
      rakazo-check

    To undo before rebuilding, copy both files back from $backup.
    After rebuilding, 'sudo nixos-rebuild switch --rollback' returns to the old images.
    EOF
  '';
}
