"""The policy as CI runs it: real git, real committed, this repository's committed.toml."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest
from rakazo_nix_tools.cli import main

CONFIG = Path(
    os.environ.get("RAKAZO_NIX_COMMITTED_TOML")
    or Path(__file__).parents[3] / "committed.toml"
)


def git(*args: str) -> str:
    return subprocess.run(
        ["git", *args], check=True, capture_output=True, text=True
    ).stdout.strip()


def commit(message: str) -> str:
    git("commit", "-q", "--allow-empty", "-m", message)
    return git("rev-parse", "HEAD")


@pytest.fixture
def repo(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    for key in ("GITHUB_ACTIONS", "HEAD_REF", "GITHUB_HEAD_REF", "PR_AUTHOR"):
        monkeypatch.delenv(key, raising=False)
    for role in ("AUTHOR", "COMMITTER"):
        monkeypatch.setenv(f"GIT_{role}_NAME", "alice")
        monkeypatch.setenv(f"GIT_{role}_EMAIL", "alice@example.com")
    git("init", "-q", "-b", "main")
    shutil.copyfile(CONFIG, tmp_path / "committed.toml")
    git("add", "committed.toml")
    commit("chore: start")
    git("switch", "-q", "-c", "topic")
    return tmp_path


def pr(monkeypatch, *, title: str, head: str, base: str = "main") -> int:
    for key, value in {
        "EVENT_NAME": "pull_request",
        "PR_TITLE": title,
        "HEAD_SHA": head,
        "BASE_REF": base,
    }.items():
        monkeypatch.setenv(key, value)
    return main(["policy", "--pr", "--major-free", "--base-branch", "main"])


def test_a_conventional_pull_request_passes(repo, monkeypatch, capsys):
    head = commit("feat(server): add an option")
    assert pr(monkeypatch, title="feat(server): add an option", head=head) == 0
    assert "policy: ok" in capsys.readouterr().out


@pytest.mark.parametrize(
    ("message", "why"),
    [
        ("add an option", "committed"),
        ("feat(nowhere): add an option", "committed"),
        ("feat!: drop an option", "major"),
        ("feat: drop an option\n\nBREAKING CHANGE: it is gone", "BREAKING CHANGE"),
    ],
)
def test_a_bad_commit_is_refused(repo, monkeypatch, capsys, message, why):
    head = commit(message)
    assert pr(monkeypatch, title="feat: a fine title", head=head) == 1
    err = capsys.readouterr().err
    assert why in err
    assert head[:12] in err


def test_a_bad_title_is_refused(repo, monkeypatch, capsys):
    head = commit("fix: a fine commit")
    assert pr(monkeypatch, title="Some changes", head=head) == 1
    assert "title:" in capsys.readouterr().err


def test_the_commit_msg_hook_refuses_a_major_bang(repo, capsys):
    message = repo / "message"
    message.write_text("refactor!: rename an option\n")
    assert main(["policy", "--commit-msg-file", str(message), "--major-free"]) == 1
    assert "Release-As" in capsys.readouterr().err


@pytest.mark.parametrize("argv", [["sync"], ["repo", "apply"], []])
def test_only_policy_is_offered(argv, capsys):
    assert main(argv) == 2
    assert "usage: rakazo-nix policy" in capsys.readouterr().err
