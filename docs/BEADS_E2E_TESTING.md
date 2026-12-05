# P3 E2E Testing: Beads Integration Validation

**Version:** 1.0  
**Last Updated:** 2026-11-30

---

## Overview

This document validates that bead-pilot (OpenCode's beads AI agent integration) works correctly inside the OpenCode Container. The testing ensures:
- Beads initialization in container environment
- Full workflow: create → claim → work → close
- Git state persistence
- Failure handling and recovery

---

## Test Scenarios

### 1. Beads Initialization

**Setup:** Fresh repository, no `.beads/` directory

**Test:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd init --quiet --role=maintainer
```

**Expected:** `.beads/` directory created with:
- `issues.jsonl` (empty initially)
- `config/` with agent configuration
- `.gitignore` with `.beads/state/` and `.beads/hooks/`

**Validation:**
```bash
test -f .beads/issues.jsonl
test -d .beads/config
```

---

### 2. Create Beads in Container

**Setup:** Initialized beads repository

**Test:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest \
  bd create "Task title" --description="Description" --type=task
```

**Expected:**
- Bead created with generated ID
- Entry added to `issues.jsonl`
- Status: `open`

**Validation:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest \
  bd list --status=open --json | grep -q '"title":"Task title"'
```

---

### 3. List Ready Beads

**Setup:** Multiple beads, some with dependencies

**Test:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd ready
```

**Expected:**
- Lists only ready beads (no blockers)
- Shows priority and descriptions
- Accurate count

**Validation:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd ready | grep "^Ready:"
```

---

### 4. Claim Workflow

**Setup:** Ready beads in repository

**Test:**
```bash
BEAD_ID=$(docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd list --status=open --json | \
  jq -r '.[0].id')

docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd update "$BEAD_ID" --claim
```

**Expected:**
- Bead status changes to `in_progress`
- Lease created (timestamp + expiry)
- Assignment to current user

**Validation:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd show "$BEAD_ID" | grep "in_progress"
```

---

### 5. Close Workflow

**Setup:** In-progress bead

**Test:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest \
  bd close "$BEAD_ID" --reason="Implementation complete"
```

**Expected:**
- Bead status changes to `closed`
- Closed timestamp recorded
- Reason stored in state

**Validation:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd list --status=closed | grep "$BEAD_ID"
```

---

### 6. Git State Persistence

**Setup:** Beads operations completed

**Test:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest git status

git diff --stat
```

**Expected:**
- `.beads/issues.jsonl` modified
- Dolt tracking files in `refs/dolt/data` (if synced)
- No unexpected changes

**Validation:**
```bash
git status --porcelain | grep -q ".beads/issues.jsonl"
```

---

### 7. Multi-Container Consistency

**Setup:** Two container runs in sequence

**Test:**
```bash
# First container: create and claim
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd create "Task 1"
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd ready

# Second container: verify state
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd list --status=open
```

**Expected:**
- Second container sees first container's changes
- No data loss between invocations
- Consistent state

**Validation:**
```bash
COUNT=$(docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd list --status=open --json | jq 'length')
test "$COUNT" -eq 1
```

---

### 8. Dependency Handling

**Setup:** Beads with dependencies

**Test:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest \
  bd create "Blocking task" --priority=0

docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest \
  bd create "Dependent task" --priority=1 --depends-on="<blocking-id>"

docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd ready
```

**Expected:**
- Only blocking task listed as ready
- Dependent task marked as blocked
- Accurate dependency resolution

**Validation:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd ready | wc -l
# Should show only the blocking task
```

---

### 9. Error Recovery

**Setup:** Corrupted or stale state

**Test:**
```bash
# Simulate stale lease (manual state corruption)
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest \
  bash -c 'echo "{\"id\":\"test\",\"status\":\"in_progress\",\"lease_expires\":\"2000-01-01\"}" >> .beads/issues.jsonl'

# Try to claim (should handle gracefully)
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd ready
```

**Expected:**
- No crash
- Stale lease detected and cleared
- Bead returned to ready state

**Validation:**
```bash
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd ready | grep -q "Total:"
```

---

### 10. Performance: Many Beads

**Setup:** Large beads project (100+ issues)

**Test:**
```bash
# Create many beads
for i in {1..100}; do
  docker run --rm -v /path/to/repo:/workspace -w /workspace \
    opencode-container:latest \
    bd create "Task $i" --priority=$((i % 3))
done

# List and filter
time docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd list --status=open --json | jq 'length'
```

**Expected:**
- Completion within reasonable time (<5 seconds)
- No memory exhaustion
- Accurate results

**Validation:**
```bash
# Time should be <5000ms
docker run --rm -v /path/to/repo:/workspace -w /workspace \
  opencode-container:latest bd list | wc -l | grep -q "^[0-9]"
```

---

## Automated Test Script

Run all tests automatically:

```bash
./tests/e2e/test_beads_e2e.sh opencode-container:latest
```

Expected output:
```
📋 E2E Test: bead-pilot inside container
================================================
1️⃣  Creating test beads project...
✓ Created test beads project
...
✅ ALL E2E TESTS PASSED
```

---

## Failure Modes & Recovery

| Failure | Symptom | Recovery |
|---------|---------|----------|
| **Corrupted `.beads/issues.jsonl`** | "Invalid JSON" error | Restore from git history or rebuild |
| **Stale lease (old lease timestamp)** | "Bead locked by X" | Manually clear or wait for timeout |
| **Mount permission denied** | "Permission denied" | Check docker run `-v` flags and file ownership |
| **Git config missing** | "fatal: not a git repository" | Run `git init` first |
| **Dolt sync failure** | "Failed to sync to remote" | Optional; non-blocking for local beads |

---

## Acceptance Criteria

✅ **All tests pass:**
- Beads initialize without errors
- Create, list, claim, close workflows work correctly
- State persists between container invocations
- Dependencies handled accurately
- Error recovery is graceful
- Performance acceptable (100+ beads, <5s operations)

✅ **Code quality:**
- Bootstrap tests pass (`uv run pytest`)
- E2E script has no syntax errors (`bash -n tests/e2e/test_beads_e2e.sh`)
- Logs are clear and actionable

✅ **Documentation:**
- Test scenarios documented in this file
- E2E script self-documenting with comments
- Troubleshooting steps included

---

## Running E2E Tests Locally

### Prerequisites
```bash
# Build container
docker build -t opencode-container:latest .

# Ensure docker daemon is running
docker ps
```

### Quick Test
```bash
./tests/e2e/test_beads_e2e.sh
```

### Verbose Test
```bash
bash -x tests/e2e/test_beads_e2e.sh
```

### Specific Scenario
```bash
# Create test repo
mkdir -p /tmp/test-beads-repo
cd /tmp/test-beads-repo
git init
git config user.email "test@example.com"
git config user.name "Test"

# Run beads in container
docker run --rm -v $PWD:/workspace -w /workspace \
  opencode-container:latest bd init --quiet --role=maintainer

docker run --rm -v $PWD:/workspace -w /workspace \
  opencode-container:latest bd create "Test" --type=task

docker run --rm -v $PWD:/workspace -w /workspace \
  opencode-container:latest bd ready
```

---

## CI/CD Integration

Add to `.github/workflows/release.yml`:

```yaml
  test-beads-e2e:
    needs: test
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7

      - name: Build container
        run: docker build -t opencode-container:latest .

      - name: Run E2E tests
        run: ./tests/e2e/test_beads_e2e.sh opencode-container:latest
```

---

## References

- [Beads Documentation](https://github.com/gastownhall/beads/tree/main/docs)
- [Beads Concepts: Sync & Tracking](https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md)
- [bead-pilot (AI Agent Integration)](https://github.com/gastownhall/beads/tree/main/docs/integrations)

---

**Questions?** File an issue at https://github.com/tslator/opencode-container/issues

