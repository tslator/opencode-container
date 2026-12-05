from pathlib import Path
from typing import Any, Callable

import bootstrap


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


def test_beads_auto_init_runs_when_opted_in(
    tmp_path: Path,
    fake_result_factory: Callable[..., Any],
) -> None:
    calls: list[tuple[list[str], object]] = []

    def run(cmd, **kwargs):
        calls.append((cmd, kwargs.get("cwd")))
        return fake_result_factory()

    bootstrap.beads_auto_init(
        {"OPENCODE_CONTAINER_BEADS": "1"},
        run=run,
        which=lambda name: "/usr/local/bin/bd",
        workspace=tmp_path,
    )
    assert calls == [(["bd", "init", "--quiet", "--role=maintainer"], str(tmp_path))]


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
    )
