"""Desktop notifications for new transcripts and failed recordings.

Watches <base>/transcripts and <base>/failed. A new transcript gets "<title>
is ready", and clicking it opens the transcript. A recording that couldn't be
transcribed gets the reason and a "Try again" button that moves it back to the
inbox. Runs as the desktop user, outside the transcriber's sandbox, which
can't reach the desktop on purpose.

What's been announced is kept in a state file, so a restart doesn't repeat
anything. With no state file, everything already there counts as announced:
the first start is silent.
"""

import argparse
import json
import shutil
import subprocess
import threading
import time
from pathlib import Path

APP = "Meetings"


def title_of(transcript):
    """The frontmatter title (a JSON string), or the file name."""
    try:
        with transcript.open() as f:
            for _, line in zip(range(12), f):
                if line.startswith("title: "):
                    return json.loads(line[len("title: ") :])
    except (OSError, ValueError):
        pass
    return transcript.stem


def free_path(directory, name):
    path = directory / name
    stem, suffix, n = path.stem, path.suffix, 2
    while path.exists():
        path = directory / f"{stem}-{n}{suffix}"
        n += 1
    return path


class Notifier:
    def __init__(self, args):
        self.base = args.base_dir
        self.state_file = args.state_file
        self.notify_send = args.notify_send
        self.opener = args.open
        self.threads = []

    def current(self):
        """Ready items, as paths relative to base. A failed recording counts
        once its .log is written, so the notification can say why."""
        items = set()
        for p in (self.base / "transcripts").glob("*.md"):
            if not p.name.startswith("."):
                items.add(f"transcripts/{p.name}")
        for p in (
            (self.base / "failed").iterdir() if (self.base / "failed").is_dir() else []
        ):
            if (
                p.is_file()
                and not p.name.startswith(".")
                and p.suffix != ".log"
                and p.with_name(p.name + ".log").exists()
            ):
                items.add(f"failed/{p.name}")
        return items

    def load(self):
        try:
            return set(json.loads(self.state_file.read_text()))
        except (OSError, ValueError):
            return None

    def save(self, seen):
        self.state_file.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.state_file.with_name(self.state_file.name + ".tmp")
        tmp.write_text(json.dumps(sorted(seen)))
        tmp.rename(self.state_file)

    def ask(self, summary, body, actions):
        """Shows a notification and waits; returns the action clicked, or ""."""
        cmd = [self.notify_send, "--app-name", APP, "--wait"]
        cmd += [f"--action={key}={label}" for key, label in actions]
        try:
            proc = subprocess.run(
                cmd + [summary, body], capture_output=True, text=True, check=False
            )
        except OSError:
            return ""
        return proc.stdout.strip()

    def transcript_ready(self, path):
        choice = self.ask(
            f"“{title_of(path)}” is ready",
            "Your meeting transcript is written. Click to open it.",
            [("default", "Open"), ("open", "Open")],
        )
        if choice in ("default", "open"):
            subprocess.Popen([self.opener, str(path)])

    def recording_failed(self, path):
        log = path.with_name(path.name + ".log")
        try:
            lines = log.read_text().strip().splitlines()
            reason = lines[0][:200] if lines else "no reason was recorded"
        except OSError:
            reason = "no reason was recorded"
        choice = self.ask(
            f"Couldn’t transcribe “{path.stem}”",
            f"{reason}\nThe recording is safe. Try again, or open the folder.",
            [("retry", "Try again"), ("default", "Open folder")],
        )
        if choice == "retry" and path.exists():
            shutil.move(path, free_path(self.base / "inbox", path.name))
            log.unlink(missing_ok=True)
        elif choice == "default":
            subprocess.Popen([self.opener, str(path.parent)])

    def announce(self, item):
        path = self.base / item
        handler = (
            self.transcript_ready
            if item.startswith("transcripts/")
            else self.recording_failed
        )
        # Each notification waits for a click, so each gets its own thread.
        t = threading.Thread(target=handler, args=(path,), daemon=True)
        t.start()
        self.threads.append(t)

    def scan(self, seen):
        now = self.current()
        if seen is None:
            seen = now
        for item in sorted(now - seen):
            self.announce(item)
        # Only what's there now: a recording that fails again after a retry is
        # new again, and so is a transcript rewritten after a deletion.
        self.save(now)
        return now


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base-dir", required=True, type=Path)
    parser.add_argument("--state-file", required=True, type=Path)
    parser.add_argument("--notify-send", default="notify-send")
    parser.add_argument("--open", default="xdg-open")
    parser.add_argument("--interval", type=float, default=3.0)
    parser.add_argument(
        "--once",
        action="store_true",
        help="scan once, wait for every notification, and exit (for tests)",
    )
    args = parser.parse_args()

    notifier = Notifier(args)
    seen = notifier.load()
    while True:
        seen = notifier.scan(seen)
        if args.once:
            for t in notifier.threads:
                t.join()
            return
        notifier.threads = [t for t in notifier.threads if t.is_alive()]
        time.sleep(args.interval)


if __name__ == "__main__":
    main()
