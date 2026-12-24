# Plan: git worktree support for workspace containers

Date: 2026-12-24

## Context

`docs/SECURITY.md` already names a `git worktree` as a valid precondition for
blanket-approval mode ("a disposable working copy the agent may trash"), but
the launcher cannot actually run a session in a worktree today. A linked
worktree's `.git` is a *file* containing `gitdir: /abs/host/path/main/.git/worktrees/<name>`.
The container mounts only the worktree directory at `/workspace`, so that
path does not exist in-container and every git-dependent operation fails:
`git status`/diff (used by OpenCode), `bd`/beads (git-backed Dolt sync), and
herdr's worktree commands.

Meanwhile the per-workspace state model is already worktree-friendly:
`ws_slug`/`ws_hash` key session stores, state, plans, and docker config by the
host workspace path, so one container per worktree automatically gets
isolated OpenCode sessions with zero changes.

## Goals

- Run one session container per worktree of the same repo, concurrently.
- Keep the narrow-mount security model intact by default; shared-`.git`
  access is explicit opt-in per project.
- Avoid split beads issue namespaces across worktrees of one repo.

## Non-goals

- Letting in-container herdr create worktrees. Upstream herdr has first-class
  worktree support (`herdr worktree`, worktree-linked workspace groups,
  `--trust-repository`), but its server lives inside one container that only
  sees `/workspace`; a worktree it creates would land outside the mount
  (invisible) or nest inside `/workspace` (broken pointers). Worktree
  creation stays a host-side/launcher-side concern.
- Cross-container herdr workspace groups (one herdr server per container).
- opencode's native worktree tools (`worktree_create`, `session_move`): same
  mount constraint applies; out of scope here.

## Benefits

1. **Parallel agent sessions**: independent checkouts per worktree, no
   branch-switch races; per-path `ws_hash` already isolates session stores.
2. **Security**: matches the documented disposable-copy precondition; an
   agent mistake is confined to one worktree's working tree (shared `.git`
   caveat below).
3. **beads**: worktrees share the git remote, so `bd`'s `refs/dolt/data`
   sync can converge issue state across worktrees.
4. **herdr (future)**: if host-side tooling ever drives herdr across
   containers, worktree-grouped workspaces become possible.

## Issues

1. **Broken git (blocker)**: see Context. Fix requires bind-mounting the
   main repo's common `.git` **at the same absolute host path**, and
   **read-write** — objects and refs are shared, so committing from a
   worktree writes into the common dir; a read-only mount cannot work.
2. **Isolation erosion**: the launcher deliberately mounts narrow paths
   (plan-security-hardening G1/G2). A rw shared-`.git` mount exposes common
   repo state (refs, objects, worktree metadata) to every worktree
   container. Concurrent containers contend on shared refs/packed-refs;
   git's own locking handles this (same as two host terminals), but it is
   new shared state the hardening plan does not cover.
3. **beads divergence**:
   - A new worktree has no `.beads/`, so `--beads` runs a fresh `bd init`
     with a prefix derived from the *worktree folder name*
     (`bootstrap.py:beads_issue_prefix` → e.g. `repo-feature` vs `repo`) →
     split issue namespaces. Needs the prefix pinned to the main repo.
   - Two worktrees both `bd sync`-ing to the same `refs/dolt/data` on the
     same remote is untested conflict/merge behavior (extend
       `docs/BEADS_E2E_TESTING.md` coverage).
   - Host bdui registers each workspace separately; each worktree shows as
     its own entry (acceptable, likely desirable).
4. **Cost**: each worktree needs its own `node_modules`/build artifacts;
   disk and install time multiply with session count.
5. **Non-issues** (verified by reading the launcher): `readlink -f` on the
   worktree path, `:Z` relabeling, and `ws_slug` (the path hash
   disambiguates same-basename worktrees) all behave correctly.

## Options considered

| Option | Mechanism | Works? | Cost |
|---|---|---|---|
| A. Parent-dir mount | user sets `OPENCODE_WORKSPACE` to the dir containing main repo + worktrees | yes (host paths preserved) | agent sees/trashes everything; all worktrees share one session store; poor fit |
| B. Launcher worktree detection | detect `.git` file → parse `gitdir:` → auto-mount common `.git` rw at same path; pin beads prefix | yes | small launcher change; opt-in shared-`.git` exposure |
| C. In-container `git worktree add` | agent creates worktrees from inside the session | no | writes land outside the mount or nest in `/workspace` |

**Decision: Option B**, gated so the shared-`.git` mount is explicit.

## Design (Option B)

### 1. Launcher: detect and mount (`bin/opencode-container`)

- After `WORKSPACE` is resolved, detect a linked worktree: `$WORKSPACE/.git`
  is a regular file containing `gitdir: <path>` where `<path>` exists and is
  under a common dir ending in `.git` (or contains `gitdir:` back-pointer —
  keep it simple: read `commondir` per git's own layout).
- New flag `--worktree` / env `OPENCODE_CONTAINER_WORKTREE=1` / conf key,
  default **auto with warning**: when a worktree is detected and the flag is
  unset, print the detected common dir and the exact extra mount being
  added. `--worktree off` refuses to launch a worktree workspace (fail fast
  with the reason) instead of launching a git-broken session.
- Extra mount (same path inside and out, so the `gitdir:` pointer resolves):

  ```sh
  MOUNT_ARGS+=(-v "$git_common_dir:$git_common_dir:rw,Z")
  ```

- Warn once per launch: shared `.git` is rw and shared with the main repo
  and sibling worktrees; concurrent git operations rely on git's locking.
- Forward the resolved host path (already done via
  `OPENCODE_WORKSPACE_HOST_PATH`) and add
  `OPENCODE_CONTAINER_WORKTREE_ROOT=<main repo worktree path>` for bootstrap
  use.

### 2. Bootstrap: beads prefix from the main repo (`bootstrap.py`)

- In `beads_issue_prefix()`, insert a source above the host folder name:
  when `OPENCODE_CONTAINER_WORKTREE_ROOT` is set, use its folder name (then
  fall through to git origin name as today). This keeps every worktree of
  one repo on one issue prefix.
- No change to the `.beads/` existence check: each worktree still gets its
  own local Dolt DB; convergence happens through `bd sync` on the shared
  remote.

### 3. Docs

- `docs/SECURITY.md`: replace the bare "a `git clone` or worktree"
  precondition with a pointer to this plan's supported workflow.
- `README.md` / launcher `usage()`: document `--worktree`, the auto-mount,
  and the beads-prefix behavior.
- `AGENTS.md`: one line under distroless/usage notes if user-visible.

### 4. Tests

- `tests/integration/test_launcher.sh`:
  - fixture: `git worktree add` a sibling worktree; assert the launcher
    adds the `-v <common-git>:<common-git>:rw,Z` mount and
    `OPENCODE_CONTAINER_WORKTREE_ROOT`;
  - `--worktree off` exits non-zero with the gitdir error;
  - non-worktree dirs are completely unaffected (no extra mount/env).
- `tests/unit/` (bootstrap): `beads_issue_prefix` prefers the forwarded
  worktree root folder name over the worktree folder name.
- New e2e case (extend `tests/e2e/` + `docs/BEADS_E2E_TESTING.md`): two
  containers on two worktrees of one repo, each `bd init`-ed with the same
  prefix, `bd sync` from both → verify remote convergence/conflict behavior
  and record findings in this doc.

## Risks / open questions

- **bd concurrent `bd sync` to one `refs/dolt/data`**: expected to behave
  like two host clones sharing a remote, but unverified; the e2e case above
  is the gate. If it conflicts badly, document "one syncing worktree at a
  time" or serialize via the bdui registration.
- **SELinux**: the shared `.git` mount gets `:Z` (private relabel) today for
  `/workspace`; relabeling the main repo's `.git` may surprise host git
  usage. Check `:z` vs `:Z` choice during implementation and note the
  outcome here.
- **Rootless podman + absolute-path mounts**: mounting the same absolute
  host path works, but confirm no uid-mapping surprise on the common dir
  (same uid map as `/workspace`, expected fine).
- **Blanket-approval claim**: with a shared rw `.git`, "disposable copy"
  still holds for the working tree, but a destructive agent could corrupt
  shared refs/objects. SECURITY.md wording must reflect that nuance.
