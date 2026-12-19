#!/usr/bin/env bash
# E2E mount-boundary test (bead opencode-container-kxr, plan T4 acceptance).
#
# Captures the launcher's real engine arguments with a stub engine, replays
# the mount flags in a real container, and asserts from INSIDE the session:
#   (a) no agent-writable path resolves to the secrets store or the
#       host-tools dir (secrets only at /run/secrets, :ro; launcher-owned
#       host state invisible),
#   (b) other projects' state under projects/ is unreachable,
#   (c) caches and HOME dotdirs are still writable (tmpfs / explicit mounts).
# Also runs the skills subcommand end-to-end against the real engine.
#
# Requires the built image (bin/oc-dev build) and, for podman, save/load to make
# the image visible in the throwaway HOME's rootless storage.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${IMAGE:-opencode-container:latest}"
ENGINE="${CONTAINER_ENGINE:-}"
if [ -z "$ENGINE" ]; then
    if command -v podman >/dev/null 2>&1; then ENGINE=podman
    elif command -v docker >/dev/null 2>&1; then ENGINE=docker
    else echo "error: no container engine found" >&2; exit 1; fi
fi

TEST_DIR="$(mktemp -d)"
FAKE_HOME="$TEST_DIR/home"
cleanup() {
    # podman's rootless storage under the throwaway HOME holds mapped-root
    # overlay dirs that plain rm cannot remove; reset the storage first.
    if [ "${ENGINE:-}" = podman ] && [ -d "$FAKE_HOME/.local/share/containers" ]; then
        HOME="$FAKE_HOME" "$ENGINE" system reset --force >/dev/null 2>&1 || true
    fi
    chmod -R u+rwX "$TEST_DIR" 2>/dev/null || true
    if [ "${ENGINE:-}" = podman ]; then
        "$ENGINE" unshare rm -rf "$TEST_DIR" 2>/dev/null || true
    fi
    rm -rf "$TEST_DIR"
}
trap cleanup EXIT
PROJ="$TEST_DIR/proj"
mkdir -p "$PROJ"

# Make the image visible under the throwaway HOME (podman rootless storage
# lives under $HOME; docker's daemon storage is HOME-independent).
if [ "$ENGINE" = podman ]; then
    "$ENGINE" save "$IMAGE" -o "$TEST_DIR/img.tar"
    HOME="$FAKE_HOME" "$ENGINE" load -i "$TEST_DIR/img.tar" >/dev/null
    rm "$TEST_DIR/img.tar"
fi

# Seed the host layout via the launcher itself (creates ocd_dir, the external
# secrets store, and all bind-mount source dirs).
HOME="$FAKE_HOME" "$ROOT_DIR/bin/opencode-container" init >/dev/null
printf 'e2e-secret-value' > "$FAKE_HOME/.opencode-container-secrets/anthropic_api_key"
chmod 600 "$FAKE_HOME/.opencode-container-secrets/anthropic_api_key"
# Decoy: another workspace's persisted state that must be unreachable.
mkdir -p "$FAKE_HOME/.opencode-container/projects/decoy-ws-000000000000/share"
printf 'other-project-state' > "$FAKE_HOME/.opencode-container/projects/decoy-ws-000000000000/share/marker"
mkdir -p "$FAKE_HOME/.opencode-container/projects/decoy-ws-000000000000/plans"
printf 'other-project-plan' > "$FAKE_HOME/.opencode-container/projects/decoy-ws-000000000000/plans/marker"
# Decoy: legacy dev-override location must be ignored (not mounted).
mkdir -p "$FAKE_HOME/.opencode-container/bin"
printf '#!/bin/sh\necho pwned\n' > "$FAKE_HOME/.opencode-container/bin/evil"
chmod +x "$FAKE_HOME/.opencode-container/bin/evil"

# --- capture the launcher's main-run engine args with a stub engine ----------
mkdir -p "$TEST_DIR/bin"
cat > "$TEST_DIR/bin/podman" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$ARGS_FILE"
EOF
chmod +x "$TEST_DIR/bin/podman"
ARGS_FILE="$TEST_DIR/args" \
HOME="$FAKE_HOME" \
PATH="$TEST_DIR/bin:$PATH" \
OPENCODE_CONTAINER_REPO="$ROOT_DIR" \
OPENCODE_WORKSPACE="$PROJ" \
  "$ROOT_DIR/bin/opencode-container"

# Extract the mount-related flags (-v/--tmpfs pairs, --read-only) so the probe
# container replays exactly what the launcher would have mounted.
python3 - "$TEST_DIR/args" "$TEST_DIR/mounts.txt" <<'PY'
import pathlib, sys
lines = pathlib.Path(sys.argv[1]).read_text().splitlines()
out, i = [], 0
while i < len(lines):
    if lines[i] in ("-v", "--tmpfs") and i + 1 < len(lines):
        out += [lines[i], lines[i + 1]]; i += 2; continue
    if lines[i] == "--read-only":
        out.append(lines[i])
    i += 1
text = "\n".join(out) + "\n"
assert "-v" in text, "no mounts captured"
pathlib.Path(sys.argv[2]).write_text(text)
PY
mapfile -t MOUNT_FLAGS < "$TEST_DIR/mounts.txt"

# --- in-container probe -------------------------------------------------------
cat > "$TEST_DIR/probe.py" <<'PYEOF'
import os, sys
fails = []
def check(name, cond):
    print(("PASS" if cond else "FAIL") + ": " + name)
    if not cond:
        fails.append(name)

# (a) launcher-owned host state and the old dual-paths are invisible
for p in ["/app/secrets", "/app/bin", "/app/projects", "/app/launcher.conf",
          "/app/profiles", "/app/bdui-serve.sh", "/app/bdui-workspaces.txt",
          "/app/.env", "/app/.claude"]:
    check(f"{p} absent", not os.path.exists(p))
# secrets reachable only through the single :ro mount
try:
    ok = open("/run/secrets/anthropic_api_key").read().strip() == "e2e-secret-value"
except OSError:
    ok = False
check("secret readable via /run/secrets", ok)
try:
    open("/run/secrets/injected", "w").close()
    ro = False
except OSError:
    ro = True
check("/run/secrets is read-only", ro)
# (b) other projects' state unreachable
check("decoy project state absent", not os.path.exists("/app/projects/decoy-ws-000000000000/share/marker"))
# plans are per-workspace: another project's plan file must not be visible
# in this workspace's /app/.opencode/plan mount
check("decoy project plan absent", not os.path.exists("/app/.opencode/plan/marker"))
# (c) writable targets: persistent mounts + tmpfs caches
for d in ["/app/.config/opencode", "/app/.config", "/app/.opencode", "/app/.dolt",
          "/app/.local/share", "/app/.local/state", "/app/.opencode/plan",
          "/app/.cache", "/app/.npm", "/workspace"]:
    f = os.path.join(d, ".write-probe")
    try:
        open(f, "w").write("x"); os.remove(f)
        ok = True
    except OSError:
        ok = False
    check(f"{d} writable", ok)
sys.exit(1 if fails else 0)
PYEOF

USERNS=()
[ "$ENGINE" = podman ] && USERNS=(--userns=keep-id)
"$ENGINE" run --rm -i "${USERNS[@]}" \
    --workdir /workspace \
    "${MOUNT_FLAGS[@]}" \
    --entrypoint /usr/bin/python3 \
    -v "$TEST_DIR/probe.py:/probe.py:ro,Z" \
    "$IMAGE" /probe.py

# --- skills subcommand against the real engine --------------------------------
# Narrow skills-site mounts must be functional end-to-end (list the catalog).
HOME="$FAKE_HOME" "$ROOT_DIR/bin/opencode-container" skills list >/dev/null
echo "PASS: skills list ran with narrow mounts"

echo "mount boundary e2e passed"
