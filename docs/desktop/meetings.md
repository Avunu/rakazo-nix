---
title: Meeting transcripts
description: Record meetings on your machine and turn them into Markdown transcripts.
nav_title: Meetings
order: 13
tags: [desktop, meetings]
updated: 2026-12-11
---

The desktop module, `nixosModules.desktop`, also turns recordings into Markdown transcripts the bots
can read (`meetings.enable`). It installs `meeting-record`, which records a call with no bot joining it
(your mic plus whatever the speakers play, through PipeWire). It also runs a background service
that transcribes anything you drop in `~/Meetings/inbox` with whisperx. Everything runs on this
machine. The first run downloads the speech models (about 1 GB for `small`) from Hugging Face.

```nix
imports = [ inputs.rakazo-nix.nixosModules.desktop ];
services.rakazo-nix.meetings = {
  enable = true;
  user = "your-user";
  # Optional, for speaker labels: a Hugging Face read token, after accepting the
  # terms of pyannote/speaker-diarization-community-1 on huggingface.co.
  # hfTokenFile = "/var/lib/meetings/hf-token";   # root-only is fine
};
```

The folder:

- `inbox/`: drop recordings here (audio or video). A new file starts a run within seconds, once
  it has sat unchanged for 30 seconds. Hidden files like `.part` downloads are left until they're
  renamed. A timer also checks every hour.
- `transcripts/`: `2026-10-08-weekly-sync.md`, with YAML frontmatter (title, date, duration,
  speakers, `status: new`) and then one paragraph per speaker turn. Agents read this folder only.
- `audio/`: each recording after it's transcribed.
- `failed/`: anything whisperx couldn't read, or that isn't audio, with a `.log` beside it. Move
  it back to `inbox/` to retry.

A transcript's date is the recording file's modified time. `mv` keeps it, but a plain `cp` makes
it today, so use `cp -p`. `speakers` are voice labels (`SPEAKER_00`), not names. `attendees` starts
empty for you or an agent to fill in. `duration` runs to the last words spoken.

To record a call, click the microphone in the bar (or run `meeting-record`, or bind it to a
key). The button turns red with a timer. Click again to stop, and a box asks for a name: type one
or pick a recent meeting, and Enter or Escape keeps "Meeting Oct 31, 2:15 PM". The recording
lands in `inbox/` under that name and is transcribed from there. When the transcript is
written, a notification says so, and clicking it opens the transcript. A recording that fails
gets a notification with the reason and a **Try again** button. `meeting-record start "Weekly
sync"` names it up front and skips the box. If you plug in a headset mid-call, the recording
follows it.

The bar button is a Noctalia plugin installed with the module. Turn it on once:

```sh
noctalia msg plugins source add meetings path /run/current-system/sw/share/noctalia-plugins
noctalia msg plugins enable rakazo/meeting-recorder
```

Then add it in Settings → Bar, or put `[widget.meetings]` with `type =
"rakazo/meeting-recorder:recorder"` in `~/.local/state/noctalia/settings.toml` and list
`"meetings"` in a bar. Right-click opens the transcripts folder. The notifications come from
`meeting-notify`, a user service in the desktop session (`recorder.notify.enable`,
`journalctl --user -u meeting-notify`). Set `recorder.voiceModel` to a Piper voice to hear "let
everyone know this call is being recorded" when recording starts.

`journalctl -u meeting-transcribe` shows each run. Transcription runs at idle priority, so it
won't slow a call down. On a laptop CPU, `small` takes roughly as long as the recording. Set
`model = "medium"` for better accuracy at several times the time. The service can write only the
meetings folder and can't see the rest of `/home`.

Some places require everyone on a call to agree to be recorded. Say so at the start.
