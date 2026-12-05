from pathlib import Path

import bootstrap


def test_vendor_commands_link_created(tmp_path: Path) -> None:
    target = tmp_path / "opt" / "my-skills" / "commands"
    target.mkdir(parents=True)
    (target / "commit.md").write_text("Commit $ARGUMENTS.\n", encoding="utf-8")
    config_home = tmp_path / "config"
    environ = {"XDG_CONFIG_HOME": str(config_home)}

    bootstrap.link_vendor_commands(environ, target=target)

    link = config_home / "opencode" / "commands" / "my-skills-commands"
    assert link.is_symlink()
    assert link.readlink() == target
    assert (link / "commit.md").is_file()


def test_vendor_commands_link_idempotent(tmp_path: Path) -> None:
    target = tmp_path / "commands"
    target.mkdir()
    environ = {"XDG_CONFIG_HOME": str(tmp_path / "config")}
    bootstrap.link_vendor_commands(environ, target=target)
    bootstrap.link_vendor_commands(environ, target=target)
    link = (
        Path(environ["XDG_CONFIG_HOME"])
        / "opencode"
        / "commands"
        / "my-skills-commands"
    )
    assert link.is_symlink() and link.readlink() == target


def test_vendor_commands_skipped_without_target(tmp_path: Path) -> None:
    config_home = tmp_path / "config"
    bootstrap.link_vendor_commands(
        {"XDG_CONFIG_HOME": str(config_home)}, target=tmp_path / "missing"
    )
    assert not (
        config_home / "opencode" / "commands" / "my-skills-commands"
    ).exists()


def test_vendor_commands_never_clobbers_user_paths(tmp_path: Path) -> None:
    target = tmp_path / "commands"
    target.mkdir()
    config_home = tmp_path / "config"
    link = config_home / "opencode" / "commands" / "my-skills-commands"
    link.mkdir(parents=True)
    (link / "mine.md").write_text("user command\n", encoding="utf-8")

    bootstrap.link_vendor_commands({"XDG_CONFIG_HOME": str(config_home)}, target=target)

    assert link.is_dir() and not link.is_symlink()
    assert (link / "mine.md").is_file()

    other = tmp_path / "elsewhere"
    other.mkdir()
    link2 = (
        tmp_path
        / "config2"
        / "opencode"
        / "commands"
        / "my-skills-commands"
    )
    link2.parent.mkdir(parents=True)
    link2.symlink_to(other)

    bootstrap.link_vendor_commands(
        {"XDG_CONFIG_HOME": str(tmp_path / "config2")}, target=target
    )

    assert link2.is_symlink() and link2.readlink() == other
