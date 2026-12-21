from pathlib import Path
from typing import Any, Callable

import bootstrap


class _Result:
    """Minimal subprocess.CompletedProcess stand-in."""

    def __init__(self, returncode: int, stdout: str = "") -> None:
        self.returncode = returncode
        self.stdout = stdout


def no_git(*args, **kwargs):
    """Probe stub for workspaces where git must not be consulted."""
    raise AssertionError("git must not be consulted")


def no_remote(*args, **kwargs):
    """Probe stub for workspaces with no usable `origin` remote."""
    return _Result(128, "error: no such remote")


def git_origin(url: str) -> Callable[..., Any]:
    """Probe stub reporting `url` as the origin remote."""
    return lambda *args, **kwargs: _Result(0, url + "\n")


def test_beads_auto_init_skipped_without_flag(
    fake_result_factory: Callable[..., Any],
) -> None:
    calls: list[list[str]] = []
    bootstrap.beads_auto_init(
        {},
        run=lambda cmd, **kwargs: calls.append(cmd) or fake_result_factory(),
        which=lambda name: "/usr/local/bin/bd",
        workspace=Path("/workspace"),
    )
    assert calls == []


def test_beads_auto_init_uses_host_folder_prefix(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
) -> None:
    """The host project name the launcher forwards becomes the issue prefix."""
    calls: list[tuple[list[str], object]] = []

    def run(cmd, **kwargs):
        calls.append((cmd, kwargs.get("cwd")))
        return fake_result_factory()

    bootstrap.beads_auto_init(
        {"OPENCODE_CONTAINER_BEADS": "1", "OPENCODE_CONTAINER_WS_NAME": "my-app"},
        run=run,
        which=lambda name: "/usr/local/bin/bd",
        workspace=tmp_path,
        probe=no_git,
    )
    assert calls == [
        (
            ["bd", "init", "--quiet", "--role=maintainer", "--prefix=my-app-"],
            str(tmp_path),
        )
    ]


def test_beads_auto_init_explicit_prefix_wins(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
) -> None:
    calls: list[list[str]] = []
    bootstrap.beads_auto_init(
        {
            "OPENCODE_CONTAINER_BEADS": "1",
            "OPENCODE_CONTAINER_WS_NAME": "my-app",
            "OPENCODE_CONTAINER_BEADS_PREFIX": "Custom_Prefix",
        },
        run=lambda cmd, **kwargs: calls.append(cmd) or fake_result_factory(),
        which=lambda name: "/usr/local/bin/bd",
        workspace=tmp_path,
        probe=no_git,
    )
    assert calls == [["bd", "init", "--quiet", "--role=maintainer", "--prefix=custom-prefix-"]]


def test_beads_auto_init_generic_name_falls_back_to_git(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
) -> None:
    """/workspace tells nothing about the project, so use the origin repo name."""
    calls: list[list[str]] = []
    bootstrap.beads_auto_init(
        {"OPENCODE_CONTAINER_BEADS": "1", "OPENCODE_CONTAINER_WS_NAME": "workspace"},
        run=lambda cmd, **kwargs: calls.append(cmd) or fake_result_factory(),
        which=lambda name: "/usr/local/bin/bd",
        workspace=tmp_path,
        probe=git_origin("git@github.com:acme/widget.git"),
    )
    assert calls == [["bd", "init", "--quiet", "--role=maintainer", "--prefix=widget-"]]


def test_beads_auto_init_falls_back_to_workspace_name(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
) -> None:
    """With no host name, git remote, or override, use the workspace directory."""
    workspace = tmp_path / "my-proj"
    workspace.mkdir()
    calls: list[list[str]] = []
    bootstrap.beads_auto_init(
        {"OPENCODE_CONTAINER_BEADS": "1"},
        run=lambda cmd, **kwargs: calls.append(cmd) or fake_result_factory(),
        which=lambda name: "/usr/local/bin/bd",
        workspace=workspace,
        probe=no_remote,
    )
    assert calls == [["bd", "init", "--quiet", "--role=maintainer", "--prefix=my-proj-"]]


def test_beads_auto_init_skipped_when_initialized(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
) -> None:
    (tmp_path / ".beads").mkdir()
    calls: list[list[str]] = []
    bootstrap.beads_auto_init(
        {"OPENCODE_CONTAINER_BEADS": "1"},
        run=lambda cmd, **kwargs: calls.append(cmd) or fake_result_factory(),
        which=lambda name: "/usr/local/bin/bd",
        workspace=tmp_path,
        probe=no_git,
    )
    assert calls == []


def test_beads_auto_init_tolerates_failure(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
) -> None:
    bootstrap.beads_auto_init(
        {"OPENCODE_CONTAINER_BEADS": "1"},
        run=lambda cmd, **kwargs: fake_result_factory(returncode=1),
        which=lambda name: "/usr/local/bin/bd",
        workspace=tmp_path,
        probe=no_remote,
    )


def test_sanitize_beads_prefix() -> None:
    assert bootstrap.sanitize_beads_prefix("my-app") == "my-app-"
    assert bootstrap.sanitize_beads_prefix("My App") == "my-app-"
    assert bootstrap.sanitize_beads_prefix("  my_app.v2  ") == "my-app-v2-"
    assert bootstrap.sanitize_beads_prefix("kw-") == "kw-"
    # unusable: generic, empty, leading digit, non-ASCII, punctuation only
    assert bootstrap.sanitize_beads_prefix("workspace") == ""
    assert bootstrap.sanitize_beads_prefix("") == ""
    assert bootstrap.sanitize_beads_prefix("2cool") == ""
    assert bootstrap.sanitize_beads_prefix("über") == ""
    assert bootstrap.sanitize_beads_prefix("...") == ""


def test_git_origin_name_parses_urls() -> None:
    def name(url: str) -> str:
        return bootstrap.git_origin_name(Path("/workspace"), run=lambda *a, **k: _Result(0, url + "\n"))

    assert name("git@github.com:acme/widget.git") == "widget"
    assert name("https://github.com/acme/widget.git") == "widget"
    assert name("https://github.com/acme/widget/") == "widget"
    assert name("https://github.com/acme/my.repo") == "my.repo"
    assert bootstrap.git_origin_name(Path("/w"), run=no_remote) == ""
    assert bootstrap.git_origin_name(Path("/w"), run=lambda *a, **k: _Result(0, "")) == ""

    def missing_git(*args, **kwargs):
        raise OSError("git not on PATH")

    assert bootstrap.git_origin_name(Path("/w"), run=missing_git) == ""
