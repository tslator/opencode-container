#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT

mkdir -p "$TEST_DIR/bin" "$TEST_DIR/home/.opencode-container" "$TEST_DIR/ws" \
    "$TEST_DIR/repo/config" "$TEST_DIR/repo/systemd"
cp "$ROOT_DIR/systemd/bdui-serve.sh" "$TEST_DIR/repo/systemd/"
cat > "$TEST_DIR/bin/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$ARGS_FILE"
EOF
chmod +x "$TEST_DIR/bin/podman"

LAUNCHER="$ROOT_DIR/bin/opencode-container"

# run_launcher ARGS_FILE WORKDIR [env assignments...] [launcher args...]
# Launches the wrapper against the stub engine; stdout lands in $TEST_DIR/stdout,
# stderr in $TEST_DIR/stderr. Leading `--` separates env from launcher args.
run_launcher() {
    local args_file="$1" workdir="$2"; shift 2
    local envs=()
    while [ "$#" -gt 0 ] && [[ "$1" == *=* ]]; do envs+=("$1"); shift; done
    if [ "${1:-}" = "--" ]; then shift; fi
    ARGS_FILE="$args_file" HOME="$TEST_DIR/home" PATH="$TEST_DIR/bin:$PATH" \
      OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" OPENCODE_WORKSPACE="$TEST_DIR/ws" \
      env "${envs[@]}" sh -c "cd '$workdir' && '$LAUNCHER' $*" \
      >"$TEST_DIR/stdout" 2>"$TEST_DIR/stderr"
}

# --- user default file ---------------------------------------------------------
printf '# user defaults\nMEMORY_LIMIT=8g\nOPENCODE_CONTAINER_HERDR=1\n' \
    > "$TEST_DIR/home/.opencode-container/launcher.conf"
run_launcher "$TEST_DIR/a_user" "$TEST_DIR/ws"
grep -F -- '--memory=8g' "$TEST_DIR/a_user"
grep -Fx -- 'OPENCODE_CONTAINER_HERDR=1' "$TEST_DIR/a_user"

# --- project file overrides user file ------------------------------------------
printf 'MEMORY_LIMIT=2g\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_proj" "$TEST_DIR/ws"
grep -F -- '--memory=2g' "$TEST_DIR/a_proj"

# --- CLI flag overrides project file -------------------------------------------
run_launcher "$TEST_DIR/a_cli" "$TEST_DIR/ws" -- --memory 16g
grep -F -- '--memory=16g' "$TEST_DIR/a_cli"

# --- PIDS_LIMIT tiers (--pids-limit) --------------------------------------------
# (keep MEMORY_LIMIT=2g in place for the env-tier check that follows)
printf 'MEMORY_LIMIT=2g\nPIDS_LIMIT=300\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_pids" "$TEST_DIR/ws"
grep -F -- '--pids-limit=300' "$TEST_DIR/a_pids"
run_launcher "$TEST_DIR/a_pids_cli" "$TEST_DIR/ws" -- --pids-limit 64
grep -F -- '--pids-limit=64' "$TEST_DIR/a_pids_cli"

# --- NETWORK_MODE tier (--network) -----------------------------------------------
printf 'MEMORY_LIMIT=2g\nNETWORK_MODE=internal-net\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_net" "$TEST_DIR/ws"
grep -Fx -- '--network=internal-net' "$TEST_DIR/a_net"
run_launcher "$TEST_DIR/a_net_cli" "$TEST_DIR/ws" -- --network none
grep -Fx -- '--network=none' "$TEST_DIR/a_net_cli"

# --- SECRETS_ONLY tier (--secret) -------------------------------------------------
printf 'MEMORY_LIMIT=2g\nSECRETS_ONLY=anthropic_api_key,github_token\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_sec" "$TEST_DIR/ws"
# a staging temp dir is mounted instead of the store itself
grep -F -- ':/run/secrets:ro,Z' "$TEST_DIR/a_sec"
grep -F -- "$TEST_DIR/home/.opencode-container-secrets:/run/secrets:ro,Z" "$TEST_DIR/a_sec" && exit 1

# --- GITHUB_CREDENTIAL_HOST tier --------------------------------------------------
# forwarded to the container only when set
run_launcher "$TEST_DIR/a_ghhost_none" "$TEST_DIR/ws"
grep -F -- 'GITHUB_CREDENTIAL_HOST' "$TEST_DIR/a_ghhost_none" && exit 1
printf 'MEMORY_LIMIT=2g\nGITHUB_CREDENTIAL_HOST=ghe.example.com\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_ghhost" "$TEST_DIR/ws"
grep -Fx -- 'GITHUB_CREDENTIAL_HOST=ghe.example.com' "$TEST_DIR/a_ghhost"

# --- env tier sits below file tiers --------------------------------------------
run_launcher "$TEST_DIR/a_env" "$TEST_DIR/ws" MEMORY_LIMIT=6g
grep -F -- '--memory=2g' "$TEST_DIR/a_env"
rm "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_env2" "$TEST_DIR/ws" OPENCODE_CONTAINER_BDUI_PORT=4321 -- --bdui
grep -F -- '127.0.0.1:4321:3000' "$TEST_DIR/a_env2"

# --- --config path form wins over project file; CLI wins over --config ---------
printf 'MEMORY_LIMIT=2g\n' > "$TEST_DIR/ws/opencode-container.conf"
printf 'MEMORY_LIMIT=12g\n' > "$TEST_DIR/big.conf"
run_launcher "$TEST_DIR/a_cfg" "$TEST_DIR/ws" -- --config "$TEST_DIR/big.conf"
grep -F -- '--memory=12g' "$TEST_DIR/a_cfg"
run_launcher "$TEST_DIR/a_cfg_cli" "$TEST_DIR/ws" -- --memory 1g --config "$TEST_DIR/big.conf"
grep -F -- '--memory=1g' "$TEST_DIR/a_cfg_cli"

# --- --config NAME resolves under profiles/ ------------------------------------
mkdir -p "$TEST_DIR/home/.opencode-container/profiles"
printf 'OPENCODE_ENABLE_EXA=1\n' > "$TEST_DIR/home/.opencode-container/profiles/heavy.conf"
run_launcher "$TEST_DIR/a_prof" "$TEST_DIR/ws" -- --config heavy
grep -Fx -- 'OPENCODE_ENABLE_EXA=1' "$TEST_DIR/a_prof"

# missing profile or path exits 2
if run_launcher "$TEST_DIR/a_missing" "$TEST_DIR/ws" -- --config nope; then exit 1; fi
grep -F -- 'config file not found' "$TEST_DIR/stderr"

# --- $OPENCODE_CONTAINER_CONFIG relocates the user default ---------------------
printf 'CPU_LIMIT=12\n' > "$TEST_DIR/alt.conf"
run_launcher "$TEST_DIR/a_reloc" "$TEST_DIR/ws" OPENCODE_CONTAINER_CONFIG="$TEST_DIR/alt.conf"
grep -F -- '--cpus=12' "$TEST_DIR/a_reloc"
if run_launcher "$TEST_DIR/a_reloc_bad" "$TEST_DIR/ws" OPENCODE_CONTAINER_CONFIG="$TEST_DIR/nope.conf"; then exit 1; fi
grep -F -- 'OPENCODE_CONTAINER_CONFIG not found' "$TEST_DIR/stderr"

# --- feature keys translate to engine args --------------------------------------
printf 'OPENCODE_ENABLE_EXA=1\nOPENCODE_EXPERIMENTAL=1\nOPENCODE_CONTAINER_HOST_ACCESS=1\n' \
    > "$TEST_DIR/feat.conf"
run_launcher "$TEST_DIR/a_feat" "$TEST_DIR/ws" -- --config "$TEST_DIR/feat.conf"
grep -Fx -- 'OPENCODE_ENABLE_EXA=1' "$TEST_DIR/a_feat"
grep -Fx -- 'OPENCODE_EXPERIMENTAL=1' "$TEST_DIR/a_feat"
grep -Fx -- 'OPENCODE_ENABLE_EXPERIMENTAL_MODELS=1' "$TEST_DIR/a_feat"
grep -F -- 'host.containers.internal' "$TEST_DIR/a_feat" \
    || grep -F -- 'host.docker.internal' "$TEST_DIR/a_feat"

# --- parser robustness: unknown key warns, comments/blanks skipped, spaces trim -
printf 'BOGUS_KEY=1\n# comment\n\n  MEMORY_LIMIT = 3g \n' \
    > "$TEST_DIR/odd.conf"
run_launcher "$TEST_DIR/a_odd" "$TEST_DIR/ws" -- --config "$TEST_DIR/odd.conf"
grep -F -- 'unknown key: BOGUS_KEY' "$TEST_DIR/stderr"
grep -F -- '--memory=3g' "$TEST_DIR/a_odd"

# --- parser edge cases (T11 audit: -598) ----------------------------------------
# empty value: parses cleanly, empty string falls through to the built-in default
printf 'MEMORY_LIMIT=\n' > "$TEST_DIR/empty.conf"
run_launcher "$TEST_DIR/a_empty" "$TEST_DIR/ws" -- --config "$TEST_DIR/empty.conf"
grep -F -- '--memory=4g' "$TEST_DIR/a_empty"

# unicode value passes through verbatim
printf 'OPENCODE_CONTAINER_TAB_LABEL=ünïcødé ✓\n' > "$TEST_DIR/uni.conf"
run_launcher "$TEST_DIR/a_uni" "$TEST_DIR/ws" -- --config "$TEST_DIR/uni.conf"
grep -Fx -- 'OPENCODE_CONTAINER_TAB_LABEL=ünïcødé ✓' "$TEST_DIR/a_uni"

# duplicate key in one file: last occurrence wins
printf 'MEMORY_LIMIT=2g\nMEMORY_LIMIT=9g\n' > "$TEST_DIR/dup.conf"
run_launcher "$TEST_DIR/a_dup" "$TEST_DIR/ws" -- --config "$TEST_DIR/dup.conf"
grep -F -- '--memory=9g' "$TEST_DIR/a_dup"

# line without '=' warns and is skipped; following lines still parse
printf 'JUSTKEY\nMEMORY_LIMIT=3g\n' > "$TEST_DIR/noeq.conf"
run_launcher "$TEST_DIR/a_noeq" "$TEST_DIR/ws" -- --config "$TEST_DIR/noeq.conf"
grep -F -- "ignoring line without '=': JUSTKEY" "$TEST_DIR/stderr"
grep -F -- '--memory=3g' "$TEST_DIR/a_noeq"

# --- --print-config shows values and source tiers --------------------------------
run_launcher "$TEST_DIR/a_print" "$TEST_DIR/ws" -- --print-config
grep -F -- 'memory' "$TEST_DIR/stdout" | grep -F -- 'opencode-container.conf'
grep -F -- 'herdr' "$TEST_DIR/stdout" | grep -F -- 'launcher.conf'

# --- init seeds launcher.conf example and profiles dir ---------------------------
HOME="$TEST_DIR/home_init" PATH="$TEST_DIR/bin:$PATH" \
  OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" "$LAUNCHER" init >/dev/null
[ -d "$TEST_DIR/home_init/.opencode-container/profiles" ]
grep -F -- 'MEMORY_LIMIT' "$TEST_DIR/home_init/.opencode-container/launcher.conf"
# user edits are never overwritten
echo 'MINE=1' > "$TEST_DIR/home_init/.opencode-container/launcher.conf"
HOME="$TEST_DIR/home_init" PATH="$TEST_DIR/bin:$PATH" \
  OPENCODE_CONTAINER_REPO="$TEST_DIR/repo" "$LAUNCHER" init >/dev/null
grep -Fx -- 'MINE=1' "$TEST_DIR/home_init/.opencode-container/launcher.conf"

# --- containers option: socket mode ---------------------------------------------
# Real (bound) unix socket file as the mount target; the stub engine is podman.
python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" "$TEST_DIR/engine.sock"

# default (off): nothing container-related reaches the engine args
run_launcher "$TEST_DIR/c_off" "$TEST_DIR/ws"
if grep -qE 'DOCKER_HOST|CONTAINER_HOST|docker\.sock|/app/\.docker' "$TEST_DIR/c_off"; then
    echo "FAIL: default launch added container args" >&2; exit 1
fi

# CLI tier: socket mode assembles mount + env + per-workspace docker config
run_launcher "$TEST_DIR/c_cli" "$TEST_DIR/ws" -- --containers socket --containers-socket "$TEST_DIR/engine.sock"
grep -F -- ":/run/docker.sock:rw" "$TEST_DIR/c_cli"
grep -Fx -- "DOCKER_HOST=unix:///run/docker.sock" "$TEST_DIR/c_cli"
grep -Fx -- "CONTAINER_HOST=unix:///run/docker.sock" "$TEST_DIR/c_cli"
grep -F -- "OPENCODE_WORKSPACE_HOST_PATH=" "$TEST_DIR/c_cli"
grep -F -- ":/app/.docker:rw,Z" "$TEST_DIR/c_cli"
grep -F -- "root-equivalent" "$TEST_DIR/stderr"
# user-owned socket (stub podman): no --group-add needed
if grep -qx -- "--group-add" "$TEST_DIR/c_cli"; then
    echo "FAIL: --group-add added for a user-owned socket" >&2; exit 1
fi

# project conf tier
printf 'OPENCODE_CONTAINER_CONTAINERS=socket\nOPENCODE_CONTAINER_SOCKET_PATH=%s\n' "$TEST_DIR/engine.sock" \
    > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/c_conf" "$TEST_DIR/ws"
grep -F -- ":/run/docker.sock:rw" "$TEST_DIR/c_conf"

# env tier
rm "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/c_env" "$TEST_DIR/ws" \
    OPENCODE_CONTAINER_CONTAINERS=socket OPENCODE_CONTAINER_SOCKET_PATH="$TEST_DIR/engine.sock" --
grep -F -- ":/run/docker.sock:rw" "$TEST_DIR/c_env"

# --print-config shows the resolved mode
run_launcher "$TEST_DIR/c_print" "$TEST_DIR/ws" -- --print-config
grep -F -- 'containers' "$TEST_DIR/stdout" | grep -F -- 'off'

# unknown mode -> exit 2
if run_launcher "$TEST_DIR/c_bad" "$TEST_DIR/ws" -- --containers bogus; then
    echo "FAIL: unknown mode did not fail" >&2; exit 1
fi
grep -F -- "must be one of: off, socket" "$TEST_DIR/stderr"

# remote is reserved for phase 1b -> exit 2
if run_launcher "$TEST_DIR/c_remote" "$TEST_DIR/ws" -- --containers remote; then
    echo "FAIL: remote did not fail" >&2; exit 1
fi
grep -F -- "phase 1b" "$TEST_DIR/stderr"

# missing socket -> hard error naming the podman.socket fix (stub engine)
if run_launcher "$TEST_DIR/c_nosock" "$TEST_DIR/ws" -- --containers socket --containers-socket "$TEST_DIR/nope.sock"; then
    echo "FAIL: missing socket did not fail" >&2; exit 1
fi
grep -F -- "no engine socket at $TEST_DIR/nope.sock" "$TEST_DIR/stderr"
grep -F -- "systemctl --user start podman.socket" "$TEST_DIR/stderr"

# --- dual-engine socket mismatch warning -----------------------------------------
# Default podman socket + a reachable docker daemon socket (via DOCKER_HOST):
# the session would silently share podman while the host's docker means dockerd.
mkdir -p "$TEST_DIR/xdg/podman"
python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" "$TEST_DIR/xdg/podman/podman.sock"
python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" "$TEST_DIR/dockerd.sock"
run_launcher "$TEST_DIR/c_dual" "$TEST_DIR/ws" \
    XDG_RUNTIME_DIR="$TEST_DIR/xdg" DOCKER_HOST="unix://$TEST_DIR/dockerd.sock" -- \
    --containers socket
grep -F -- "$TEST_DIR/xdg/podman/podman.sock:/run/docker.sock:rw" "$TEST_DIR/c_dual"
grep -F -- "different daemons" "$TEST_DIR/stderr"
grep -F -- "OPENCODE_CONTAINER_SOCKET_PATH=$TEST_DIR/dockerd.sock" "$TEST_DIR/stderr"

# explicit socket path = intentional choice -> no warning
run_launcher "$TEST_DIR/c_dual_explicit" "$TEST_DIR/ws" \
    XDG_RUNTIME_DIR="$TEST_DIR/xdg" DOCKER_HOST="unix://$TEST_DIR/dockerd.sock" -- \
    --containers socket --containers-socket "$TEST_DIR/xdg/podman/podman.sock"
if grep -q "different daemons" "$TEST_DIR/stderr"; then
    echo "FAIL: warning emitted for an explicit socket path" >&2; exit 1
fi

# no docker daemon socket (DOCKER_HOST points nowhere) -> no warning
run_launcher "$TEST_DIR/c_dual_nodock" "$TEST_DIR/ws" \
    XDG_RUNTIME_DIR="$TEST_DIR/xdg" DOCKER_HOST="unix://$TEST_DIR/absent.sock" -- \
    --containers socket
if grep -q "different daemons" "$TEST_DIR/stderr"; then
    echo "FAIL: warning emitted with no docker daemon socket" >&2; exit 1
fi

# --- rootless podman cannot map a foreign-uid socket --------------------------
# Rootless podman's user namespace squashes a root-owned socket (rootful
# docker's root:docker) to nobody:nogroup inside the session -> EACCES.
# stat/id are stubbed to simulate a root-owned socket for an unprivileged user.
python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" "$TEST_DIR/rootowned.sock"
python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" "$TEST_DIR/owned.sock"
STAT_BIN="$(command -v stat)"
ID_BIN="$(command -v id)"
cat > "$TEST_DIR/bin/stat" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-c" ]; then
    case "\$3" in
        $TEST_DIR/rootowned.sock) case "\$2" in %u) echo 0 ;; %g) echo 984 ;; esac; exit 0 ;;
        $TEST_DIR/owned.sock)     case "\$2" in %u) echo 1000 ;; %g) echo 1000 ;; esac; exit 0 ;;
    esac
fi
exec $STAT_BIN "\$@"
EOF
cat > "$TEST_DIR/bin/id" <<EOF
#!/usr/bin/env bash
[ "\$1" = "-u" ] && { echo 1000; exit 0; }
exec $ID_BIN "\$@"
EOF
chmod +x "$TEST_DIR/bin/stat" "$TEST_DIR/bin/id"

run_launcher "$TEST_DIR/c_rootless" "$TEST_DIR/ws" -- \
    --containers socket --containers-socket "$TEST_DIR/rootowned.sock"
grep -F -- "rootless podman cannot map" "$TEST_DIR/stderr"
grep -F -- "CONTAINER_ENGINE=docker" "$TEST_DIR/stderr"
# the gid is still added (correct for the docker engine), even though it is
# squashed under rootless podman
grep -Fx -- "--group-add" "$TEST_DIR/c_rootless"
grep -Fx -- "984" "$TEST_DIR/c_rootless"

# user-owned socket under rootless podman -> no warning
run_launcher "$TEST_DIR/c_rootless_ok" "$TEST_DIR/ws" -- \
    --containers socket --containers-socket "$TEST_DIR/owned.sock"
if grep -q "rootless podman cannot map" "$TEST_DIR/stderr"; then
    echo "FAIL: warning emitted for a user-owned socket" >&2; exit 1
fi

# --- CONTAINER_ENGINE config key -------------------------------------------------
# The conf/env tiers can pin the engine (autodetect prefers podman, so a
# docker-socket project must be able to select docker from its own conf).
cat > "$TEST_DIR/bin/docker" <<'EOF'
#!/usr/bin/env bash
echo docker-stub >> "$ARGS_FILE"
printf '%s\n' "$@" >> "$ARGS_FILE"
EOF
chmod +x "$TEST_DIR/bin/docker"
printf 'CONTAINER_ENGINE=docker\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_engine" "$TEST_DIR/ws"
grep -Fx -- "docker-stub" "$TEST_DIR/a_engine"

# env tier
rm "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_engine_env" "$TEST_DIR/ws" CONTAINER_ENGINE=docker --
grep -Fx -- "docker-stub" "$TEST_DIR/a_engine_env"

# bogus value -> hard error
printf 'CONTAINER_ENGINE=bogus\n' > "$TEST_DIR/ws/opencode-container.conf"
if run_launcher "$TEST_DIR/a_engine_bad" "$TEST_DIR/ws"; then
    echo "FAIL: bogus CONTAINER_ENGINE did not fail" >&2; exit 1
fi
grep -F -- "must be podman or docker" "$TEST_DIR/stderr"
rm "$TEST_DIR/ws/opencode-container.conf"

# --- OPENCODE_CONTAINER_DEVICES / --device ---------------------------------------
# /dev/null and /dev/zero are character devices on every Linux host. The podman
# stub gets --device per port plus --group-add keep-groups (host supplementary
# groups, e.g. dialout, map into the keep-id user namespace).
printf 'OPENCODE_CONTAINER_DEVICES=/dev/null\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_dev" "$TEST_DIR/ws"
grep -Fx -- "--device" "$TEST_DIR/a_dev"
grep -Fx -- "/dev/null" "$TEST_DIR/a_dev"
grep -Fx -- "--group-add" "$TEST_DIR/a_dev"
grep -Fx -- "keep-groups" "$TEST_DIR/a_dev"

# multiple comma-separated devices (whitespace around entries is trimmed)
printf 'OPENCODE_CONTAINER_DEVICES=/dev/null, /dev/zero\n' > "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_dev_multi" "$TEST_DIR/ws"
grep -Fx -- "/dev/null" "$TEST_DIR/a_dev_multi"
grep -Fx -- "/dev/zero" "$TEST_DIR/a_dev_multi"

# CLI --device is repeatable and replaces the conf value wholesale
run_launcher "$TEST_DIR/a_dev_cli" "$TEST_DIR/ws" -- --device /dev/zero
grep -Fx -- "/dev/zero" "$TEST_DIR/a_dev_cli"
if grep -Fx -- "/dev/null" "$TEST_DIR/a_dev_cli"; then
    echo "FAIL: CLI --device did not replace the conf value" >&2; exit 1
fi

# env tier sits below the file tier
rm "$TEST_DIR/ws/opencode-container.conf"
run_launcher "$TEST_DIR/a_dev_env" "$TEST_DIR/ws" OPENCODE_CONTAINER_DEVICES=/dev/zero --
grep -Fx -- "/dev/zero" "$TEST_DIR/a_dev_env"

# missing device -> hard error naming the path
printf 'OPENCODE_CONTAINER_DEVICES=/dev/does-not-exist\n' > "$TEST_DIR/ws/opencode-container.conf"
if run_launcher "$TEST_DIR/a_dev_bad" "$TEST_DIR/ws"; then
    echo "FAIL: missing device did not fail" >&2; exit 1
fi
grep -F -- "not a character device" "$TEST_DIR/stderr"
grep -F -- "/dev/does-not-exist" "$TEST_DIR/stderr"
rm "$TEST_DIR/ws/opencode-container.conf"

# regular file (not a device) -> hard error too
: > "$TEST_DIR/notadevice"
printf 'OPENCODE_CONTAINER_DEVICES=%s\n' "$TEST_DIR/notadevice" > "$TEST_DIR/ws/opencode-container.conf"
if run_launcher "$TEST_DIR/a_dev_file" "$TEST_DIR/ws"; then
    echo "FAIL: regular-file device did not fail" >&2; exit 1
fi
grep -F -- "not a character device" "$TEST_DIR/stderr"
rm "$TEST_DIR/ws/opencode-container.conf" "$TEST_DIR/notadevice"

echo "config file tier checks passed"
