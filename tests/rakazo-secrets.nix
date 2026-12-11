# Runs rakazo-secrets on files in the build sandbox and asserts on the result.
{
  runCommand,
  rakazo-secrets,
}:
runCommand "rakazo-secrets-test" { nativeBuildInputs = [ rakazo-secrets ]; } ''
  export RAKAZO_SECRETS_OWNER=$(id -u)
  keys="POSTGRES_APP_PASSWORD BETTER_AUTH_SECRET ENCRYPTION_KEY SCREEN_PROXY_SECRET SANDBOX_SUPERVISOR_TOKEN"
  failed() { echo "FAILED: $*"; exit 1; }
  value() { sed -n "s/^$1=//p" "$2"; }

  # By hand, once: the file is created owner-only with every secret, ready to store.
  f=$PWD/state/secrets.env
  rakazo-secrets generate "$f"
  [ "$(stat -c %a "$f")" = 600 ] || failed "new file is mode $(stat -c %a "$f")"
  for key in $keys; do [ -n "$(value $key "$f")" ] || failed "$key not generated"; done
  [[ $(value ENCRYPTION_KEY "$f") =~ ^[0-9a-f]{64}$ ]] || failed "ENCRYPTION_KEY is not 64 hex"
  [ "$(for key in $keys; do value $key "$f"; done | sort -u | wc -l)" = 5 ] || failed "secrets are not independent"
  # The database URLs are made on the host, and the owner role has no password.
  grep -Eq '^(DATABASE_|POSTGRES_PASSWORD=)' "$f" && failed "generate wrote a database URL or an owner password"

  # Running it again leaves every byte alone.
  cp "$f" before
  rakazo-secrets generate "$f"
  cmp -s before "$f" || failed "second generate changed the file"

  # A file from before the module made the URLs itself still validates: what it no
  # longer needs is left alone.
  ownerkey=POSTGRES_PASSWORD
  oldsecret=old
  { cat before; echo "$ownerkey=00ff"; echo "DATABASE_URL=postgres://rakazo_app:$oldsecret@127.0.0.1:5432/rakazo"; } >"$f"
  cp "$f" old
  rakazo-secrets generate "$f"
  cmp -s old "$f" || failed "generate changed an older file"
  rakazo-secrets validate "$f" || failed "an older file does not validate"
  cp before "$f"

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

  # validate only checks: a refused file is left byte for byte.
  grep -v '^ENCRYPTION_KEY=' before >supplied; chmod 600 supplied; cp supplied supplied.orig
  expect_refusal validate supplied 'ENCRYPTION_KEY is missing'
  cmp -s supplied supplied.orig || failed "validate changed the file"
  { cat before; echo 'BETTER_AUTH_SECRET='; } >supplied
  expect_refusal validate supplied 'BETTER_AUTH_SECRET is missing or empty'
  { cat before; echo 'ENCRYPTION_KEY=short'; } >supplied
  expect_refusal validate supplied '64 hex'
  appkey=POSTGRES_APP_PASSWORD
  { cat before; echo "$appkey=p@ss"; } >supplied
  expect_refusal validate supplied 'database URL'
  grep -v '^POSTGRES_APP_PASSWORD=' before >supplied
  expect_refusal validate supplied 'POSTGRES_APP_PASSWORD is missing'
  expect_refusal validate "$PWD/nope" 'does not exist'
  RAKAZO_SECRETS_OWNER=0 expect_refusal validate "$f" 'owned by uid'

  # agenix hands out a symlink; the file it points at is what's checked.
  ln -s "$f" link
  rakazo-secrets validate link || failed "a symlink to a good file was refused"

  # Quoted values, as Compose env files allow, are accepted.
  sed -E 's/^([A-Z_]+)=(.*)$/\1="\2"/' before >quoted; chmod 600 quoted
  rakazo-secrets validate quoted || failed "quoted values rejected"

  touch $out
''
