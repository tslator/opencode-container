#!/usr/bin/env bash
# E2E per-session secret staging test (bead opencode-container-e9b, plan T8).
#
# Captures the launcher's engine args with a stub engine that snapshots the
# /run/secrets mount source (the real staging dir is removed by the launcher's
# exit trap) and rewrites the mount to the snapshot, then replays the mounts
# in a real container and asserts from INSIDE the session:
#   (a) default run: the whole store is mounted at /run/secrets,
#   (b) --secret run: only the named file is staged; other stored keys absent,
#   (c) staged content is intact and /run/secrets stays read-only,
#   (d) the image's git credential bridge (system /etc/gitconfig +
#       git-credential-opencode) serves the staged github_token to
#       `git credential fill`, and stays silent when it is not staged.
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

if [ "$ENGINE" = podman ]; then
    "$ENGINE" save "$IMAGE" -o "$TEST_DIR/img.tar"
    HOME="$FAKE_HOME" "$ENGINE" load -i "$TEST_DIR/img.tar" >/dev/null
    rm "$TEST_DIR/img.tar"
fi

# Seed the host layout and two keys in the store.
HOME="$FAKE_HOME" "$ROOT_DIR/bin/opencode-container" init >/dev/null
printf 'anthropic-value' > "$FAKE_HOME/.opencode-container-secrets/anthropic_api_key"
printf 'github-value' > "$FAKE_HOME/.opencode-container-secrets/github_token"
chmod 600 "$FAKE_HOME/.opencode-container-secrets/"*

# --- capture engine args, snapshotting the /run/secrets mount source ----------
mkdir -p "$TEST_DIR/bin"
cat > "$TEST_DIR/bin/podman" <<'EOF'
#!/usr/bin/env bash
args=("$@")
for i in "${!args[@]}"; do
    case "${args[$i]}" in
        *:/run/secrets:ro,Z)
            src="${args[$i]%:/run/secrets:ro,Z}"
            rm -rf "$STAGE_SNAP"
            cp -r "$src" "$STAGE_SNAP"
            args[$i]="$STAGE_SNAP:/run/secrets:ro,Z"
            ;;
    esac
done
printf '%s\n' "${args[@]}" > "$ARGS_FILE"
EOF
chmod +x "$TEST_DIR/bin/podman"

capture() { # capture ARGS_FILE_NAME [launcher args...]
    local args_file="$TEST_DIR/$1"; shift
    # Per-capture snapshot dir: later captures must not clobber the staged
    # content an earlier capture's replay (probe/git_probe) still reads.
    ARGS_FILE="$args_file" \
    HOME="$FAKE_HOME" \
    PATH="$TEST_DIR/bin:$PATH" \
    OPENCODE_CONTAINER_REPO="$ROOT_DIR" \
    OPENCODE_WORKSPACE="$PROJ" \
    STAGE_SNAP="$TEST_DIR/snap_$(basename "$args_file")" \
      "$ROOT_DIR/bin/opencode-container" "$@"
}

# Extract the mount-related flags so the probe container replays exactly what
# the launcher would have mounted.
extract_mounts() { # extract_mounts ARGS_FILE OUT_FILE
    python3 - "$1" "$2" <<'PY'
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
}

# --- in-container probe: /run/secrets must contain exactly the expected files -
cat > "$TEST_DIR/probe.py" <<'PYEOF'
import os, sys
EXPECTED = {"anthropic_api_key": "anthropic-value", "github_token": "github-value"}
want = sorted(sys.argv[1:])
fails = []
def check(name, cond):
    print(("PASS" if cond else "FAIL") + ": " + name)
    if not cond:
        fails.append(name)

entries = sorted(os.listdir("/run/secrets"))
check(f"contents == {','.join(want) or '(empty)'} (got {','.join(entries)})",
      entries == want)
for name, value in EXPECTED.items():
    if name in want:
        try:
            ok = open(f"/run/secrets/{name}").read() == value
        except OSError:
            ok = False
        check(f"{name} content intact", ok)
try:
    open("/run/secrets/injected", "w").close()
    ro = False
except OSError:
    ro = True
check("/run/secrets is read-only", ro)
sys.exit(1 if fails else 0)
PYEOF

USERNS=()
[ "$ENGINE" = podman ] && USERNS=(--userns=keep-id)
probe() { # probe ARGS_FILE expected-files...
    local args_file="$1"; shift
    extract_mounts "$args_file" "$TEST_DIR/mounts.txt"
    mapfile -t MOUNT_FLAGS < "$TEST_DIR/mounts.txt"
    HOME="$FAKE_HOME" "$ENGINE" run --rm -i "${USERNS[@]}" \
        --workdir /workspace \
        "${MOUNT_FLAGS[@]}" \
        --entrypoint /usr/bin/python3 \
        -v "$TEST_DIR/probe.py:/probe.py:ro,Z" \
        "$IMAGE" /probe.py "$@"
}

# (a) default: whole store visible
capture args_default
probe "$TEST_DIR/args_default" anthropic_api_key github_token
echo "PASS: default run stages the whole store"

# (b) --secret: only the named key is staged
capture args_subset --secret anthropic_api_key
probe "$TEST_DIR/args_subset" anthropic_api_key
echo "PASS: --secret stages only the named key"

# --- (d) git credential bridge ---------------------------------------------------
# The image must ship the helper and a system gitconfig wiring it up.
HOME="$FAKE_HOME" "$ENGINE" run --rm --entrypoint /usr/bin/sh "$IMAGE" -c \
    'test -x /usr/local/bin/git-credential-opencode \
     && grep -q git-credential-opencode /etc/gitconfig'
echo "PASS: image ships git credential helper + system gitconfig"

# git_probe ARGS_FILE — replay the captured mounts and ask git for GitHub
# credentials the way a push would (GIT_TERMINAL_PROMPT=0 so a broken bridge
# errors instead of hanging on a prompt).
git_probe() {
    local args_file="$1"
    extract_mounts "$args_file" "$TEST_DIR/mounts.txt"
    mapfile -t MOUNT_FLAGS < "$TEST_DIR/mounts.txt"
    HOME="$FAKE_HOME" "$ENGINE" run --rm -i "${USERNS[@]}" \
        --workdir /workspace \
        "${MOUNT_FLAGS[@]}" \
        -e GIT_TERMINAL_PROMPT=0 \
        --entrypoint /usr/bin/sh \
        "$IMAGE" -c 'printf "protocol=https\nhost=github.com\n\n" | git credential fill' 2>&1
}

# default run: staged github_token is served to git
if out="$(git_probe "$TEST_DIR/args_default")" \
   && printf '%s\n' "$out" | grep -qx 'username=x-access-token' \
   && printf '%s\n' "$out" | grep -qx 'password=github-value'; then
    echo "PASS: git credential fill serves the staged token"
else
    echo "FAIL: git credential fill did not serve the staged token: $out"
    exit 1
fi

# --secret subset without github_token: git stays unauthenticated, token absent
if out="$(git_probe "$TEST_DIR/args_subset")" && printf '%s\n' "$out" | grep -q 'github-value'; then
    echo "FAIL: unstaged token leaked via git credential fill: $out"
    exit 1
fi
echo "PASS: unstaged token is unreachable by git"

echo "secret staging e2e passed"
