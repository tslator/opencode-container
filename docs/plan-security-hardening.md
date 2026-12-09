# Security Hardening Plan — Mount Boundaries, Credentials, Doc Reconciliation

**Date:** 2026-12-09
**Status:** Ready for implementation
**Supersedes:** `docs/SECURITY_AND_IMPROVEMENTS_PLAN.md` (nearly fully implemented — see §1)
**Inputs:** `docs/security-analysis.md`, `docs/SECURITY.md` (v1.0), `docs/SECURITY_AND_IMPROVEMENTS_PLAN.md`
**Verified against:** `bin/opencode-container`, `Dockerfile`, `bootstrap.py`, `config/opencode.json`, `.github/`

---

## 1. Cross-reference findings

### 1.1 Prior improvement plan is stale — already done

| Prior item | Status | Evidence |
|---|---|---|
| 1.1 Trivy scanning | done | `.github/workflows/release.yml` (SARIF upload, gating) |
| 1.2 `--pid=private` / `--ipc=private` | done | `bin/opencode-container` (both main and skills runs) |
| 1.3 `docs/SECURITY.md` | done | exists, v1.0 |
| 2.1 Dependabot | done | `.github/dependabot.yml` |
| 2.2 HEALTHCHECK | done | `Dockerfile` final stage |
| 3.1 K8s / systemd docs | done | `docs/kubernetes.md`, `docs/systemd.md` |
| 3.2 arm64 builds | done | `release.yml` `platforms: linux/amd64,linux/arm64` |
| 3.3 Audit logging | done | `bootstrap.py` `audit_log()`, `OPENCODE_AUDIT_LOG=1` |
| 2.3 Edge-case tests | unclear | needs audit of `tests/` |

Action: archive/retire the old plan (T11).

### 1.2 `docs/SECURITY.md` v1.0 overstates protection — must be corrected

| SECURITY.md claim | Reality |
|---|---|
| Writable paths "limited to /workspace, /tmp, /app/.local/{share,state}, /run/secrets(ro)" | Entire `/app` = `~/.opencode-container` is rw (launcher `-v "$HOME/.opencode-container:/app:rw,Z"`) |
| "Secrets injected via secret files (not env vars)" | `bootstrap.py` `load_secrets()` puts them into `os.environ`; all subprocesses inherit |
| "Read-only FS prevents tee/cp exfiltration… Residual Risk: None" | `/app/secrets` is the same directory, writable; keys are in env regardless |
| "`--network=bridge`: host services unreachable except via gateway" | Launcher sets no `--network`; `--host-access` adds a host alias; no egress control |
| "`--uts=private`, `--userns-remap`" | Only conditional `--userns=keep-id`; no `--uts` flag |
| "DoS from resource exhaustion is prevented" | No `--pids-limit`; no disk quota on rw bind mounts |
| Unsafe: "Mounting Secrets from /home" | Launcher itself mounts secrets from `$HOME/.opencode-container/secrets` — self-contradiction |

SECURITY.md describes the *intended* model; `docs/security-analysis.md` describes the *actual* mounts. Reconcile (T10).

### 1.3 New gaps (from security-analysis.md, verified in code)

- **G1 — secrets dual-path:** `/run/secrets` is `:ro`, but the same host dir is writable via `/app/secrets` (parent mount is rw, same UID 1000). A `:ro` bind does not constrain alternate mounts of the same source.
- **G2 — host-tools injection (not in the analysis; higher severity):** `~/.opencode-container/bin` is mounted `:ro` at `/opt/host-tools` with `PATH=/opt/host-tools:...` prepended (dev override), but the same dir is writable via `/app/bin` → persistent host-side binary execution in every future session.
- **G3 — cross-project state exposure:** all workspaces' `projects/*/` state is writable from any session via the `/app` parent mount; per-project mounts provide separation of *locations*, not isolation.
- **G4 — no egress control, no PID limit:** unrestricted outbound network; no `--pids-limit`; `--tmpfs /tmp size=512m` doesn't bound `/workspace` or `/app` writes.
- **G6 — skills subcommand has the same broad mount:** the launcher's `skills` run site (`SKILL_MOUNTS`, ~line 564) also mounts `ocd_dir` rw at `/app` — same secrets/host-tools/project-state exposure as G1/G3. All mount fixes must cover **both run sites**.
- **G5 — V1 permission field on V2 OpenCode:** `config/opencode.json` has `"permission": "allow"` (V1) while the Dockerfile pins OpenCode 2.3.0 (V2, which uses the `permissions` rule array). V2's default base policy is allow-all, so the stale field is ignored — it is *not* the likely cause of prompts — but the config should migrate to V2 to express real deny/ask rules.

---

## 2. Workstreams

### Phase 0 — Mount boundary fixes (P0)

**T1. Inventory `~/.opencode-container` contents.**
Enumerate what must be agent-writable at `/app` (config/, per-project `projects/<ws>/share|state|plans`, …) vs. what must not be (secrets/, bin/ dev-override, launcher-owned files). Deliverable: written table (in this doc) plus (a) HOME dotdirs that lose writability if the parent mount is removed — `/app/.cache` (XDG_CACHE_HOME unset → `~/.cache`; npm/uv/opencode caches), `.npm`, lazygit/ttt config dirs —, (b) the `skills` subcommand run site (G6), and (c) an explicit **path decision**: incremental (T2+T3 only) vs. narrow mounts (T4, which supersedes T2/T3).

#### T1 inventory (host-layout audit, 2026-12-09)

Audited live: `~/.opencode-container` (inside a running session, where `/app` *is* the host dir), `bin/opencode-container` (main run site lines 717–739; `skills` run site lines 564–583), `bootstrap.py`, `Dockerfile` final stage (lines 300, 316–324), `README.md` persistence claims (lines 40, 47–48, 219, 289–298). `ocd_dir` = `~/.opencode-container` (`bin/opencode-container:158`).

**(a) Must stay agent-writable at `/app`**

| Host path (`~/.opencode-container/…`) | `/app` mount path | Who writes | Notes |
|---|---|---|---|
| `config/` | `/app/.config/opencode` (dedicated rw mount, launcher:733) *and* `/app/config` (via parent) | user (host edits); launcher `init`/`-u` seed (launcher:437–441, 482); skills installer `enable/disable` writes the `skills` key in `opencode.json` (launcher:553); `bin/oc-dev herdr-skill` (host) | `OPENCODE_CONFIG_DIR=/app/.config/opencode` (Dockerfile:320). Same dir visible at two paths today — T4 keeps only the `.config/opencode` one. |
| `projects/<ws>/share/` | `/app/.local/share` (launcher:735) | OpenCode (session store; `XDG_DATA_HOME`, Dockerfile:321) | per-workspace, created at launcher:625 |
| `projects/<ws>/state/` | `/app/.local/state` (launcher:736) | OpenCode (TUI tabs/history); `bootstrap.py` audit log (`bootstrap.py:61–76`) | per-workspace |
| `projects/<ws>/plans/` | `/app/.claude/plans` (launcher:737) | OpenCode plan mode | per-workspace |
| current workspace's `projects/<ws>/` only | — | — | other projects' dirs must become unreachable (G3), not writable |

**(b) Must NOT be agent-writable**

| Host path | Exposed today via | Why |
|---|---|---|
| `secrets/` (e.g. `github_token`) | `/app/secrets` via parent rw mount; also `/run/secrets:ro` (launcher:734) | G1: `:ro` on one bind doesn't constrain the rw alternate; same UID 1000 → agent can read/replace keys (key-swap → usage theft/exfil). `bootstrap.py:94–114` loads them into `os.environ` from `/run/secrets` only — the rw alternate is pure exposure. |
| `bin/` (dev override) | `/app/bin` via parent; mounted `:ro` at `/opt/host-tools` with PATH prepend (launcher:700–703) | G2: agent-writable PATH-preceded dir → persistent host-side binary execution in every future session. |
| `launcher.conf`, `profiles/` | `/app/launcher.conf`, `/app/profiles` via parent | Launcher reads them on the **host** before the container starts (launcher:346, 369). Agent write = containment-config tampering (memory/cpus limits, `host_access`, opt-ins). |
| `bdui-serve.sh` | `/app/bdui-serve.sh` via parent | Launcher seeds it (launcher:429–434); the **host** systemd user service executes it → agent-writable = host code execution (same class as G2). |
| `bdui-workspaces.txt` | `/app/bdui-workspaces.txt` via parent | Launcher-owned state (written at launcher:636, pruned 663–668); host bdui service re-registers every listed path — agent write injects host paths into a host service. |
| `.env` (legacy) | — | Launcher deletes it every run (launcher:587); must not be recreated with secrets. |
| `ocd_dir/.local/share/opencode/` (legacy shared store) | shadowed at runtime by the per-ws mount | README:298 marks it deletable; no live writer. |

**(c) HOME dotdirs that lose writability if the broad parent mount is removed** (rootfs is `--read-only`; Dockerfile:300 pre-creates `/app/.local/{share,state}`, `/app/.config/opencode`, `/app/.cache` in the rootfs, but unmounted = read-only). `XDG_CACHE_HOME` is **unset** (Dockerfile:318–322 sets only CONFIG/DATA/STATE) → caches default to `/app/.cache`.

| `/app` path | Writer | Content / purpose | Suggested under T4 |
|---|---|---|---|
| `.cache/` (uv, opencode/bin, fontconfig, ms-playwright) | agent tools | rebuildable caches | tmpfs |
| `.npm/` (`_cacache`, `_logs`, `_npx`) | npm/npx at runtime | plugin/package installs | tmpfs (or host dir if warm cache wanted) |
| `.bun/install/cache` | bun (bdui/beads-ui) | rebuildable | tmpfs |
| `.java/` | plantuml/JRE prefs | trivial state | tmpfs |
| `.config/bd/` (`config.yaml`) | `bd` | persistent bd config | explicit host mount |
| `.config/lazygit/`, `.config/ttt/` | lazygit/ttt on first use | README:219 promises persistence | explicit host mount |
| `.config/herdr/config.toml` | user/bootstrap (`bootstrap.py:266–272` copies it forward) | keybindings persistence | explicit host mount |
| `.opencode/skills/` | skills installer global target (see `docs/plan-remove-config-skills.md:66`) | installed global skills | explicit host mount (or fold into `config/`) |
| `.beads/eventsData/` | `bd` eventkit | telemetry queue | tmpfs (disposable) |
| `.dolt/config_global.json` | `bd`/dolt | global dolt config | explicit host mount |
| `.claude/` (non-`plans` remainder) | OpenCode | launcher:612–615 deliberately left "the rest of ~/.claude and ~/.opencode shared" via the parent | decide per use; `plans` already mounted |

**(d) `skills` subcommand run site (G6).** `bin/opencode-container:564`: `SKILL_MOUNTS=(-v "$ocd_dir:/app:rw,Z" -v "$ocd_dir/config:/app/.config/opencode:rw,Z")`, workdir `/app` (565), one-shot `install_skills.py` run (570–583). The broad `ocd_dir:/app:rw` here exposes the same secrets (`/app/secrets`), host-tools (`/app/bin`), and all-projects state as the main run site — and it needs no `/run/secrets` mount at all. Any T4 mount set must be applied to **both** sites; the skills site only needs `config` rw (+ its install target from (c)).

**(e) Path decision — recommendation: narrow mounts (T4 / bead `-kxr`), skip T2/T3 (`-5hv`/`-82j`).** The writable set this inventory found is small and already mostly mounted (`config` + current workspace's `share`/`state`/`plans`); everything else is either launcher-owned host state or a cache/dotdir that maps cleanly onto tmpfs or a handful of explicit mounts, so the incremental path's main benefit — avoiding the dotdir work — is exactly what (c) shows to be small and enumerable. T2+T3 close only G1/G2 and leave G3 (cross-project state) plus launcher-owned-file tampering open, then get superseded anyway, duplicating launcher/test/doc edits on both run sites. Both paths need the T13 host-layout migration regardless, so going straight to `-kxr` pays that cost once.

**T2. Eliminate the secrets dual-path (G1).** *(incremental path only; superseded by T4)*
Move the secrets store out of the `/app` tree (e.g. `~/.opencode-container-secrets/`), keep a single `:ro` mount at `/run/secrets`. Cover **both run sites** (main launch + `skills` subcommand). Update launcher, bootstrap docs, tests, and README quick-start secrets paths (~lines 33/48/255). Acceptance: integration test asserts no agent-writable path resolves to the secret files.

**T3. Eliminate the host-tools path (G2).** *(incremental path only; superseded by T4)*
Move the dev-override bin dir out of the agent-writable tree (e.g. `~/.opencode-container-dev/bin`), or drop it once T4 removes the parent mount. Keep `/opt/host-tools:ro` + PATH prepend semantics. Update README dev-override docs (~lines 176/234). Acceptance: test asserts every PATH-preceded dir has no agent-writable alternate mount.

**T4. Replace the broad `/app` rw mount with explicit narrow mounts (G1/G3).**
Mount only: `config → /app/.config/opencode`, current project's `share`/`state`/`plans` (already per-project), plus anything T1 finds required. Everything else under `~/.opencode-container` becomes invisible. **Must handle HOME dotdirs that lose writability** (rootfs is `--read-only`): add tmpfs or explicit mounts for `/app/.cache` and friends per T1. Cover **both run sites** (main launch + `skills` subcommand, G6). Update `bootstrap.py`, `tests/integration/` mount tests, and README secrets/dev-override paths. Acceptance: no writable alternate path to secrets/host-tools; other projects' `projects/*/` state unreachable; caches still writable.

*Done (2026-12-09, bead `-kxr`).* Both run sites now use narrow mounts only — the `ocd_dir:/app:rw` parent mount is gone from the launcher. Mount set: `config`, `.config`, `.opencode`, `.dolt` as explicit host rw binds; per-workspace `share`/`state`/`plans`; tmpfs for `.cache` (exec, 2g), `.npm` (exec, 1g), `.bun` (exec, 512m), `.java`, `.beads`, `.claude` (64m each; the `plans` bind nests inside the `.claude` tmpfs, so tmpfs order precedes the bind). Secrets store moved to `~/.opencode-container-secrets/` and dev-override bin to `~/.opencode-container-dev/bin` — both outside `ocd_dir`, so no mounted path reaches them (this also completes the T2/T3 goals and the host-move half of T13). The `skills` site mounts only `.config`/`config`/`.opencode` (installer's global root is `$XDG_CONFIG_HOME/opencode/skills` inside the config mount; legacy `ocd_dir/.opencode/skills` preserved) and no secrets. `bootstrap.py` needed no change (already reads `/run/secrets` only). Tests: `tests/integration/test_launcher.sh` gained broad-mount absence checks, a mount-source allowlist audit, cross-workspace isolation, and legacy-`bin`-ignored assertions; new `tests/e2e/test_mounts_e2e.sh` replays the captured mount flags in a real container and probes 22 boundary conditions from inside. README persistence table, quick start, secrets/dev-override docs, and the manual `docker run` example updated; `docs/systemd.md` EnvironmentFile example moved off the old path.

**T5. Migrate `config/opencode.json` to the V2 `permissions` array.** *(after T14 — findings inform the rules)*
Replace `"permission": "allow"` with ordered rules: allow-all base + `ask` for MCP/remote tools + optional `deny`/`ask` on sensitive paths. Scope note: repo config changes do **not** reach existing installs (seed is missing-files-only; `-u` overwrites wholesale) — needs a config-versioning/update story, coordinated with T13.

#### T5 migration (config/opencode.json, 2026-12-09)

**Correction to the T14 ordering premise.** T14 read the matching semantics as *first*-match-wins; the V2 docs (opencode.ai/docs/permissions) and a fresh A/B probe prove it is **last-match-wins** ("OpenCode combines rules in order and uses the last match"; config rules are appended *after* the built-in base policy, agent rules last). Probe: identical rules, only order swapped — ask-rules-then-allow-all let a `.env` read through **silently** (reproducing the exact suppression bug); allow-all-then-ask-rules printed `permission requested: read (.env); auto-rejecting`. So the bead's "asks first, allow-all base after" prescription is inverted here: the allow-all base must come **first** and every ask/deny override **after** it, or the base swallows them.

**Final rule set** (`"permission": "allow"` removed; `permissions` array, evaluated last-match-wins):

| # | Rule | Why |
|---|------|-----|
| 1 | `* * → allow` | allow-all base (reproduces intended V1 semantics), placed first so later rules override |
| 2 | `read *.env → ask` | keep built-in secret-read ask explicit |
| 3 | `read *.env.* → ask` | ditto (`.env.local` etc.) |
| 4 | `read *.env.example → allow` | re-allows templates after rule 3 (`*.env.*` matches them) |
| 5 | `context7_* → ask` | MCP tool actions are `<server>_<tool>` with resource `*` (docs "Actions" table); context7 is the repo's only (remote) MCP server |
| 6 | `opencode_list_mcp_resources * → ask` | MCP resource access is a separate action, resource = server name |
| 7 | `opencode_read_mcp_resource * → ask` | resource = `<server>:<uri>` |
| 8 | `browser * → deny` | explicit deny after the base so it wins under last-match-wins; mirrors the built-in agent default, kept so intent survives built-in drift |
| 9 | `skill browser → deny` | ditto |

Everything else in the file (`$schema`, `mcp`, `plugin`, `skills`) unchanged. Note the trade-off: asks make non-interactive `opencode run` auto-reject `.env` reads and context7/MCP-resource calls (use `--auto` or approve interactively); path rules remain UX guardrails, not a security boundary (T14 §5).

**Verification (in-container, v2.3.0, `--standalone` + throwaway `OPENCODE_CONFIG_DIR` under `/tmp/opencode/t5/`):** `jq` parses; no `permission` key; `opencode --standalone debug config` loads the 9 rules verbatim in order; probe run (dummy `.env`) with the migrated rules printed `! permission requested: read (.env); auto-rejecting` and the secret value never appeared in the transcript; order-inverted control read succeeded silently (proof of last-match-wins). `uv run pytest tests/unit -q` → 31 passed (no unit test parses `config/opencode.json`); `tests/integration`/`tests/e2e` not run — they need a container engine, unavailable in this environment.

**Persisted configs are NOT updated by this change** — the launcher seeds only missing files and `-u` overwrites wholesale, so existing `~/.opencode-container/config/opencode.json` files keep the stale V1 field. Applying this rule set to persisted configs is bead `-6st`'s job (T13 coordination); it should use the table above as the target state and preserve runtime-added blocks (e.g. `providers`).

**T13. Launcher migration for existing `~/.opencode-container` layout.**
Whatever mount path T1 selects, `init` must relocate/adjust the host layout one-time and idempotently (precedent: `ws_root` migration in `bin/opencode-container` ~line 617), including the persisted-config update path from T5.

*Done (2026-12-09, bead `-6st`).* `setup_state_dirs` (runs on every launch and on `init`) now performs three idempotent one-time steps: (1) merge-move `ocd_dir/secrets/` → `~/.opencode-container-secrets/` and (2) `ocd_dir/bin/` → `~/.opencode-container-dev/bin/` — an existing destination file wins and its legacy counterpart is left behind with a warning; the old dir is removed once empty; (3) a persisted `config/opencode.json` still carrying the V1 `"permission": "allow"` is rewritten in place to the T5 `permissions` rule array (key replaced in position, all other blocks — `providers`, `mcp`, user additions — preserved verbatim, original kept as `opencode.json.bak`). Custom V1 values (e.g. `"permission": "ask"`) are deliberately not auto-migrated — the user gets a warning pointing at the T5 table. The rewrite needs host `python3`; without it the step warns and skips (`-u` remains the fallback). Tests: `tests/integration/test_launcher.sh` covers the full migration, idempotent re-run, destination-wins conflict, and custom-value skip.

**T14. Spike: diagnose actual runtime prompt cause.**
In a live container, capture running version, effective loaded permission rules, and one real prompt with its triggering rule. Candidates: persisted config divergence, agent-specific policies (e.g. plan-mode edit denies). The stale V1 field is *not* the cause — V2's default base policy is allow-all.

#### T14 findings (live container audit, 2026-12-09)

Run inside this pane's live container (`HOME=/app`, i.e. the host `~/.opencode-container`). Throwaway experiment files under `/tmp/opencode/t14/` only.

**(a) Running version.** `opencode --version` → `opencode v2.3.0`.

**(b) Effective config chain** (`opencode debug config`, `opencode debug paths`):

- Global document loaded: `/app/.config/opencode/opencode.json` — the *only* global document (`config` path = `/app/.config/opencode`).
- **Divergence vs repo `config/opencode.json`:** the persisted file has an extra `providers.amd-halo` block (runtime-added provider) and `skills` includes an extra `/opt/skills/fleet-skills` entry; both files still carry `"permission": "allow"`. Confirms the seed-is-missing-files-only problem called out in T5: repo config edits never reach existing installs.
- **Project configs walking up from `/workspace`:** none (no `/workspace/opencode.json`, no `/opencode.json`). `/workspace/.opencode/` exists but contains only `agents/herdr/SKILL.md` — no agent-level permission rules anywhere. Side quirk: that SKILL.md is registered as a *primary agent* named `herdr/SKILL` (with default rules) because it sits under `agents/`.
- **Agent-level effective rules** (`opencode debug agents`): every agent (build/plan/explore/general/compaction/summary/title) carries built-in defaults `read *.env → ask`, `read *.env.* → ask`, `read *.env.example → allow`, `browser → deny`, `skill browser → deny`. The `plan` agent adds `edit * → deny` + `edit /app/.opencode/plan/* → allow` — the plan-mode edit block is a hard **deny** (surfaces as a "Permission denied" error, not an interactive prompt). The `explore` subagent uses deny-all base + explicit allows + `subagent → deny`.

**(c) V2 treatment of the stale V1 `"permission"` field — silently migrated, NOT ignored.** `opencode debug config` shows `"permission": "allow"` normalized to `permissions: [{action:"*", resource:"*", effect:"allow"}]`. No warning in logs or stderr (`--print-logs --log-level warn` is clean). An invalid value (`"permission": "bogus"`) silently coerces to a **deny-all** rule. The migrated rule is placed *ahead of* the built-in ask rules and matching is first-match-wins, so the field actively **suppresses** every built-in ask rule (proved in (d)). [CORRECTED — see T5 migration: matching is **last-match-wins**, not first-match-wins; the suppression mechanism is the appended allow-all *overriding* the earlier built-in asks (last match wins), and ask rules must come **after** the base allow, not ahead of it. The observed suppression itself stands.]

**(d) One real authorization prompt, observed live.** Throwaway `/tmp/opencode/t14/.env` (`SECRET_KEY=dummy-not-a-real-secret`) + minimal task `opencode run --standalone "Read the file ./.env …"` with a config lacking the `permission` key (V2 defaults):

```
! permission requested: read (.env); auto-rejecting
✗ Read .env failed
Error: This non-interactive run cannot ask the user for permission, so the request was rejected. Continue without this action.
```

Triggering rule: built-in `{action: read, resource: *.env, effect: ask}`. **Non-interactive client limitation:** `opencode run` cannot answer an ask — it prints the line above and auto-rejects (the `--auto` flag flips this to auto-approve anything not explicitly denied). A/B/C proof of what the stale field does (standalone runs, `OPENCODE_CONFIG_DIR=/tmp/opencode/t14/cfg`):

- cfg **without** `permission` key → ask fires (transcript above).
- cfg **with** `"permission": "allow"` → `.env` read succeeds silently (built-in ask suppressed).
- cfg with explicit `read *.env → deny` → `Error: Permission denied: read`, but the agent then ran `cat ./.env` via the shell tool and obtained the secret — path rules do not constrain shell execution (consistent with §5).

Methodology caveat: plain `opencode run`/`debug` attach to the running background server, which ignores per-invocation `OPENCODE_CONFIG_DIR` (uses its startup env); `--standalone` honors it.

**(e) Conclusion.** The real cause of authorization prompts in V2 is the built-in per-agent default rules — chiefly `read *.env / *.env.* → ask` — not the stale V1 field; on the contrary, the persisted `"permission": "allow"` is silently migrated into a first-match allow-all rule that suppresses *all* built-in asks, which is why this container prompts for nothing. For -88s: migrate to explicit V2 `permissions`, and decide deliberately whether the `.env` asks should live — a naive allow-all base rule reproduces today's silent-suppression (first-match-wins), so any `ask` rules must be enumerated ahead of the base allow. Also budget for the non-interactive client auto-rejecting asks (breaks `opencode run` on `.env` reads unless `--auto` or explicit allows), and treat path-scoped rules as UX guardrails, not a security boundary (shell bypass confirmed). [CORRECTED — see T5 migration: matching is **last-match-wins**; the "first-match allow-all" characterization is wrong — the migrated allow-all suppresses built-in asks because it is appended and *overrides* the earlier asks (last match wins), so ask rules must be enumerated **after** the base allow, not ahead of it.]

### Phase 1 — Containment & credentials (P1)

**T6. Resource controls.** Add `--pids-limit` (suggested default 512, configurable via launcher config tiers) and `--uts=private` (SECURITY.md already claims it) to the launcher; detect silently-ignored limits (rootless podman warns-and-ignores `--memory`/`--cpus` without cgroup v2 + systemd user session — see launcher ponytail comment) with a runtime check/warning; document that disk quotas on bind mounts are engine/host-dependent (recommend separate filesystem/quota for the state dir).

*Done (2026-12-09, bead `-5y4`).* `--pids-limit` added (default 512; full config-tier support via `PIDS_LIMIT`), `--uts=private` passed on podman only (docker rejects the value — its UTS namespace is private by default), and the launcher now warns up front when rootless podman will silently ignore `--memory`/`--cpus`/`--pids-limit` (host lacks the unified cgroup v2 hierarchy). Disk-quota guidance (separate filesystem / XFS project quota / user quota — the engine cannot quota bind mounts) is in SECURITY.md's DoS section, which now reflects the pids cap; README flags/config tables updated. Tests: default + CLI override + config-tier `PIDS_LIMIT` in `test_launcher.sh`/`test_config.sh`, docker-engine absence of `--uts=private`.

**T7. Egress options.** Document `--network=none` / custom-network usage; consider a launcher flag for host/LAN blocking; keep honest wording that default = unrestricted egress.

*Done (2026-12-09, bead `-g5d`, code half).* The launcher gained `--network` / `NETWORK_MODE` (full config-tier support) passed through to the engine verbatim: default unset = engine default bridge (unchanged behavior, unrestricted egress); `none` warns that providers/npm/MCP/web-search all stop working; `host` warns that network isolation is disabled; custom names pass through silently (filtered-egress networks are engine-side config — `podman network create --internal` + gateway). Host/LAN blocking is achieved via a custom internal network rather than a bespoke flag, keeping the launcher engine-agnostic. README "Network Egress" rewritten around the flag; SECURITY.md namespace + egress entries updated. Tests: default absence, `none`/`host` warnings, custom passthrough (`test_launcher.sh`), `NETWORK_MODE` tier + CLI override (`test_config.sh`).

#### T7 docs status

Docs half done (docs-only run, no container engine available for integration tests): README.md gained a "Network Egress" subsection (default = unrestricted egress on the engine's default bridge; `--host-access` = host alias, not a firewall; existing escape hatches = engine-level network config, launcher modification, or proxy forwarding; `--network=none` trade-offs). docs/SECURITY.md "Namespace Isolation" network claims were corrected surgically to match. The launcher-flag half (`--network=none` / host-LAN blocking flag) is deferred to a host-pane run; the pilot tracks it.

**T8. Credential minimization.** Docs for narrow-scope, per-session keys; optional launcher flag to stage only the secret files needed for a session into a temp dir mounted at `/run/secrets`. Coordinate staging target with the secrets location chosen by T2/T4.

*Done (2026-12-09, bead `-e9b`, code half).* The launcher gained repeatable `--secret NAME` (config/env key `SECRETS_ONLY`, comma-separated; CLI list wins over the tier value). When set, only the named files are copied (mode 600) into a `mktemp -d` staging dir (mode 700, `trap … EXIT` cleanup) that replaces the store as the `/run/secrets:ro` mount source; default behavior (whole store) is unchanged. Path-ish names are rejected, missing names warn, and an empty staging result warns that the session gets no secrets. README "Credential Minimization" rewritten around the flag (the `HOME=<alt>` workaround demoted to full-profile separation); SECURITY.md residual-risk updated. Tests: `test_launcher.sh` (stub-snapshot of the staged dir: subset content/modes, temp-dir cleanup, invalid/missing-name warnings), `test_config.sh` (tier), new `tests/e2e/test_secrets_staging_e2e.sh` replays captured mounts in a real container and probes `/run/secrets` contents from inside for default and `--secret` runs.

#### T8 docs status

Docs half done (docs-only run, no container engine available for integration tests): README.md "Secrets Management" gained a "Credential Minimization" subsection — threat framing (the launcher mounts the whole `~/.opencode-container/secrets/` dir at `/run/secrets` on every launch, `bin/opencode-container:734`, and `bootstrap.py:94-118` exports every whitelisted file into every session's environment, so one compromised session exposes all stored keys), practice guidance limited to mechanisms that exist today (narrow-scope/revocable provider keys, minimal secrets dir with the required 700/600 modes, and the manual `HOME=<alt>` full-state-dir workaround, since the secrets path has no override — it is derived from `$HOME` at `bin/opencode-container:158`), and a plain statement that per-session staging is **not** possible today. The optional launcher staging-flag half is deferred to a host-pane run; the pilot tracks it. Coordination note: the flag's temp-dir staging target must match the post-move secrets store produced by the mount-narrowing decision (`-kxr`, with `-5hv` superseded per the §T1(e) recommendation).

**T9. Workspace recoverability.** Add guidance to SECURITY.md deployment section: disposable working copy or independent backup as a precondition for blanket-approval autonomous mode.

#### T9 status

Added a "Workspace Recoverability Precondition (Blanket-Approval Mode)" subsection at the end of docs/SECURITY.md §3 "Deployment Recommendations" (after "Unsafe Deployments"): blanket approval makes mistakes/prompt-injection silent data loss, path rules are UX guardrails (shell bypass, T14), precondition = disposable working copy or independent recovery (pushed history / host snapshots), and the bind mount makes writes host-destructive. Bead `-6h8` must fold this into the SECURITY.md v1.1 rewrite (T10).

### Phase 2 — Documentation reconciliation (P2)

**T10. Rewrite `docs/SECURITY.md` (v1.1).** Fix every claim in the §1.2 table: actual writable paths, secrets-in-env truth, network reality, actual namespace flags, DoS residual risk, remove the "secrets from /home" contradiction. Add the mount-model description produced by T2–T4. Scope also covers README.md overstatements ("current directory is mounted as the only writable workspace" in the intro and hero SVG caption; "keys mounted read-only") plus a claim audit of `docs/kubernetes.md` and `docs/systemd.md`.

*Done (2026-12-09, bead `-6h8`).* SECURITY.md v1.1: header notes the v1.0 overstatement correction; overview reframed as defense-in-depth (no "production-grade sandbox" / "prevents unauthorized access to secrets" framing); new "Mount Model" section documents the exact post-T4 rw/ro/tmpfs set and what is invisible, plus the `-6st` first-run migration; File-System-Escape and Namespace sections now list only flags the launcher actually passes (`--pid=private`, `--ipc=private`, podman-only `--userns=keep-id`, no `--uts`, no `--network`); Secret File Protection states the env-export truth and a non-zero residual risk; DoS downgraded to partial (no `--pids-limit`, no disk quota → `-5y4`); new "✗ Network Egress" non-protection entry (→ `-g5d`); the "Mounting Secrets from /home" contradiction replaced with guidance against adding mounts beyond the launcher's set; blanket-approval precondition kept and updated to the V2 rules; monitoring/checklist updated to the rw mount set. README: intro and hero SVG (tagline, `<desc>`, alt text; "NO SHELL" → "MINIMAL SHELL") no longer claim "only writable workspace"; the secrets feature bullet states env export. `docs/kubernetes.md` and `docs/systemd.md` audited — no launcher-mount claims to fix (systemd EnvironmentFile path already moved in `-kxr`).

**T11. Retire `docs/SECURITY_AND_IMPROVEMENTS_PLAN.md`.** Mark completed/archived (or delete), pointing to this plan; audit `tests/` coverage for old-plan item 2.3.

#### T11 retirement + 2.3 coverage audit (2026-12-09)

**Retirement:** `docs/SECURITY_AND_IMPROVEMENTS_PLAN.md` was archived in place (not deleted — git history + banner beats deletion). A banner at the top marks it ARCHIVED 2026-12-09, points here as successor, and links this audit. The rest of the file is untouched.

**Coverage audit of old-plan §2.3 "Expand Test Coverage (Edge Cases)".** Checklist enumerated from the old plan (~line 350: config-parsing edge cases, workspace hash collisions, bdui registration failures, secret-name collisions; proposed tests `test_config_empty_value`, `test_config_unicode`, `test_workspace_hash_collision`, `test_bdui_registration_timeout`). Every "covered" citation below was opened and verified.

| Old-2.3 item | Status | Evidence / gap |
|---|---|---|
| Config parsing edge cases (empty values, unicode, duplicate keys) | **partial** | Parser robustness covered: `tests/integration/test_config.sh:91–96` (unknown key warns, comments/blanks skipped, spaces trimmed) plus tier-precedence and missing-`--config`-file error paths (lines 33–79). **Gaps:** empty value (`KEY=`), unicode value (`MEMORY_LIMIT=4g™`), duplicate keys in one file, and the launcher's "ignoring line without '='" warning (`bin/opencode-container` `load_config`) are untested. |
| Workspace hash collision scenarios | **not covered** | Only the *shape* of the hash-suffixed project dir is asserted: `tests/integration/test_launcher.sh:29–31` (`projects/workspace-[0-9a-f]+/…` regex). No two-workspaces-same-hash test exists. Note: a true sha1-12-hex collision is unforgeable, so the realistic test target is the slug scheme itself (basename + hash, `bin/opencode-container:613–615`) and the `cksum` fallback (line 614). |
| bdui registration failures | **covered** | `tests/integration/test_launcher.sh:239–247` "dead server: launcher unaffected, nothing recorded" (unreachable server → graceful continue, same failure class as the proposed timeout test; the launcher bounds calls with `curl -m 1/-m 2`, lines 635/638). Also covered: no-`.beads` skips registration (206–214), `--bdui` skips host registration (228–237), stale-list pruning (249–259), first-launch race re-check (261–284). Gap note: a slow-response (true timeout) stub is not simulated — low value over the dead-server case. |
| Secret collision with many similar filenames | **covered** | `tests/unit/test_secrets.py::test_collisions_fail` (`anthropic-api-key` vs `anthropic.api.key` → `RuntimeError` naming `ANTHROPIC_API_KEY`) and `::test_similar_secret_names_do_not_collide` (`AWS_ACCESS_KEY_ID` vs `AWS_SECRET_ACCESS_KEY` both load). |

**Headline: 2 of 4 items covered, 1 partial, 1 missing.**

Extra edge coverage found beyond the old checklist (not requested, but shows the suite is stronger than the old plan assumed): empty/unicode secret values (`test_secrets.py:73–90`), unreadable secret file (`:60–62`), invalid UTF-8 secret (`:65–70`), herdr failure fallback + tab-rename failure (`test_herdr.py:191–221, 254–272`), vendor-link never clobbers user paths (`test_vendor_commands.py::test_vendor_commands_never_clobbers_user_paths`).

**Recommendations for the gaps** (follow-up bead candidates — not created here; the pilot decides):
1. Extend `tests/integration/test_config.sh` with the four missing parser cases (empty value, unicode value, duplicate key last-wins, missing-`=` warning) — cheap, reuses the existing stub-engine harness.
2. Add a launcher test that two distinct workspace paths sharing a basename get separate `projects/<slug>` dirs, and exercise the `cksum` fallback path (line 614) — a real hash collision cannot be constructed.
3. (Optional, low priority) bdui slow-response stub to exercise the `curl -m` timeout path; the dead-server test already covers the failure class.

*Done (2026-12-09, bead `-598`).* Recommendation 1: `tests/integration/test_config.sh` now covers the empty value (`KEY=` → built-in default), unicode value (verbatim passthrough), duplicate-key last-wins, and the `ignoring line without '='` warning. Recommendation 2: `tests/integration/test_launcher.sh` launches two workspaces sharing the basename `proj` and asserts distinct `projects/proj-<hash>` dirs (on disk and in the mount args), plus a `sha1sum`-stubbed run proving the `cksum` fallback produces the exact expected slug. Recommendation 3 deliberately skipped as low value over the existing dead-server test.

**T12. Bead tracking.** One top-level bead per T1–T11, T13–T15; dependencies where noted. (Done at plan approval; beads `-15y -5hv -82j -kxr -88s -5y4 -jvg -a14 -21o -6h8 -qc2 -6st -apc -a95`.)

**T15. Secrets-permissions guard.** *(P2 hardening, not docs)* Launcher warns (existing warning style) when the secrets dir isn't `700` or secret files are group/world-readable — README already requires these modes but nothing checks them.

*Done (2026-12-09, bead `-a95`).* Before each launch the launcher warns (stderr, existing style) listing any secret file with group/other bits set (`chmod 600` hint included); the store dir itself is already re-chmod'd to 700 by `setup_state_dirs` every launch, with a warning as fallback if that ever fails (e.g. not owner). Covered by `tests/integration/test_launcher.sh` (loose-file warning, dir auto-enforce, silent when tight).

---

## 3. Ordering & effort

| Order | Tasks | Effort | Rationale |
|---|---|---|---|
| 1 | T1 (inventory + path decision) | ~1h | gates everything; picks incremental vs narrow-mounts |
| 2a | incremental: T2 → T3 → T13 | ~2h | closes both persistent-host-modification vectors |
| 2b | narrow: T4 → T13 | 2–4h + tests | structural fix; supersedes T2/T3 |
| 3 | T14 → T5 | spike + ~1h | diagnose prompt cause first; findings inform V2 rules |
| 4 | T6–T9, T15 | ~half day | hardening + honest docs |
| 5 | T10–T12 | ~2h | stop SECURITY.md/README from overstating protection |

## 4. Success criteria

- No agent-writable path resolves to the secrets store or the host-tools dir — on **both** run sites (main launch and `skills` subcommand).
- No session can read or write another project's state through `/app`.
- Launcher warns on loose secrets-file permissions and on silently-ignored resource limits.
- Existing host layouts migrate cleanly, one-time and idempotently; persisted configs receive the V2 permissions update.
- Caches and HOME dotdirs remain writable under the chosen mount model (integration-tested).
- `config/opencode.json` uses V2 `permissions`; effective-policy check shows intended rules; prompt cause identified (T14).
- Launcher enforces a PID limit and `--uts=private`; egress and disk-quota limits documented honestly.
- `docs/SECURITY.md` v1.1 and README match actual launcher behavior; old improvement plan retired.

## 5. Out of scope

- Kernel/engine escape hardening beyond current flags (covered by SECURITY.md assumptions).
- OpenCode-internal permission enforcement quality (path restrictions and command deny patterns are explicitly *not* treated as a security boundary — arbitrary shell execution always runs with the process's real filesystem/network authority).
