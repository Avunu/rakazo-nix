# Runs meeting-notify against a fake notify-send and opener, and checks what
# gets announced, what a click does, and that nothing is announced twice.
{
  runCommand,
  writeShellScript,
  meeting-notify,
}:
let
  # Logs the summary and actions, then "clicks" the action the test asked
  # for: FAKE_READY for transcripts, FAKE_FAILED for failed recordings.
  fakeNotify = writeShellScript "notify-send" ''
    summary=''${*: -2:1}
    echo "NOTIFY $*" >>"$FAKE_LOG"
    case $summary in
      *ready*) echo "''${FAKE_READY:-}" ;;
      *transcribe*) echo "''${FAKE_FAILED:-}" ;;
    esac
  '';
  fakeOpen = writeShellScript "xdg-open" ''echo "OPEN $1" >>"$FAKE_LOG"'';
in
runCommand "meeting-notify-test" { nativeBuildInputs = [ meeting-notify ]; } ''
  failed() { echo "FAILED: $*"; cat "$FAKE_LOG" 2>/dev/null; exit 1; }
  export FAKE_LOG=$PWD/fake.log
  touch $FAKE_LOG
  base=$PWD/Meetings
  mkdir -p $base/inbox $base/transcripts $base/failed
  run() {
    meeting-notify --base-dir $base --state-file $PWD/state/seen.json \
      --notify-send ${fakeNotify} --open ${fakeOpen} --once
  }

  # --- First start: what's already there is not announced ---
  printf -- '---\ntitle: "Old meeting"\n---\n' >$base/transcripts/2026-10-01-old.md
  run
  [ -s $FAKE_LOG ] && failed "first start should be silent"
  grep -q old.md state/seen.json || failed "existing transcript not recorded as seen"

  # --- A new transcript, a failure with its log, one still being written ---
  printf -- '---\ntitle: "Call with \\"Sam\\""\ndate: 2026-10-31\n---\n' >$base/transcripts/2026-10-31-call.md
  echo .tmp >$base/transcripts/.2026-10-31-other.md.tmp
  echo audio >"$base/failed/Weekly sync.flac"
  printf 'whisperx exited 1\nboom\n' >"$base/failed/Weekly sync.flac.log"
  echo audio >$base/failed/no-log-yet.flac
  FAKE_READY=default FAKE_FAILED=retry run
  cat $FAKE_LOG
  grep -q 'NOTIFY .*“Call with "Sam"” is ready' $FAKE_LOG || failed "transcript title not announced"
  grep -q "OPEN $base/transcripts/2026-10-31-call.md" $FAKE_LOG || failed "click didn't open the transcript"
  grep -q 'Couldn’t transcribe “Weekly sync”' $FAKE_LOG || failed "failure not announced"
  grep -q 'whisperx exited 1' $FAKE_LOG || failed "failure reason missing"
  grep -q -- '--action=retry=Try again' $FAKE_LOG || failed "no Try again button"
  [ -f "$base/inbox/Weekly sync.flac" ] || failed "Try again didn't move the recording to the inbox"
  [ -e "$base/failed/Weekly sync.flac.log" ] && failed "log left behind after retry"
  grep -q no-log-yet $FAKE_LOG && failed "announced a failure before its log was written"
  grep -q 'other.md' $FAKE_LOG && failed "announced a hidden temp file"
  grep -q 'Old meeting' $FAKE_LOG && failed "re-announced an old transcript"

  # --- Nothing new: nothing announced ---
  lines=$(wc -l <$FAKE_LOG)
  rm $base/failed/no-log-yet.flac
  run
  [ "$(wc -l <$FAKE_LOG)" = "$lines" ] || failed "announced something twice"

  # --- The retried recording fails again: announced again; Open folder ---
  mv "$base/inbox/Weekly sync.flac" $base/failed/
  echo "unsupported file type" >"$base/failed/Weekly sync.flac.log"
  FAKE_FAILED=default run
  [ "$(grep -c 'Weekly sync' $FAKE_LOG)" -ge 2 ] || failed "second failure not announced"
  grep -q "OPEN $base/failed" $FAKE_LOG || failed "Open folder didn't open failed/"
  [ -f "$base/failed/Weekly sync.flac" ] || failed "Open folder moved the recording"

  # --- A dismissed notification does nothing ---
  printf -- '---\ntitle: "Dismissed"\n---\n' >$base/transcripts/2026-10-31-dismissed.md
  opens=$(grep -c OPEN $FAKE_LOG)
  run
  [ "$(grep -c OPEN $FAKE_LOG)" = "$opens" ] || failed "a dismissed notification opened something"

  echo "all meeting-notify checks passed"
  touch $out
''
