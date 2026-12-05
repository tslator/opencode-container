import os

import pytest


class FakeResult:
    def __init__(
        self,
        returncode: int = 0,
        stdout: str = "",
        stderr: str = "",
    ) -> None:
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr


@pytest.fixture
def fake_result_factory():
    return FakeResult


@pytest.fixture
def terminal_size() -> os.terminal_size:
    return os.terminal_size((80, 24))


@pytest.fixture
def herdr_workspace_response() -> str:
    return '{"result":{"root_pane":{"pane_id":"w1:p1"},"tab":{"tab_id":"w1:t1"}}}'
