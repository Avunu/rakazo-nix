# Runs meeting-transcribe against a fake whisperx and asserts on the
# transcripts it writes and where it files each recording.
{
  runCommand,
  writeShellScript,
  meeting-transcribe,
}:
let
  # Stands in for whisperx: logs its arguments and environment, then writes
  # <stem>.json into --output_dir from the fixture the audio file names.
  # An audio file containing "fail" makes it exit 1.
  fakeWhisperx = writeShellScript "whisperx" ''
    audio=$1; shift
    echo "ARGS $audio $*" >>"$FAKE_LOG"
    out=.
    while [ $# -gt 0 ]; do
      case $1 in --output_dir) out=$2; shift ;; esac
      shift
    done
    echo "TOKEN ''${HF_TOKEN:-none}" >>"$FAKE_LOG"
    fixture=$(cat "$audio")
    [ "$fixture" = fail ] && { echo "boom" >&2; exit 1; }
    [ "$fixture" = garbage ] && { echo "not json" >"$out/$(basename "''${audio%.*}").json"; exit 0; }
    stem=$(basename "$audio"); stem=''${stem%.*}
    cp "$FIXTURES/$fixture.json" "$out/$stem.json"
  '';
in
runCommand "meeting-transcribe-test" { nativeBuildInputs = [ meeting-transcribe ]; } ''
  failed() { echo "FAILED: $*"; exit 1; }
  export FIXTURES=$PWD/fixtures FAKE_LOG=$PWD/fake.log
  mkdir fixtures
  # Two speakers; SPEAKER_00's first two segments belong in one paragraph.
  cat >fixtures/diarized.json <<'EOF'
  {"language": "en", "segments": [
    {"start": 1.2, "end": 4.0, "text": " Welcome everyone.", "speaker": "SPEAKER_00"},
    {"start": 4.1, "end": 7.5, "text": " Let's start with the proofs.", "speaker": "SPEAKER_00"},
    {"start": 8.0, "end": 3725.0, "text": " I'll send them Friday.", "speaker": "SPEAKER_01"}
  ]}
  EOF
  # No diarization: segments carry no speaker.
  cat >fixtures/plain.json <<'EOF'
  {"language": "en", "segments": [
    {"start": 0.0, "end": 2.0, "text": " Just me talking."},
    {"start": 2.5, "end": 5.0, "text": " Still me."}
  ]}
  EOF

  base=$PWD/Meetings
  mkdir -p $base/inbox
  echo diarized >"$base/inbox/Weekly Sync_LC.m4a"
  echo plain >$base/inbox/voice-memo.wav
  echo fail >$base/inbox/broken.mp3
  echo garbage >$base/inbox/garbled.ogg
  echo hello >$base/inbox/notes.txt
  echo partial >$base/inbox/.download.m4a.part
  touch -d 2026-10-08T14:03:00 "$base/inbox/Weekly Sync_LC.m4a" $base/inbox/voice-memo.wav
  echo secret-token >hf-token

  run() {
    meeting-transcribe --base-dir $base --whisperx ${fakeWhisperx} \
      --model small --language en --settle 0 "$@"
  }

  # One broken file makes the run fail, after the others are done.
  if run --hf-token-file $PWD/hf-token; then failed "a failed recording should fail the run"; fi

  # --- The diarized meeting ---
  t=$base/transcripts/2026-10-08-weekly-sync-lc.md
  [ -f $t ] || { ls -R $base; failed "diarized transcript missing"; }
  cat $t
  grep -qx -- '---' $t || failed "no frontmatter"
  grep -qx 'title: "Weekly Sync LC"' $t || failed "title"
  grep -qx 'date: 2026-10-08' $t || failed "date"
  grep -q '^recorded: "2026-10-08T14:03:00' $t || failed "recorded timestamp"
  grep -qx 'source: "audio/Weekly Sync_LC.m4a"' $t || failed "source"
  grep -qx 'duration: "01:02:05"' $t || failed "duration"
  grep -qx 'language: en' $t || failed "language"
  grep -qx 'speakers: \["SPEAKER_00", "SPEAKER_01"\]' $t || failed "speakers"
  grep -qx 'attendees: \[\]' $t || failed "attendees placeholder for names"
  grep -qx 'status: new' $t || failed "status"
  grep -qx '# Weekly Sync LC' $t || failed "heading"
  grep -qx "\*\*SPEAKER_00\*\* \[00:00:01\]: Welcome everyone. Let's start with the proofs." $t \
    || failed "same-speaker segments should merge into one paragraph"
  grep -qx "\*\*SPEAKER_01\*\* \[00:00:08\]: I'll send them Friday." $t || failed "second speaker"

  # --- The undiarized memo ---
  p=$base/transcripts/2026-10-08-voice-memo.md
  [ -f $p ] || failed "plain transcript missing"
  grep -qx 'speakers: \[\]' $p || failed "plain speakers"
  grep -qx '\[00:00:00\] Just me talking. Still me.' $p || failed "plain body"
  grep -q 'SPEAKER' $p && failed "plain transcript should have no speaker labels"

  # --- Filing ---
  [ -f "$base/audio/Weekly Sync_LC.m4a" ] || failed "transcribed audio not filed"
  [ -f $base/audio/voice-memo.wav ] || failed "memo not filed"
  [ -f $base/failed/broken.mp3 ] || failed "broken recording not moved to failed/"
  grep -q boom $base/failed/broken.mp3.log || failed "failure log should hold whisperx stderr"
  [ -f $base/failed/garbled.ogg ] || failed "unreadable whisperx output should fail the file, not the run"
  grep -qi json $base/failed/garbled.ogg.log || failed "garbled log should name the JSON error"
  [ -f $base/failed/notes.txt ] || failed "unsupported file not moved to failed/"
  grep -qi unsupported $base/failed/notes.txt.log || failed "unsupported file log"
  [ -f $base/inbox/.download.m4a.part ] || failed "hidden partial download should be left alone"
  [ "$(ls $base/inbox)" = "" ] || failed "inbox should hold only hidden files"

  # --- What whisperx was asked ---
  cat $FAKE_LOG
  grep -q -- '--diarize' $FAKE_LOG || failed "token present: should diarize"
  grep -q -- '--output_format json' $FAKE_LOG || failed "json output"
  grep -q -- '--model small' $FAKE_LOG || failed "model"
  grep -q -- '--compute_type int8' $FAKE_LOG || failed "int8 on CPU"
  grep -qx 'TOKEN secret-token' $FAKE_LOG || failed "token goes in through HF_TOKEN"
  grep '^ARGS' $FAKE_LOG | grep -q secret-token && failed "token must never be on argv"

  # --- Without a token: no diarization; a name clash gets a suffix ---
  : >$FAKE_LOG
  echo plain >$base/inbox/voice-memo.wav
  touch -d 2026-10-08T15:00:00 $base/inbox/voice-memo.wav
  run || failed "a clean run should succeed"
  grep -q -- '--diarize' $FAKE_LOG && failed "no token: should not diarize"
  grep -qx 'TOKEN none' $FAKE_LOG || failed "no token in env"
  [ -f $base/transcripts/2026-10-08-voice-memo-2.md ] || failed "transcript name clash"
  [ -f $base/audio/voice-memo-2.wav ] || failed "audio name clash"
  grep -qx 'source: "audio/voice-memo-2.wav"' $base/transcripts/2026-10-08-voice-memo-2.md \
    || failed "source should point at the renamed audio"

  # An empty inbox is a no-op success.
  run || failed "empty inbox"

  echo "all meeting-transcribe tests passed"
  touch $out
''
