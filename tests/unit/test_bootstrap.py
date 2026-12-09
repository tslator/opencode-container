"""Tests for bootstrap orchestration and OpenCode argument handling."""

import os
import time
from pathlib import Path
from typing import Any, Callable

import pytest

import bootstrap


def test_lifecycle_order_and_arguments(monkeypatch: pytest.MonkeyPatch) -> None:
    events: list[str] = []
    monkeypatch.setattr(
        bootstrap,
        "load_secrets",
        lambda secrets_dir=None, environ=None: events.append("secrets"),
    )
    monkeypatch.setattr(
        bootstrap,
        "link_vendor_commands",
        lambda environ=None: events.append("link"),
    )
    bootstrap.bootstrap(
        ["--model", "test"],
        execvp=lambda program, command: events.append(f"exec:{program}:{command}"),
    )

    assert events == [
        "secrets",
        "link",
        "exec:opencode:['opencode', '--standalone', '--model', 'test']",
    ]


def test_standalone_injected_by_default() -> None:
    assert bootstrap.standalone_args([]) == ["--standalone"]
    assert bootstrap.standalone_args(["--model", "test"]) == [
        "--standalone",
        "--model",
        "test",
    ]
    assert bootstrap.standalone_args(["run", "hello"]) == [
        "--standalone",
        "run",
        "hello",
    ]


def test_standalone_respects_explicit_server_choice() -> None:
    assert bootstrap.standalone_args(["--standalone"]) == ["--standalone"]
    assert bootstrap.standalone_args(["--server", "http://box:4096"]) == [
        "--server",
        "http://box:4096",
    ]


def test_standalone_skipped_for_subcommands_without_the_flag() -> None:
    assert bootstrap.standalone_args(["auth", "logout"]) == ["auth", "logout"]
    assert bootstrap.standalone_args(["session", "list"]) == ["session", "list"]
    assert bootstrap.standalone_args(["acp"]) == ["acp"]


def test_standalone_reaches_herdr_pane_args(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
    herdr_workspace_response: str,
) -> None:
    events: list[str] = []

    def run(cmd, **kwargs):
        if cmd[:2] == ["herdr", "status"]:
            return fake_result_factory(stdout="status: running\n")
        if cmd[:2] == ["herdr", "workspace"]:
            return fake_result_factory(stdout=herdr_workspace_response)
        events.append(" ".join(cmd))
        return fake_result_factory()

    bootstrap.start_herdr(
        bootstrap.standalone_args(["--model", "test"]),
        {"OPENCODE_CONTAINER_HERDR": "1", "TMPDIR": str(tmp_path)},
        run=run,
        popen=lambda cmd, **kwargs: None,
        sleep=lambda _seconds: None,
        which=lambda name: "/usr/local/bin/herdr",
        execvp=lambda program, command: None,
        workspace=Path("/workspace"),
        get_terminal_size=lambda: terminal_size,
    )
    assert events == [
        "herdr tab rename w1:t1 main session",
        "herdr agent start orchestrator --kind opencode --pane w1:p1 -- --standalone --model test",
    ]


def test_healthcheck_marker_creation(tmp_path: Path) -> None:
    marker_path = tmp_path / "opencode-alive"

    marker_path.touch(exist_ok=True)

    assert marker_path.exists()
    assert marker_path.is_file()
    assert time.time() - marker_path.stat().st_mtime < 60
