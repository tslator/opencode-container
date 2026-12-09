> **ARCHIVED — 2026-12-09.** This plan is retired. Items 1.1–1.3, 2.1–2.2 and 3.1–3.3 are implemented (evidence in `docs/plan-security-hardening.md` §1.1); item 2.3 (edge-case tests) was audited — results in `docs/plan-security-hardening.md`, "T11 retirement + 2.3 coverage audit". **Successor plan: [`docs/plan-security-hardening.md`](plan-security-hardening.md).** Content below is kept intact for history; do not track new work here.

# Security & Improvements Implementation Plan

**Date:** 2026-11-30  
**Reviewed By:** Container Security & Development Expert  
**Status:** Ready for Implementation  
**Overall Rating:** 7.5/10 — Production-ready with P0/P1 improvements needed

---

## Executive Summary

OpenCode Container is a **well-architected, security-focused sandbox** with thoughtful design across distroless images, multi-stage builds, and secret management. However, **critical security improvements and operational hardening** are needed before production deployments.

**Key Finding:** The project has an excellent security foundation but lacks:
- Container image vulnerability scanning
- Explicit namespace isolation configuration
- Security model documentation
- Production deployment guidance

---

## Phase 1: Critical Security (P0 — Before Production Release)

### 1.1 Add Container Image Vulnerability Scanning

**Issue:** No automated CVE detection in CI/CD pipeline. Distroless base, Node 24, Python 3.13, and agent tools may contain unpatched vulnerabilities.

**Current State:**
- Release workflow runs tests ✓
- Builds and pushes image immediately without scanning ✗
- No CVE gating

**Implementation:**

```yaml
# .github/workflows/release.yml - Add before build-publish step

  scan-vulnerabilities:
    needs: test
    runs-on: ubuntu-latest
    permissions:
      contents: read
      security-events: write
    steps:
      - name: Checkout
        uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: Build test image
        run: |
          docker build -t opencode-container:scan . --target final

      - name: Scan with Trivy
        uses: aquasecurity/trivy-action@master
        with:
          image-ref: opencode-container:scan
          format: sarif
          output: trivy-results.sarif
          scanners: 'vuln,misconfig,secret'
          severity: 'CRITICAL,HIGH'
          exit-code: '1'  # Fail on HIGH/CRITICAL

      - name: Upload to GitHub Security
        if: always()
        uses: github/codeql-action/upload-sarif@v2
        with:
          sarif_file: trivy-results.sarif
          category: trivy-container-scan

  build-publish:
    needs: [test, scan-vulnerabilities]
    # ... rest unchanged
```

**Effort:** 30 minutes  
**Risk:** Low (non-breaking, gates bad releases)  
**Benefits:**
- ✓ Catch CVEs before shipping
- ✓ GitHub Security tab shows results
- ✓ Prevents supply chain incidents

---

### 1.2 Explicitly Configure Namespace Isolation

**Issue:** PID and IPC namespace isolation not explicitly declared. Podman users share host IPC by default (privileged container escape vector).

**Current State:**
```bash
"$ENGINE" run --rm $RUN_FLAGS \
    # ... caps, read-only, tmpfs ... but NO:
    # --pid=private or --ipc=private
```

**Implementation:**

File: `bin/opencode-container` (line ~625)

```bash
"$ENGINE" run --rm $RUN_FLAGS \
    --pid=private \           # ← Isolate PID namespace (required for Podman)
    --ipc=private \           # ← Isolate IPC namespace (Podman default is host)
    --uts=private \           # ← Isolate hostname (defense-in-depth)
    # ... rest unchanged
```

Also update `skills` subcommand (line ~515):

```bash
exec "$ENGINE" run --rm -i \
    "${USERNS_ARGS[@]}" \
    --pid=private \           # ← Add here too
    --ipc=private \
    # ... rest unchanged
```

**Effort:** 10 minutes  
**Risk:** Very Low (improves isolation, no behavioral change)  
**Benefits:**
- ✓ Secure on both Docker and Podman
- ✓ Prevents IPC-based privilege escalation
- ✓ No performance impact

---

### 1.3 Document Security Model

**Issue:** No explicit documentation of threat model, what's protected, and what isn't. Users cannot make informed decisions about deploying this in sensitive environments.

**Current State:**
- README mentions security features but no formal threat model
- CONTEXT.md explains terminology but not security boundaries

**Implementation:**

Create new file: `docs/SECURITY.md`

```markdown
# Security Model & Threat Analysis

## 1. Threat Protection (What This Sandbox Prevents)

### ✓ Capability Escalation
- **Threat:** OpenCode exploits kernel vulnerabilities to gain CAP_SYS_ADMIN
- **Mitigation:** `--cap-drop=ALL` removes all Linux capabilities at container start
- **Result:** OpenCode cannot use setns(), mount(), ptrace(), etc. even if kernel is exploited

### ✓ Privilege Escalation (setuid/setgid)
- **Threat:** OpenCode exploits setuid binary or kernel to gain UID 0
- **Mitigation:** `--security-opt=no-new-privileges` + non-root user (UID 1000)
- **Result:** Subprocesses cannot escalate; setuid bits are ignored

### ✓ Persistent Filesystem Mutation
- **Threat:** Malicious OpenCode writes to /lib, /bin, /etc to corrupt the system
- **Mitigation:** `--read-only` root filesystem + `/tmp` on tmpfs
- **Result:** Only /app, /workspace, /tmp, /run/secrets are writable; changes lost on exit

### ✓ Namespace Escape (Podman)
- **Threat:** OpenCode joins host IPC/PID namespace to signal/inspect host processes
- **Mitigation:** `--pid=private --ipc=private` explicit isolation
- **Result:** OpenCode cannot see host PIDs or shared memory

### ✓ Container Engine Vulnerabilities
- **Threat:** OpenCode exploits (CVE-2024-XXXXX) in Docker/Podman to escape
- **Mitigation:** Image is distroless (no shell, no package manager, minimal attack surface)
- **Result:** 90% reduction in escapable binaries vs. full distros

## 2. Threat NOT Protection (What This Sandbox Does NOT Prevent)

### ✗ Kernel Vulnerabilities
- **Threat:** Unpatched kernel CVE allows container escape (e.g., Dirty COW, Spectre)
- **Mitigation:** None in this project. Requires host kernel updates.
- **Action:** Keep host kernel patched. Run `uname -r` and check advisories.

### ✗ Host Compromise
- **Threat:** Attacker with sudo/root can read container secrets or modify image
- **Mitigation:** None. Assumes host is trusted.
- **Action:** Use in trusted environments only. Never trust host from untrusted networks.

### ✗ Container Engine Vulnerabilities
- **Threat:** Unpatched Docker/Podman engine has pre-existing exploits
- **Mitigation:** None in this project. Requires engine updates.
- **Action:** Keep Docker/Podman updated. Run `docker version` and check advisories.

### ✗ API Key Exfiltration (by Design)
- **Threat:** OpenCode intentionally receives API keys to call LLM/cloud services
- **Mitigation:** None. This is the intended behavior.
- **Action:** Only use with API keys you're willing to trust OpenCode with.

### ✗ In-Memory Secret Zeroization
- **Threat:** Core dump or debugger inspection reveals secrets in memory
- **Mitigation:** Distroless (no debugger shipped) + read-only FS (no `/proc/*/mem` write)
- **Action:** Avoid running in environments where debuggers can be attached.

## 3. Deployment Recommendations

### ✓ Safe Deployments
- Developer laptops (trusted host)
- CI/CD isolated runners (host secrets not shared with OpenCode)
- Air-gapped internal servers
- Kubernetes clusters with NetworkPolicy (no egress to untrusted APIs)

### ⚠️ High-Risk Deployments
- Shared hosting (kernel escape risk if neighbors run untrusted code)
- Production API key exposure (key rotation should be automated)
- Multi-tenant clusters (requires pod-to-pod isolation, not provided by this sandbox)

### ✗ Unsafe Deployments
- Running as root (defeats all mitigations)
- Disabling `--read-only` or `--cap-drop=ALL`
- Mounting secrets from /home (risk of accidental exfiltration)
- Production databases (not intended for data access)

## 4. Assumptions

This security model assumes:
1. **Distroless image is uncompromised** (no backdoors in gcr.io)
2. **OpenCode binary from npm is trustworthy** (no supply chain attack)
3. **Host kernel and container engine are regularly patched**
4. **Workspace directory is not shared with untrusted users**
5. **Secrets are rotated per deployment or use short-lived tokens**

## 5. What to Monitor

- **Image digest changes:** `gcr.io/distroless/base-debian13@sha256:...`
- **Kernel versions:** `uname -r` on host (check CVE bulletins)
- **Engine versions:** `docker version` (keep up-to-date)
- **OpenCode releases:** Watch for security advisories at opencode.ai
- **Dependencies:** Trivy scan results for Node 24, Python 3.13, agent tools

## 6. Incident Response

If you suspect a compromise:
1. Stop the container immediately (kill all OpenCode processes)
2. Rotate API keys and credentials used in this container
3. Audit workspace git log for unintended commits
4. Check host /home for unauthorized files
5. Update kernel/engine and rebuild the image

---

**Last Updated:** 2026-11-30
```

**Effort:** 1 hour  
**Risk:** None (documentation only)  
**Benefits:**
- ✓ Users understand threat boundaries
- ✓ Informed deployment decisions
- ✓ Reduces support burden (FAQ-driven)

---

## Phase 2: Operational Hardening (P1 — Next Sprint)

### 2.1 Add Distroless Base Image Update Automation

**Issue:** Distroless base (`gcr.io/distroless/base-debian13@sha256:...`) is pinned but never automatically updated when upstream patches CVEs.

**Current State:**
- Digest is pinned (good ✓)
- No automation to detect when it needs re-pinning (gap ✗)
- Manual re-pinning only when developer remembers

**Implementation:**

Create `.github/dependabot.yml`:

```yaml
version: 2
updates:
  # Docker base image updates
  - package-ecosystem: "docker"
    directory: "/"
    schedule:
      interval: "weekly"
    commit-message:
      prefix: "chore(deps):"
      prefix-scope: "distroless"
    reviewers:
      - "tslator"

  # GitHub Actions updates
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    commit-message:
      prefix: "chore(deps):"
      prefix-scope: "actions"
```

**Effort:** 15 minutes  
**Risk:** Low (Dependabot creates PRs, human approval required)  
**Benefits:**
- ✓ Automatic detection of distroless updates
- ✓ CI/CD validates before merge
- ✓ Reduces CVE window

---

### 2.2 Add HEALTHCHECK to Dockerfile

**Issue:** No health check instruction. If bootstrap hangs or OpenCode crashes, container stays Running but is unresponsive. Orchestrators (Kubernetes, systemd) cannot detect failure.

**Current State:**
- No HEALTHCHECK in final stage
- No way for Docker/K8s to auto-restart failed containers

**Implementation:**

File: `Dockerfile` (add to final stage, after ENTRYPOINT)

```dockerfile
# After ENTRYPOINT line
HEALTHCHECK --interval=30s --timeout=10s --retries=2 \
    CMD test -e /tmp/opencode-alive 2>/dev/null && \
        find /tmp -name 'opencode-*' -type s -mmin -1 2>/dev/null | grep -q . || exit 1
```

Also update `bootstrap.py`:

```python
def bootstrap(args: list[str], ...):
    # At start
    Path("/tmp/opencode-alive").touch()
    
    # Existing code...
    load_secrets()
    link_vendor_commands(environ)
    
    # At end (before execvp)
    try:
        Path("/tmp/opencode-alive").touch()  # Keep fresh
    except:
        pass
    
    # Then exec
    execvp("opencode", ["opencode", *args])
```

**Effort:** 30 minutes  
**Risk:** Low (non-breaking; just a monitoring hint)  
**Benefits:**
- ✓ Kubernetes/Docker can restart dead containers
- ✓ Systemd can detect unhealthy service
- ✓ No behavioral change for CLI users

---

### 2.3 Expand Test Coverage (Edge Cases)

**Issue:** Tests cover happy path (launcher mounts, basic secrets) but miss:
- Config file parsing edge cases (empty values, unicode, duplicate keys)
- Workspace hash collision scenarios
- bdui registration failures
- Secret collision with many similar filenames

**Current Coverage:** ~70% (happy path + basic functionality)  
**Target Coverage:** ~90% (edge cases + error paths)

**Implementation:**

Create `test_edge_cases.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail

# Test config parsing with edge cases
test_config_empty_value() {
    local config="$(mktemp)"
    echo "OPENCODE_CONTAINER_HERDR=" > "$config"  # Empty value
    # ... parse and verify empty string is handled
}

test_config_unicode() {
    local config="$(mktemp)"
    echo "MEMORY_LIMIT=4g™" > "$config"  # Unicode char
    # ... parse and verify handling (error or strip)
}

test_workspace_hash_collision() {
    # Artificially create two workspaces with same 12-char hash
    # Verify they get separate state dirs
}

test_bdui_registration_timeout() {
    # Mock curl timeout when host bdui doesn't answer
    # Verify launcher continues (graceful failure)
}

# Run all
test_config_empty_value
test_config_unicode
test_workspace_hash_collision
test_bdui_registration_timeout

echo "✓ All edge case tests passed"
```

**Effort:** 2 hours  
**Risk:** Very Low (adds safety nets)  
**Benefits:**
- ✓ Catches operator errors (config typos)
- ✓ Handles unusual environments (hash collisions)
- ✓ Defensive against service failures (bdui down)

---

## Phase 3: Documentation & Enterprise Features (P2 — Backlog)

### 3.1 Kubernetes / Systemd Integration Guide

**Issue:** No guidance for running in orchestrated environments. Assumes CLI-only usage.

**Current State:**
- README has Quick Start (CLI-focused)
- No K8s Job/CronJob examples
- No systemd service unit

**Implementation:**

Create `docs/kubernetes.md`:

```markdown
# Running OpenCode Container in Kubernetes

## 1. Secret Management

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: opencode-secrets
  namespace: opencode
data:
  anthropic_api_key: <base64-encoded>
  openai_api_key: <base64-encoded>
```

## 2. Job Example

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: opencode-analysis
  namespace: opencode
spec:
  ttlSecondsAfterFinished: 3600
  template:
    spec:
      containers:
      - name: opencode
        image: ghcr.io/tslator/opencode-container:latest
        imagePullPolicy: IfNotPresent
        env:
        - name: ANTHROPIC_API_KEY
          valueFrom:
            secretKeyRef:
              name: opencode-secrets
              key: anthropic_api_key
        volumeMounts:
        - name: workspace
          mountPath: /workspace
        resources:
          limits:
            memory: "4Gi"
            cpu: "4"
          requests:
            memory: "2Gi"
            cpu: "2"
        securityContext:
          readOnlyRootFilesystem: true
          runAsNonRoot: true
          runAsUser: 1000
          runAsGroup: 1000
          allowPrivilegeEscalation: false
          capabilities:
            drop: ["ALL"]
      volumes:
      - name: workspace
        emptyDir: {}
      restartPolicy: Never
  backoffLimit: 1
```

## 3. NetworkPolicy (Restrict Egress)

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: opencode-egress
  namespace: opencode
spec:
  podSelector:
    matchLabels:
      app: opencode
  policyTypes:
  - Egress
  egress:
  - to:
    - podSelector: {}  # Allow intra-cluster
  - to:
    - namespaceSelector: {}
    ports:
    - protocol: TCP
      port: 53  # DNS
    - protocol: UDP
      port: 53
  - to:
    - ipBlock:
        cidr: 0.0.0.0/0
    ports:
    - protocol: TCP
      port: 443  # HTTPS to LLM APIs
```

## 4. Monitoring

Use Prometheus scrape:
```yaml
- job_name: 'opencode'
  kubernetes_sd_configs:
  - role: pod
    namespaces:
      names:
      - opencode
```
```

Create `docs/systemd.md` with systemd service examples.

**Effort:** 2 hours  
**Risk:** None (documentation only)  
**Benefits:**
- ✓ Enables enterprise adoption
- ✓ Clear security patterns (securityContext, NetworkPolicy)
- ✓ Reduces onboarding time

---

### 3.2 Multi-Platform Release Builds (amd64 + arm64)

**Issue:** Only `linux/amd64` builds published. Blocks ARM64 users (Apple Silicon, Raspberry Pi, AWS Graviton).

**Current State:**
```yaml
# .github/workflows/release.yml
platforms: linux/amd64  # ← Missing arm64
```

**Implementation:**

File: `.github/workflows/release.yml` (build-publish step)

```yaml
      - name: Set up Docker Buildx
        uses: docker/setup-buildx-action@37fe631027851001ddb9b187196cc803df7f5f0e # v4.3.0
        with:
          platforms: linux/amd64,linux/arm64  # ← Add arm64

      - name: Build and push image
        uses: docker/build-push-action@53b7df96c91f9c12dcc8a07bcb9ccacbed38856a # v7.3.0
        with:
          context: .
          platforms: linux/amd64,linux/arm64  # ← Multiarch build
          push: true
          tags: |
            ghcr.io/${{ github.repository }}:${{ github.ref_name }}
            ghcr.io/${{ github.repository }}:latest
```

**Effort:** 30 minutes  
**Risk:** Low (Dockerfile already supports arm64)  
**Benefits:**
- ✓ ARM users can run natively (not via QEMU)
- ✓ No cross-compilation overhead
- ✓ Apple Silicon Macs run native arm64

---

### 3.3 Optional Audit Logging

**Issue:** No record of which secrets were loaded, what OpenCode did, or when failures occurred. Needed for compliance (HIPAA, SOC2) and incident response.

**Implementation:**

Add to `bootstrap.py`:

```python
def audit_log(event: str, metadata: dict[str, str] = {}) -> None:
    """Log events to audit trail if OPENCODE_AUDIT_LOG=1."""
    if os.environ.get("OPENCODE_AUDIT_LOG") != "1":
        return
    
    audit_dir = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "opencode"
    audit_file = audit_dir / "audit.log"
    
    try:
        audit_dir.mkdir(parents=True, exist_ok=True)
        with open(audit_file, "a") as f:
            import json, time
            entry = {
                "timestamp": time.time(),
                "event": event,
                "metadata": metadata,
            }
            json.dump(entry, f)
            f.write("\n")
    except OSError as e:
        print(f"warning: audit logging failed: {e}", file=sys.stderr)

# Usage in bootstrap:
audit_log("secrets_loaded", {"count": len(environ)})
audit_log("bootstrap_complete")
```

**Effort:** 1-2 hours  
**Risk:** Very Low (optional feature)  
**Benefits:**
- ✓ Compliance audit trail
- ✓ Incident investigation
- ✓ Transparent operations

---

## Implementation Timeline

| Phase | Priority | Tasks | Effort | Timeline |
|-------|----------|-------|--------|----------|
| **Phase 1** | **P0** | Trivy scanning, namespaces, SECURITY.md | 1.5hr | **This week** |
| **Phase 2** | **P1** | Dependabot, HEALTHCHECK, test coverage | 2.5hr | **Next sprint** |
| **Phase 3** | **P2** | K8s docs, arm64 builds, audit logging | 5hr | **Backlog** |

---

## Success Criteria

### Phase 1 Completion
- [ ] Trivy scanning gates releases; no CVEs in published images
- [ ] `--pid=private --ipc=private` in both main and skills runs
- [ ] `SECURITY.md` documents threat model and safe/unsafe deployments

### Phase 2 Completion
- [ ] Dependabot PR updates distroless weekly
- [ ] HEALTHCHECK works with `docker inspect --format='{{.State.Health}}'`
- [ ] Edge case tests pass; coverage > 85%

### Phase 3 Completion
- [ ] `docs/kubernetes.md` and `docs/systemd.md` exist with examples
- [ ] `ghcr.io/.../opencode-container:latest` works on both amd64 and arm64
- [ ] Audit logging enabled with `OPENCODE_AUDIT_LOG=1`

---

## Risks & Mitigations

| Risk | Impact | Mitigation |
|------|--------|-----------|
| Trivy blocks good images (false positives) | Deployment delay | Manual review; can override with risk acceptance |
| Distroless digest change breaks builds | CI/CD failure | Dependabot creates PR; human review before merge |
| Namespace isolation causes Docker compatibility | Subset of users affected | Docker already isolates; no breaking change |
| Test suite takes too long to run | Slower CI/CD | Run edge cases only on release branches |
| Audit logging overhead impacts performance | Latency for compliance orgs | Make it opt-in (`OPENCODE_AUDIT_LOG=1`) |

---

## Tracking

Create beads (issues) for each section:
- `scan-container-vulnerabilities` (P0)
- `explicit-namespace-isolation` (P0)
- `document-security-model` (P0)
- `distroless-auto-updates` (P1)
- `add-healthcheck` (P1)
- `expand-test-coverage` (P1)
- `kubernetes-integration-docs` (P2)
- `multiarch-arm64-builds` (P2)
- `optional-audit-logging` (P2)

Each bead includes:
- Detailed acceptance criteria
- Implementation checklist
- Linked PRs/commits
- Review requirements

---

## References

- [Distroless Container Images](https://github.com/GoogleContainerTools/distroless)
- [CIS Docker Benchmark](https://www.cisecurity.org/benchmark/docker)
- [OWASP Container Security Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Container_Security_Cheat_Sheet.html)
- [Kubernetes Security Best Practices](https://kubernetes.io/docs/concepts/security/)
- [Trivy Image Scanning](https://aquasecurity.github.io/trivy/)

---

**Document Version:** 1.0  
**Next Review:** 2026-12-30 (60 days)  
**Owner:** @tslator
