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

# Narrow mounts (T4): the whole state dir must never be mounted at /app;
# only allow-listed subpaths may appear as mount sources.
grep -F "$TEST_DIR/home/.opencode-container:/app:rw,Z" "$TEST_DIR/args" && exit 1
grep -F "$TEST_DIR/home/.opencode-container/config:/app/.config/opencode:rw,Z" "$TEST_DIR/args"
grep -F "$TEST_DIR/home/.opencode-container-secrets:/run/secrets:ro,Z" "$TEST_DIR/args"
grep -F "$TEST_DIR/workspace:/workspace:rw,Z" "$TEST_DIR/args"
# HOME dotdirs that lose the parent mount get tmpfs so caches stay writable
grep -F -- '/app/.cache:exec,size=2g,mode=1777' "$TEST_DIR/args"
grep -F -- '/app/.npm:exec,size=1g,mode=1777' "$TEST_DIR/args"
# persistent HOME dotdirs are explicit host mounts
grep -F "$TEST_DIR/home/.opencode-container/.config:/app/.config:rw,Z" "$TEST_DIR/args"
grep -F "$TEST_DIR/home/.opencode-container/.opencode:/app/.opencode:rw,Z" "$TEST_DIR/args"
grep -F "$TEST_DIR/home/.opencode-container/.dolt:/app/.dolt:rw,Z" "$TEST_DIR/args"
# per-project data and state dirs mounted over /app/.local/{share,state}
# (sessions and TUI tabs isolated per workspace)
grep -E '^[^ ]*/home/.opencode-container/projects/workspace-[0-9a-f]+/share:/app/.local/share:rw,Z$' "$TEST_DIR/args"
grep -E '^[^ ]*/home/.opencode-container/projects/workspace-[0-9a-f]+/state:/app/.local/state:rw,Z$' "$TEST_DIR/args"
grep -E '^[^ ]*/home/.opencode-container/projects/workspace-[0-9a-f]+/plans:/app/.opencode/plan:rw,Z$' "$TEST_DIR/args"
[ -d "$TEST_DIR/home/.opencode-container/projects" ]
[ -n "$(find "$TEST_DIR/home/.opencode-container/projects" -type d -name state -print -quit)" ]
# the dead .claude plan path (opencode <2.3 default) must not be mounted
grep -F "/app/.claude" "$TEST_DIR/args" && exit 1

# plan-leak migration: files left in the shared .opencode/plan dir by older
# launchers are quarantined to projects/_migrated-plans on the next run
mkdir -p "$TEST_DIR/home/.opencode-container/.opencode/plan"
printf 'leaked' > "$TEST_DIR/home/.opencode-container/.opencode/plan/leaked.md"
ARGS_FILE="$TEST_DIR/args_migrate" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" >"$TEST_DIR/migrate_out" 2>&1
[ ! -e "$TEST_DIR/home/.opencode-container/.opencode/plan/leaked.md" ]
[ -f "$TEST_DIR/home/.opencode-container/projects/_migrated-plans/leaked.md" ]
grep -F "_migrated-plans" "$TEST_DIR/migrate_out"

# secrets-permissions guard (T15): loose file modes warn; the dir is
# auto-enforced to 700 by setup_state_dirs; tight modes stay silent
mkdir -p "$TEST_DIR/home7/.opencode-container-secrets"
printf 'k' > "$TEST_DIR/home7/.opencode-container-secrets/anthropic_api_key"
chmod 755 "$TEST_DIR/home7/.opencode-container-secrets"
chmod 644 "$TEST_DIR/home7/.opencode-container-secrets/anthropic_api_key"
ARGS_FILE="$TEST_DIR/args_perm" \
HOME="$TEST_DIR/home7" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" 2>"$TEST_DIR/perm_err"
grep -F "group/world-readable" "$TEST_DIR/perm_err"
grep -F "anthropic_api_key" "$TEST_DIR/perm_err"
[ "$(stat -c '%a' "$TEST_DIR/home7/.opencode-container-secrets")" = 700 ]
chmod 600 "$TEST_DIR/home7/.opencode-container-secrets/anthropic_api_key"
ARGS_FILE="$TEST_DIR/args_perm2" \
HOME="$TEST_DIR/home7" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" 2>"$TEST_DIR/perm_err2"
[ ! -s "$TEST_DIR/perm_err2" ]

# resource limits + namespace flags (T6): pids-limit default 2048, podman gets
# --uts=private; docker isolates UTS by default and rejects the value "private"
grep -F -- '--pids-limit=2048' "$TEST_DIR/args"
grep -Fx -- '--uts=private' "$TEST_DIR/args"
ARGS_FILE="$TEST_DIR/args_pids" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --pids-limit 256
grep -F -- '--pids-limit=256' "$TEST_DIR/args_pids"
cp "$TEST_DIR/bin/podman" "$TEST_DIR/bin/docker"
ARGS_FILE="$TEST_DIR/args_docker" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
CONTAINER_ENGINE=docker \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container"
grep -F -- '--pids-limit=2048' "$TEST_DIR/args_docker"
grep -Fx -- '--uts=private' "$TEST_DIR/args_docker" && exit 1
rm "$TEST_DIR/bin/docker"

# egress gating (T7, bead -g5d): no --network by default (engine default);
# --network passes through verbatim, none/host warn about the trade-off
grep -F -- '--network' "$TEST_DIR/args" && exit 1
ARGS_FILE="$TEST_DIR/args_net" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --network none 2>"$TEST_DIR/net_err"
grep -Fx -- '--network=none' "$TEST_DIR/args_net"
grep -F "no network at all" "$TEST_DIR/net_err"
ARGS_FILE="$TEST_DIR/args_net_host" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --network host 2>"$TEST_DIR/net_err_host"
grep -Fx -- '--network=host' "$TEST_DIR/args_net_host"
grep -F "shares the host network" "$TEST_DIR/net_err_host"
ARGS_FILE="$TEST_DIR/args_net_cus" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --network my-egress-net 2>"$TEST_DIR/net_err_cus"
grep -Fx -- '--network=my-egress-net' "$TEST_DIR/args_net_cus"
[ ! -s "$TEST_DIR/net_err_cus" ]

# per-session secret staging (T8, bead -e9b): --secret copies only the named
# files into a private 700 temp dir mounted at /run/secrets (removed on exit).
# The stub engine snapshots the mount source so it can be inspected after.
mkdir -p "$TEST_DIR/bin_stage"
cat > "$TEST_DIR/bin_stage/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$ARGS_FILE"
prev=""
for a in "$@"; do
    if [ "$prev" = "-v" ] && [ "${a%:/run/secrets:ro,Z}" != "$a" ]; then
        rm -rf "$STAGE_SNAP"
        cp -r "${a%:/run/secrets:ro,Z}" "$STAGE_SNAP" 2>/dev/null || true
    fi
    prev="$a"
done
EOF
chmod +x "$TEST_DIR/bin_stage/podman"
mkdir -p "$TEST_DIR/home8/.opencode-container-secrets"
printf 'a' > "$TEST_DIR/home8/.opencode-container-secrets/anthropic_api_key"
printf 'g' > "$TEST_DIR/home8/.opencode-container-secrets/github_token"
chmod 600 "$TEST_DIR/home8/.opencode-container-secrets/"*
run_stage() {
    ARGS_FILE="$TEST_DIR/args_stage" \
    HOME="$TEST_DIR/home8" \
    PATH="$TEST_DIR/bin_stage:$TEST_DIR/bin:$PATH" \
    OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
    OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
    STAGE_SNAP="$TEST_DIR/stage_snap" \
      "$ROOT_DIR/bin/opencode-container" "$@"
}
# default: whole store mounted
run_stage
grep -F -- "$TEST_DIR/home8/.opencode-container-secrets:/run/secrets:ro,Z" "$TEST_DIR/args_stage"
# subset: only the named file staged, from a temp dir instead of the store
run_stage --secret anthropic_api_key
grep -F -- "$TEST_DIR/home8/.opencode-container-secrets:/run/secrets:ro,Z" "$TEST_DIR/args_stage" && exit 1
[ -f "$TEST_DIR/stage_snap/anthropic_api_key" ]
[ ! -e "$TEST_DIR/stage_snap/github_token" ]
[ "$(stat -c '%a' "$TEST_DIR/stage_snap/anthropic_api_key")" = 600 ]
[ "$(stat -c '%a' "$TEST_DIR/stage_snap")" = 700 ]
# the temp staging dir is cleaned up once the session ends: the launcher execs
# the engine, so a reaper subshell removes the dir shortly after that PID dies
stage_dir="$(sed -n 's|^\(.*\):/run/secrets:ro,Z$|\1|p' "$TEST_DIR/args_stage" | head -1)"
case "$stage_dir" in *opencode-container-secrets.*) ;; *) exit 1 ;; esac
for _ in $(seq 1 100); do [ ! -e "$stage_dir" ] && break; sleep 0.1; done
[ ! -e "$stage_dir" ]
# unknown name warns; path-ish names are rejected outright
run_stage --secret nope 2>"$TEST_DIR/stage_err"
grep -F "not found in" "$TEST_DIR/stage_err"
grep -F "nothing staged" "$TEST_DIR/stage_err"
run_stage --secret '../etc/passwd' 2>"$TEST_DIR/stage_err"
grep -F "invalid name" "$TEST_DIR/stage_err"

# workspace slug uniqueness (T11 audit, bead -598): two workspaces sharing a
# basename must land in distinct projects/<slug> dirs; when sha1sum yields
# nothing, the cksum fallback keeps the suffix deterministic.
mkdir -p "$TEST_DIR/slug/a/proj" "$TEST_DIR/slug/b/proj"
for p in a b; do
    ARGS_FILE="$TEST_DIR/args_slug_$p" \
    HOME="$TEST_DIR/home" \
    PATH="$TEST_DIR/bin:$PATH" \
    OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
    OPENCODE_WORKSPACE="$TEST_DIR/slug/$p/proj" \
      "$ROOT_DIR/bin/opencode-container"
done
slug_a="$(grep -oE 'projects/proj-[0-9a-f]+' "$TEST_DIR/args_slug_a" | head -1)"
slug_b="$(grep -oE 'projects/proj-[0-9a-f]+' "$TEST_DIR/args_slug_b" | head -1)"
[ -n "$slug_a" ] && [ -n "$slug_b" ] && [ "$slug_a" != "$slug_b" ]
[ -d "$TEST_DIR/home/.opencode-container/$slug_a" ]
[ -d "$TEST_DIR/home/.opencode-container/$slug_b" ]
mkdir -p "$TEST_DIR/bin_nosha"
printf '#!/bin/sh\nexit 0\n' > "$TEST_DIR/bin_nosha/sha1sum"
chmod +x "$TEST_DIR/bin_nosha/sha1sum"
slug_ws="$TEST_DIR/slug/a/proj"
ARGS_FILE="$TEST_DIR/args_cksum" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin_nosha:$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$slug_ws" \
  "$ROOT_DIR/bin/opencode-container"
grep -F -- "/projects/proj-$(printf '%s' "$slug_ws" | cksum | tr -d ' ')/share:/app/.local/share:rw,Z" "$TEST_DIR/args_cksum"

# assert_mount_sources FILE — every -v mount source inside ocd_dir must be an
# allow-listed subpath (config, .config, .opencode, .dolt, projects/<ws>/...).
# Catches regressions re-exposing secrets, launcher state, or other projects
# (G1/G2/G3).
assert_mount_sources() {
    python3 - "$1" "$TEST_DIR/home/.opencode-container" <<'PY'
import pathlib, sys
args = pathlib.Path(sys.argv[1]).read_text().splitlines()
ocd = pathlib.Path(sys.argv[2]).resolve()
allow = {"config", ".config", ".opencode", ".dolt", "projects"}
bad = []
for i, a in enumerate(args):
    if a == "-v" and i + 1 < len(args):
        src = pathlib.Path(args[i + 1].split(":")[0]).resolve()
        if src == ocd or ocd in src.parents:
            rel = src.relative_to(ocd).parts
            if not rel or rel[0] not in allow or (rel[0] == "projects" and len(rel) < 2):
                bad.append(str(src))
if bad:
    sys.exit("mount sources expose launcher state: " + ", ".join(bad))
PY
}
assert_mount_sources "$TEST_DIR/args"

# other workspaces' projects/<ws> dirs are never mounted (G3)
first_slug="$(find "$TEST_DIR/home/.opencode-container/projects" -mindepth 1 -maxdepth 1 -printf '%f\n' | head -1)"
mkdir -p "$TEST_DIR/ws_other"
ARGS_FILE="$TEST_DIR/args_otherws" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/ws_other" \
  "$ROOT_DIR/bin/opencode-container"
grep -F "$first_slug" "$TEST_DIR/args_otherws" && exit 1
grep -F "$TEST_DIR/home/.opencode-container/projects:" "$TEST_DIR/args_otherws" && exit 1
assert_mount_sources "$TEST_DIR/args_otherws"

grep -Fx -- 'OPENCODE_ENABLE_EXA=1' "$TEST_DIR/args"
grep -Fx -- 'OPENCODE_EXPERIMENTAL=1' "$TEST_DIR/args"
grep -Fx -- 'OPENCODE_ENABLE_EXPERIMENTAL_MODELS=1' "$TEST_DIR/args"
# herdr display name defaults to the workspace folder name
grep -Fx -- 'OPENCODE_CONTAINER_WS_NAME=workspace' "$TEST_DIR/args"
[ "$(grep -c -- '^--env$' "$TEST_DIR/args")" -eq 4 ]

# herdr/beads opt-ins plus host-tools dev override (lives outside ocd_dir, G2;
# a legacy ~/.opencode-container/bin must be ignored)
mkdir -p "$TEST_DIR/home/.opencode-container-dev/bin" "$TEST_DIR/home/.opencode-container/bin"
ARGS_FILE="$TEST_DIR/args2" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --herdr --beads

grep -Fx -- 'OPENCODE_CONTAINER_HERDR=1' "$TEST_DIR/args2"
grep -Fx -- 'OPENCODE_CONTAINER_BEADS=1' "$TEST_DIR/args2"
grep -F "$TEST_DIR/home/.opencode-container-dev/bin:/opt/host-tools:ro,Z" "$TEST_DIR/args2"
grep -F "$TEST_DIR/home/.opencode-container/bin:" "$TEST_DIR/args2" && exit 1
grep -Fx -- 'PATH=/opt/host-tools:/usr/local/bin:/usr/bin' "$TEST_DIR/args2"
assert_mount_sources "$TEST_DIR/args2"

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

# --beads-prefix sets the bd issue prefix; unset lets bootstrap derive it
ARGS_FILE="$TEST_DIR/args_beads_prefix" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
  "$ROOT_DIR/bin/opencode-container" --beads --beads-prefix my-app
grep -Fx -- 'OPENCODE_CONTAINER_BEADS=1' "$TEST_DIR/args_beads_prefix"
grep -Fx -- 'OPENCODE_CONTAINER_BEADS_PREFIX=my-app' "$TEST_DIR/args_beads_prefix"
ARGS_FILE="$TEST_DIR/args_beads_prefix_env" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
OPENCODE_WORKSPACE="$TEST_DIR/workspace" \
OPENCODE_CONTAINER_BEADS_PREFIX=from-env \
  "$ROOT_DIR/bin/opencode-container" --beads
grep -Fx -- 'OPENCODE_CONTAINER_BEADS_PREFIX=from-env' "$TEST_DIR/args_beads_prefix_env"
grep -F -- 'OPENCODE_CONTAINER_BEADS_PREFIX' "$TEST_DIR/args2" && exit 1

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
grep -F -- '/home/.opencode-container/.config:/app/.config:rw,Z' "$TEST_DIR/args_skills_g"
grep -F -- '/home/.opencode-container:/app:rw,Z' "$TEST_DIR/args_skills_g" && exit 1
grep -F -- 'secrets' "$TEST_DIR/args_skills_g" && exit 1
assert_mount_sources "$TEST_DIR/args_skills_g"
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

# skills subcommand: --global is rejected for non-opencode targets (ephemeral HOME)
for target_arg in "--target claude" "--target=agents"; do
  # shellcheck disable=SC2086
  if HOME="$TEST_DIR/home" PATH="$TEST_DIR/bin:$PATH" \
       OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
       "$ROOT_DIR/bin/opencode-container" skills install --global $target_arg \
       2>"$TEST_DIR/err_skills_g"; then
    exit 1
  fi
  grep -F -- '--global supports --target opencode only' "$TEST_DIR/err_skills_g"
done

# skills subcommand: non-opencode targets pass --target through at project scope
ARGS_FILE="$TEST_DIR/args_skills_t" \
HOME="$TEST_DIR/home" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" skills install --target claude --project "$TEST_DIR/workspace"
grep -Fx -- '--target' "$TEST_DIR/args_skills_t" >/dev/null
grep -Fx -- 'claude' "$TEST_DIR/args_skills_t" >/dev/null
grep -F -- "$TEST_DIR/workspace:/workspace:rw,Z" "$TEST_DIR/args_skills_t"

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
[ -d "$TEST_DIR/home3/.opencode-container/.opencode" ]
[ -d "$TEST_DIR/home3/.opencode-container/.dolt" ]
[ -d "$TEST_DIR/home3/.opencode-container-secrets" ]
[ ! -e "$TEST_DIR/home3/.opencode-container/secrets" ]
[ "$(stat -c '%a' "$TEST_DIR/home3/.opencode-container")" = 700 ]
[ "$(stat -c '%a' "$TEST_DIR/home3/.opencode-container-secrets")" = 700 ]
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

# --- one-time host-layout migration (bead -6st, plan T13) ----------------------
# legacy secrets/ and bin/ inside ocd_dir move out; persisted V1 config gains
# the V2 permissions rules with user blocks preserved; re-runs are no-ops.
LEG="$TEST_DIR/home4/.opencode-container"
mkdir -p "$LEG/secrets" "$LEG/bin" "$LEG/config"
printf 'legacy-key' > "$LEG/secrets/anthropic_api_key"
printf 'legacy-token\n' > "$LEG/secrets/github_token"
printf '#!/bin/sh\n' > "$LEG/bin/herdr"
cat > "$LEG/config/opencode.json" <<'EOF'
{
  "permission": "allow",
  "providers": { "foo": { "options": { "baseURL": "https://example.test" } } }
}
EOF
HOME="$TEST_DIR/home4" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" init >/dev/null
[ "$(cat "$TEST_DIR/home4/.opencode-container-secrets/anthropic_api_key")" = legacy-key ]
[ -f "$TEST_DIR/home4/.opencode-container-secrets/github_token" ]
[ ! -e "$LEG/secrets" ]
[ -f "$TEST_DIR/home4/.opencode-container-dev/bin/herdr" ]
[ ! -e "$LEG/bin" ]
python3 - "$LEG/config/opencode.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert "permission" not in cfg, "legacy key still present"
assert cfg["providers"]["foo"]["options"]["baseURL"] == "https://example.test"
rules = cfg["permissions"]
assert rules[0] == {"action": "*", "resource": "*", "effect": "allow"}
assert len(rules) == 9
assert list(cfg).index("permissions") == 0  # replaced "permission" in place
PY
[ -f "$LEG/config/opencode.json.bak" ]
grep -F '"permission": "allow"' "$LEG/config/opencode.json.bak"
# idempotent: second init leaves everything as-is
before="$(sha256sum "$LEG/config/opencode.json" | cut -d' ' -f1)"
HOME="$TEST_DIR/home4" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" init >/dev/null
[ "$(sha256sum "$LEG/config/opencode.json" | cut -d' ' -f1)" = "$before" ]
[ ! -e "$LEG/secrets" ] && [ ! -e "$LEG/bin" ]

# destination wins on conflict; the losing legacy file is left for review
CONF="$TEST_DIR/home5/.opencode-container"
mkdir -p "$CONF/secrets" "$TEST_DIR/home5/.opencode-container-secrets"
printf 'new' > "$TEST_DIR/home5/.opencode-container-secrets/anthropic_api_key"
printf 'old' > "$CONF/secrets/anthropic_api_key"
printf 'extra\n' > "$CONF/secrets/openai_api_key"
HOME="$TEST_DIR/home5" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" init >/dev/null 2>&1
[ "$(cat "$TEST_DIR/home5/.opencode-container-secrets/anthropic_api_key")" = new ]
[ "$(cat "$TEST_DIR/home5/.opencode-container-secrets/openai_api_key")" = extra ]
[ -f "$CONF/secrets/anthropic_api_key" ]
[ ! -e "$CONF/secrets/openai_api_key" ]

# a custom V1 permission value is NOT auto-migrated
ASK="$TEST_DIR/home6/.opencode-container"
mkdir -p "$ASK/config"
echo '{"permission": "ask"}' > "$ASK/config/opencode.json"
HOME="$TEST_DIR/home6" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" \
  "$ROOT_DIR/bin/opencode-container" init >/dev/null 2>&1
grep -F '"permission": "ask"' "$ASK/config/opencode.json"
[ ! -f "$ASK/config/opencode.json.bak" ]

# --- --merge-config (bead -91n): repo config merges into the persisted one ---
# repo-owned keys take repo values; user blocks (providers, custom keys, mcp
# entries) survive; skills union; .bak kept; re-runs are no-ops.
MG="$TEST_DIR/home7/.opencode-container"
mkdir -p "$TEST_DIR/repo7/config" "$MG/config"
cat > "$TEST_DIR/repo7/config/opencode.json" <<'EOF'
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": { "context7": { "type": "remote", "url": "https://mcp.test/mcp", "enabled": true } },
  "permissions": [ { "action": "*", "resource": "*", "effect": "allow" } ],
  "skills": ["/opt/skills/meta-skills"]
}
EOF
cat > "$MG/config/opencode.json" <<'EOF'
{
  "mcp": { "context7": { "enabled": false }, "mine": { "type": "local", "command": ["x"] } },
  "providers": { "amd-halo": { "options": { "baseURL": "http://127.0.0.1:20128/v1" } } },
  "skills": ["/opt/skills/python-skills"],
  "myCustom": { "keep": true }
}
EOF
HOME="$TEST_DIR/home7" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo7" \
  "$ROOT_DIR/bin/opencode-container" --merge-config init >/dev/null 2>&1
python3 - "$MG/config/opencode.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert cfg["permissions"] == [{"action": "*", "resource": "*", "effect": "allow"}]
assert cfg["$schema"] == "https://opencode.ai/config.json"
assert cfg["providers"]["amd-halo"]["options"]["baseURL"] == "http://127.0.0.1:20128/v1"
assert cfg["myCustom"] == {"keep": True}
assert cfg["mcp"]["context7"] == {"enabled": False}  # live entry wins
assert cfg["mcp"]["mine"] == {"type": "local", "command": ["x"]}
assert cfg["skills"] == ["/opt/skills/meta-skills", "/opt/skills/python-skills"]
PY
[ -f "$MG/config/opencode.json.bak" ]
grep -F '"amd-halo"' "$MG/config/opencode.json.bak"
# idempotent: a second merge changes nothing
before="$(sha256sum "$MG/config/opencode.json" | cut -d' ' -f1)"
HOME="$TEST_DIR/home7" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo7" \
  "$ROOT_DIR/bin/opencode-container" --merge-config init >/dev/null 2>&1
[ "$(sha256sum "$MG/config/opencode.json" | cut -d' ' -f1)" = "$before" ]

# -u and --merge-config together is rejected
if HOME="$TEST_DIR/home7" PATH="$TEST_DIR/bin:$PATH" \
     OPENCODE_CONTAINER_REPO="$TEST_DIR/repo7" \
     "$ROOT_DIR/bin/opencode-container" -u --merge-config init >/dev/null 2>&1; then
    echo "expected -u --merge-config to fail" >&2; exit 1
fi

# unparseable live config is kept untouched with a warning
BAD="$TEST_DIR/home8/.opencode-container"
mkdir -p "$BAD/config"
printf 'not json\n' > "$BAD/config/opencode.json"
HOME="$TEST_DIR/home8" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$TEST_DIR/repo7" \
  "$ROOT_DIR/bin/opencode-container" --merge-config init >"$TEST_DIR/bad_out" 2>&1
printf 'not json\n' | cmp -s - "$BAD/config/opencode.json"
grep -F "keeping" "$TEST_DIR/bad_out"

echo "launcher mount and environment checks passed"
