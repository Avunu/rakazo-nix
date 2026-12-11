"""Transcribe recordings dropped in <base>/inbox into Markdown transcripts.

Each audio or video file in the inbox goes through whisperx, becomes
<base>/transcripts/YYYY-MM-DD-<slug>.md (YAML frontmatter, then one
paragraph per speaker turn), and is filed in <base>/audio. A recording
whisperx can't handle, or a file that isn't audio, goes to <base>/failed
with a .log beside it, so the inbox always drains. Hidden files (partial
downloads) are left alone until they're renamed.

The Hugging Face token for speaker labels is read from a file and passed to
whisperx through HF_TOKEN, never on the command line. Without one, the
transcript has no speaker labels.

Every failure, of any kind, sends that one file to failed/ and the run goes
on. Runs until the inbox holds nothing it can take, so recordings dropped mid-run
are picked up too. Exits 1 if any recording failed.
"""

import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

MEDIA = {
    ".aac",
    ".flac",
    ".m4a",
    ".mkv",
    ".mov",
    ".mp3",
    ".mp4",
    ".oga",
    ".ogg",
    ".opus",
    ".wav",
    ".webm",
    ".wma",
}


def hms(seconds):
    s = int(seconds)
    return f"{s // 3600:02}:{s % 3600 // 60:02}:{s % 60:02}"


def slugify(text):
    return re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-") or "recording"


def free_path(directory, stem, suffix):
    """directory/stem+suffix, or stem-2, stem-3... if that's taken."""
    path = directory / f"{stem}{suffix}"
    n = 2
    while path.exists():
        path = directory / f"{stem}-{n}{suffix}"
        n += 1
    return path


def turns(segments):
    """Merges consecutive segments from the same speaker into (speaker, start, text)."""
    merged = []
    for seg in segments:
        text = seg.get("text", "").strip()
        if not text:
            continue
        speaker = seg.get("speaker")
        if merged and merged[-1][0] == speaker:
            merged[-1][2].append(text)
        else:
            merged.append((speaker, seg.get("start", 0.0), [text]))
    return [(speaker, start, " ".join(parts)) for speaker, start, parts in merged]


def render(result, title, recorded, source):
    segments = result.get("segments", [])
    speakers = sorted({s["speaker"] for s in segments if s.get("speaker")})
    duration = max((s.get("end", 0.0) for s in segments), default=0.0)
    # JSON strings are valid YAML scalars, and safe for any title.
    lines = [
        "---",
        f"title: {json.dumps(title)}",
        f"date: {recorded.date().isoformat()}",
        f"recorded: {json.dumps(recorded.isoformat(timespec='seconds'))}",
        f"source: {json.dumps(source)}",
        f"duration: {json.dumps(hms(duration))}",
        f"language: {result.get('language') or 'unknown'}",
        f"speakers: [{', '.join(json.dumps(s) for s in speakers)}]",
        # Diarization labels voices, not people; names go here by hand or agent.
        "attendees: []",
        "status: new",
        "---",
        "",
        f"# {title}",
        "",
    ]
    for speaker, start, text in turns(segments):
        if speaker:
            lines.append(f"**{speaker}** [{hms(start)}]: {text}")
        else:
            lines.append(f"[{hms(start)}] {text}")
        lines.append("")
    return "\n".join(lines)


def wait_until_settled(path, settle):
    """Waits until the file hasn't changed for `settle` seconds (still copying)."""
    while True:
        age = time.time() - path.stat().st_mtime
        if age >= settle:
            return
        time.sleep(settle - age)


def fail(path, failed_dir, message):
    target = free_path(failed_dir, path.stem, path.suffix)
    shutil.move(path, target)
    target.with_name(target.name + ".log").write_text(message)
    last = (message.strip().splitlines() or ["(no output)"])[-1]
    print(f"failed: {path.name} -> {target}: {last}", file=sys.stderr)


def transcribe(path, args, env, dirs):
    if path.suffix.lower() not in MEDIA:
        raise ValueError(f"unsupported file type: {path.suffix or '(none)'}")
    wait_until_settled(path, args.settle)
    recorded = datetime.datetime.fromtimestamp(path.stat().st_mtime).astimezone()
    with tempfile.TemporaryDirectory() as out:
        cmd = [
            args.whisperx,
            str(path),
            "--model",
            args.model,
            "--device",
            "cpu",
            "--compute_type",
            "int8",
            "--output_format",
            "json",
            "--output_dir",
            out,
        ]
        if args.language:
            cmd += ["--language", args.language]
        if "HF_TOKEN" in env:
            cmd.append("--diarize")
        proc = subprocess.run(cmd, env=env, capture_output=True, text=True, check=False)
        result_file = Path(out) / f"{path.stem}.json"
        if proc.returncode != 0 or not result_file.exists():
            raise RuntimeError(
                f"whisperx exited {proc.returncode}\n{proc.stdout}\n{proc.stderr}"
            )
        try:
            result = json.loads(result_file.read_text())
        except json.JSONDecodeError as e:
            raise RuntimeError(f"whisperx wrote unreadable JSON: {e}") from e

    title = re.sub(r"[_-]+", " ", path.stem).strip() or "Recording"
    audio = free_path(dirs["audio"], path.stem, path.suffix)
    transcript = free_path(
        dirs["transcripts"],
        f"{recorded.date().isoformat()}-{slugify(path.stem)}",
        ".md",
    )
    text = render(result, title, recorded, f"audio/{audio.name}")
    # Written whole then renamed, so readers never see half a transcript, and
    # before the recording moves, so a failed write leaves it to retry.
    tmp = transcript.with_name(f".{transcript.name}.tmp")
    tmp.write_text(text)
    tmp.rename(transcript)
    shutil.move(path, audio)
    print(f"transcribed: {audio.name} -> {transcript}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base-dir", required=True, type=Path)
    parser.add_argument("--whisperx", default="whisperx")
    parser.add_argument("--model", default="small")
    parser.add_argument("--language", default=None)
    parser.add_argument("--hf-token-file", type=Path, default=None)
    parser.add_argument(
        "--settle",
        type=float,
        default=30.0,
        help="seconds a file must sit unchanged before it's transcribed",
    )
    args = parser.parse_args()

    dirs = {
        name: args.base_dir / name
        for name in ("inbox", "audio", "transcripts", "failed")
    }
    for d in dirs.values():
        d.mkdir(parents=True, exist_ok=True)

    env = dict(os.environ)
    env.pop("HF_TOKEN", None)
    if args.hf_token_file and args.hf_token_file.exists():
        token = args.hf_token_file.read_text().strip()
        if token:
            env["HF_TOKEN"] = token

    ok = True
    stuck = set()  # files that failed and couldn't even be moved to failed/
    while True:
        pending = sorted(
            p
            for p in dirs["inbox"].iterdir()
            if p.is_file() and not p.name.startswith(".") and p not in stuck
        )
        if not pending:
            break
        for path in pending:
            try:
                transcribe(path, args, env, dirs)
            except Exception as e:  # noqa: BLE001 - one bad file must not stop the batch
                ok = False
                try:
                    fail(path, dirs["failed"], f"{e}\n")
                except OSError as move_error:
                    # Gone (deleted mid-run) or unmovable: leave it, don't spin.
                    print(
                        f"failed: {path.name}: {e}; and couldn't file it: {move_error}",
                        file=sys.stderr,
                    )
                    stuck.add(path)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
