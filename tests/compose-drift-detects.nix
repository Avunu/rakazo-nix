# Runs the drift check against the pinned upstream Compose file (it must
# pass) and against copies with one change each (each must fail, naming the
# service and the field).
{
  runCommand,
  callPackage,
  compose-drift,
}:
let
  inherit (callPackage ./support/compose.nix { })
    composeFile
    manifestJson
    lockFile
    rev
    ;
in
runCommand "compose-drift-test"
  {
    nativeBuildInputs = [ compose-drift ];
  }
  ''
    failed() { echo "FAILED: $*"; exit 1; }

    compose-drift ${composeFile} ${manifestJson} ${lockFile} ${rev} || failed "the pinned file drifted"

    # mutate <case> <sed script> <pattern>...: the Compose file with one
    # change must fail and the report must match every pattern.
    mutate() {
      local name=$1 script=$2; shift 2
      sed "$script" ${composeFile} >"$name.yml"
      cmp -s ${composeFile} "$name.yml" && failed "$name: the edit changed nothing"
      local code=0
      output=$(compose-drift "$name.yml" ${manifestJson} ${lockFile} ${rev} 2>&1) || code=$?
      echo "--- $name (exit $code)"; echo "$output"
      [ "$code" -ne 0 ] || failed "$name: expected drift to be reported"
      for pattern in "$@"; do
        grep -Eq "$pattern" <<<"$output" || failed "$name: report lacks /$pattern/"
      done
    }

    # api's environment gains a variable
    mutate new-variable '/API_HOST: "0.0.0.0"/a\      NEW_VARIABLE: ''${NEW_VARIABLE:-1}' \
      '^api$' 'environment\.NEW_VARIABLE'
    # an upstream default changes (supervisor's LOG_LEVEL)
    mutate changed-default 's/LOG_LEVEL:-info/LOG_LEVEL:-debug/' \
      '^supervisor$' 'environment\.LOG_LEVEL.*info.*debug'
    # a new service appears
    mutate new-service '/^  web:$/i\  redis:\n    image: redis:7' \
      '^redis$' 'new upstream service'
    # a health check changes (the first 10s interval is supervisor's)
    mutate changed-healthcheck '0,/interval: 10s/s//interval: 30s/' \
      '^supervisor$' 'healthcheck\.interval'
    # Postgres is pinned by digest upstream; the lock has to follow it
    mutate changed-digest 's/e17e86066e5e/000000000000/' \
      '^postgres$' 'image: the lock pins postgres:16@sha256:e17e'
    # a new dependency on an ignored service (migrate's section only: later
    # services have depends_on blocks of other shapes)
    mutate new-ignored-dependency '/^  migrate:$/,/^  api:$/ s/^    depends_on:$/    depends_on:\n      data-init:\n        condition: service_completed_successfully/' \
      '^migrate$' 'ignoredDependsOn'
    # a changed limit
    # (api's limit is a variable with a default; the default is what changes)
    mutate changed-limit 's/RAKAZO_API_MEMORY_LIMIT:-1536m/RAKAZO_API_MEMORY_LIMIT:-3g/' '^api$' 'memLimit'

    touch $out
  ''
