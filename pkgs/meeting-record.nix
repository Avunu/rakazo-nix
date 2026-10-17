{
  writeShellApplication,
  coreutils,
  ffmpeg-headless,
  gnused,
  libnotify,
  pipewire,
  util-linux,
  wireplumber,
  # What the module configured; MEETINGS_DIR overrides it.
  baseDir ? "$HOME/Meetings",
}:
writeShellApplication {
  name = "meeting-record";
  runtimeInputs = [
    coreutils
    ffmpeg-headless
    gnused
    libnotify
    pipewire
    util-linux
    wireplumber
  ];
  text = ''
    # Toggle a bot-free meeting recording. The first run starts two PipeWire
    # captures: the default mic, and the monitor of the default output (a copy
    # of whatever the call plays). The second run stops them, mixes both into
    # one FLAC and moves it into the inbox for meeting-transcribe.
    # Usage: meeting-record [slug]

    base=''${MEETINGS_DIR:-${baseDir}}
    state=''${MEETING_RECORD_STATE:-''${XDG_RUNTIME_DIR:-/tmp}/meeting-record}
    work=$base/.recording

    notify() {
      notify-send "Meeting recorder" "$1" 2>/dev/null || true
      echo "$1"
    }

    if [[ -f $state/pids ]]; then
      read -r -a pids <"$state/pids"
      read -r slug stamp <"$state/meta"
      kill -INT "''${pids[@]}" 2>/dev/null || true
      while kill -0 "''${pids[@]}" 2>/dev/null; do sleep 0.2; done
      rm -f "$state/pids"

      # The transcriber adds the date itself and suffixes -2 on clashes.
      name="$slug.flac"
      # Mixed outside the inbox: a write there wakes the transcriber early,
      # and the rename then lands while it runs, so that trigger is lost.
      tmp="$work/$name"
      # Even out each track's loudness, then 16 kHz mono, what whisperx uses.
      ffmpeg -hide_banner -loglevel error -y \
        -i "$work/$stamp-mic.wav" -i "$work/$stamp-sys.wav" \
        -filter_complex "[0]dynaudnorm[m];[1]dynaudnorm[s];[m][s]amix=inputs=2:normalize=0,aresample=16000[out]" \
        -map "[out]" -ac 1 -c:a flac "$tmp"
      # Same filesystem, so the file appears in the inbox whole, in one step.
      mv "$tmp" "$base/inbox/$name"
      rm -f "$work/$stamp-mic.wav" "$work/$stamp-sys.wav" "$state/meta"
      notify "Saved $name to the inbox"
      exit 0
    fi

    slug=''${1:-meeting}
    stamp=$(date +%F-%H%M%S)
    # Fixed at the start: switching to a headset mid-call isn't followed.
    sink=$(wpctl inspect @DEFAULT_AUDIO_SINK@ | sed -n 's/.*node.name = "\(.*\)"/\1/p')
    if [[ -z $sink ]]; then
      notify "No default audio output found; is PipeWire running?"
      exit 1
    fi
    mkdir -p "$state" "$work" "$base/inbox"

    setsid pw-record "$work/$stamp-mic.wav" </dev/null >/dev/null 2>&1 &
    mic=$!
    setsid pw-record --target "$sink" -P '{ stream.capture.sink = true }' \
      "$work/$stamp-sys.wav" </dev/null >/dev/null 2>&1 &
    sys=$!
    echo "$mic $sys" >"$state/pids"
    echo "$slug $stamp" >"$state/meta"
    notify "Recording (mic + $sink). Run again to stop. Tell everyone it's recorded."
  '';
}
