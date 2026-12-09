#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT

mkdir -p "$TEST_DIR/bin" "$TEST_DIR/home" "$TEST_DIR/workspace" "$TEST_DIR/repo/config" "$TEST_DIR/repo/systemd"
cp "$ROOT_DIR/systemd/bdui-serve.sh" "$ROOT_DIR/systemd/bdui.service" "$TEST_DIR/repo/systemd/"
cat > "$TEST_DIR/bin/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$ARGS_FILE"
EOF
chmod +x "$TEST_DIR/bin/podman"

ARGS_FILE="$TEST_DIR/args" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" -w -e

grep -F "$TEST_DIR/home/.opencode-container:/app:rw,Z" "$TEST_DIR/args"
grep -F "$TEST_DIR/home/.opencode-container/config:/app/.config/opencode:rw,Z" "$TEST_DIR/args"
grep -F "$TEST_DIR/home/.opencode-container/secrets:/run/secrets:ro,Z" "$TEST_DIR/args"
grep -F "$TEST_DIR/workspace:/workspace:rw,Z" "$TEST_DIR/args"
# per-project data and state dirs mounted over /app/.local/{share,state}
# (sessions and TUI tabs isolated per workspace)
grep -E '^[^ ]*/home/.opencode-container/projects/workspace-[0-9a-f]+/share:/app/.local/share:rw,Z$' "$TEST_DIR/args"
grep -E '^[^ ]*/home/.opencode-container/projects/workspace-[0-9a-f]+/state:/app/.local/state:rw,Z$' "$TEST_DIR/args"
grep -E '^[^ ]*/home/.opencode-container/projects/workspace-[0-9a-f]+/plans:/app/.claude/plans:rw,Z$' "$TEST_DIR/args"
[ -d "$TEST_DIR/home/.opencode-container/projects" ]
[ -n "$(find "$TEST_DIR/home/.opencode-container/projects" -type d -name state -print -quit)" ]

grep -Fx -- 'OPENCODE_ENABLE_EXA=1' "$TEST_DIR/args"
grep -Fx -- 'OPENCODE_EXPERIMENTAL=1' "$TEST_DIR/args"
grep -Fx -- 'OPENCODE_ENABLE_EXPERIMENTAL_MODELS=1' "$TEST_DIR/args"
# herdr display name defaults to the workspace folder name
grep -Fx -- 'OPENCODE_CONTAINER_WS_NAME=workspace' "$TEST_DIR/args"
[ "$(grep -c -- '^--env$' "$TEST_DIR/args")" -eq 4 ]

# herdr/beads opt-ins plus host-tools dev override
mkdir -p "$TEST_DIR/home/.opencode-container/bin"
ARGS_FILE="$TEST_DIR/args2" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --herdr --beads

grep -Fx -- 'OPENCODE_CONTAINER_HERDR=1' "$TEST_DIR/args2"
grep -Fx -- 'OPENCODE_CONTAINER_BEADS=1' "$TEST_DIR/args2"
grep -F "$TEST_DIR/home/.opencode-container/bin:/opt/host-tools:ro,Z" "$TEST_DIR/args2"
grep -Fx -- 'PATH=/opt/host-tools:/usr/local/bin:/usr/bin' "$TEST_DIR/args2"

# host environment opt-in works without flags
ARGS_FILE="$TEST_DIR/args3" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_HERDR=1 \
  "$ROOT_DIR/bin/opencode-container"

grep -Fx -- 'OPENCODE_CONTAINER_HERDR=1' "$TEST_DIR/args3"
grep -Fx -- 'OPENCODE_CONTAINER_BEADS=1' "$TEST_DIR/args3" && exit 1

# --name overrides the herdr display name; host env overrides the folder default
ARGS_FILE="$TEST_DIR/args_name" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --name my-app
grep -Fx -- 'OPENCODE_CONTAINER_WS_NAME=my-app' "$TEST_DIR/args_name"
ARGS_FILE="$TEST_DIR/args_name_env" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_WS_NAME=from-env \
  "$ROOT_DIR/bin/opencode-container"
grep -Fx -- 'OPENCODE_CONTAINER_WS_NAME=from-env' "$TEST_DIR/args_name_env"
ARGS_FILE="$TEST_DIR/args_name_cli" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_WS_NAME=from-env \
  "$ROOT_DIR/bin/opencode-container" --name from-cli
grep -Fx -- 'OPENCODE_CONTAINER_WS_NAME=from-cli' "$TEST_DIR/args_name_cli"

# --agent-name sets the herdr agent name; unset keeps the bootstrap default
ARGS_FILE="$TEST_DIR/args_agent" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --agent-name orch-2
grep -Fx -- 'OPENCODE_CONTAINER_AGENT_NAME=orch-2' "$TEST_DIR/args_agent"
grep -Fx -- 'OPENCODE_CONTAINER_WS_NAME=workspace' "$TEST_DIR/args_agent"
grep -F -- 'OPENCODE_CONTAINER_AGENT_NAME' "$TEST_DIR/args" && exit 1

# -h/--help prints wrapper usage without invoking the engine or creating state dirs
ARGS_FILE="$TEST_DIR/args_help" \
HOME="$TEST_DIR/home2" \
PATH="$TEST_DIR/bin:$PATH" \
  "$ROOT_DIR/bin/opencode-container" --help > "$TEST_DIR/usage"
grep -F -- '--opencode-help' "$TEST_DIR/usage"
grep -F -- '--websearch' "$TEST_DIR/usage"
[ ! -e "$TEST_DIR/args_help" ]
[ ! -e "$TEST_DIR/home2/.opencode-container" ]

# --opencode-help runs the container with --help only (no state mounts)
ARGS_FILE="$TEST_DIR/args4" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --opencode-help
[ "$(tail -n1 "$TEST_DIR/args4")" = "--help" ]
grep -F -- '/workspace:rw,Z' "$TEST_DIR/args4" && exit 1
grep -F -- '--workdir' "$TEST_DIR/args4" && exit 1

# skills subcommand: global mode maps --global to the mounted global config
ARGS_FILE="$TEST_DIR/args_skills_g" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" skills enable --global
grep -Fx -- '--config' "$TEST_DIR/args_skills_g" >/dev/null
grep -Fx -- '/app/.config/opencode/opencode.json' "$TEST_DIR/args_skills_g" >/dev/null
grep -Fx -- '/opt/my-skills/scripts/install_skills.py' "$TEST_DIR/args_skills_g"
grep -F -- '/home/.opencode-container/config:/app/.config/opencode:rw,Z' "$TEST_DIR/args_skills_g"
grep -F -- '/workspace:rw,Z' "$TEST_DIR/args_skills_g" && exit 1
grep -Fx -- '--workdir' "$TEST_DIR/args_skills_g" >/dev/null
grep -Fx -- '/app' "$TEST_DIR/args_skills_g" >/dev/null

# skills subcommand: --project DIR mounts DIR at /workspace and rewrites the arg
ARGS_FILE="$TEST_DIR/args_skills_p" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" skills enable --project "$TEST_DIR/workspace"
grep -F -- "$TEST_DIR/workspace:/workspace:rw,Z" "$TEST_DIR/args_skills_p"
grep -Fx -- '/workspace' "$TEST_DIR/args_skills_p" >/dev/null
grep -Fx -- '--config' "$TEST_DIR/args_skills_p" && exit 1

# --bdui publishes a deterministic per-workspace 127.0.0.1 port and opts in
ARGS_FILE="$TEST_DIR/args_bdui" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --bdui
expected_port=$((3000 + $(printf '%s' "$(readlink -f "$TEST_DIR/workspace")" | cksum | cut -d' ' -f1) % 1000))
grep -Fx -- "127.0.0.1:${expected_port}:3000" "$TEST_DIR/args_bdui"
grep -Fx -- '-p' "$TEST_DIR/args_bdui" >/dev/null
grep -Fx -- 'OPENCODE_CONTAINER_BDUI=1' "$TEST_DIR/args_bdui"

# --bdui-port overrides the hashed port
ARGS_FILE="$TEST_DIR/args_bdui2" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --bdui --bdui-port 4599
grep -Fx -- "127.0.0.1:4599:3000" "$TEST_DIR/args_bdui2"

# no --bdui: no port publishing, no bdui env
ARGS_FILE="$TEST_DIR/args_nobdui" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container"
grep -F -- '3000' "$TEST_DIR/args_nobdui" && exit 1
grep -Fx -- 'OPENCODE_CONTAINER_BDUI=1' "$TEST_DIR/args_nobdui" && exit 1

# host bdui service wrapper is seeded from the repo
cmp -s "$ROOT_DIR/systemd/bdui-serve.sh" "$TEST_DIR/home/.opencode-container/bdui-serve.sh"

# --- host bdui auto-registration ---------------------------------------------
# stub bdui server: answers /api/workspaces, records POST bodies
python3 - "$TEST_DIR" <<'PY' &
import http.server, pathlib, sys
d = pathlib.Path(sys.argv[1])
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers()
        self.wfile.write(b'{"ok":true,"workspaces":[]}')
    def do_POST(self):
        n = int(self.headers.get('content-length', 0))
        d.joinpath('bdui-post.json').write_bytes(self.rfile.read(n))
        self.send_response(200); self.end_headers(); self.wfile.write(b'{"ok":true}')
    def log_message(self, *a): pass
srv = http.server.HTTPServer(('127.0.0.1', 0), H)
d.joinpath('bdui-port').write_text(str(srv.server_address[1]))
srv.serve_forever()
PY
STUB_PID=$!
for i in $(seq 1 50); do [ -f "$TEST_DIR/bdui-port" ] && break; sleep 0.1; done
BDUI_URL="http://127.0.0.1:$(cat "$TEST_DIR/bdui-port")"
trap 'kill $STUB_PID 2>/dev/null || true; rm -rf "$TEST_DIR"' EXIT

# no .beads: no registration
ARGS_FILE="$TEST_DIR/args_noreg" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_BDUI_HOST_URL="$BDUI_URL" \
  "$ROOT_DIR/bin/opencode-container"
[ ! -f "$TEST_DIR/home/.opencode-container/bdui-workspaces.txt" ]

# .beads present: registered + recorded
mkdir -p "$TEST_DIR/workspace/.beads"
ARGS_FILE="$TEST_DIR/args_reg" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_BDUI_HOST_URL="$BDUI_URL" \
  "$ROOT_DIR/bin/opencode-container"
grep -Fxq "$(readlink -f "$TEST_DIR/workspace")" "$TEST_DIR/home/.opencode-container/bdui-workspaces.txt"
grep -F '"database"' "$TEST_DIR/bdui-post.json" | grep -Fq '.beads'

# --bdui (container-private) skips host registration
rm "$TEST_DIR/bdui-post.json"
ARGS_FILE="$TEST_DIR/args_reg2" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_BDUI_HOST_URL="$BDUI_URL" \
  "$ROOT_DIR/bin/opencode-container" --bdui
[ ! -f "$TEST_DIR/bdui-post.json" ]

# dead server: launcher unaffected, nothing recorded
ARGS_FILE="$TEST_DIR/args_dead" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_BDUI_HOST_URL="http://127.0.0.1:1" \
  "$ROOT_DIR/bin/opencode-container"
grep -Fxq "$(readlink -f "$TEST_DIR/workspace")" "$TEST_DIR/home/.opencode-container/bdui-workspaces.txt"

# stale list entries are pruned on launch (deleted project or beads removed)
printf '%s\n%s\n' "$TEST_DIR/gone" "$(readlink -f "$TEST_DIR/workspace")" \
  > "$TEST_DIR/home/.opencode-container/bdui-workspaces.txt"
ARGS_FILE="$TEST_DIR/args_prune" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container"
grep -Fxq "$(readlink -f "$TEST_DIR/workspace")" "$TEST_DIR/home/.opencode-container/bdui-workspaces.txt"
grep -F "gone" "$TEST_DIR/home/.opencode-container/bdui-workspaces.txt" && exit 1

# first-launch race: .beads appears only after the engine starts (bd init runs
# inside the container); the background re-check must register it before exit
mkdir -p "$TEST_DIR/bin_slow"
cat > "$TEST_DIR/bin_slow/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$ARGS_FILE"
sleep 5
EOF
chmod +x "$TEST_DIR/bin_slow/podman"
mkdir -p "$TEST_DIR/ws_race"
rm -f "$TEST_DIR/bdui-post.json"
ARGS_FILE="$TEST_DIR/args_race" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin_slow:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/ws_race" \
OPENCODE_CONTAINER_BDUI_HOST_URL="$BDUI_URL" \
  "$ROOT_DIR/bin/opencode-container" &
RACE_PID=$!
sleep 0.5
mkdir -p "$TEST_DIR/ws_race/.beads"
wait "$RACE_PID"
grep -Fxq "$(readlink -f "$TEST_DIR/ws_race")" "$TEST_DIR/home/.opencode-container/bdui-workspaces.txt"
grep -Fq 'ws_race' "$TEST_DIR/bdui-post.json"

# --- bdui-service subcommand --------------------------------------------------
cat > "$TEST_DIR/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
EOF
chmod +x "$TEST_DIR/bin/systemctl"

SYSTEMCTL_LOG="$TEST_DIR/systemctl" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" bdui-service install
grep -F "daemon-reload" "$TEST_DIR/systemctl"
grep -F "enable --now bdui" "$TEST_DIR/systemctl"
grep -Fq "Description=beads-ui" "$TEST_DIR/home/.config/systemd/user/bdui.service"

SYSTEMCTL_LOG="$TEST_DIR/systemctl" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" bdui-service status
grep -F "is-active bdui" "$TEST_DIR/systemctl"

SYSTEMCTL_LOG="$TEST_DIR/systemctl" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" bdui-service uninstall
grep -F "disable --now bdui" "$TEST_DIR/systemctl"
[ ! -f "$TEST_DIR/home/.config/systemd/user/bdui.service" ]

HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" bdui-service bogus && exit 1

# --- init subcommand ----------------------------------------------------------
# fresh home: creates state dirs, seeds config + bdui wrapper, no engine call
ARGS_FILE="$TEST_DIR/args_init" \
HOME="$TEST_DIR/home3" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" init > "$TEST_DIR/init_out"
grep -F "initialized" "$TEST_DIR/init_out"
[ ! -e "$TEST_DIR/args_init" ]
[ -d "$TEST_DIR/home3/.opencode-container/.config" ]
[ -d "$TEST_DIR/home3/.opencode-container/config" ]
[ -d "$TEST_DIR/home3/.opencode-container/secrets" ]
[ "$(stat -c '%a' "$TEST_DIR/home3/.opencode-container")" = 700 ]
[ "$(stat -c '%a' "$TEST_DIR/home3/.opencode-container/secrets")" = 700 ]
cmp -s "$ROOT_DIR/systemd/bdui-serve.sh" "$TEST_DIR/home3/.opencode-container/bdui-serve.sh"

# seed repo config defaults
mkdir -p "$TEST_DIR/repo/config"
echo '{"seeded":true}' > "$TEST_DIR/repo/config/opencode.json"
HOME="$TEST_DIR/home3" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" init > "$TEST_DIR/init_out2"
grep -F "already initialized" "$TEST_DIR/init_out2"
grep -F '"seeded":true' "$TEST_DIR/home3/.opencode-container/config/opencode.json"

# re-run never overwrites user edits
echo '{"user":true}' > "$TEST_DIR/home3/.opencode-container/config/opencode.json"
HOME="$TEST_DIR/home3" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" init >/dev/null
grep -F '"user":true' "$TEST_DIR/home3/.opencode-container/config/opencode.json"

echo "launcher mount and environment checks passed"
