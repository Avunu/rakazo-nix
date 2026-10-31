# meeting-record builds through shellcheck. Capture needs a live PipeWire
# session, so that's tested by hand; this checks what the bar reads (status)
# and that the bar plugin ships where Noctalia's path source looks.
{
  runCommand,
  meeting-record,
}:
runCommand "meeting-record-test" { nativeBuildInputs = [ meeting-record ]; } ''
  failed() { echo "FAILED: $*"; exit 1; }
  export MEETINGS_DIR=$PWD/Meetings MEETING_RECORD_STATE=$PWD/state
  mkdir -p $MEETINGS_DIR/inbox $MEETINGS_DIR/failed

  got=$(meeting-record-status)
  [ "$got" = "idle 0 0 0 $MEETINGS_DIR" ] || failed "idle, empty: got '$got'"
  [ -e state/pids ] && failed "status started a recording"

  # Queued: visible files in the inbox. Failed: recordings, not their logs.
  echo a >"$MEETINGS_DIR/inbox/Call with Sam.flac"
  echo b >$MEETINGS_DIR/inbox/.partial.m4a
  echo c >$MEETINGS_DIR/failed/broken.mp3
  echo d >$MEETINGS_DIR/failed/broken.mp3.log
  got=$(meeting-record status)
  [ "$got" = "idle 0 1 1 $MEETINGS_DIR" ] || failed "counts: got '$got'"

  # Recording, started 75 seconds ago.
  mkdir -p state
  echo "1 2" >state/pids
  printf '%s\n%s\n\n' 2026-10-31-141500 "$(($(date +%s) - 75))" >state/meta
  got=$(meeting-record-status)
  case $got in
    "recording 75 1 1 $MEETINGS_DIR" | "recording 76 1 1 $MEETINGS_DIR") ;;
    *) failed "recording: got '$got'" ;;
  esac

  touch state/saving
  got=$(meeting-record-status)
  [ "''${got%% *}" = saving ] || failed "saving: got '$got'"

  p=${meeting-record}/share/noctalia-plugins/meeting-recorder
  grep -qx 'id = "rakazo/meeting-recorder"' $p/plugin.toml || failed "plugin manifest missing"
  [ -f $p/widget.luau ] || failed "plugin widget missing"
  [ -x ${meeting-record}/bin/meeting-record ] || failed "meeting-record missing"

  echo "all meeting-record checks passed"
  touch $out
''
