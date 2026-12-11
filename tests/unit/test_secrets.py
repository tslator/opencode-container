from pathlib import Path

import pytest

from bootstrap import load_secrets


def test_secret_loading(tmp_path: Path) -> None:
    secrets = tmp_path / "secrets"
    secrets.mkdir()
    (secrets / "anthropic-api.key").write_text("key\n", encoding="utf-8")
    (secrets / "nested").mkdir()
    environment: dict[str, str] = {"ANTHROPIC_API_KEY": "old"}

    load_secrets(secrets, environment)

    assert environment["ANTHROPIC_API_KEY"] == "key"


def test_unsupported_secret_names_are_ignored(tmp_path: Path) -> None:
    secrets = tmp_path / "secrets"
    secrets.mkdir()
    (secrets / "PATH").write_text("not-a-path", encoding="utf-8")
    (secrets / "unrelated-file").write_text("must-not-be-read", encoding="utf-8")
    environment: dict[str, str] = {"PATH": "old"}

    load_secrets(secrets, environment)

    assert environment == {"PATH": "old"}


def test_collisions_fail(tmp_path: Path) -> None:
    secrets = tmp_path / "secrets"
    secrets.mkdir()
    (secrets / "anthropic-api-key").write_text("one", encoding="utf-8")
    (secrets / "anthropic.api.key").write_text("two", encoding="utf-8")

    with pytest.raises(RuntimeError, match="ANTHROPIC_API_KEY"):
        load_secrets(secrets, {})


class UnreadableEntry:
    name = "anthropic_api_key"

    def is_file(self) -> bool:
        return True

    def read_text(self, **_: object) -> str:
        raise PermissionError("permission denied")


class UnreadableDirectory:
    def is_dir(self) -> bool:
        return True

    def iterdir(self) -> list[UnreadableEntry]:
        return [UnreadableEntry()]


def test_unreadable_files_fail() -> None:
    with pytest.raises(PermissionError, match="permission denied"):
        load_secrets(UnreadableDirectory(), {})  # type: ignore[arg-type]


def test_invalid_utf8_fails(tmp_path: Path) -> None:
    secret = tmp_path / "anthropic_api_key"
    secret.write_bytes(b"\xff")

    with pytest.raises(UnicodeDecodeError):
        load_secrets(secret.parent, {})


def test_empty_secret_values_are_preserved(tmp_path: Path) -> None:
    (tmp_path / "ANTHROPIC_API_KEY").write_text("", encoding="utf-8")
    environment: dict[str, str] = {}

    load_secrets(tmp_path, environment)

    assert environment.get("ANTHROPIC_API_KEY") == ""


def test_unicode_in_secrets_is_preserved(tmp_path: Path) -> None:
    (tmp_path / "ANTHROPIC_API_KEY").write_text(
        "key-with-émojis-🔑", encoding="utf-8"
    )
    environment: dict[str, str] = {}

    load_secrets(tmp_path, environment)

    assert environment["ANTHROPIC_API_KEY"] == "key-with-émojis-🔑"


def test_similar_secret_names_do_not_collide(tmp_path: Path) -> None:
    (tmp_path / "AWS_ACCESS_KEY_ID").write_text("key1", encoding="utf-8")
    (tmp_path / "AWS_SECRET_ACCESS_KEY").write_text("key2", encoding="utf-8")
    environment: dict[str, str] = {}

    load_secrets(tmp_path, environment)

    assert environment["AWS_ACCESS_KEY_ID"] == "key1"
    assert environment["AWS_SECRET_ACCESS_KEY"] == "key2"


def test_github_token_is_exported(tmp_path: Path) -> None:
    (tmp_path / "github_token").write_text("ghp_abc123\n", encoding="utf-8")
    environment: dict[str, str] = {}

    load_secrets(tmp_path, environment)

    assert environment["GITHUB_TOKEN"] == "ghp_abc123"
