# Boots the meetings module with a fake whisperx and drives it the way it
# runs for real: a file dropped in the inbox starts the path unit, the
# service runs as the user under its sandbox, reads the token as a root-only
# credential, and leaves a transcript.
{
  testers,
  writeShellScriptBin,
  meetingsModule,
}:
let
  # Stands in for whisperx: records whether it got the token and whether it
  # could write outside the meetings folder, then writes one
  # diarized segment as <stem>.json into --output_dir.
  fakeWhisperx = writeShellScriptBin "whisperx" ''
    audio=$1; shift
    while [ $# -gt 0 ]; do
      case $1 in --output_dir) out=$2; shift ;; esac
      shift
    done
    if touch /home/alice/escape 2>/dev/null; then escaped=yes; else escaped=no; fi
    # whisperx's aligner loads this, and downloads it to ~/nltk_data if missing.
    if [ -d "$NLTK_DATA/tokenizers/punkt_tab/english" ]; then punkt=yes; else punkt=no; fi
    echo "token=''${HF_TOKEN:-none} hf_home=$HF_HOME escaped=$escaped punkt=$punkt" \
      >/home/alice/Meetings/.cache/fake-env
    stem=$(basename "$audio"); stem=''${stem%.*}
    echo '{"language":"en","segments":[{"start":0,"end":3,"text":" Hello Rakazo.","speaker":"SPEAKER_00"}]}' \
      >"$out/$stem.json"
  '';
in
testers.runNixOSTest {
  name = "meetings-service";
  nodes.machine = {
    imports = [ meetingsModule ];
    users.users.alice = {
      isNormalUser = true;
    };
    environment.etc."meetings-hf-token" = {
      text = "hf_secret";
      mode = "0400";
    };
    services.meetings = {
      enable = true;
      user = "alice";
      whisperx = fakeWhisperx;
      hfTokenFile = "/etc/meetings-hf-token";
      # The real AppImage is big; its build is checked on its own.
      openwhispr.enable = false;
    };
  };
  testScript = ''
    machine.wait_for_unit("meeting-transcribe.path")
    machine.succeed("stat -c '%U %a' /home/alice/Meetings/inbox | grep -x 'alice 700'")

    machine.succeed("su alice -c 'echo audio > /home/alice/Meetings/inbox/standup.m4a'")
    machine.wait_until_succeeds("ls /home/alice/Meetings/transcripts/*-standup.md", timeout=120)

    t = machine.succeed("cat /home/alice/Meetings/transcripts/*-standup.md")
    print(t)
    assert "**SPEAKER_00** [00:00:00]: Hello Rakazo." in t
    assert 'source: "audio/standup.m4a"' in t
    machine.succeed("test -f /home/alice/Meetings/audio/standup.m4a")
    machine.succeed("test -z \"$(ls /home/alice/Meetings/inbox)\"")
    machine.succeed("stat -c %U /home/alice/Meetings/transcripts/*-standup.md | grep -x alice")

    env = machine.succeed("cat /home/alice/Meetings/.cache/fake-env")
    assert "token=hf_secret" in env, env
    assert "hf_home=/home/alice/Meetings/.cache/huggingface" in env, env
    assert "punkt=yes" in env, env

    # The sandbox: the rest of alice's home is hidden from the run.
    assert "escaped=no" in env, env
    machine.fail("test -e /home/alice/escape")
  '';
}
