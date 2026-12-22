# Security Model & Threat Analysis

**Last Updated:** 2026-12-09  
**Version:** 1.1

Version 1.1 corrects the v1.0 document, which described an *intended* model that
the launcher did not fully implement (overstated writable-path, secrets, network,
namespace, and DoS claims). Every statement below reflects the launcher and
bootstrap as they exist today; the mount model matches the narrow-mount redesign
(beads `-kxr`/`-6st`, plan `docs/plan-security-hardening.md` T4/T13).

---

## Overview

OpenCode Container is **defense-in-depth for a compromised agent session**: it
limits what a malicious or prompt-injected OpenCode session, MCP server, or
skill can reach and modify outside its own task. It reduces blast radius; it
does **not** prevent a session from reading or leaking exactly what it was
given — your workspace, your API keys, and your mounted config.

The sandbox aims to prevent:

- Escape to the host via capability abuse or privilege escalation
- Modification of host state outside an explicit, narrow mount set
- Access to the key store or other workspaces' state through mounted paths

It does **not** prevent a session from exfiltrating its own mounted data over
the (unrestricted by default) network — see §2.

This document explains **what is protected, what is not, and how to deploy safely**.

---

## 1. Threat Protection (What This Sandbox Prevents)

### ✓ Capability Escalation

**Threat:** OpenCode exploits kernel vulnerabilities to gain `CAP_SYS_ADMIN` and escape the sandbox.

**Mitigation:** `--cap-drop=ALL` removes all Linux capabilities at container start. Even if the kernel is exploited, OpenCode cannot use:
- `setns()` (break namespace isolation)
- `mount()` (mount filesystems)
- `ptrace()` (debug other processes)
- Netlink sockets (configure networking)

**Result:** ✓ Escapes requiring capabilities are prevented

**Residual Risk:** Kernel exploits in privileged syscalls (setuid(), getuid(), etc.) may still work but are limited in scope.

---

### ✓ Privilege Escalation (Setuid/Setgid)

**Threat:** OpenCode exploits setuid binary or kernel to gain `UID 0` (root).

**Mitigation:**
- `--security-opt=no-new-privileges` prevents setuid bits from taking effect
- Container runs as non-root user (UID 1000)
- Distroless image has no setuid binaries

**Result:** ✓ Setuid-based escalation is blocked

**Residual Risk:** Kernel exploits in uid-switching syscalls could theoretically escalate.

---

### ✓ Mount Model (What a Session Can Actually See)

The launcher mounts **only explicit narrow paths** — the host state directory
is never mounted as a whole, so everything not listed here is invisible to the
session:

| Container path | Host source | Mode | Content |
|---|---|---|---|
| `/workspace` | current directory | rw | your project |
| `/app/.config` (+ nested `/app/.config/opencode`) | `~/.opencode-container/.config`, `~/.opencode-container/config` | rw | persistent tool config, OpenCode config |
| `/app/.opencode` | `~/.opencode-container/.opencode` | rw | installed global skills (plan subdir isolated per workspace, next row) |
| `/app/.dolt` | `~/.opencode-container/.dolt` | rw | bd/dolt config |
| `/app/.local/share`, `/app/.local/state` | `~/.opencode-container/projects/<ws>/share|state` | rw | **this workspace's** sessions and TUI state only |
| `/app/.opencode/plan` | `~/.opencode-container/projects/<ws>/plans` | rw | this workspace's plan-mode files only |
| `/tmp`, `/app/.cache`, `/app/.npm`, `/app/.bun`, `/app/.java`, `/app/.beads` | tmpfs | rw, size-capped | rebuildable caches, discarded at exit |
| `/run/secrets` | `~/.opencode-container-secrets` | **ro** | API keys (single mount, see below) |
| everything else | image rootfs | **read-only** (`--read-only`) | binaries, libraries |

Not reachable from any session: the key store except via the single `:ro`
mount, other workspaces' `projects/` state, launcher-owned files
(`launcher.conf`, `profiles/`, bdui state), and the dev-override bin dir
(`~/.opencode-container-dev/bin`, mounted `:ro` at `/opt/host-tools` only when
present). The same narrow set applies to the `skills` subcommand run site.

Installs created before this model are migrated automatically on first launch
(or `init`): `~/.opencode-container/secrets/` and `~/.opencode-container/bin/`
move to the new external locations, and a V1 persisted config is upgraded to
V2 `permissions` rules (original kept as `.bak`).

**Result:** ✓ No agent-writable host path leads to secrets, host-executable
binaries, or other projects' state.

**Residual Risk:** The listed rw mounts *are* host paths — a destructive
session can corrupt your config, your own workspace's session history, and
your project (see "Workspace Recoverability Precondition" in §3).

---

### ✓ File System Escape

**Threat:** OpenCode breaks out of `/workspace` and accesses host system files.

**Mitigation:**
- `--read-only` makes the container root filesystem immutable
- Writable paths are exactly the rw/tmpfs rows in the Mount Model table above
- Bind-mounted paths are individually chosen; the parent state dir is not mounted

**Result:** ✓ Escape beyond the explicit mount set is prevented (cannot modify system binaries or reach unmounted host paths)

**Residual Risk:** Very low; relies on correct mount configuration in the launcher (covered by `tests/e2e/test_mounts_e2e.sh`, which probes the boundaries from inside a real container).

---

### ✓ Namespace Isolation

**Threat:** OpenCode breaks out of container namespaces and accesses host network/IPC/PID.

**Mitigation (actual launcher flags):**
- `--pid=private`: PID namespace isolated (cannot see/kill host processes)
- `--ipc=private`: IPC namespace isolated (cannot access host message queues/shared memory)
- `--userns=keep-id` **on podman only** (rootless): the container UID maps to your host UID; on docker, user remapping depends on the daemon's configuration (rootless docker or `--userns-remap`), not on the launcher
- `--uts=private` **on podman only** (docker isolates the UTS namespace by default and only accepts `--uts=host` to opt out): the container hostname is sandboxed
- Network namespace isolated by the engine (the launcher passes no `--network` flag by default, so the engine's default bridge applies; `--network`/`NETWORK_MODE` passes a value through when set — `none` for no egress, a custom network name for filtered egress, `host` which disables network isolation and warns). Egress to the internet is **unrestricted by default**; host/LAN reachability is engine- and host-firewall-dependent. `--host-access` only adds a host alias (`host.docker.internal` / `host.containers.internal`) — it is not a firewall.

**Result:** ✓ Processes and IPC are isolated; the network namespace is isolated too, but default egress to the internet is unrestricted (see README "Network Egress")

**Residual Risk:** Low; relies on container engine not having namespace bugs.

---

### ✓ Secret File Protection

**Threat:** OpenCode reads or exfiltrates API keys mounted at `/run/secrets`.

**Mitigation:**
- The key store (`~/.opencode-container-secrets/`) lives **outside** every mounted tree; `/run/secrets` is its single, read-only mount — no writable alternate path exists inside the container
- The bootstrap loads only whitelisted filenames (`SUPPORTED_SECRET_NAMES`)
- **Git bridge:** the image bakes a system `/etc/gitconfig` whose credential helper (`/usr/local/bin/git-credential-opencode`) serves `/run/secrets/github_token` to git for `github.com` (or `GITHUB_CREDENTIAL_HOST` for GHE) only, and `github_token` is whitelisted for env export (`GITHUB_TOKEN`). This adds no new exposure beyond the caveat below — anything that can run git can already read the staged file (same UID) — but it does mean a staged GitHub PAT is usable for pushes without any extra wiring by the session
- **Honest caveat:** the bootstrap then exports those files into the session's **environment** (`os.environ`), so every process in the container — including MCP servers and subprocesses — can read every mounted key, and the read-only filesystem does not stop an env var from being sent over the network

**Result:** ✓ Keys cannot be modified or replaced from inside the session, and no broader host path exposes them

**Residual Risk:** **Not none.** Any stored key is readable by a compromised session and exfiltrable via the unrestricted default network. Mitigate with narrow-scope, individually revocable provider keys, a minimal store (see README "Credential Minimization"), and per-session staging (`--secret` / `SECRETS_ONLY`), which mounts only the named keys from a throwaway temp dir instead of the whole store.

---

### ⚠️ Denial of Service (Memory/CPU/PIDs) — Partial

**Threat:** OpenCode consumes all host memory or CPU, forks unboundedly, or fills the host disk.

**Mitigation:**
- `--memory=LIMIT` enforces a memory cap (launcher default **4g**)
- `--cpus=LIMIT` enforces a CPU cap (launcher default **4**; requires cgroup v2 + systemd user session, else rootless podman warns and ignores them — the launcher detects and warns)
- `--pids-limit=LIMIT` caps the process count (launcher default **2048**), bounding fork bombs
- tmpfs mounts (`/tmp` 512m, `/app/.cache` 2g, etc.) are size-capped

**Result:** ⚠️ Memory, CPU, and process-count exhaustion is bounded; **disk exhaustion is not**: there is no quota on the rw bind mounts — writes to `/workspace` or `/app/.local/*` consume host disk without limit.

**Residual Risk:** Moderate on shared or disk-constrained hosts. To bound disk use, host-side options: put `~/.opencode-container` (and the workspace) on a separate filesystem with a quota, use an XFS project quota, or rely on the user's disk group quota. The engine itself does not quota bind mounts.

---

## 2. Threat Non-Protection (What This Sandbox Does NOT Prevent)

### ✗ Intentional Secret Exfiltration

**Threat:** OpenCode intentionally receives API keys to call LLM/cloud services.

**Mitigation:** None. This is the intended behavior.

**Action:** Only use API keys and credentials you're willing to trust OpenCode with. Assume any key passed to this container could be exfiltrated or leaked in LLM context windows.

---

### ✗ Network Egress

**Threat:** A compromised session or malicious MCP server sends mounted data (workspace files, env-var keys) to any internet endpoint.

**Mitigation:** None by default — the launcher sets no `--network` flag and no egress filter unless you pass `--network` (config key `NETWORK_MODE`). `--host-access` *widens* reachability (adds the host alias); it is not a control.

**Action:** Enforce egress at the host/firewall level, or use the launcher's `--network` passthrough: `--network none` for no egress at all (breaks provider access — offline workflows only), or join an engine network with an egress policy (`podman network create --internal` plus a filtering gateway, Kubernetes NetworkPolicy, nftables rules for the container's interface).

---

### ✗ Workspace Exfiltration

**Threat:** OpenCode reads/exfiltrates source code or workspace files.

**Mitigation:** None. OpenCode requires read-write access to `/workspace` to function.

**Action:** Only mount projects you're willing to share with OpenCode. Consider:
- Excluding `.env` or `secrets.json` from workspace
- Mounting read-only where possible
- Using separate API key files outside the project root

---

### ✗ In-Memory Secret Zeroization

**Threat:** Core dump or debugger inspection reveals secrets in memory.

**Mitigation:**
- Distroless image (no GDB, lldb, strace shipped)
- Read-only filesystem prevents writing to `/proc/<pid>/mem`

**Action:** Avoid running OpenCode in environments where:
- Host has unrestricted `ptrace()` access
- Debuggers can be attached to container processes
- Core dumps are captured to disk

---

### ✗ Supply Chain (npm, Docker Hub)

**Threat:** `npm install opencode` or container registry contains backdoors.

**Mitigation:** None by this project; relies on upstream security.

**Action:** Verify package signatures/checksums when deploying to production.

---

### ⚠️ Container Support: `--containers socket` (opt-in, root-equivalent)

**Threat:** For projects that need containers themselves, the launcher can
mount the host engine's socket into the session (`OPENCODE_CONTAINER_CONTAINERS=socket`).
Full control of the host Docker/Podman daemon is root-equivalent: a session
can launch a privileged container mounting `/` and read/write anything on the
host. Every hardening layer above (dropped caps, read-only rootfs, no-new-privs)
still applies to the session itself, but the socket bypasses all of it — the
escape runs on the daemon, not in the session.

**Mitigation:** None automatic — this is an explicit, per-project opt-in via
`$PWD/opencode-container.conf` (or CLI flag), never on by default; the
launcher prints a warning on every such launch. The socket mount is never
SELinux-relabelled (`:Z` would break the host daemon); on Enforcing hosts the
mount may additionally need `--security-opt label=disable`, which further
weakens the session's own labeling — the launcher warns.

**Action:** Enable only for workspaces you trust to handle host-root
consequences, ideally combined with `NETWORK_MODE=none` (no egress; the unix
socket still works). Isolated alternatives that avoid host socket exposure
(`remote` tcp+TLS daemons, nested podman, dind sidecar, sysbox) are planned
or parked — see `docs/plan-container-socket-mode.md`.

---

## 3. Deployment Recommendations

### ✓ Safe Deployments

**Developer Laptops (Recommended)**
- Trusted host, known users, no other workloads
- Acceptable risk: kernel/engine bugs, host intrusion
- Mitigations: Keep host patched, use strong passwords

**CI/CD Isolated Runners**
- Dedicated hardware, no other jobs running concurrently
- Acceptable risk: host intrusion (but secrets are ephemeral)
- Mitigations: Rotate API keys after each run, audit logs

**Air-Gapped Internal Servers**
- No internet access, no untrusted users
- Acceptable risk: very low if host is properly secured
- Mitigations: Keep OS/engine patched, monitor file access

**Kubernetes with NetworkPolicy**
- Pod-level isolation + network policies
- Acceptable risk: kernel escape, but limited by network rules
- Mitigations: Enable pod security policies, audit logs, RBAC

---

### ⚠️ High-Risk Deployments

**Shared Hosting (Multiple Users)**
- Other tenants run untrusted code
- Risk: kernel escape from neighboring container
- Mitigations: Isolate hardware, monitor kernel CVEs, limit container count

**Production API Keys**
- Keys are needed for LLM/cloud access
- Risk: key compromise leads to service abuse or data exposure
- Mitigations: Rotate keys frequently, use short-lived tokens, monitor usage, audit logs

**Multi-Tenant Kubernetes**
- Other pods may run untrusted code
- Risk: kernel escape → lateral movement
- Mitigations: Enable network policies, pod security policies, node isolation

---

### ✗ Unsafe Deployments

**Running as Root**
- Defeats `--security-opt=no-new-privileges` and UID isolation
- **Never do this**

**Disabling Security Flags**
- Removing `--read-only`, `--cap-drop=ALL`, or `--security-opt`
- **Never do this**; it defeats all sandbox protections

**Mounting Additional Host Paths Beyond the Launcher's Set**
- The launcher's own key-store mount (`~/.opencode-container-secrets` → `/run/secrets:ro`) is deliberate and narrow; adding *broader* host mounts (whole home dir, `~/.ssh`, other projects) re-creates the exposure the narrow-mount model removed
- If you script your own `docker`/`podman run`, replicate only the mount set in the Mount Model table (README "Manual Container Run" has a working example)

**Production Databases**
- OpenCode is not intended for direct database access
- Risk: credentials compromise, data exfiltration
- Use API layers instead

**Container Restart Loops**
- If the container crashes repeatedly, do not auto-restart without investigation
- Could hide privilege escalation attempts

---

### ⚠️ Workspace Recoverability Precondition (Blanket-Approval Mode)

The shipped config uses an allow-all permissions base (V2 `permissions` rules:
allow-all first, with `ask` overrides for `.env` reads and MCP tool calls and
`deny` for the browser tool), so for ordinary files the agent modifies or
deletes workspace content **without prompting**. A model mistake or a
prompt-injection attack then becomes silent data loss. Path-scoped permission
rules are UX guardrails, not a security boundary — the shell tool bypasses them
(confirmed in `docs/plan-security-hardening.md` T14 findings).

Note also that the agent's writes land on **real host paths**: `/workspace` is
a bind mount of your project directory, so destructive actions are
host-destructive, not sandbox-confined.

**Precondition:** run blanket-approval mode only against

- **(a)** a disposable working copy the agent may trash (a `git clone` or worktree), or
- **(b)** a workspace with independent recovery: committed **and pushed** git history, or host snapshots/backups of the workspace.

Local-only git history does **not** protect uncommitted work or un-pushed commits from deletion.

---

## 4. Assumptions

This security model assumes:

1. **Distroless image is uncompromised**
   - No backdoors in `gcr.io/distroless/base-debian13`
   - Mitigated by: pinned digest, Trivy scans

2. **OpenCode binary from npm is trustworthy**
   - No supply chain attack on npm package
   - Mitigated by: package signature verification (future)

3. **Host kernel and container engine are regularly patched**
   - Critical for escape prevention
   - Mitigated by: automated security updates, monitoring

4. **Workspace directory is not shared with untrusted users**
   - Assumption: only trusted users mount workspace
   - Mitigated by: file permissions, SELinux labels (optional)

5. **Secrets are rotated per deployment or use short-lived tokens**
   - Assumption: tokens expire, keys are not reused indefinitely
   - Mitigated by: automated rotation, audit logs

---

## 5. What to Monitor

### Image & Build Security

- **Base image digest changes**
  ```bash
  grep "FROM gcr.io/distroless" Dockerfile | grep sha256
  ```
  Trivy scans flag known CVEs in base image layers.

- **SHA256 pinning on tool downloads**
  ```bash
  grep "echo.*sha256sum" Dockerfile
  ```
  Verify checksums match official releases (GitHub, HashiCorp, etc.).

---

### Host & Runtime Security

- **Kernel versions** (check CVE databases)
  ```bash
  uname -r
  ```
  Subscribe to linux-distro security advisories.

- **Container engine versions**
  ```bash
  docker version
  ```
  Keep Docker/Podman up-to-date; check Docker Security Advisories.

- **OpenCode releases**
  - Subscribe to opencode.ai security advisories
  - Pin specific OpenCode versions in `--version` flag

---

### Runtime Monitoring

- **Resource usage**
  ```bash
  docker stats opencode-container
  ```
  Ensure memory/CPU limits are not constantly exceeded.

- **Network traffic**
  ```bash
  docker logs <container> | grep curl/wget
  ```
  Unexpected external calls may indicate compromise.

- **File modifications**
  ```bash
  docker diff <container> | grep CHANGED
  ```
  Should only show changes in the rw mount set: `/workspace`,
  `/app/.config`, `/app/.opencode`, `/app/.dolt`, `/app/.local/{share,state}`,
  `/app/.opencode/plan`, and the tmpfs caches (`/tmp`, `/app/.cache`, …).
  Anything else indicates a mount-model regression.

---

### Dependency Scanning

- **Trivy scan results**
  - Check `.github/workflows/release.yml` for SARIF uploads
  - Review GitHub Security tab for vulnerabilities
  - Critical/High CVEs block releases

- **npm vulnerability audit**
  ```bash
  npm audit
  ```
  Run on installed OpenCode version.

---

## 6. Incident Response

**If you suspect a compromise:**

1. **Stop the container immediately**
   ```bash
   docker stop <container> || docker kill <container>
   ```
   Prevents further execution or data exfiltration.

2. **Rotate API keys and credentials**
   - Revoke all API keys used in this container
   - Issue new tokens with minimal lifetime
   - Monitor old tokens for abuse

3. **Audit workspace for unauthorized changes**
   ```bash
   git log -1 --format="%H %ai %an %s" <workspace>
   git diff HEAD~5..HEAD <workspace>
   ```
   Check for commits or files you didn't create.

4. **Check host for unauthorized files**
   ```bash
   find $HOME -newermt "5 minutes ago" -type f
   find /tmp -newermt "5 minutes ago" -type f
   ```
   Look for exfiltrated data or malware.

5. **Update kernel and container engine**
   - Install latest security patches
   - Reboot host if kernel update applied
   - Rebuild container image to get patched base layers

6. **Review logs and audit trail**
   - Container logs: `docker logs <container>`
   - System logs: `journalctl -xe`
   - Kubernetes audit: `kubectl logs -f pod/<name>`

7. **Notify your team**
   - If this was a production environment
   - Provide timeline of potential exposure
   - Distribute new API keys

---

## 7. Security Checklist for Deployment

Before deploying to production:

- [ ] Read this entire document and understand assumptions
- [ ] Run Trivy scan: `docker run --rm -v /var/run/docker.sock:/var/run/docker.sock aquasec/trivy image opencode-container:latest`
- [ ] Verify the launcher's security flags: `grep -E '\-\-(read-only|cap-drop|security-opt|pid|ipc)' bin/opencode-container`
- [ ] Verify no broad state-dir mount: `grep -F '$ocd_dir:/app' bin/opencode-container` must print nothing
- [ ] Rotate all API keys and issue new tokens for this deployment
- [ ] Set memory/CPU limits appropriate for your infrastructure
- [ ] Enable audit logging if required by compliance
- [ ] Test incident response plan (how to rotate keys, audit logs, etc.)
- [ ] Document API key rotation schedule (e.g., weekly)
- [ ] Set up alerts for unexpected container restarts
- [ ] Review and approve with security team (if required)

---

## 8. Glossary

| Term | Definition |
|------|-----------|
| **CAP_SYS_ADMIN** | Linux capability allowing administrative operations (mount, namespace manipulation) |
| **Distroless** | Minimal container image with only runtime (no package manager or build tools; a minimal POSIX shell is included because OpenCode's shell tool requires one) |
| **Namespace** | Kernel abstraction isolating resources (PID, IPC, network, filesystem, UTS, user) |
| **Cgroup** | Kernel mechanism for resource limiting (memory, CPU, I/O) |
| **SARIF** | Standard format for security tool results (GitHub integrates via SARIF) |
| **Setuid** | Unix permission bit allowing a file to execute as its owner (risk of escalation) |
| **SELinux** | MAC (Mandatory Access Control) system enforced by kernel; optional hardening |
| **AppArmor** | Alternative MAC system (lighter-weight than SELinux) |
| **Trivy** | Container and dependency vulnerability scanner (part of release workflow) |

---

## 9. References

- [CIS Docker Benchmark](https://www.cisecurity.org/benchmark/docker)
- [OWASP Container Security Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Container_Security_Cheat_Sheet.html)
- [Kubernetes Security Best Practices](https://kubernetes.io/docs/concepts/security/)
- [Linux Capabilities Man Page](https://man7.org/linux/man-pages/man7/capabilities.7.html)
- [Docker Security](https://docs.docker.com/engine/security/)
- [Podman Security](https://docs.podman.io/en/latest/markdown/podman.1.html)

---

**Questions?** File an issue at https://github.com/tslator/opencode-container/issues
