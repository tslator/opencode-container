# OpenCode Container

Run the [OpenCode](https://opencode.ai) CLI inside a locked-down container (Docker or Podman): read-only root filesystem, all Linux capabilities dropped, privilege escalation blocked, and API keys loaded from files instead of the command line. Only a narrow, explicit set of paths is writable — your workspace, per-workspace state, and ephemeral caches — never the whole host state directory.

Run it with the canonical launcher:

- **`bin/opencode-container`** (recommended) — persists everything to `~/.opencode-container/` and works from any directory.

<p align="center">
  <img src="./assets/readme/hero.svg" width="100%" alt="OpenCode Container hero: the real container run flags the wrapper applies — read-only filesystem, all capabilities dropped, no-new-privileges, 4 GB memory and 4 CPU limits, secrets mounted read-only at /run/secrets, and only a narrow explicit set of writable mounts">
</p>

## Getting Started

### Prerequisites

- [Podman](https://podman.io/docs/installation) or [Docker](https://docs.docker.com/get-docker/) installed on your machine.
- Bash (the `bin/oc-dev` helper; no task runner to install)
- `uv` for reproducible Python development/test dependencies
- `curl` and `jq` (required for `bin/oc-dev build-latest`)

### Quick Start

```bash
# Build the image
./bin/oc-dev build

# Create ~/.opencode-container/ and seed default config (optional;
# normal runs self-create it, init just makes the first step explicit)
bin/opencode-container init

# Add a provider API key (one-time)
echo "your-api-key" > ~/.opencode-container-secrets/anthropic_api_key
chmod 600 ~/.opencode-container-secrets/*

# Run with the wrapper script (recommended)
bin/opencode-container
```

The OpenCode TUI starts inside the container. Your current directory is mounted at `/workspace`; sessions and settings persist in `~/.opencode-container/` (rebuildable caches are ephemeral tmpfs inside the container). See [Secrets Management](#secrets-management) for other providers.

### Using the Wrapper Script

The `bin/opencode-container` script is the recommended way to run OpenCode Container. It:

- Picks an engine: `$CONTAINER_ENGINE` if set, else `podman`, else `docker`
- Persists sessions, settings, and config to `~/.opencode-container/` (rebuildable caches are ephemeral tmpfs inside the container); session history and TUI state are isolated per workspace directory (stored under `~/.opencode-container/projects/<name>-<hash>/`)
- Reads secrets from `~/.opencode-container-secrets/` (outside the session-visible state dir)
- Uses the current directory as the workspace
- Works from any directory once added to your PATH

Run `bin/opencode-container init` once to create `~/.opencode-container/` and seed the default config up front; it is idempotent and never overwrites your edits (normal launches also self-create the state dirs, so init is convenience, not a requirement). Installs created before the narrow-mount change are migrated automatically on the next launch or `init`: `~/.opencode-container/secrets/` moves to `~/.opencode-container-secrets/`, a dev-override `~/.opencode-container/bin/` moves to `~/.opencode-container-dev/bin/`, and a persisted `config/opencode.json` still using the V1 `"permission"` key is upgraded to the V2 `permissions` rules (original saved as `config/opencode.json.bak`).

To pull repo config updates (new `permissions` rules, default `skills`) into an existing install **without** losing your local additions (e.g. a `providers` block for a local LLM), run `bin/opencode-container --merge-config init`. It merges the repo `config/opencode.json` into the persisted one — repo-owned keys take repo values, your blocks are preserved — and saves the pre-merge file as `config/opencode.json.bak`. Plain `-u` remains the wholesale-reset path.

#### Options

| Flag | Default | Description |
|------|---------|-------------|
| `-w`, `--websearch` | off | Enable Exa web search |
| `-e`, `--experimental` | off | Enable experimental features and models |
| `-u`, `--update-config` | off | Overwrite `~/.opencode-container/config/` with the repo's `config/` |
| `--merge-config` | off | Merge the repo's `config/opencode.json` into the persisted one instead of overwriting: repo-owned keys (`permissions`, `$schema`, `plugin`, …) take repo values; your own blocks (`providers`, custom keys) are preserved; `providers`/`mcp` merge entry-by-entry (live entries win); `skills` arrays are unioned. Pre-merge file saved as `opencode.json.bak`. Mutually exclusive with `-u` |
| `--herdr` | off | Start OpenCode inside a [herdr](https://herdr.dev) pane (terminal multiplexer for agents) |
| `--beads` | off | Run `bd init` automatically on first launch in a workspace without `.beads/` |
| `--beads-prefix` | host folder name | Issue prefix for that `bd init` (fallback: git origin repo name) |
| `--bdui` | off | Start the [beads-ui](https://github.com/mantoni/beads-ui) web server in the container and publish a per-workspace `127.0.0.1` port (prints the URL); see also the [host bdui service](#host-bdui-service-with-auto-registration) |
| `--bdui-port` | hashed | Override the host port used by `--bdui` |
| `--memory` | `4g` | Container memory limit |
| `--cpus` | `4` | Container CPU count |
| `--pids-limit` | `2048` | Container process count limit (bounds fork bombs) |
| `--network` | engine default | Engine network mode passthrough: `none` (no egress at all), `host` (host network, isolation off), `bridge`, or a custom network name |
| `--secret` | whole store | Stage only the named secret file into the session (repeatable; see [Credential Minimization](#credential-minimization)) |
| `--host-access` | off | Add the engine's host alias (`host.docker.internal` for Docker, `host.containers.internal` for Podman) so the container can reach host services (see [Accessing Host Services](#accessing-host-services)) |
| `--containers MODE` | `off` | Container support for projects that need containers: `off` or `socket` (mount the host engine socket; root-equivalent — see [Projects that need containers](#projects-that-need-containers-socket-mode)) |
| `--containers-socket PATH` | per engine | Host engine socket to mount in `socket` mode (docker: `/var/run/docker.sock`, podman: `$XDG_RUNTIME_DIR/podman/podman.sock`) |
| `--device PATH` | none | Pass a host character device into the session (repeatable; e.g. `/dev/ttyACM0` — see [Serial devices](#serial-devices-embedded-projects)) |
| `--tab-label S` | `main session` | Herdr tab label for the OpenCode tab (empty keeps herdr's default `1`; see `--herdr`) |
| `--name S` | workspace folder name | Herdr workspace label (spaces pane); see `--herdr` |
| `--agent-name S` | `orchestrator` | Herdr agent name (agents pane) used to target this session; see `--herdr` |
| `--config NAME\|PATH` | — | Load options from a config file: `NAME` resolves to `~/.opencode-container/profiles/NAME.conf`; a value containing `/` is used as a path |
| `--print-config` | — | Print effective option values with the tier each came from, then exit |
| `--opencode-help` | — | Show OpenCode's own CLI options (runs the container with `--help`) |
| `-h`, `--help` | — | Show `opencode-container`'s own options |

Everything else is passed through to the OpenCode CLI — including short flags like `-m`/`--model`, `-c`/`--continue`, and `-s`/`--session`, as well as subcommands. Run `opencode-container --opencode-help` to see them all.

#### Configuration files

Tired of typing the same flags every launch? Put them in a `KEY=value` file
instead. Files are plain data (never sourced): one `KEY=value` per line, `#`
comments and blank lines allowed, values are literal strings.

| File | Scope |
|------|-------|
| `$PWD/opencode-container.conf` | per-project defaults (in the workspace directory) |
| `~/.opencode-container/launcher.conf` | user defaults (seeded commented by `init`) |
| `$OPENCODE_CONTAINER_CONFIG` | optional env var holding a path that replaces the user default file |
| `--config NAME\|PATH` | explicit profile (`~/.opencode-container/profiles/NAME.conf`) or file path, per invocation |

Precedence (highest wins):

```
CLI flags > --config FILE > $OPENCODE_CONTAINER_CONFIG
        > $PWD/opencode-container.conf > ~/.opencode-container/launcher.conf
        > environment variables > built-in defaults
```

Recognized keys (identical to the environment variable names):

| Key | Equivalent flag |
|-----|-----------------|
| `OPENCODE_CONTAINER_HERDR=1` | `--herdr` |
| `OPENCODE_CONTAINER_TAB_LABEL=S` | — (herdr tab label; default `main session`) |
| `OPENCODE_CONTAINER_WS_NAME=S` | `--name S` (herdr spaces-pane label; default: workspace folder name) |
| `OPENCODE_CONTAINER_AGENT_NAME=S` | `--agent-name S` (herdr agents-pane name; default `orchestrator`) |
| `OPENCODE_CONTAINER_BEADS=1` | `--beads` |
| `OPENCODE_CONTAINER_BEADS_PREFIX=S` | `--beads-prefix S` (issue prefix for `bd init`; default: host folder name, then git origin repo name) |
| `OPENCODE_CONTAINER_BDUI=1` | `--bdui` |
| `OPENCODE_CONTAINER_BDUI_PORT=N` | `--bdui-port N` |
| `OPENCODE_ENABLE_EXA=1` | `-w`, `--websearch` |
| `OPENCODE_EXPERIMENTAL=1` | `-e`, `--experimental` |
| `OPENCODE_CONTAINER_HOST_ACCESS=1` | `--host-access` |
| `OPENCODE_CONTAINER_CONTAINERS=socket` | `--containers socket` (`off`\|`socket`) |
| `OPENCODE_CONTAINER_SOCKET_PATH=/path/to/engine.sock` | `--containers-socket PATH` |
| `OPENCODE_CONTAINER_DEVICES=/dev/ttyACM0` | `--device PATH` (comma-separated list) |
| `CONTAINER_ENGINE=docker` | — (engine running the session: `podman`\|`docker`; default: autodetect, podman first) |
| `MEMORY_LIMIT=8g` | `--memory 8g` |
| `CPU_LIMIT=8` | `--cpus 8` |
| `PIDS_LIMIT=2048` | `--pids-limit 2048` |
| `NETWORK_MODE=none` | `--network none` |
| `SECRETS_ONLY=a,b` | `--secret a --secret b` |
| `GITHUB_CREDENTIAL_HOST=ghe.example.com` | — (host the git credential helper serves the GitHub PAT for; default `github.com`) |

Example `~/.opencode-container/launcher.conf`:

```bash
# my usual setup: beads-enabled workspace with websearch
OPENCODE_CONTAINER_BEADS=1
OPENCODE_ENABLE_EXA=1
MEMORY_LIMIT=8g
```

Use `opencode-container --print-config` to see the effective value of every
option and which tier supplied it.

#### Adding to PATH

Adjust the path below to where you cloned this repository.

**Bash** — add to `~/.bashrc`, then run `source ~/.bashrc`:

```bash
export PATH="$HOME/git/opencode-container/bin:$PATH"
```

**Fish**:

```fish
fish_add_path $HOME/git/opencode-container/bin
```

#### Usage

Once added to your PATH, you can run from any directory:

```bash
# Run in the current directory
opencode-container

# Continue a session (passed through to OpenCode)
opencode-container -s ses_2d068fdfaffefxNTts5doK0upT

# Pass subcommands through (cwd is the mounted workspace)
opencode-container -e -w auth logout
opencode-container run "fix the login bug"

# Override the workspace directory
OPENCODE_WORKSPACE=/path/to/project opencode-container

# Raise resource limits for a heavy session
opencode-container --memory 8g --cpus 8

# Manage the baked skill library (see Skills Library below)
opencode-container skills enable --global
```

### Bundled agent tools: beads and herdr

The image ships pinned release binaries for [beads](https://github.com/gastownhall/beads) (`bd`, `beads`) and [herdr](https://herdr.dev) (`herdr`). Both are opt-in per launch:

- **`--herdr`** (or `OPENCODE_CONTAINER_HERDR=1`): bootstrap starts a headless herdr server, creates a workspace for `/workspace`, launches OpenCode in a pane, and attaches the herdr client. The tab is labeled `main session` (override with `OPENCODE_CONTAINER_TAB_LABEL`; empty keeps herdr's default `1`). The herdr `spaces` label defaults to the host project folder name (override with `--name` / `OPENCODE_CONTAINER_WS_NAME`; without either, `workspace`). The `agents` pane shows the agent handle `orchestrator` (override with `--agent-name` / `OPENCODE_CONTAINER_AGENT_NAME`); it stays a stable name because that is what other agents and skills use to target this session. From inside the session the agent can control panes via the `herdr` skill (generated by `bin/oc-dev herdr-skill`). If any step fails (including no usable terminal), OpenCode starts directly instead. herdr's first-run onboarding and integrations dialogs are suppressed by default (bootstrap writes `onboarding = false` into the ephemeral herdr config); to see them again, set `onboarding = true` in `~/.opencode-container/.config/herdr/config.toml`.
- **`--beads`** (or `OPENCODE_CONTAINER_BEADS=1`): on first launch in a workspace without `.beads/`, bootstrap runs `bd init` once, which creates `.beads/`, project `AGENTS.md`/`CLAUDE.md` integration, and the beads skill. Repeat launches skip it. Every host directory mounts at `/workspace`, so `bd`'s own prefix default (the current directory name) would make every project's issues `workspace-xxx`; bootstrap therefore passes an explicit `--prefix` derived from the host project folder name, falling back to the `origin` remote's repo name and overriding with `--beads-prefix` / `OPENCODE_CONTAINER_BEADS_PREFIX`. Names that say nothing about the project (`workspace`, `src`, `app`, …) and names that `bd` would reject (not lowercase alphanumeric/hyphen, not starting with a letter) are skipped in that chain. Already-created databases are fixed with `bd rename-prefix <prefix>-` (see `--dry-run`).

To iterate on either binary without rebuilding the image, drop a replacement in `~/.opencode-container-dev/bin/` (e.g. `~/.opencode-container-dev/bin/herdr`); it is mounted read-only at `/opt/host-tools` and takes PATH precedence.

After bumping `HERDR_VERSION` in the Dockerfile, regenerate the herdr skill into the host config: `bin/oc-dev herdr-skill` (writes `~/.opencode-container/config/skills/herdr/SKILL.md`).

### Bundled web UI: bdui (beads-ui)

The image ships the pinned [beads-ui](https://github.com/mantoni/beads-ui) npm package (`bdui`, a web UI for `bd`). It is opt-in per launch:

- **`--bdui`** (or `OPENCODE_CONTAINER_BDUI=1`): bootstrap starts `bdui start --host 0.0.0.0` inside the container (which auto-registers the workspace's `.beads/` database), and the launcher publishes it on a host port bound to `127.0.0.1` only, then prints the exact URL, e.g. `bdui: http://127.0.0.1:3289/`. Open it in your host browser. If `bdui` fails to start, OpenCode still launches normally with only a warning.

**Multi-project:** each container has its own network namespace and runtime dir, so N project folders = N containers, each running its own bdui. The default host port is derived from the workspace path (`3000 + cksum(path) % 1000`), so a given project always gets the same URL and concurrent projects almost never collide — but the hash can collide (birthday-paradox odds rise around ~40 concurrent projects in the 1000-port space). On collision the container fails to start the port mapping; fix with `--bdui-port N` (or `OPENCODE_CONTAINER_BDUI_PORT`) to pick a free port.

**Single-host alternative:** bdui natively supports multiple workspaces (REST `POST /api/register-workspace`, in-UI workspace picker). If you prefer one bookmarked URL for all projects, run `npm i -g beads-ui && bdui start` on the host and register each project folder — e.g. `curl -X POST http://127.0.0.1:3000/api/register-workspace -H 'content-type: application/json' -d '{"path":"/path/to/project","database":"/path/to/project/.beads"}'` — the host `bd` reads each repo's beads DB directly, so no container or port juggling is needed. Use `--bdui` per container instead when the beads DB must stay container-private.

#### Host bdui service with auto-registration

For a permanent single-host UI, the repo ships a systemd **user** service that runs one host bdui server and keeps every bead workspace in its dropdown automatically:

- `systemd/bdui.service` — `Type=simple` unit (foreground node server on `127.0.0.1:3000`)
- `systemd/bdui-serve.sh` — wrapper that locates node + beads-ui (nvm-aware), starts the server, then re-registers every workspace listed in `~/.opencode-container/bdui-workspaces.txt` (API registrations are in-memory only and would otherwise be lost on every service restart)

Install (the launcher seeds `~/.opencode-container/bdui-serve.sh` from the repo automatically on every run):

```bash
opencode-container bdui-service install    # or the manual steps below
opencode-container bdui-service status     # active state + registered workspaces
opencode-container bdui-service uninstall  # disable + remove the unit
```

Manual fallback (e.g. if you don't run the launcher from the repo):

```bash
mkdir -p ~/.config/systemd/user
cp systemd/bdui.service ~/.config/systemd/user/bdui.service
cp systemd/bdui-serve.sh ~/.opencode-container/bdui-serve.sh
systemctl --user daemon-reload
systemctl --user enable --now bdui
```

Then just use `opencode-container` normally: whenever the workspace has a `.beads/` directory and the host service answers on `http://127.0.0.1:3000`, the launcher POSTs `register-workspace` with the host paths and appends the workspace to `bdui-workspaces.txt`, so it appears in the dropdown at <http://127.0.0.1:3000> — and reappears after `systemctl --user restart bdui` or a reboot. The check is a 1-second probe; with no service running the launcher is silent and unaffected. On a workspace's very first launch `.beads/` may not exist yet (the container's `bd init` creates it a few seconds after startup), so the launcher keeps re-checking in the background while the container runs and registers the workspace as soon as `.beads/` appears. Set `OPENCODE_CONTAINER_BDUI_HOST_URL` to point at a different URL, and skip auto-registration entirely by passing `--bdui` (container-private server takes precedence).

### Bundled terminal tools: lazygit and ttt

The image also ships pinned release binaries for [lazygit](https://github.com/jesseduffield/lazygit) (git TUI client) and [ttt](https://tttedit.dev) (terminal text editor/IDE). Unlike beads and herdr, these need no launcher flags — they are always on `PATH` and run in any interactive TTY inside the container. Their runtime dependencies (`git`, `rg`) are already bundled. Configs are read from `$HOME/.config` (e.g. `/app/.config/lazygit`, `/app/.config/ttt`), which is backed by `~/.opencode-container/.config/` on the host and therefore persists between launches.

### Bundled diagramming: plantuml

[PlantUML](https://plantuml.com) ships as the official GraalVM **native** binary (no JRE in the image), pinned by version and sha256 like the other tools. It is always on `PATH`:

```bash
# From inside the container (or via the agent's shell tool):
plantuml diagram.puml -tsvg     # recommended: SVG (no host fonts needed)
plantuml -tpng diagram.puml
echo '@startuml\nA -> B\n@enduml' | plantuml -tsvg -pipe > out.svg
```

The binary and its helper libraries live at `/opt/plantuml/` (`/usr/local/bin/plantuml` is a thin wrapper that forces `-headless` and prints usage instead of the unusable Swing GUI when called with no arguments — bare `plantuml` would otherwise die with `java.awt.HeadlessException`). A small fontconfig setup with DejaVu fonts is bundled so text measurement works; `-tsvg` output is still the most reliable. Graphviz (`dot`) is **not** bundled, so diagram types that need its layout engine (class, state, component, …) need `!pragma layout smetana`; sequence and use-case diagrams work out of the box. Diagrams can also be piped through the plantuml server protocol, but no server is bundled — rendering is local.

To iterate on either binary without rebuilding the image, drop a replacement in `~/.opencode-container-dev/bin/` (e.g. `~/.opencode-container-dev/bin/lazygit`); it is mounted read-only at `/opt/host-tools` and takes PATH precedence.

### Projects that need containers (socket mode)

Some projects manage containers themselves — a `Dockerfile` to build, a
`docker compose` test stack, deployment smoke tests. The session container is
hardened and runs no engine, but with `--containers socket` the launcher
mounts the **host** engine's socket into the session (the image ships a
pinned static `docker` CLI that talks to it). This is **opt-in per project**
and gives the session **root-equivalent access to the host** through the
engine API — enable it only for projects that need it, and see
[SECURITY.md](docs/SECURITY.md) for the threat model.

Setup — one file committed in the project root:

```conf
# $PWD/opencode-container.conf
OPENCODE_CONTAINER_CONTAINERS=socket
```

Then launch from the project directory as usual; no flags needed. The socket
path defaults from the host engine: docker uses `/var/run/docker.sock` (or a
`unix://` `$DOCKER_HOST`); podman uses `$XDG_RUNTIME_DIR/podman/podman.sock`
— start it once with `systemctl --user start podman.socket`. A missing socket
is a hard error naming the fix command. Override the path with
`--containers-socket` / `OPENCODE_CONTAINER_SOCKET_PATH`.

Inside the session the agent uses plain `docker`:

```sh
docker build -t myapp:smoke .
docker compose -f docker-compose.test.yml up -d
```

What the launcher adds in socket mode:

- `-v <host-sock>:/run/docker.sock:rw` (never relabeled — `:Z` on the host
  daemon's socket would break the host) plus `DOCKER_HOST`/`CONTAINER_HOST`
  pointing at it;
- `--group-add <socket gid>` when the socket is not user-owned (rootful
  docker's `root:docker 0660` socket is otherwise inaccessible to the
  session's UID);
- `OPENCODE_WORKSPACE_HOST_PATH` — the **host** path of the workspace;
- a per-workspace writable `~/.docker` (`/app/.docker`) so `docker login`
  and contexts persist across sessions on the read-only rootfs.

**Dual-engine hosts (podman + docker):** the socket default follows the
launcher's detected engine, which prefers **podman** when both are installed —
so the session's `docker` CLI talks to podman's docker-compatible API, not
dockerd. Images, volumes, and storage then differ from the host terminal's
`docker`, even though `docker info` reports the same `name` (both default to
the hostname). Compare `DockerRootDir`/`ServerVersion` to see which daemon a
shell actually reaches:

```sh
docker info --format 'root={{.DockerRootDir}} ver={{.ServerVersion}}'
```

To share the host's docker daemon instead, set the socket explicitly —
`OPENCODE_CONTAINER_SOCKET_PATH=/var/run/docker.sock` in the project conf (or
`--containers-socket /var/run/docker.sock`) — **and select the docker engine:
`CONTAINER_ENGINE=docker` in the project conf, `launcher.conf`, or the
environment**. Mounting the rootful docker socket while the
session itself runs under *rootless podman* cannot work: podman's user
namespace squashes the socket's `root:docker` ownership to `nobody:nogroup`
inside the container and every call fails with permission denied (the
launcher warns when it detects this combination). The launcher also warns
whenever it defaults to the podman socket while a docker daemon socket exists.

**Host-path translation caveat:** the daemon resolves bind-mount sources on
the host, but the client inside the session only sees `/workspace`. Relative
paths in compose files therefore silently resolve to `/workspace/...` **on
the host** — template every bind instead:

```yaml
volumes:
  - ${OPENCODE_WORKSPACE_HOST_PATH}/tests/init.sql:/docker-entrypoint-initdb.d/init.sql:ro
```

`docker build` is unaffected (the build context is tarred and sent to the
daemon). Published compose ports land on the **host** network namespace, not
the session's — reach them via `--host-access` (`host.docker.internal`) or
run the test client inside a container on the compose network.

Synergy: `NETWORK_MODE=none` + socket mode gives the session zero network
egress while builds still work (a unix socket needs no network).

`remote` mode (forward `DOCKER_HOST` to a remote/tcp+TLS daemon, no host
socket exposure) is planned as phase 1b; until then `--containers remote`
errors out. Isolated alternatives (nested podman, dind sidecar, sysbox) are
parked follow-ups — see `docs/plan-container-socket-mode.md`.

### Serial devices (embedded projects)

Embedded work needs the session to talk to a board over a serial port
(`/dev/ttyACM0`, `/dev/ttyUSB0`, …). The launcher is `--cap-drop=ALL` and sees
no host devices by default; `--device` passes specific character devices
through — the engine grants device access without any privileges, and the
launcher maps the group ownership (usually `dialout`) so the session user can
open the port. Opt in per project:

```conf
# $PWD/opencode-container.conf
OPENCODE_CONTAINER_DEVICES=/dev/ttyACM0
```

Multiple ports: comma-separate them (`/dev/ttyACM0,/dev/ttyUSB0`) or repeat
`--device` on the CLI. The device must exist at launch — a missing or
misspelled path is a hard error (unplug/replug means relaunching the session,
since the container's `/dev` entry goes stale). The launcher warns if your
host user itself lacks read/write access to the device: add yourself to its
group on the host (e.g. `usermod -aG dialout $USER`, then re-login) — the
container inherits your host permissions, it cannot exceed them.

Inside the session the port appears at the same path (`/dev/ttyACM0`); tools
like `picocom`, `minicom`, `openocd`, or Python `pyserial` (install per
project with `uv`) work against it directly.

**Rootless podman caveat:** the session's user namespace maps only your own
uid and groups inside your subgid range. A `root:dialout 0660` port therefore
appears as `nobody:nogroup` inside the session and only root can open it —
`--group-add` cannot fix that (gid 20 is not mappable; the launcher warns at
launch when it detects this). Host-side fixes, any one of them:

```sh
sudo chmod 666 /dev/ttyACM0        # quick; reverts on unplug/replug
```

```udev
# /etc/udev/rules.d/99-serial-user.rules — persistent; then
# sudo udevadm control --reload && sudo udevadm trigger
SUBSYSTEM=="tty", KERNEL=="ttyACM[0-9]*", GROUP="dialout", MODE="0666"
```

Or keep the mode tight and hand the node to your user instead
(`OWNER="<you>", MODE="0660"` — keep-id maps your uid 1:1 into the session).
Or run the session under rootful docker (`CONTAINER_ENGINE=docker` in the
project conf), which has no user namespace and uses the device gid directly.

## Security Features

The container applies several independent layers of restriction:

- **Distroless runtime:** no package manager and no compiler; a minimal POSIX shell (`/bin/sh`) is present because OpenCode's shell tool and npm require one
- **Read-only root filesystem:** only `/tmp` (tmpfs) and mounted volumes are writable
- **Dropped capabilities:** `--cap-drop=ALL` removes all Linux capabilities (principle of least privilege)
- **No privilege escalation:** `--security-opt=no-new-privileges` blocks setuid/setgid exploits
- **Non-root user:** runs as UID 1000 (configurable at build time)
- **Resource limits:** the wrapper defaults to 4 GB memory / 4 CPUs / 2048 processes; rootless podman silently ignores these on hosts without cgroup v2 (the launcher warns when it detects that)
- **File-based secrets:** keys mounted read-only at `/run/secrets` — never baked into the image or passed on the command line; the bootstrap exports them into the session environment, so treat every stored key as readable by anything running in the session (see [Credential Minimization](#credential-minimization))
- **SELinux-compatible bind mounts:** host mounts use the private `:Z` label so Fedora's SELinux policy permits the image to access them

## Secrets Management

API keys live as plain files on the host and are loaded at container start — they are never baked into the image or passed on the command line.

### How It Works

1. Set up one file per key as shown in [Quick Start](#quick-start) (`~/.opencode-container-secrets/`, directory `700`, files `600`). The launcher re-enforces the `700` directory mode on every run and warns (without rewriting) about any secret file that is group- or world-readable.
2. The runtime bootstrap (`bootstrap.py`) reads only supported secret filenames
   from `/run/secrets` and exports them as environment variables.
   Unsupported files are ignored. Filenames are uppercased; dashes and dots
   become underscores.
3. The table below lists the supported provider secrets. Other filenames do not
   create environment variables.

### Commonly Used Secrets

| Filename | Environment Variable | Provider |
|----------|---------------------|----------|
| `anthropic_api_key` | `ANTHROPIC_API_KEY` | Anthropic |
| `openai_api_key` | `OPENAI_API_KEY` | OpenAI |
| `context7_api_key` | `CONTEXT7_API_KEY` | Context7 MCP |
| `google_application_credentials` | `GOOGLE_APPLICATION_CREDENTIALS` | Vertex AI |
| `aws_access_key_id` | `AWS_ACCESS_KEY_ID` | AWS Bedrock |
| `aws_secret_access_key` | `AWS_SECRET_ACCESS_KEY` | AWS Bedrock |
| `github_token` | `GITHUB_TOKEN` | GitHub — git push/fetch and API use (see [Git / GitHub Auth](#git--github-auth)) |

**Note:** the launcher mounts these files read-only at `/run/secrets`; the
bootstrap loads supported secrets directly into the OpenCode process
environment. OpenCode commands and plugins can therefore access configured
provider secrets. Do not place unrelated files in the secrets directory.

On SELinux-enabled hosts such as Fedora, the launcher applies the private
`:Z` label to its bind mounts automatically. This relabels the mounted paths
for container use while leaving their normal permissions unchanged.

### Credential Minimization

**Threat framing.** By default the launcher bind-mounts the *entire*
`~/.opencode-container-secrets/` directory read-only at `/run/secrets` on
every launch, and the bootstrap loads **every** supported secret file in
that directory into the session environment
(`bootstrap.py` `load_secrets()` iterates the directory and exports each
whitelisted filename — the whitelist is `SUPPORTED_SECRET_NAMES` — as an
environment variable). Without per-session selection, every session
gets every key you have stored. A compromised session — or a malicious MCP
server or skill running inside one — can therefore exfiltrate **all**
providers' keys, not just the one that session needed. (The store lives
outside `~/.opencode-container/` so no session can reach it through any
other mounted path; `/run/secrets` is the single, read-only door — and
`--secret` narrows what is behind it per launch, see below.)

What you can do today, with the mechanisms that actually exist:

1. **Use narrow-scope provider keys.** Where your provider supports it, create
   project-scoped, individually revocable, or per-agent API keys (Anthropic
   and OpenAI consoles both offer this) instead of dropping your root account
   key into the secrets dir. A leak then costs one scoped key, and revocation
   is surgical.
2. **Keep the directory minimal.** Store only the files you currently use and
   delete stale keys. The `700` directory / `600` file modes required above
   limit host-side reads, but every file in the directory is mounted into
   every container regardless of whether the bootstrap whitelists its name —
   unsupported filenames are not exported as env vars, yet they remain
   readable inside the session.
3. **Stage only the keys a session needs: `--secret`.** The repeatable
   `--secret NAME` flag (config key `SECRETS_ONLY`, comma-separated) copies
   just the named files from the store into a private `700` temp directory
   that is mounted at `/run/secrets` and removed when the session exits. A
   compromised session then sees only the keys you named:

   ```bash
   # this session gets the Anthropic key and nothing else
   bin/opencode-container --secret anthropic_api_key
   ```

   Names must be plain filenames (no paths); a name missing from the store
   warns and is skipped, and if nothing is staged the session runs with no
   secrets at all. The default (no `--secret`) keeps mounting the whole
   store, so minimization is opt-in per launch.
4. **Full profile separation with a separate `HOME`.** For a completely
   isolated profile (config, sessions, and secrets), run with a different
   `HOME`, which relocates the whole state layout and must be seeded first:

    ```bash
    HOME=/tmp/oc-min bin/opencode-container init   # creates /tmp/oc-min/.opencode-container
    # copy the config you need into /tmp/oc-min/.opencode-container/config/, then
    # place ONLY the secret files this session needs in
    # /tmp/oc-min/.opencode-container-secrets/
    HOME=/tmp/oc-min bin/opencode-container
    ```

    Use this when `--secret` is not enough — e.g. you also want separate
    session history and config, not just a filtered key view.

### Git / GitHub Auth

The image ships `git` (and `lazygit`) but **no SSH client and no `gh`**, and
the runtime rootfs is read-only with no TTY for interactive prompts — so
HTTPS + a personal access token (PAT) is the only supported git auth path.
The container bridges a stored PAT into git automatically:

1. Store the PAT once on the host (same store as provider keys):

   ```bash
   echo "ghp_..." > ~/.opencode-container-secrets/github_token
   chmod 600 ~/.opencode-container-secrets/github_token
   ```

2. Launch normally. Two consumers pick the token up inside the session:
   - **git itself:** the image bakes a system `/etc/gitconfig` whose
     `credential.helper` (`/usr/local/bin/git-credential-opencode`) answers
     git's HTTPS credential requests for `github.com` with
     `x-access-token` / the token — no per-repo config, no token in the
     remote URL, nothing in shell history. `git push`/`fetch`/`pull` and
     lazygit pushes work out of the box.
   - **Everything else:** the bootstrap exports the file as `GITHUB_TOKEN`
     in the session environment for non-git uses (curl against the API,
     scripts).

If you use GitHub Enterprise, point the helper at your hostname with the
`GITHUB_CREDENTIAL_HOST` config key or env var; the helper then serves the
token only for that host instead of `github.com`:

```bash
echo "GITHUB_CREDENTIAL_HOST=ghe.example.com" >> ~/.opencode-container/launcher.conf
```

Interaction with [Credential Minimization](#credential-minimization): the
helper reads `/run/secrets/github_token`, so a `--secret` run that omits
`github_token` leaves git unauthenticated (pushes fail exactly as before
the bridge existed). Stage it explicitly when the session should push:
`bin/opencode-container --secret anthropic_api_key --secret github_token`.

The token is reachable by anything running inside the session (git helpers
are ordinary subprocesses, and the staged file is session-readable) — treat
it like every other stored secret and use a narrow-scope, revocable PAT.

## Data Persistence & Configuration

When using the wrapper script (`bin/opencode-container`):

| Data | Location | Description |
|------|----------|-------------|
| **Home Directory** | `~/.opencode-container/` | OpenCode plugins, settings, persistent tool configs (`config/`, `.config/`, `.opencode/`, `.dolt/`) |
| **Sessions** | `~/.opencode-container/projects/<name>-<hash>/share/` | Per-workspace session store (keyed by workspace path) |
| **TUI state** | `~/.opencode-container/projects/<name>-<hash>/state/` | Per-workspace tabs, prompt history, model selection |
| **Plan files** | `~/.opencode-container/projects/<name>-<hash>/plans/` | Per-workspace plan-mode documents (mounted at `/app/.opencode/plan`) |
| **Secrets** | `~/.opencode-container-secrets/` | API keys and credentials (outside the state dir; mounted only at `/run/secrets`, read-only) |
| **Launcher defaults** | `~/.opencode-container/launcher.conf`, `profiles/` | Persisted CLI options (see [Configuration files](#configuration-files)) |
| **Config** | `./config/` (this repo) | OpenCode configuration, MCP servers, global skill enablement |
| **Workspace** | Current directory | Your project files |

The launcher mounts only the rows above into the container — never the whole
state dir. Rebuildable caches (`~/.cache`, `~/.npm`, `~/.bun`, `~/.java`,
`~/.beads`) are ephemeral tmpfs inside the container, so they are discarded
when the session ends; other workspaces' `projects/` dirs, the launcher's own
files (`launcher.conf`, `profiles/`, bdui state), and the key store are not
visible to sessions at all.

Because every workspace mounts at `/workspace` inside the container, OpenCode would otherwise merge all projects' sessions into one list and restore another workspace's session tabs (its TUI state keys tabs by cwd). The launcher therefore mounts a dedicated session store at `/app/.local/share`, TUI state at `/app/.local/state`, and plan-mode files at `/app/.opencode/plan` (OpenCode's default plan directory) per workspace path. Older versions kept a single shared store at `~/.opencode-container/.local/share/opencode/`; that history is no longer shown and can be deleted once you no longer need it.

## Skills Library

The image bakes the [my-skills](https://github.com/tslator/my-skills) skill library at `/opt/my-skills` (stable symlink: `/opt/skills`), root-owned so the agent cannot edit its own skill sources. No network access or `--host-access` is involved: skill content ships in the image, and enablement is plain OpenCode configuration — the native `skills` key in `opencode.json` lists directories to discover skills from.

### Fleet skills

Fleet/workflow skills (`fleet-orchestrator`, `fleet-bead-pilot`) live in the my-skills `fleet-skills/` area and are installed like any other library skill, e.g. `bin/opencode-container skills enable fleet-orchestrator`. The `herdr` skill is tool-owned: regenerate it from the image's pinned herdr binary with `bin/oc-dev herdr-skill` (writes to `~/.opencode-container/config/skills/herdr/`).

### Global vs project layering

| Layer | File | For |
|-------|------|-----|
| Global | `~/.opencode-container/config/opencode.json` | how-you-work skills (workflow, orchestration, all meta-skills) |
| Project | `<project>/opencode.json` (or `.opencode/opencode.json`) | language/domain skills (e.g. Python) |

Project entries **append** to global ones (both layers are active together), edits are picked up live by the config watcher — no restart — and unknown paths degrade with a warning instead of failing.

### Managing skills

```bash
# enable the whole library globally (writes the global config's skills array)
opencode-container skills enable --global

# enable for one project (default: current directory)
cd ~/my-python-project && opencode-container skills enable

# inspect / remove / other installer subcommands
opencode-container skills status
opencode-container skills disable --global
opencode-container skills list
```

`skills <args...>` runs the image-baked installer (`/opt/my-skills/scripts/install_skills.py`) in a one-shot hardened container; `--global` maps to the mounted global config, `--project DIR` mounts `DIR`. Inside a session, the baked meta-skills (all default-enabled) can interview you and curate per-skill selections directly.

**First run:** the default config enables all baked meta-skills (`meta-skill-library-admin`, `meta-skill-eng-brief`, `meta-skill-eng-review`) via the `/opt/skills/meta-skills` directory entry. Just ask the agent — e.g. "help me choose skills for this project" — and it will walk the taxonomy with you and write the right config layer. Existing state dirs predate the default; run `opencode-container -u` once (or `opencode-container skills enable --global`) to adopt it.

### Updating skill content

Enablement changes are config edits only. To pick up new or changed skills from the library, bump the pin and rebuild:

```bash
bin/oc-dev skills-bump   # re-pin vendor/my-skills.sha to upstream HEAD
bin/oc-dev build         # re-vendor the checkout and rebuild the image
```

## Commands Library

The same my-skills checkout can ship slash commands via a top-level `commands/`
directory (`.md` files; body is the prompt template, optional frontmatter:
`description`, `agent`, `model`, `subagent`). At container start, `bootstrap.py`
symlinks `/opt/my-skills/commands` into the mounted config dir as
`~/.opencode-container/config/commands/my-skills-commands`, so library commands
appear as `/my-skills-commands/<name>` — namespaced, read-only, and incapable of
colliding with your own commands.

| Layer | Path | Command name |
|-------|------|--------------|
| Library (image) | `/opt/my-skills/commands/review.md` | `/my-skills-commands/review` |
| User global (host) | `~/.opencode-container/config/commands/review.md` | `/review` |
| Project | `<project>/.opencode/commands/review.md` | `/review` (overrides global) |

The symlink is created on the host volume but only resolves in-container (where
`/opt/my-skills` exists), so it looks dangling on the host — that is expected.
An existing real file/dir (or foreign symlink) at that name is never clobbered;
bootstrap warns and skips. New library commands arrive via the same
`skills-bump` + `build` cycle as skills.

## Advanced Usage

### Accessing Host Services

By default, `127.0.0.1` inside the container refers to the container itself.
The default bridge network can still have engine- and host-firewall-dependent
reachability to host or local-network services. Launch with `--host-access` to
add an engine-appropriate host alias:

```bash
opencode-container --host-access
```

Inside the container, reach host ports via:

- **Docker:** `http://host.docker.internal:<port>`
- **Podman:** `http://host.containers.internal:<port>`

The launcher prints a warning when host access is enabled. Host services must
authenticate requests and should not expose administrative endpoints to the
agent. On Linux, host services must listen beyond `127.0.0.1` — bind them to
`0.0.0.0` (or, with Docker, the bridge IP usually `172.17.0.1`) if access is
required.

**Note:** skills no longer need `--host-access` — the skill library ships in
the image (see [Skills Library](#skills-library)); host access is only for
reaching host-run services such as model gateways.

**Example — OmniRoute gateway:** with Omniroute listening on port 20128, paste this into `~/.opencode-container/config/opencode.json`, then launch `opencode-container --host-access`. It serves an OpenAI-compatible `/v1` and is keyless by default; if a key is ever needed, add `"apiKey": "{env:OMNIROUTE_API_KEY}"` under `options`. Podman users: use `host.containers.internal` in `baseURL` instead.

```json
{
  "provider": {
    "omniroute": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "OmniRoute",
      "options": {
        "baseURL": "http://host.docker.internal:20128/v1"
      },
      "models": {
        "auto": { "name": "OmniRoute auto" }
      }
    }
  }
}
```

### Network Egress

By default the container joins the engine's default bridge network and has
**unrestricted internet egress**. The launcher passes no `--network` flag
unless you ask it to, and this is intentional: OpenCode needs outbound access
to reach model-provider APIs, and first launches fetch npm-based
providers/plugins and `npx`/`uvx` MCP servers on demand.

`--host-access` is **not a firewall** and does not by itself expose or protect
anything: it only adds the engine's host alias (`host.docker.internal` for
Docker, `host.containers.internal` for Podman) via `--add-host`. Whether the
default bridge can reach host or LAN services is engine- and
host-firewall-dependent, with or without the flag.

**Restricting egress.** The launcher offers `--network` (config key
`NETWORK_MODE`) as a passthrough to the engine's `--network` option:

- `--network none` — no network at all. The launcher warns: OpenCode cannot
  reach model-provider APIs, on-demand npm provider/plugin downloads,
  `npx`/`uvx` MCP servers, or web search — all stop working. Use only for
  fully offline workflows against a locally reachable model.
- `--network <name>` — join a network you defined on the engine. This is how
  you get *partial* egress (e.g. internet but no host/LAN access): create an
  internal network (`podman network create --internal`, or the docker
  equivalent) with a filtering gateway or firewall rules, and route or proxy
  what you want to allow.
- `--network host` — the session shares the host network namespace; container
  network isolation is disabled entirely. The launcher warns when you pick it.

For finer control beyond network names, the existing escape hatches remain:
engine-level firewall configuration on the bridge, or proxy forwarding
(`HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY` are forwarded credential-free into the
container — filtering, not blocking: anything that ignores proxy env vars
still connects directly).

Regardless of egress policy, the container's own network namespace stays
isolated from the host's — what is unrestricted is outbound internet traffic,
not host-internal interfaces.

### Development Commands

```bash
bin/oc-dev --help                       # list all commands
bin/oc-dev test                         # Python + shell integration tests
bin/oc-dev test --e2e                   # also run container E2E tests
bin/oc-dev build                        # Build with auto-detected UID/GID
bin/oc-dev build 2.0.9                  # Build a specific OpenCode version
bin/oc-dev build-latest                 # Build the latest OpenCode release
bin/oc-dev tag-latest 2.0.9             # Tag a built version as latest
bin/oc-dev shell                        # Debug shell (builder-tools stage with bash)
bin/oc-dev clean                        # Remove image
```

For Python-only validation, run `uv sync --frozen --group dev` once and
`uv run pytest`. Test sources are grouped under `tests/unit`,
`tests/integration`, and `tests/e2e`. `uv` and `pytest` are maintainer tooling;
the deployed Bootstrap remains the stdlib-only
[`bootstrap.py`](./bootstrap.py), copied directly into the image. Runtime `uv`
is still available inside the image for user projects.

The version examples above match `ARG OPENCODE_VERSION` in the Dockerfile; check there for the current default. The binary is pinned by tarball hash (`ARG OPENCODE_SHA256`); `bin/oc-dev build <version>` overrides both (empty hash falls back to the npm registry's integrity check). To bump manually: fetch the new hash with `curl -fsSL "https://registry.npmjs.org/@opencode%2fcli-linux-x64/-/cli-linux-x64-<version>.tgz" | sha256sum`.

### Manual Container Run

For advanced users who need custom container configuration. The wrapper script is the maintained reference and defaults to 4 GB / 4 CPUs. Identical flags work with both `docker run` and `podman run`. Adjust the config mount to your clone path.

```bash
docker run --rm -it \
  --workdir /workspace \
  --read-only \
  --tmpfs /tmp:exec,size=512m,mode=1777 \
  --cap-drop ALL \
  --security-opt=no-new-privileges \
  --memory=2g \
  --cpus=2 \
  -v ~/.opencode-container/.config:/app/.config:rw,Z \
  -v ~/.opencode-container/config:/app/.config/opencode:rw,Z \
  -v ~/.opencode-container/.opencode:/app/.opencode:rw,Z \
  -v ~/.opencode-container/.dolt:/app/.dolt:rw,Z \
  -v ~/.opencode-container/projects/<name>-<hash>/share:/app/.local/share:rw,Z \
  -v ~/.opencode-container/projects/<name>-<hash>/state:/app/.local/state:rw,Z \
  -v ~/.opencode-container/projects/<name>-<hash>/plans:/app/.opencode/plan:rw,Z \
  --tmpfs /app/.cache:exec,size=2g,mode=1777 \
  --tmpfs /app/.npm:exec,size=1g,mode=1777 \
  -v $(pwd):/workspace:rw,Z \
  -v ~/.opencode-container-secrets:/run/secrets:ro,Z \
  opencode-container
```

`<name>-<hash>` is the launcher's per-workspace slug (workspace folder name +
hash of its path, under `~/.opencode-container/projects/`); reuse it to share
session history with wrapper runs, or point the three per-workspace mounts at
fresh directories for an isolated manual run. The wrapper also adds tmpfs for
`/app/.bun`, `/app/.java`, and `/app/.beads`. The plans mount nests inside the
shared `/app/.opencode` mount, so plan files stay per-workspace.

### Building Manually

```bash
# Default UID/GID (1000) — same flags for podman build
docker build -t opencode-container .

# With your UID/GID (recommended)
docker build --build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g) -t opencode-container .

# With version tag
docker build --build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g) -t opencode-container:2.0.9 .
```

`bin/oc-dev build` does this for you with whichever engine is installed (override with `CONTAINER_ENGINE=docker` or `CONTAINER_ENGINE=podman`).

### Adding a Custom CA Bundle

Place an optional PEM bundle named `custom-ca.crt` at the build-context root and run `bin/oc-dev build`. The image keeps Debian's default certificates, splits and validates each certificate from the bundle, then runs `update-ca-certificates` after `ca-certificates` is installed. The normalized certificates are retained so hash-based TLS lookups continue to work in the distroless runtime.

This uses a BuildKit-capable builder to read the optional file without requiring a placeholder in the repository.

The custom CA is installed before the remaining build-time HTTPS downloads, including NodeSource and OpenCode. npm is configured to use the resulting system CA bundle for both build-time and runtime registry access. The initial Debian package bootstrap still uses the base image's system trust.

### Building Behind a Proxy

Export credential-free proxy variables in your shell and `bin/oc-dev build` / `bin/oc-dev build-builder-tools`. BuildKit supplies them to network commands without storing them as image `ENV` values; runtime commands receive both upper- and lower-case forms (so apt/curl/npm all pick them up):

```bash
export HTTP_PROXY=http://proxy.example:3128
export HTTPS_PROXY=$HTTP_PROXY
export NO_PROXY=localhost,127.0.0.1
bin/oc-dev build
```

Credential-free proxy URLs are forwarded into the running container, so
OpenCode inside it can reach the network. Proxy URLs containing embedded
credentials are rejected; use a credential-free proxy or configure proxy
authentication outside this launcher. If a previously failed (no-proxy) build
left stale layers, run `bin/oc-dev prune-cache` first. Note: if your proxy terminates
TLS with a corporate CA certificate, build-time certificate validation will
still fail unless that CA is added to the image.

### Runtime Details

The image uses a multi-stage build with a distroless runtime:

- **Base:** `gcr.io/distroless/base-debian13` (no package manager; Debian `dash` is added as `/bin/sh` for OpenCode's shell tool and npm)
- **Node.js:** Node 24 from NodeSource, runtime dependencies extracted via `collect-runtime-deps.sh`
- **Python:** Python 3 with venv support from Debian 13, plus pinned [uv](https://github.com/astral-sh/uv) release binaries (`uv`, `uvx`) for fast package/project management
- **OpenCode:** installed from the checksum-verified npm platform tarball (`@opencode/cli-linux-x64`), pinned via `OPENCODE_VERSION` + `OPENCODE_SHA256`
- **Runtime collector:** resolves and verifies every executable in the Dockerfile manifest before the final image is assembled
- **Bootstrap:** `bootstrap.py` loads supported secrets from `/run/secrets`, then execs OpenCode
