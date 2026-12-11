# What a unit's command sees: only the named variables of the secrets file, no override of
# what the unit already sets, and each credential as a whole file.
{
  runCommand,
  rakazo-env,
}:
runCommand "rakazo-env-test" { nativeBuildInputs = [ rakazo-env ]; } ''
  failed() { echo "FAILED: $*"; exit 1; }

  printf '%s\n' '# comment' 'WANTED=from-file' 'OTHER=not-listed' 'KEPT=from-file' \
    'CERT=from-file' 'WITH_EQUALS=a=b' >secrets.env
  printf 'line one\nline two\n' >CERT
  export CREDENTIALS_DIRECTORY=$PWD

  KEPT=from-unit rakazo-env WANTED,KEPT,CERT,WITH_EQUALS secrets.env --credential CERT -- env >out
  grep -qx 'WANTED=from-file' out || failed "a listed variable is missing"
  grep -qx 'KEPT=from-unit' out || failed "the secrets file overrode the unit"
  grep -qx 'WITH_EQUALS=a=b' out || failed "a value with = was cut"
  grep -q '^OTHER=' out && failed "an unlisted variable leaked"
  [ "$(rakazo-env CERT secrets.env --credential CERT -- printenv CERT)" = "$(cat CERT)" ] ||
    failed "a credential must be the whole file and win over the secrets file"

  if rakazo-env WANTED secrets.env --credential MISSING -- true 2>/dev/null; then
    failed "a missing credential must stop the unit"
  fi

  # The last assignment wins and quotes are dropped, as validate reads the file.
  appkey=POSTGRES_APP_PASSWORD
  printf '%s\n' 'TWICE=first' 'TWICE="second"' "SINGLE='a b'" "$appkey=\"abc123\"" >more.env
  rakazo-env TWICE,SINGLE more.env -- env >out
  grep -qx 'TWICE=second' out || failed "the last assignment did not win"
  grep -qx 'SINGLE=a b' out || failed "quotes were kept"
  grep -q '^POSTGRES_APP_PASSWORD=' out && failed "the app password leaked"

  # DATABASE_URL is made from the password, unless something else set it.
  url='postgres://u:{password}@localhost/db?host=/run/postgresql'
  [ "$(rakazo-env X more.env --database-url "$url" -- printenv DATABASE_URL)" = \
    'postgres://u:abc123@localhost/db?host=/run/postgresql' ] || failed "DATABASE_URL was not made"
  [ "$(DATABASE_URL=mine rakazo-env X more.env --database-url "$url" -- printenv DATABASE_URL)" = mine ] ||
    failed "DATABASE_URL was overwritten"
  if rakazo-env X secrets.env --database-url "$url" -- true 2>/dev/null; then
    failed "a missing app password must stop the unit"
  fi

  touch $out
''
