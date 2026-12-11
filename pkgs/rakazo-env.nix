# Runs a command with the secrets a unit may read, exported.
#
#   rakazo-env NAMES FILE [--credential NAME]... [--database-url TEMPLATE] -- COMMAND...
#
# From FILE, an env file, only the comma-separated NAMES are taken (the last assignment of
# each, without its surrounding quotes, as `rakazo-secrets validate` reads them), and a
# variable that is already set keeps its value. Each --credential NAME sets NAME to the
# whole content of the systemd credential of that name (a PEM key, say, which a line of an
# env file cannot hold), and wins over both. --database-url sets DATABASE_URL, unless it is
# set already, to TEMPLATE with `{password}` replaced by FILE's POSTGRES_APP_PASSWORD.
{ lib, writeShellApplication }:
writeShellApplication {
  meta.license = lib.licenses.mit;
  name = "rakazo-env";
  text = ''
    names=$1 file=$2
    shift 2
    template=""
    while true; do
      case ''${1:-} in
        --credential)
          value=$(<"$CREDENTIALS_DIRECTORY/$2")
          export "$2=$value"
          shift 2
          ;;
        --database-url)
          template=$2
          shift 2
          ;;
        *) break ;;
      esac
    done
    [ "''${1:-}" = -- ] && shift

    declare -A found=()
    while IFS= read -r line || [ -n "$line" ]; do
      case $line in
        "" | '#'*) continue ;;
      esac
      key=''${line%%=*}
      [ "$key" != "$line" ] || continue
      value=''${line#*=}
      case $value in
        '"'*'"' | "'"*"'") value=''${value:1:-1} ;;
      esac
      case ",$names,POSTGRES_APP_PASSWORD," in
        *",$key,"*) found[$key]=$value ;;
      esac
    done <"$file"

    if [ -n "$template" ] && [ -z "''${DATABASE_URL+x}" ]; then
      password=''${found[POSTGRES_APP_PASSWORD]:-}
      if [ -z "$password" ]; then
        echo "rakazo-env: POSTGRES_APP_PASSWORD is missing from $file" >&2
        exit 1
      fi
      export DATABASE_URL="''${template/\{password\}/$password}"
    fi

    for key in "''${!found[@]}"; do
      case ",$names," in
        *",$key,"*) ;;
        *) continue ;;
      esac
      if [ -z "''${!key+x}" ]; then
        export "$key=''${found[$key]}"
      fi
    done
    exec "$@"
  '';
}
