# Plan: container support for projects that need containers

## Motivation

Some projects managed by OpenCode Container require a container engine
themselves — Dockerfiles to build, `docker compose` test stacks, deployment
smoke tests. The session container currently cannot provide one:

- the final image is distroless with a hand-collected rootfs (no container
  client or engine);
- the session runs `--cap-drop=ALL --security-opt=no-new-privileges
  --read-only`, no `/dev/fuse`, no writable storage area, so an inner engine
  cannot start;
- the host engine socket is not mounted and no `DOCKER_HOST`/`CONTAINER_HOST`
  plumbing exists.

The environment must be opt-in per project (config files), since most
projects must keep the hardened default.

## Options considered

| Mode | Mechanism | Isolation | Cost |
|---|---|---|---|
| `socket` | mount host daemon socket + static client CLI | root-equivalent host access from the session (opt-in, warned) | launcher-only + one static binary |
| `remote` | forward `DOCKER_HOST` to a remote/other daemon (tcp+TLS, unix) | none added | trivial; user supplies endpoint |
| `nested` | podman-in-podman image variant + relaxed outer flags (`--device /dev/fuse --cap-add SYS_ADMIN`, seccomp unconfined) + per-workspace container storage | strongest: inner containers stay children of the session sandbox; `/workspace` paths resolve consistently | large image work, vfs/fuse-overlayfs perf, cgroup delegation |
| `dind` | disposable privileged `docker:dind` sidecar on a dedicated network, workspace mounted at the same path, `DOCKER_HOST=tcp://…` | session unprivileged; privileged part isolated/throwaway | launcher lifecycle + network plumbing |
| sysbox | host-installed `--runtime=sysbox-runc` | full nested engine, no `--privileged`, no socket exposure | host-level install prerequisite |

**Decision (phase 1):** implement `socket` + `remote` with the **docker CLI**
as the in-image client. Fastest path that unblocks "project has a
Dockerfile/compose/deploy-test" cases; per-project opt-in via conf files.
`nested` (phase 2) and `dind` remain parked as follow-up beads.

## Decisions

- **Client:** static `docker` CLI (works against the docker socket, the
  podman API-compatible socket, and tcp endpoints). `docker compose` support
  via an optional cli-plugin build ARG.
- **Socket mount never relabels** (no `:Z`): relabeling the host daemon's
  socket would break the host.
- **Missing socket in `socket` mode is a hard error** with the exact fix
  command (e.g. `systemctl --user start podman.socket`), since the mode is
  explicitly requested.
- **`ssh://` endpoints unsupported** in `remote` mode (no ssh client in the
  distroless image); `tcp://` (+TLS) and `unix://` only.

## Launcher options (`bin/opencode-container`)

Follow the existing tiered-option pattern (`opt_meta`, `opt_for_key`,
`OPT_KEYS`, `usage()`, `launcher.conf` seed, `--print-config`):

| CLI | conf/env key | meaning |
|---|---|---|
| `--containers MODE` | `OPENCODE_CONTAINER_CONTAINERS` | `off` (default) \| `socket` \| `remote` |
| `--containers-socket PATH` | `OPENCODE_CONTAINER_SOCKET_PATH` | host socket to mount (socket mode) |
| `--containers-host URL` | `OPENCODE_CONTAINER_DOCKER_HOST` | endpoint for remote mode |
| `--containers-cert-dir PATH` | `OPENCODE_CONTAINER_CERT_DIR` | optional TLS certs (remote) |

Validation: unknown mode → exit 2; `remote` without host → exit 2; missing
socket file → hard error with the fix command.

## Mode behavior

### `socket`

- Default socket by host engine:
  - docker → `/var/run/docker.sock` (honor a `unix://` `$DOCKER_HOST` if set);
  - podman → `/run/user/$UID/podman/podman.sock`
    (`systemctl --user start podman.socket`).
- Mount `-v "$sock:/run/docker.sock:rw"` (no `:Z`, see Decisions).
- Env into the session:
  - `DOCKER_HOST=unix:///run/docker.sock`
  - `CONTAINER_HOST=unix:///run/docker.sock` (podman-client compat)
  - `OPENCODE_WORKSPACE_HOST_PATH=$WORKSPACE` — the daemon resolves bind
    sources on the **host**, so compose/run files need the host path; the
    launcher exports it for substitution.
- Bind `ws_root/docker → /app/.docker` (rw) so `docker login`/contexts
  persist per-workspace on the read-only rootfs.
- stderr warning (root-equivalent host access), same style as
  `--host-access`.
- Documented synergy: `--network none` + `socket` = no egress but builds
  still work (unix socket needs no network).

### `remote`

- Forward `--containers-host` as `DOCKER_HOST`/`CONTAINER_HOST`.
- TLS: optional cert dir mounted ro at `/run/docker-certs` +
  `DOCKER_CERT_PATH=/run/docker-certs`.
- No mounts, no privileges — isolation fully preserved.

`bootstrap.py`: no changes (env passes through; herdr panes inherit).

## Image (`Dockerfile`)

- `agent-tools` stage: pin `DOCKER_VERSION` + `DOCKER_SHA256_AMD64/ARM64`;
  fetch `docker-<ver>.tgz` from the download.docker.com static channel;
  install only the `docker` CLI (static Go binary) → `/out/bin/docker`.
- Optional `WITH_COMPOSE` build ARG: bake `docker-compose` cli-plugin at
  `/usr/local/lib/docker/cli-plugins/docker-compose` (root-owned, works on
  the ro rootfs) so `docker compose` works.
- Collector: add `docker` to the `collect-runtime-deps.sh` list (no-op for
  a static binary; keeps the pattern).
- Update tool lists in `AGENTS.md` + README.

## Docs

- README section "Projects that need containers": per-project opt-in example
  (`OPENCODE_CONTAINER_CONTAINERS=socket` in `$PWD/opencode-container.conf`),
  podman.socket setup, host-path translation caveat +
  `OPENCODE_WORKSPACE_HOST_PATH` usage in compose files.
- `docs/SECURITY.md`: threat model per mode — `socket` = root-equivalent
  escape surface, opt-in only; `remote` = no new host exposure; note
  `nested`/`dind` as future isolated alternatives.
- Seed the new keys (commented) in the generated `launcher.conf`.

## Tests

- `tests/unit`: option resolution across tiers; `--print-config` line;
  socket default per engine; arg assembly (mount + env present only in the
  right mode); validation failures; default mode adds nothing.
- `tests/integration`: launch with `--containers socket`, run
  `docker info`/`docker ps` in-session; confirm the warning; confirm the
  default launch has no socket mount.

## Beads

- Launcher `--containers` option plumbing (options, validation, arg
  assembly, warnings).
- Image: pinned docker CLI in `agent-tools` (+ optional compose plugin).
- Docs: README section + SECURITY.md threat model + launcher.conf seed.
- Tests: unit + integration.
- Parked follow-ups: phase 2 `nested` podman variant; `dind` sidecar option.
