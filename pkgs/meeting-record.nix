{
  lib,
  writeShellApplication,
  symlinkJoin,
  coreutils,
  ffmpeg-headless,
  findutils,
  gawk,
  gnused,
  libnotify,
  pipewire,
  piper-tts,
  util-linux,
  wireplumber,
  # What the module configured; MEETINGS_DIR overrides it.
  baseDir ? "$HOME/Meetings",
  # A Piper .onnx voice that speaks the consent reminder; null for none.
  voiceModel ? null,
}:
let
  recorder = writeShellApplication {
    name = "meeting-record";
    runtimeInputs = [
      coreutils
      ffmpeg-headless
      findutils
      gawk
      gnused
      libnotify
      pipewire
      util-linux
      wireplumber
    ]
    ++ lib.optional (voiceModel != null) piper-tts;
    text = ''
      # Bot-free meeting recording. `start` runs two PipeWire captures: the
      # default mic, and the monitor of the default output (a copy of whatever
      # the call plays). `stop` ends them, asks for a name, mixes both into one
      # FLAC and moves it into the inbox for meeting-transcribe.
      # Usage: meeting-record [toggle|start [name]|stop|status]
      #        meeting-record <name>   (old form: toggle, naming a new recording)
      # status prints "<idle|recording|saving> <seconds recording> <queued>
      # <failed> <meetings folder>" for the bar.

      base=''${MEETINGS_DIR:-${baseDir}}
      state=''${MEETING_RECORD_STATE:-''${XDG_RUNTIME_DIR:-/tmp}/meeting-record}
      work=$base/.recording
      voice=${if voiceModel == null then "" else lib.escapeShellArg voiceModel}

      notify() {
        notify-send -a "Meeting recorder" -i audio-input-microphone "Meeting recorder" "$1" 2>/dev/null || true
        echo "$1"
      }

      count() {
        find "$1" -maxdepth 1 -type f ! -name '.*' "''${@:2}" 2>/dev/null | wc -l
      }

      status() {
        local now=idle elapsed=0 started
        if [[ -f $state/saving ]]; then
          now=saving
        elif [[ -f $state/pids ]]; then
          now=recording
          started=$(sed -n 2p "$state/meta" 2>/dev/null)
          elapsed=$(($(date +%s) - ''${started:-$(date +%s)}))
        fi
        echo "$now $elapsed $(count "$base/inbox") $(count "$base/failed" ! -name '*.log') $base"
      }

      # Names of recent meetings, newest first, offered when naming a new one.
      recent_titles() {
        find "$base/transcripts" -maxdepth 1 -name '*.md' ! -name '.*' -printf '%T@ %p\n' 2>/dev/null \
          | sort -rn | head -n 30 | cut -d' ' -f2- \
          | while read -r f; do head -n 3 "$f" | sed -n 's/^title: "\(.*\)"$/\1/p'; done \
          | sed '/^Meeting [A-Z][a-z][a-z] [0-9]/d' | awk '!seen[$0]++' | head -n 6
      }

      ask_name() {
        local default=$1 choice=""
        # Noctalia's launcher: Enter on no match returns the typed text, and
        # Escape returns nothing, which keeps the default. Never a discard.
        if command -v noctalia >/dev/null && [[ -n ''${WAYLAND_DISPLAY:-} ]]; then
          local code=0
          choice=$({ echo "$default"; recent_titles; } \
            | timeout 300 noctalia dmenu -p "Name this recording (Enter keeps the date)" 2>/dev/null) || code=$?
          # Killing dmenu leaves the launcher on screen; close it too.
          [[ $code == 124 ]] && noctalia msg panel-close launcher >/dev/null 2>&1
        fi
        # No slashes or leading dots: it becomes a file name in the inbox.
        choice=$(printf '%s' "$choice" | head -n 1 | tr -d '/' | sed 's/^[. ]*//; s/[ ]*$//' | cut -c1-80)
        echo "''${choice:-$default}"
      }

      say() {
        [[ -n $voice ]] || return 0
        (
          wav=$(mktemp --suffix .wav)
          printf '%s' "$1" | piper -m "$voice" -f "$wav" >/dev/null 2>&1 && pw-play "$wav" 2>/dev/null
          rm -f "$wav"
        ) </dev/null >/dev/null 2>&1 9>&- &
      }

      lock() {
        mkdir -p "$state"
        exec 9>"$state/lock"
        flock -n 9 || { notify "Still saving the last recording; try again in a moment."; exit 1; }
      }

      start() {
        lock
        [[ -f $state/pids ]] && { notify "Already recording."; exit 0; }
        if ! wpctl inspect @DEFAULT_AUDIO_SOURCE@ >/dev/null 2>&1; then
          notify "No microphone found. Plug one in and try again."
          exit 1
        fi
        if ! wpctl inspect @DEFAULT_AUDIO_SINK@ >/dev/null 2>&1; then
          notify "No speakers or headset found; is PipeWire running?"
          exit 1
        fi
        mkdir -p "$work" "$base/inbox"
        local stamp started
        stamp=$(date +%F-%H%M%S)
        started=$(date +%s)
        # Neither capture names a device, so WirePlumber links each to the
        # current default and moves it when the default changes (a headset
        # plugged in mid-call). 9>&-: the captures mustn't hold the lock, or
        # stop finds it taken for as long as they run.
        setsid pw-record "$work/$stamp-mic.wav" </dev/null >/dev/null 2>&1 9>&- &
        local mic=$!
        setsid pw-record -P '{ stream.capture.sink = true }' \
          "$work/$stamp-sys.wav" </dev/null >/dev/null 2>&1 9>&- &
        local sys=$!
        echo "$mic $sys" >"$state/pids"
        printf '%s\n%s\n%s\n' "$stamp" "$started" "''${1:-}" >"$state/meta"
        notify "Recording. Tell everyone this call is being recorded."
        say "Recording started. Let everyone know this call is being recorded."
      }

      stop() {
        lock
        [[ -f $state/pids ]] || { notify "Not recording."; exit 0; }
        local pids stamp started name
        read -r -a pids <"$state/pids"
        { read -r stamp; read -r started; read -r name || true; } <"$state/meta"
        touch "$state/saving"
        trap 'rm -f "$state/saving"' EXIT
        # Captures end before the name prompt, so a slow answer adds nothing.
        kill -INT "''${pids[@]}" 2>/dev/null || true
        while kill -0 "''${pids[@]}" 2>/dev/null; do sleep 0.2; done
        rm -f "$state/pids"

        if [[ -z $name ]]; then
          name=$(ask_name "Meeting $(date -d "@$started" '+%b %-d, %-I:%M %p')")
        fi
        # The transcriber adds the date itself and suffixes -2 on clashes;
        # the inbox has to avoid them itself.
        local target=$base/inbox/$name.flac n=2
        while [[ -e $target ]]; do target="$base/inbox/$name-$n.flac"; n=$((n + 1)); done
        # Mixed outside the inbox: a write there wakes the transcriber early,
        # and the rename then lands while it runs, so that trigger is lost.
        local tmp=$work/$stamp.flac
        # Even out each track's loudness, then 16 kHz mono, what whisperx uses.
        if ! ffmpeg -hide_banner -loglevel error -y \
          -i "$work/$stamp-mic.wav" -i "$work/$stamp-sys.wav" \
          -filter_complex "[0]dynaudnorm[m];[1]dynaudnorm[s];[m][s]amix=inputs=2:normalize=0,aresample=16000[out]" \
          -map "[out]" -ac 1 -c:a flac "$tmp"; then
          notify "Couldn't save \"$name\". The raw audio is kept in $work."
          exit 1
        fi
        # Same filesystem, so the file appears in the inbox whole, in one step.
        mv "$tmp" "$target"
        rm -f "$work/$stamp-mic.wav" "$work/$stamp-sys.wav" "$state/meta"
        notify "Saved \"$name\". You'll get a notification when the transcript is ready."
      }

      case ''${1:-toggle} in
        status) status ;;
        start) start "''${2:-}" ;;
        stop) stop ;;
        toggle) if [[ -f $state/pids ]]; then stop; else start "''${2:-}"; fi ;;
        *) if [[ -f $state/pids ]]; then stop; else start "$1"; fi ;;
      esac
    '';
  };

  # Its own command, so a bar polling for status can never start a recording
  # through an older meeting-record that read any argument as a name.
  status = writeShellApplication {
    name = "meeting-record-status";
    text = "exec ${recorder}/bin/meeting-record status";
  };
in
symlinkJoin {
  name = "meeting-record";
  paths = [
    recorder
    status
  ];
  # The Noctalia bar button, for a `path` plugin source at
  # /run/current-system/sw/share/noctalia-plugins.
  postBuild = ''
    mkdir -p $out/share/noctalia-plugins
    cp -r ${../noctalia-plugins/meeting-recorder} $out/share/noctalia-plugins/meeting-recorder
  '';
  meta = {
    mainProgram = "meeting-record";
    license = lib.licenses.mit;
  };
}
