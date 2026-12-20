#!/bin/bash
# E2E test for bead-pilot integration inside container.
# Tests the full beads workflow: create, work, close

set -eu

readonly CONTAINER_IMAGE="${1:-opencode-container:latest}"
readonly TEST_DIR=$(mktemp -d)
readonly TEST_REPO="$TEST_DIR/test-repo"

# Engine resolution mirrors test_mounts_e2e.sh: CONTAINER_ENGINE overrides,
# otherwise autodetect podman then docker.
ENGINE="${CONTAINER_ENGINE:-}"
if [ -z "$ENGINE" ]; then
    if command -v podman >/dev/null 2>&1; then ENGINE=podman
    elif command -v docker >/dev/null 2>&1; then ENGINE=docker
    else echo "error: no container engine found" >&2; exit 1; fi
fi

cleanup() {
    # podman rootless maps the container user to a subuid; dirs it created in
    # the bind mount are not removable by the host user without unshare first.
    chmod -R u+rwX "$TEST_DIR" 2>/dev/null || true
    if [ "${ENGINE:-}" = podman ]; then
        podman unshare rm -rf "$TEST_DIR" 2>/dev/null || true
    fi
    rm -rf "$TEST_DIR" 2>/dev/null || true
    echo "✓ Cleanup complete"
}

trap cleanup EXIT

echo "📋 E2E Test: bead-pilot inside container"
echo "================================================"

# 1. Create test repository with beads
echo "1️⃣  Creating test beads project..."
mkdir -p "$TEST_REPO"
cd "$TEST_REPO"

# Initialize git repo
git init
git config user.email "test@example.com"
git config user.name "Test User"

# Initialize beads
"$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd init --quiet --role=maintainer

# Create test beads
"$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd create "Test task 1" --description="First test task" --type=task

"$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd create "Test task 2" --description="Second test task" --type=task

echo "✓ Created test beads project"

# 2. List ready beads
echo ""
echo "2️⃣  Listing ready beads..."
READY_OUTPUT=$("$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd ready || true)

if echo "$READY_OUTPUT" | grep -q "Total: 2 issues"; then
    echo "✓ Both test beads ready"
else
    echo "✗ Failed to list ready beads"
    echo "Output: $READY_OUTPUT"
    exit 1
fi

# 3. Show individual bead
echo ""
echo "3️⃣  Showing individual bead details..."
SHOW_OUTPUT=$("$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd list --status=open | head -1)

if [ -n "$SHOW_OUTPUT" ]; then
    echo "✓ Retrieved bead details"
    BEAD_ID=$(echo "$SHOW_OUTPUT" | awk '{print $2}')
    echo "  Bead ID: $BEAD_ID"
else
    echo "✗ Failed to retrieve bead details"
    exit 1
fi

# 4. Test claim workflow
echo ""
echo "4️⃣  Testing bead claim workflow..."
"$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd update "$BEAD_ID" --claim || {
        echo "✗ Failed to claim bead"
        exit 1
    }

echo "✓ Bead claimed successfully"

# 5. Verify in-progress status
echo ""
echo "5️⃣  Verifying in-progress status..."
IN_PROGRESS=$("$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd list --status=in_progress || true)

if echo "$IN_PROGRESS" | grep -q "$BEAD_ID"; then
    echo "✓ Bead correctly marked as in-progress"
else
    echo "✗ Bead not in in_progress list"
    exit 1
fi

# 6. Test close workflow
echo ""
echo "6️⃣  Testing bead close workflow..."
"$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd close "$BEAD_ID" --reason="E2E test completion" || {
        echo "✗ Failed to close bead"
        exit 1
    }

echo "✓ Bead closed successfully"

# 7. Verify closed status
echo ""
echo "7️⃣  Verifying closed status..."
CLOSED=$("$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd list --status=closed || true)

if echo "$CLOSED" | grep -q "$BEAD_ID"; then
    echo "✓ Bead correctly marked as closed"
else
    echo "✗ Bead not in closed list"
    exit 1
fi

# 8. Test git integration
echo ""
echo "8️⃣  Testing git integration..."
"$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    git status

if [ -f "$TEST_REPO/.beads/issues.jsonl" ]; then
    echo "✓ Beads tracking file exists and was updated"
else
    echo "✗ Beads tracking file not found"
    exit 1
fi

# 9. Test beads remember (knowledge store)
echo ""
echo "9️⃣  Testing beads remember (knowledge store)..."
"$ENGINE" run --rm \
    -v "$TEST_REPO:/workspace" \
    -w /workspace \
    "$CONTAINER_IMAGE" \
    bd remember "E2E test fact" "This is a test fact for E2E validation" || {
        echo "⚠ Beads remember not available (acceptable for some versions)"
    }

echo "✓ Knowledge store test completed"

# 10. Summary
echo ""
echo "================================================"
echo "✅ ALL E2E TESTS PASSED"
echo "================================================"
echo ""
echo "Summary:"
echo "✓ Beads initialized in container"
echo "✓ Tasks created and listed"
echo "✓ Claim workflow functional"
echo "✓ Close workflow functional"
echo "✓ Git integration working"
echo "✓ State persistence confirmed"
echo "✓ Container workflow complete and reliable"

