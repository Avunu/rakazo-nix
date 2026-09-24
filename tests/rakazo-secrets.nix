# Runs rakazo-secrets on files in the build sandbox and asserts on the result.
{
  runCommand,
  rakazo-secrets,
}:
runCommand "rakazo-secrets-test" { nativeBuildInputs = [ rakazo-secrets ]; } ''
  export RAKAZO_SECRETS_OWNER=$(id -u)
  keys="POSTGRES_PASSWORD BETTER_AUTH_SECRET ENCRYPTION_KEY SCREEN_PROXY_SECRET SANDBOX_SUPERVISOR_TOKEN"
  failed() { echo "FAILED: $*"; exit 1; }
  value() { sed -n "s/^$1=//p" "$2"; }

  # First start: the file is created root-only with every secret.
  f=$PWD/state/secrets.env
  rakazo-secrets generate "$f"
  [ "$(stat -c %a "$f")" = 600 ] || failed "new file is mode $(stat -c %a "$f")"
  for key in $keys; do [ -n "$(value $key "$f")" ] || failed "$key not generated"; done
  [[ $(value ENCRYPTION_KEY "$f") =~ ^[0-9a-f]{64}$ ]] || failed "ENCRYPTION_KEY is not 64 hex"
  [ "$(for key in $keys; do value $key "$f"; done | sort -u | wc -l)" = 5 ] || failed "secrets are not independent"

  # Later starts leave every byte alone.
  cp "$f" before
  rakazo-secrets generate "$f"
  cmp -s before "$f" || failed "second generate changed the file"

  # Only a missing or empty key is filled in; the others stay as they were.
  grep -v '^SCREEN_PROXY_SECRET=' before >"$f"
  echo 'SANDBOX_SUPERVISOR_TOKEN=' >>"$f"
  rakazo-secrets generate "$f"
  [ "$(value ENCRYPTION_KEY "$f")" = "$(value ENCRYPTION_KEY before)" ] || failed "ENCRYPTION_KEY changed"
  [ -n "$(value SCREEN_PROXY_SECRET "$f")" ] || failed "missing SCREEN_PROXY_SECRET not added"
  rakazo-secrets validate "$f" || failed "refilled file does not validate"

  # A file without a final newline gets the new key on its own line.
  grep -v '^SANDBOX_SUPERVISOR_TOKEN=' before | head -c -1 >"$f"
  rakazo-secrets generate "$f"
  [ "$(value SCREEN_PROXY_SECRET "$f")" = "$(value SCREEN_PROXY_SECRET before)" ] || failed "appending corrupted the last line"
  rakazo-secrets validate "$f" || failed "file without final newline does not validate after generate"

  # expect_refusal <mode> <file> <pattern>
  expect_refusal() {
    local out
    if out=$(rakazo-secrets "$1" "$2" 2>&1); then failed "$1 accepted $2"; fi
    echo "refused: $out"
    grep -Eq "$3" <<<"$out" || failed "message lacks /$3/: $out"
  }

  # Loose permissions fail closed, and generate doesn't write into such a file.
  cp before loose; chmod 640 loose; cp loose loose.orig
  expect_refusal generate loose 'mode 640'
  cmp -s loose loose.orig || failed "generate wrote into a group-readable file"
  chmod 604 loose
  expect_refusal validate loose 'mode 604'

  # Operator-supplied files are only checked.
  grep -v '^ENCRYPTION_KEY=' before >supplied; chmod 600 supplied
  expect_refusal validate supplied 'ENCRYPTION_KEY is missing'
  { cat before; echo 'BETTER_AUTH_SECRET='; } >supplied
  expect_refusal validate supplied 'BETTER_AUTH_SECRET is missing or empty'
  { cat before; echo 'ENCRYPTION_KEY=short'; } >supplied
  expect_refusal validate supplied '64 hex'
  { cat before; echo 'POSTGRES_PASSWORD=p@ss'; } >supplied
  expect_refusal validate supplied 'DATABASE_URL'
  expect_refusal validate "$PWD/nope" 'does not exist'
  RAKAZO_SECRETS_OWNER=0 expect_refusal validate "$f" 'owned by uid'

  # Quoted values, as Compose env files allow, are accepted.
  sed -E 's/^([A-Z_]+)=(.*)$/\1="\2"/' before >quoted; chmod 600 quoted
  rakazo-secrets validate quoted || failed "quoted values rejected"

  touch $out
''
