{
  lib,
  writeShellApplication,
  coreutils,
  gnugrep,
  gnused,
  openssl,
}:
writeShellApplication {
  name = "rakazo-secrets";
  runtimeInputs = [
    coreutils
    gnugrep
    gnused
    openssl
  ];
  text = ''
    # rakazo-secrets generate|validate <file>
    #   generate: a tool you run by hand, once. Adds each missing secret,
    #     never touching one that is set, then validates. Store the result the
    #     way you keep secrets (agenix, sops-nix, a file on the host); the
    #     module never generates anything itself.
    #   validate: only checks, and changes nothing. The module runs it before
    #     the services start, and rakazo-check runs it too.
    # Any problem exits non-zero with one line on stderr, so the service fails closed.
    mode=''${1:?usage: rakazo-secrets generate|validate <file>}
    file=''${2:?usage: rakazo-secrets generate|validate <file>}
    # On the host the decrypted file is root's. generate is run by hand on a
    # copy you then store, so there it belongs to whoever runs it. Tests
    # run unprivileged, so they point this at their own uid.
    if [ "$mode" = generate ]; then
      owner=''${RAKAZO_SECRETS_OWNER:-$(id -u)}
    else
      owner=''${RAKAZO_SECRETS_OWNER:-0}
    fi

    required=(POSTGRES_APP_PASSWORD BETTER_AUTH_SECRET ENCRYPTION_KEY SCREEN_PROXY_SECRET SANDBOX_SUPERVISOR_TOKEN)

    die() {
      echo "rakazo-secrets: $*" >&2
      exit 1
    }

    # The last assignment wins, as in Compose's env files; surrounding quotes are dropped.
    value() {
      sed -n "s/^$1=//p" "$file" | tail -n 1 | sed -E "s/^\"(.*)\"$/\1/; s/^'(.*)'$/\1/"
    }

    check_permissions() {
      local uid perms
      [ -f "$file" ] || die "$file does not exist"
      read -r uid perms < <(stat -L -c '%u %a' "$file")
      [ "$uid" = "$owner" ] || die "$file is owned by uid $uid, not $owner"
      (( (8#$perms & 8#077) == 0 )) ||
        die "$file has mode $perms; it must not be readable by group or others (chmod 600)"
    }

    generate() {
      case $1 in
        # Hex is URL-safe, so it survives interpolation into the database URL.
        POSTGRES_APP_PASSWORD) openssl rand -hex 16 ;;
        *) openssl rand -hex 32 ;;
      esac
    }

    # add <key> <value>: append unless the key already has a value.
    add() {
      if [ -z "$(value "$1")" ]; then
        printf '%s=%s\n' "$1" "$2" >>"$file"
        echo "rakazo-secrets: added $1 to $file"
      fi
    }

    case $mode in
      generate)
        if [ -e "$file" ]; then
          check_permissions
        else
          (umask 077 && install -D -m 600 /dev/null "$file")
        fi
        # A hand-edited file may lack its final newline; appending straight
        # after it would glue the new key onto the last secret.
        if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then
          echo >>"$file"
        fi
        for key in "''${required[@]}"; do
          add "$key" "$(generate "$key")"
        done
        ;;
      validate) ;;
      *) die "unknown mode '$mode'; use generate or validate" ;;
    esac

    check_permissions
    for key in "''${required[@]}"; do
      [ -n "$(value "$key")" ] || die "$key is missing or empty in $file"
    done
    [[ $(value ENCRYPTION_KEY) =~ ^[0-9a-fA-F]{64}$ ]] ||
      die "ENCRYPTION_KEY in $file must be 64 hex characters"
    [[ $(value POSTGRES_APP_PASSWORD) =~ ^[A-Za-z0-9._~-]+$ ]] ||
      die "POSTGRES_APP_PASSWORD in $file has characters that break the database URL; use hex"
  '';
  meta.license = lib.licenses.mit;
}
