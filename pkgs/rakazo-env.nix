# Runs a command with the secrets a unit may read, exported.
#
#   rakazo-env NAMES FILE [--credential NAME]... -- COMMAND...
#
# From FILE, an env file, only the comma-separated NAMES are taken, and a variable that is
# already set keeps its value. Each --credential NAME sets NAME to the whole content of the
# systemd credential of that name (a PEM key, say, which a line of an env file cannot
# hold), and wins over both.
{ writeShellApplication }:
writeShellApplication {
  name = "rakazo-env";
  text = ''
    names=$1 file=$2
    shift 2
    while [ "''${1:-}" = --credential ]; do
      value=$(<"$CREDENTIALS_DIRECTORY/$2")
      export "$2=$value"
      shift 2
    done
    [ "''${1:-}" = -- ] && shift
    while IFS= read -r line || [ -n "$line" ]; do
      case $line in
        "" | '#'*) continue ;;
      esac
      key=''${line%%=*}
      [ "$key" != "$line" ] || continue
      case ",$names," in
        *",$key,"*) ;;
        *) continue ;;
      esac
      if [ -z "''${!key+x}" ]; then
        export "$key=''${line#*=}"
      fi
    done <"$file"
    exec "$@"
  '';
}
