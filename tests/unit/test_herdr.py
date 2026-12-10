import os
import subprocess
from pathlib import Path
from typing import Any, Callable

import bootstrap


def test_herdr_skipped_without_flag_or_inside_pane() -> None:
    assert not bootstrap.start_herdr([], {}, which=lambda name: "/usr/local/bin/herdr")
    assert not bootstrap.start_herdr(
        [],
        {"OPENCODE_CONTAINER_HERDR": "1", "HERDR_ENV": "1"},
        which=lambda name: "/usr/local/bin/herdr",
    )


def test_herdr_skipped_without_binary() -> None:
    assert not bootstrap.start_herdr(
        [], {"OPENCODE_CONTAINER_HERDR": "1"}, which=lambda name: None
    )


def test_herdr_start_sequence_and_attach(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
    herdr_workspace_response: str,
) -> None:
    events: list[str] = []
    created = fake_result_factory(stdout=herdr_workspace_response)
    statuses = iter(
        [
            fake_result_factory(stdout="status: not running\n"),
            fake_result_factory(stdout="status: running\n"),
        ]
    )

    def run(cmd, **kwargs):
        if cmd[:2] == ["herdr", "status"]:
            events.append("status")
            return next(statuses)
        if cmd[:2] == ["herdr", "workspace"]:
            events.append("workspace")
            return created
        if cmd[:2] == ["herdr", "tab"]:
            events.append(f"rename:{' '.join(cmd)}")
            return fake_result_factory()
        events.append(f"start:{' '.join(cmd)}")
        return fake_result_factory()

    environ = {"OPENCODE_CONTAINER_HERDR": "1", "TMPDIR": str(tmp_path)}
    started = bootstrap.start_herdr(
        ["--model", "test"],
        environ,
        run=run,
        popen=lambda cmd, **kwargs: events.append("server"),
        sleep=lambda _seconds: None,
        which=lambda name: "/usr/local/bin/herdr",
        execvp=lambda program, command: events.append(f"exec:{program}"),
        workspace=Path("/workspace"),
        get_terminal_size=lambda: terminal_size,
    )
    assert started
    assert events == [
        "server",
        "status",
        "status",
        "workspace",
        "rename:herdr tab rename w1:t1 main session",
        "start:herdr agent start orchestrator --kind opencode --pane w1:p1 -- --model test",
        "exec:herdr",
    ]
    assert environ["XDG_CONFIG_HOME"] == str(tmp_path / "herdr-config")
    assert (tmp_path / "herdr-config" / "herdr").is_dir()


def test_herdr_tab_label_options(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
    herdr_workspace_response: str,
) -> None:
    def collect(name: str, environ_extra: dict[str, str]) -> list[str]:
        events: list[str] = []
        created = fake_result_factory(stdout=herdr_workspace_response)

        def run(cmd, **kwargs):
            if cmd[:2] == ["herdr", "status"]:
                return fake_result_factory(stdout="status: running\n")
            if cmd[:2] == ["herdr", "workspace"]:
                return created
            events.append(" ".join(cmd))
            return fake_result_factory()

        case_dir = tmp_path / name
        case_dir.mkdir()
        environ = {
            "OPENCODE_CONTAINER_HERDR": "1",
            "TMPDIR": str(case_dir),
            **environ_extra,
        }
        bootstrap.start_herdr(
            [],
            environ,
            run=run,
            popen=lambda cmd, **kwargs: None,
            sleep=lambda _seconds: None,
            which=lambda name: "/usr/local/bin/herdr",
            execvp=lambda program, command: None,
            workspace=Path("/workspace"),
            get_terminal_size=lambda: terminal_size,
        )
        return [event for event in events if event.startswith("herdr tab rename")]

    assert collect("default", {}) == ["herdr tab rename w1:t1 main session"]
    assert collect("custom", {"OPENCODE_CONTAINER_TAB_LABEL": "work"}) == [
        "herdr tab rename w1:t1 work"
    ]
    assert collect("empty", {"OPENCODE_CONTAINER_TAB_LABEL": ""}) == []


def test_herdr_ws_name_labels_workspace_only(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
    herdr_workspace_response: str,
) -> None:
    """OPENCODE_CONTAINER_WS_NAME labels the spaces pane only; the agent name
    stays "orchestrator" unless OPENCODE_CONTAINER_AGENT_NAME overrides it."""

    def collect(name: str, environ_extra: dict[str, str]) -> list[str]:
        events: list[str] = []
        created = fake_result_factory(stdout=herdr_workspace_response)

        def run(cmd, **kwargs):
            if cmd[:2] == ["herdr", "status"]:
                return fake_result_factory(stdout="status: running\n")
            if cmd[:2] == ["herdr", "workspace"]:
                events.append(" ".join(cmd))
                return created
            if cmd[:2] == ["herdr", "agent"]:
                events.append(" ".join(cmd))
                return fake_result_factory()
            return fake_result_factory()

        case_dir = tmp_path / name
        case_dir.mkdir()
        environ = {
            "OPENCODE_CONTAINER_HERDR": "1",
            "TMPDIR": str(case_dir),
            **environ_extra,
        }
        bootstrap.start_herdr(
            [],
            environ,
            run=run,
            popen=lambda cmd, **kwargs: None,
            sleep=lambda _seconds: None,
            which=lambda name: "/usr/local/bin/herdr",
            execvp=lambda program, command: None,
            workspace=Path("/workspace"),
            get_terminal_size=lambda: terminal_size,
        )
        return events

    default_events = collect("default", {})
    assert "--label workspace --no-focus" in default_events[0]
    assert default_events[1].startswith("herdr agent start orchestrator ")

    named_events = collect("named", {"OPENCODE_CONTAINER_WS_NAME": "my-project"})
    assert "--label my-project --no-focus" in named_events[0]
    assert named_events[1].startswith("herdr agent start orchestrator ")

    empty_events = collect("empty", {"OPENCODE_CONTAINER_WS_NAME": ""})
    assert "--label workspace --no-focus" in empty_events[0]
    assert empty_events[1].startswith("herdr agent start orchestrator ")

    agent_events = collect("agent", {"OPENCODE_CONTAINER_AGENT_NAME": "orch-2"})
    assert "--label workspace --no-focus" in agent_events[0]
    assert agent_events[1].startswith("herdr agent start orch-2 ")

    named_agent_events = collect(
        "named-agent",
        {"OPENCODE_CONTAINER_WS_NAME": "my-project", "OPENCODE_CONTAINER_AGENT_NAME": "orch-2"},
    )
    assert "--label my-project --no-focus" in named_agent_events[0]
    assert named_agent_events[1].startswith("herdr agent start orch-2 ")


def test_herdr_tab_rename_failure_does_not_block(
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
        if cmd[:2] == ["herdr", "tab"]:
            return fake_result_factory(returncode=1, stderr="boom")
        events.append(" ".join(cmd))
        return fake_result_factory()

    started = bootstrap.start_herdr(
        [],
        {"OPENCODE_CONTAINER_HERDR": "1", "TMPDIR": str(tmp_path)},
        run=run,
        popen=lambda cmd, **kwargs: None,
        sleep=lambda _seconds: None,
        which=lambda name: "/usr/local/bin/herdr",
        execvp=lambda program, command: events.append(f"exec:{program}"),
        workspace=Path("/workspace"),
        get_terminal_size=lambda: terminal_size,
    )
    assert started
    assert events == ["herdr agent start orchestrator --kind opencode --pane w1:p1", "exec:herdr"]


def test_herdr_config_survives_ephemeral_state(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
) -> None:
    persisted = tmp_path / "persisted" / "herdr"
    persisted.mkdir(parents=True)
    (persisted / "config.toml").write_text("[ui]\ntheme = \"dark\"\n", encoding="utf-8")
    environ = {
        "OPENCODE_CONTAINER_HERDR": "1",
        "TMPDIR": str(tmp_path / "tmp"),
        "XDG_CONFIG_HOME": str(tmp_path / "persisted"),
    }
    (tmp_path / "tmp").mkdir()
    bootstrap.start_herdr(
        [],
        environ,
        run=lambda cmd, **kwargs: fake_result_factory(stdout="status: running\n"),
        popen=lambda cmd, **kwargs: None,
        sleep=lambda _seconds: None,
        which=lambda name: "/usr/local/bin/herdr",
        execvp=lambda program, command: None,
        workspace=tmp_path,
        get_terminal_size=lambda: terminal_size,
    )
    copied = tmp_path / "tmp" / "herdr-config" / "herdr" / "config.toml"
    assert copied.read_text(encoding="utf-8") == (
        "onboarding = false\n[ui]\ntheme = \"dark\"\n"
    )
    assert (persisted / "config.toml").is_file()


def test_herdr_onboarding_disabled_by_default(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
) -> None:
    """No persisted config: the ephemeral config.toml gets onboarding = false
    so herdr skips the first-run onboarding and integrations dialogs."""
    environ = {
        "OPENCODE_CONTAINER_HERDR": "1",
        "TMPDIR": str(tmp_path / "tmp"),
        "XDG_CONFIG_HOME": str(tmp_path / "persisted"),
    }
    (tmp_path / "tmp").mkdir()
    bootstrap.start_herdr(
        [],
        environ,
        run=lambda cmd, **kwargs: fake_result_factory(stdout="status: running\n"),
        popen=lambda cmd, **kwargs: None,
        sleep=lambda _seconds: None,
        which=lambda name: "/usr/local/bin/herdr",
        execvp=lambda program, command: None,
        workspace=tmp_path,
        get_terminal_size=lambda: terminal_size,
    )
    copied = tmp_path / "tmp" / "herdr-config" / "herdr" / "config.toml"
    assert copied.read_text(encoding="utf-8") == "onboarding = false\n"


def test_herdr_onboarding_user_setting_preserved(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
) -> None:
    """An explicit top-level onboarding key in the persisted config wins."""
    persisted = tmp_path / "persisted" / "herdr"
    persisted.mkdir(parents=True)
    original = 'onboarding = true\n[ui]\ntheme = "dark"\n'
    (persisted / "config.toml").write_text(original, encoding="utf-8")
    environ = {
        "OPENCODE_CONTAINER_HERDR": "1",
        "TMPDIR": str(tmp_path / "tmp"),
        "XDG_CONFIG_HOME": str(tmp_path / "persisted"),
    }
    (tmp_path / "tmp").mkdir()
    bootstrap.start_herdr(
        [],
        environ,
        run=lambda cmd, **kwargs: fake_result_factory(stdout="status: running\n"),
        popen=lambda cmd, **kwargs: None,
        sleep=lambda _seconds: None,
        which=lambda name: "/usr/local/bin/herdr",
        execvp=lambda program, command: None,
        workspace=tmp_path,
        get_terminal_size=lambda: terminal_size,
    )
    copied = tmp_path / "tmp" / "herdr-config" / "herdr" / "config.toml"
    assert copied.read_text(encoding="utf-8") == original


def test_herdr_falls_back_on_failure(
    fake_result_factory: Callable[..., Any],
    terminal_size: os.terminal_size,
) -> None:
    def run(cmd, **kwargs):
        if cmd[:2] == ["herdr", "status"]:
            return fake_result_factory(stdout="status: running\n")
        raise subprocess.CalledProcessError(1, cmd)

    assert not bootstrap.start_herdr(
        [],
        {"OPENCODE_CONTAINER_HERDR": "1"},
        run=run,
        popen=lambda cmd, **kwargs: None,
        sleep=lambda _seconds: None,
        which=lambda name: "/usr/local/bin/herdr",
        workspace=Path("/tmp"),
        get_terminal_size=lambda: terminal_size,
    )


def test_herdr_skipped_without_usable_terminal() -> None:
    def failing_size():
        raise OSError("not a tty")

    assert not bootstrap.start_herdr(
        [],
        {"OPENCODE_CONTAINER_HERDR": "1"},
        which=lambda name: "/usr/local/bin/herdr",
        get_terminal_size=failing_size,
    )
    assert not bootstrap.start_herdr(
        [],
        {"OPENCODE_CONTAINER_HERDR": "1"},
        which=lambda name: "/usr/local/bin/herdr",
        get_terminal_size=lambda: os.terminal_size((0, 0)),
    )
