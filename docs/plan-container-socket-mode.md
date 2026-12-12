# Sub-plan: container support phase 1a — `socket` mode only

Scope: launcher + image + docs + tests for `--containers socket`.
`remote`, the compose plugin ARG, `nested`, `dind`, and sysbox are excluded
(parked beads, see Beads). Parent plan: `docs/plan-container-support.md`.

## Scenario (drives the design)

`~/work/acme-api` — FastAPI service with a `Dockerfile` and a Postgres-backed
compose test stack. The agent must `docker build` and run `docker compose`
smoke tests inside the session. The whole project-side setup is one file,
committed in the repo root (tier 2, `$PWD/opencode-container.conf`):

```conf
# this project builds images and runs a compose test stack
OPENCODE_CONTAINER_CONTAINERS=socket
```

Nothing else. The socket path defaults from the host engine: docker →
`/var/run/docker.sock` (honoring a `unix://` `$DOCKER_HOST`); podman →
`${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/podman/podman.sock` (requires
`systemctl --user start podman.socket` once on the host). Override with
`--containers-socket` / `OPENCODE_CONTAINER_SOCKET_PATH` only if the default
is wrong.

The developer launches a session normally from the project dir
(`bin/opencode-container`); the launcher resolves the mode, warns
(root-equivalent access), and adds to the main `exec "$ENGINE" run` line:

```
-v "$sock:/run/docker.sock:rw"                          # no :Z
--env DOCKER_HOST=unix:///run/docker.sock
--env CONTAINER_HOST=unix:///run/docker.sock
--env OPENCODE_WORKSPACE_HOST_PATH="$WORKSPACE"
--group-add "$(stat -c %g "$sock")"                     # fixes rootful-docker EACCES
-v "$ws_root/docker:/app/.docker:rw,Z"                  # + mkdir -p "$ws_root/docker"
```

In-session the agent uses plain `docker` / `docker compose` with no awareness
of the indirection. `docker login` / contexts persist per-workspace via the
`/app/.docker` bind (survives the read-only rootfs).

Compose files must template host paths — the daemon resolves binds on the
**host** while the client sees `/workspace`:

```yaml
volumes:
  - ${OPENCODE_WORKSPACE_HOST_PATH}/tests/init.sql:/docker-entrypoint-initdb.d/init.sql:ro
```

## WS1 — Launcher (`bin/opencode-container`)

Options (follow the existing tiered pattern):

- `containers` → `CONTAINERS_OPTIN:OPENCODE_CONTAINER_CONTAINERS`
  (`off` default | `socket`; `remote` accepted in the schema but exits 2
  "not implemented in phase 1a")
- `containers_socket` → `CONTAINER_SOCKET_PATH:OPENCODE_CONTAINER_SOCKET_PATH`
  (optional override)
- CLI: `--containers MODE`, `--containers-socket PATH`; add to `OPT_KEYS`,
  `opt_meta`, `opt_for_key`, `usage()`, and the launcher.conf seed (commented).

Validation — after `apply_env_tier` (conf files can set the mode, so not at
CLI parse time), before the engine exec:

- mode ∉ {off, socket, remote} → exit 2
- `remote` → exit 2 with a pointer to phase 1b
- socket mode: resolve the default per engine (see Scenario); missing socket
  file → hard error with the exact fix command
  (`systemctl --user start podman.socket` / `systemctl start docker`)
- `--print-config` stays engine-agnostic (it exits before `detect_engine`;
  print resolved values only, no socket-default expansion).

Arg assembly — main run site only (`exec "$ENGINE" run`); the
`--opencode-help` and `skills` run sites stay untouched:

- `-v "$sock:/run/docker.sock:rw"` — never `:Z` (relabeling the host daemon's
  socket would break the host)
- env: `DOCKER_HOST=unix:///run/docker.sock`,
  `CONTAINER_HOST=unix:///run/docker.sock` (podman-client compat),
  `OPENCODE_WORKSPACE_HOST_PATH=$WORKSPACE`
- `--group-add "$(stat -c %g "$sock")"` — the session runs as the host uid
  (`USER_UID=$(id -u)` build arg); a rootful docker socket is `root:docker
  0660` and would otherwise be EACCES. Rootless podman works via `keep-id`.
- bind `ws_root/docker → /app/.docker:rw,Z` (+ `mkdir -p`), matching the
  existing per-workspace `ws_root/{share,state,plans}` pattern
- stderr warning (root-equivalent host access), `--host-access` style
- SELinux: if `getenforce` = Enforcing, warn that socket access may need
  `--security-opt label=disable` (documented, not auto-applied).

## WS2 — Image (`Dockerfile`)

- `agent-tools` stage: `DOCKER_VERSION` + `DOCKER_SHA256_AMD64/ARM64` pins;
  fetch `docker-<ver>.tgz` from the download.docker.com static channel,
  sha256-check, extract **only** `bin/docker` (the tgz also ships
  containerd/runc) → `/out/bin/docker`; smoke `docker --version`.
- `collector` stage: `COPY --from=agent-tools /out/bin/docker
  /usr/local/bin/docker` + add `docker` to the `collect-runtime-deps.sh`
  list (no-op for a static binary; keeps the pattern).
- Placeholder mountpoint (read-only rootfs safety; distroless has no mkdir at
  runtime): in the collector, `mkdir -p /opt/runtime-rootfs/run && touch
  /opt/runtime-rootfs/run/docker.sock`.
- Update tool lists in `AGENTS.md` + README.
- No compose plugin, no `WITH_COMPOSE` (parked).

## WS3 — Docs

- README section "Projects that need containers": the acme-api example above;
  engine socket prerequisites; compose bind templating with
  `OPENCODE_WORKSPACE_HOST_PATH` (**every** bind — relative paths silently
  resolve to `/workspace/...` on the host; `docker build` is safe because the
  context is tarred); published-port reachability note (compose publishes on
  the host netns — use `--host-access` or run tests on the compose network);
  `--network none` synergy (unix socket needs no network); `docker login`
  persistence via `/app/.docker`.
- `docs/SECURITY.md`: threat model — `socket` = opt-in root-equivalent escape
  surface; no-relabel rationale; SELinux caveat; `remote`/`nested`/`dind` as
  future isolated alternatives.
- Seed the new keys (commented) in the generated `launcher.conf`.

## WS4 — Tests

`tests/integration/test_config.sh` (bash, stub engine — **not** `tests/unit`,
which is pytest for `bootstrap.py` only):

- tier resolution for `containers` (conf vs CLI vs env); `--print-config`
  shows the key
- default `off`: stub args contain no `DOCKER_HOST`, no socket mount
  (default launch byte-identical to today)
- `socket`: stub args contain the sock mount + 3 envs + `--group-add` +
  `/app/.docker` mount
- unknown mode → exit 2; `remote` → exit 2; missing socket → error text
  contains the fix command
- optional gated e2e: real `--containers socket` launch, `docker info`
  in-session.

## Acceptance criteria

1. Default launch byte-identical to today (zero added args).
2. Rootful-docker host: `docker info` works in-session (via `--group-add`).
3. Rootless podman host: works after `systemctl --user start podman.socket`;
   the not-started error names that exact command.
4. `docker login` persists across sessions per workspace.
5. All existing integration tests pass unmodified.

## Beads

| Bead | Work |
|---|---|
| `opencode-container-t2d` | epic: phase 1a socket mode |
| `opencode-container-t2d.1` | WS1 launcher option plumbing + validation |
| `opencode-container-t2d.2` | WS2 pinned docker CLI in image |
| `opencode-container-t2d.3` | WS3 docs (blocked by WS1+WS2) |
| `opencode-container-t2d.4` | WS4 tests (blocked by WS1+WS2) |

Parked follow-ups: `opencode-container-b96` (phase 1b `remote` mode),
`opencode-container-g0v` (`WITH_COMPOSE` plugin ARG),
`opencode-container-g4c` (phase 2 `nested` podman variant),
`opencode-container-y5h` (`dind` sidecar mode),
`opencode-container-yal` (sysbox spike).
