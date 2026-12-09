# Security Model & Threat Analysis

**Last Updated:** 2026-11-30  
**Version:** 1.0

---

## Overview

OpenCode Container is a **production-grade sandbox** that isolates the OpenCode CLI to prevent:
- Escape to host system via kernel exploits
- Lateral movement to other services
- Unauthorized access to secrets or workspace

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

### ✓ File System Escape

**Threat:** OpenCode breaks out of `/workspace` and accesses host system files.

**Mitigation:**
- `--read-only` makes container root filesystem immutable
- Writable paths limited to:
  - `/workspace` (project directory, read-write)
  - `/tmp` (tmpfs, cleared on exit)
  - `/app/.local/{share,state}` (session/cache data, isolated per workspace)
  - `/run/secrets` (read-only, secrets only)

**Result:** ✓ File system escape is prevented (cannot modify system binaries or escape mount points)

**Residual Risk:** Very low; relies on correct mount configuration in launcher.

---

### ✓ Namespace Isolation

**Threat:** OpenCode breaks out of container namespaces and accesses host network/IPC/PID.

**Mitigation:**
- `--pid=private`: PID namespace isolated (cannot see/kill host processes)
- `--ipc=private`: IPC namespace isolated (cannot access host message queues/shared memory)
- `--uts=private`: UTS namespace isolated (hostname is sandboxed)
- Network namespace isolated by the engine (the launcher passes no `--network` flag, so the engine's default bridge applies). Egress to the internet is **unrestricted by default**; host/LAN reachability is engine- and host-firewall-dependent. `--host-access` only adds a host alias (`host.docker.internal` / `host.containers.internal`) — it is not a firewall.
- `--userns-remap`: User namespace remapping (UID 0 in container is UID 1000+ on host)

**Result:** ✓ Processes and IPC are isolated; the network namespace is isolated too, but default egress to the internet is unrestricted (see README "Network Egress")

**Residual Risk:** Low; relies on container engine not having namespace bugs.

---

### ✓ Secret File Protection

**Threat:** OpenCode reads or exfiltrates API keys mounted at `/run/secrets`.

**Mitigation:**
- `/run/secrets` is mounted read-only
- Secrets are injected via Docker secret files (not env vars)
- Bootstrap whitelist enforces only approved secrets can be loaded
- Read-only filesystem prevents `tee` / `cp` exfiltration

**Result:** ✓ Secrets can be read (intentional) but not extracted or corrupted

**Residual Risk:** None; files are explicitly intended for OpenCode to read.

---

### ✓ Denial of Service (Memory/CPU)

**Threat:** OpenCode consumes all host memory or CPU, starving other processes.

**Mitigation:**
- `--memory=LIMIT` enforces memory cap (default 2GB)
- `--cpus=LIMIT` enforces CPU cap (default 1.0, requires cgroup v2 + systemd user session)
- `/tmp` is tmpfs with 512MB size limit

**Result:** ✓ DoS from resource exhaustion is prevented

**Residual Risk:** Very low; cgroup limits are kernel-enforced.

---

## 2. Threat Non-Protection (What This Sandbox Does NOT Prevent)

### ✗ Intentional Secret Exfiltration

**Threat:** OpenCode intentionally receives API keys to call LLM/cloud services.

**Mitigation:** None. This is the intended behavior.

**Action:** Only use API keys and credentials you're willing to trust OpenCode with. Assume any key passed to this container could be exfiltrated or leaked in LLM context windows.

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

**Mounting Secrets from /home**
- Risk of accidental exfiltration or workspace pollution
- Use `/run/secrets` (tmpfs, ephemeral)

**Production Databases**
- OpenCode is not intended for direct database access
- Risk: credentials compromise, data exfiltration
- Use API layers instead

**Container Restart Loops**
- If the container crashes repeatedly, do not auto-restart without investigation
- Could hide privilege escalation attempts

---

### ⚠️ Workspace Recoverability Precondition (Blanket-Approval Mode)

The shipped config uses blanket tool approval (`"permission": "allow"`, migrated to an allow-all permissions base), so the agent modifies or deletes workspace files **without prompting**. A model mistake or a prompt-injection attack then becomes silent data loss. Path-scoped permission rules are UX guardrails, not a security boundary — the shell tool bypasses them (confirmed in `docs/plan-security-hardening.md` T14 findings).

Note also that the agent's writes land on **real host paths**: `/workspace` is a bind mount of your project directory, so destructive actions are host-destructive, not sandbox-confined.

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
  Should only see changes in `/workspace` and `/tmp`.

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
- [ ] Verify namespace flags: `grep "\-\-pid=private \-\-ipc=private" bin/opencode-container`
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
| **Distroless** | Minimal container image with only runtime (no shell, package manager, or build tools) |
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

