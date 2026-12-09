# Plan: project-named herdr workspace and agent labels

Date: 2026-12-09

## Context

When `opencode-container` launches from a project directory, both the herdr
`spaces` and `agents` panes show the name `workspace`:

- `bootstrap.py` `start_herdr()` creates the herdr workspace with a hardcoded
  label: `herdr workspace create --cwd /workspace --label workspace`
  (line 288).
- The agent is registered with the literal name `main`:
  `herdr agent start main --kind opencode --pane <id>` (line 313). `main` is
  just bootstrap's chosen handle for the primary OpenCode session; nothing
  else in the repo references it, so it is safe to rename. The repo's own
  terminology prefers "orchestrator" for the main session, so the default
  agent name becomes `orchestrator`.

The host project folder name is available in the launcher as
`basename "$WORKSPACE"`, but the container only ever sees `/workspace`, so the
name must be forwarded via the environment.

Out of scope (possible Option B later): mounting at
`/workspace/<name>` so OpenCode's own project/session lists also show the
folder name. That touches the fixed `/workspace` assumptions in the launcher,
bootstrap, skills subcommand, tests, and docs.

## Steps

### 1. Launcher: compute and forward the name (`bin/opencode-container`)

- Add a `--name NAME` flag and honor host env `OPENCODE_CONTAINER_WS_NAME`.
- Default: `basename "$WORKSPACE"` (computed next to the existing `ws_slug`
  logic, ~line 577).
- Forward into the container alongside the existing `TAB_LABEL` forwarding
  (~line 642):

  ```sh
  ENV_ARGS+=(--env "OPENCODE_CONTAINER_WS_NAME=$WS_NAME")
  ```

- Update `usage()` to document `--name`.

### 2. Bootstrap: use the forwarded name (`bootstrap.py`)

In `start_herdr()`:

- Workspace label: replace the hardcoded `"workspace"` with
  `environ.get("OPENCODE_CONTAINER_WS_NAME") or "workspace"` (line 288).
- Agent name: replace `"main"` with
  `environ.get("OPENCODE_CONTAINER_WS_NAME") or "orchestrator"` (line 313).
  One name drives both panes; no separate agent-name env in v1.

### 3. Tests

- `tests/integration/test_launcher.sh`: assert the env var is forwarded with
  the workspace basename, and that `--name` / host env override it.
- `tests/unit/`: bootstrap tests that the `herdr workspace create` call uses
  the env label (fallback `workspace`) and `herdr agent start` uses the env
  name (fallback `orchestrator`).

### 4. Docs

- README `--herdr` section: document `--name` / `OPENCODE_CONTAINER_WS_NAME`
  and what it renames (herdr spaces label + agent name).

## Validation

- `bin/oc-dev test` passes.
- Manual: launch from a project dir with `--herdr`; spaces and agents panes
  show the folder name (or `--name` value); agent targeting still works via
  `herdr agent list`.

## Correction (2026-12-09, after first manual check)

One name for both panes was wrong: the spaces label correctly showed the host
folder name (`opencode-container`), but the agents pane then showed the folder
name too, where the stable handle `orchestrator` is expected (that handle is
what other agents and skills target).

Decoupled:

- `OPENCODE_CONTAINER_WS_NAME` / `--name` labels the herdr `spaces` pane only.
- New `OPENCODE_CONTAINER_AGENT_NAME` / `--agent-name` names the agent in the
  `agents` pane; default `orchestrator` (bootstrap fallback, launcher forwards
  only when set).
- Tests: `tests/unit/test_herdr.py` asserts the agent name ignores `WS_NAME`
  and honors `AGENT_NAME`; `tests/integration/test_launcher.sh` covers
  `--agent-name` forwarding and the unset default.
