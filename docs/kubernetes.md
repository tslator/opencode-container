# Kubernetes Integration Guide

**Version:** 1.0  
**Last Updated:** 2026-11-30

---

## Overview

This guide explains how to run OpenCode Container in Kubernetes clusters. OpenCode Container provides automated LLM-based code analysis and generation, and Kubernetes provides reliable orchestration, scaling, and secret management.

**Common Use Cases:**
- Scheduled code reviews via CronJob
- Continuous integration & code generation
- Batch processing with job parallelization
- Multi-tenant environments with strict isolation

---

## 1. Secret Management

### Kubernetes Secrets

Store API keys and credentials in Kubernetes Secrets, not in environment variables or ConfigMaps:

```yaml
---
apiVersion: v1
kind: Secret
metadata:
  name: opencode-secrets
  namespace: default
type: Opaque
stringData:
  ANTHROPIC_API_KEY: "sk-ant-..."
  OPENAI_API_KEY: "sk-..."  # optional
  AWS_ACCESS_KEY_ID: "AKIA..."
  AWS_SECRET_ACCESS_KEY: "..."
```

**Best Practices:**
- Use separate namespaces per tenant (default, dev, prod, staging)
- Rotate secrets quarterly or on key compromise
- Use short-lived tokens (STS AssumeRole for AWS) when possible
- Encrypt secrets at rest via etcd encryption
- Audit secret access with RBAC

### Secret Injection via tmpfs

Mount Kubernetes Secrets as tmpfs (read-only) inside the container:

```yaml
volumes:
  - name: api-secrets
    secret:
      secretName: opencode-secrets
      defaultMode: 0400  # read-only, owner only

volumeMounts:
  - name: api-secrets
    mountPath: /run/secrets
    readOnly: true
```

The container's bootstrap.py automatically loads secrets from `/run/secrets` with a whitelist:
- `ANTHROPIC_API_KEY`
- `OPENAI_API_KEY`
- `GOOGLE_APPLICATION_CREDENTIALS`
- `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`
- `CONTEXT7_API_KEY`

---

## 2. Job Example: One-Time Code Analysis

Run OpenCode once to analyze a repository:

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: opencode-analyze-repo
  namespace: default
spec:
  backoffLimit: 2  # Retry up to 2 times
  template:
    spec:
      serviceAccountName: opencode-reader  # see RBAC section
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        fsGroup: 1000
        seccompProfile:
          type: RuntimeDefault
      containers:
      - name: opencode
        image: ghcr.io/tslator/opencode-container:latest
        imagePullPolicy: IfNotPresent
        args:
          - "--file"
          - "/workspace/src/main.py"
          - "--prompt"
          - "Find and fix security vulnerabilities in this Python code."
        resources:
          requests:
            memory: "1Gi"
            cpu: "500m"
          limits:
            memory: "2Gi"
            cpu: "1000m"
        securityContext:
          allowPrivilegeEscalation: false
          capabilities:
            drop:
              - ALL
          readOnlyRootFilesystem: true
        volumeMounts:
          - name: workspace
            mountPath: /workspace
            readOnly: false  # write required for analysis
          - name: api-secrets
            mountPath: /run/secrets
            readOnly: true
          - name: tmp
            mountPath: /tmp
        env:
          - name: WORKSPACE
            value: /workspace
          - name: ANTHROPIC_MODEL
            value: "claude-opus"
      volumes:
        - name: workspace
          emptyDir: {}  # Temporary analysis directory
        - name: api-secrets
          secret:
            secretName: opencode-secrets
            defaultMode: 0400
        - name: tmp
          emptyDir:
            sizeLimit: 512Mi  # Match Dockerfile tmpfs
      restartPolicy: Never
```

**Configuration Explained:**
- `backoffLimit: 2` — Retry on transient failures (pod crash, timeout)
- `runAsUser: 1000` — Non-root execution (default distroless user)
- `fsGroup: 1000` — Grants GID 1000 for volume access
- `readOnlyRootFilesystem: true` — Prevents rootkit installation
- `allowPrivilegeEscalation: false` — Blocks setuid/setgid
- `drop: ALL` — Remove all Linux capabilities
- Memory requests: 1Gi; limits: 2Gi (adjust per workload)

---

## 3. CronJob: Scheduled Analysis

Run code analysis on a schedule (e.g., nightly builds):

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: opencode-nightly-review
  namespace: default
spec:
  schedule: "0 2 * * *"  # 2 AM UTC daily
  timeZone: "UTC"
  concurrencyPolicy: Forbid  # Only one job at a time
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 1
  jobTemplate:
    spec:
      backoffLimit: 2
      template:
        spec:
          serviceAccountName: opencode-reader
          securityContext:
            runAsNonRoot: true
            runAsUser: 1000
            fsGroup: 1000
            seccompProfile:
              type: RuntimeDefault
          containers:
          - name: opencode
            image: ghcr.io/tslator/opencode-container:latest
            imagePullPolicy: IfNotPresent
            args:
              - "--file"
              - "/workspace/repository.zip"
              - "--prompt"
              - "Review for: 1) Security flaws, 2) Performance issues, 3) Code quality. Prioritize fixes."
            resources:
              requests:
                memory: "1.5Gi"
                cpu: "750m"
              limits:
                memory: "2.5Gi"
                cpu: "1500m"
            securityContext:
              allowPrivilegeEscalation: false
              capabilities:
                drop:
                  - ALL
              readOnlyRootFilesystem: true
            volumeMounts:
              - name: workspace
                mountPath: /workspace
              - name: api-secrets
                mountPath: /run/secrets
                readOnly: true
              - name: tmp
                mountPath: /tmp
            livenessProbe:
              exec:
                command:
                  - test
                  - -f
                  - /tmp/opencode-alive
              initialDelaySeconds: 30
              periodSeconds: 10
              failureThreshold: 2
          volumes:
            - name: workspace
              emptyDir: {}
            - name: api-secrets
              secret:
                secretName: opencode-secrets
                defaultMode: 0400
            - name: tmp
              emptyDir:
                sizeLimit: 512Mi
          restartPolicy: Never
```

**Key Features:**
- `schedule: "0 2 * * *"` — Cron expression for 2 AM UTC
- `concurrencyPolicy: Forbid` — Prevent overlapping jobs
- `livenessProbe` — Checks HEALTHCHECK marker; restarts if hung

---

## 4. NetworkPolicy: Egress Control

Restrict OpenCode's network access to only necessary APIs:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: opencode-egress-policy
  namespace: default
spec:
  podSelector:
    matchLabels:
      app: opencode
  policyTypes:
    - Egress
  egress:
    # Allow DNS queries (required for API resolution)
    - to:
        - namespaceSelector:
            matchLabels:
              name: kube-system
      ports:
        - protocol: UDP
          port: 53
    
    # Allow Anthropic API (api.anthropic.com)
    - to:
        - podSelector: {}  # Allow external traffic
      ports:
        - protocol: TCP
          port: 443
    
    # Allow OpenAI API (api.openai.com)
    - to:
        - podSelector: {}
      ports:
        - protocol: TCP
          port: 443
    
    # Allow AWS API calls (sts.amazonaws.com, etc.)
    - to:
        - podSelector: {}
      ports:
        - protocol: TCP
          port: 443
    
    # Deny all other egress
```

**Security Model:**
- Pods can only reach external APIs (port 443/TCP)
- No pod-to-pod communication
- DNS resolution allowed (UDP 53)
- All other traffic denied

**Apply labels to Job pods:**

```yaml
metadata:
  labels:
    app: opencode
```

---

## 5. Resource Requests & Limits

Configure memory and CPU appropriately:

| Scenario | Memory Request | Memory Limit | CPU Request | CPU Limit |
|----------|---|---|---|---|
| Single file analysis | 1Gi | 2Gi | 500m | 1000m |
| Repository review | 1.5Gi | 2.5Gi | 750m | 1500m |
| Large codebase | 2Gi | 4Gi | 1000m | 2000m |
| Batch processing | 1Gi | 2Gi | 500m | 1000m |

**Guidelines:**
- Requests are reserved; limits are caps
- OOMKilled pods indicate request was too low
- Throttled CPU indicates limit is too low
- Monitor with `kubectl top pod` and adjust

---

## 6. Monitoring & Observability

### Liveness Probe (Container Health)

The HEALTHCHECK ensures Kubernetes detects hung containers:

```yaml
livenessProbe:
  exec:
    command:
      - test
      - -f
      - /tmp/opencode-alive
  initialDelaySeconds: 30  # Give bootstrap 30s to start
  periodSeconds: 10        # Check every 10s
  failureThreshold: 2      # Fail after 2 consecutive failures
  timeoutSeconds: 5        # Command timeout
```

### Readiness Probe (Traffic Admission)

For long-running containers (not typical for Jobs):

```yaml
readinessProbe:
  exec:
    command:
      - test
      - -f
      - /tmp/opencode-alive
  initialDelaySeconds: 10
  periodSeconds: 5
```

### Logs

Access OpenCode output:

```bash
# View logs from a completed Job
kubectl logs job/opencode-analyze-repo

# View logs from a CronJob's last run
kubectl logs -f cronjob/opencode-nightly-review

# Stream logs as pod runs
kubectl logs -f pod/opencode-analyze-repo-xxxxx
```

### Events

Check for failures and resource issues:

```bash
# View pod events
kubectl describe pod opencode-analyze-repo-xxxxx

# View node resource pressure
kubectl top nodes
kubectl top pods --all-namespaces
```

---

## 7. RBAC (Role-Based Access Control)

Create a minimal service account for OpenCode:

```yaml
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: opencode-reader
  namespace: default

---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: opencode-reader
  namespace: default
rules:
  # Only needed if accessing ConfigMaps/Secrets from within container
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["get"]
  # No pod/node/cluster access needed for typical usage

---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: opencode-reader
  namespace: default
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: opencode-reader
subjects:
  - kind: ServiceAccount
    name: opencode-reader
    namespace: default
```

**Principle:** Grant only permissions needed. OpenCode typically needs none; Secrets are mounted via volume.

---

## 8. Troubleshooting

### Pod Stuck in Pending

```bash
kubectl describe pod <pod-name>
```

**Common causes:**
- Insufficient resources (node memory/CPU full)
- Image pull errors (registry credentials, network)
- Node selector/affinity constraints not met

**Solution:** Add more nodes or adjust resource requests.

### Container Crashes (CrashLoopBackOff)

```bash
kubectl logs <pod-name> --previous  # Last attempt's logs
```

**Common causes:**
- Missing API key (Secret not mounted or empty)
- Workspace not found (emptyDir not populated)
- Out of memory (OOMKilled)

**Solution:** Verify Secrets and resource limits; check logs.

### HEALTHCHECK Failures

```bash
kubectl exec <pod-name> -- test -f /tmp/opencode-alive
echo $?  # 0 = healthy, 1 = failed
```

**Causes:**
- Bootstrap timeout (increase `initialDelaySeconds`)
- OpenCode hung (check logs)
- Filesystem corrupted (rare)

**Solution:** Increase delay or memory limits.

### API Rate Limiting

```bash
kubectl logs <pod-name> | grep "rate limit"
```

**Common cause:** Too many parallel Jobs hitting the same API key.

**Solution:**
- Use separate API keys per namespace
- Add delays between Jobs (`--requests-per-second=1`)
- Use request queuing or backoff

---

## 9. Example: Multi-Tenant Setup

Isolate teams using separate namespaces:

```bash
# Create namespaces
kubectl create namespace team-a
kubectl create namespace team-b

# Create Secrets in each namespace
kubectl create secret generic opencode-secrets \
  --from-literal=ANTHROPIC_API_KEY=sk-ant-... \
  -n team-a
kubectl create secret generic opencode-secrets \
  --from-literal=ANTHROPIC_API_KEY=sk-ant-... \
  -n team-b

# Apply ServiceAccount and NetworkPolicy per namespace
kubectl apply -f rbac.yaml -n team-a
kubectl apply -f rbac.yaml -n team-b
kubectl apply -f networkpolicy.yaml -n team-a
kubectl apply -f networkpolicy.yaml -n team-b

# Launch Jobs in separate namespaces
kubectl apply -f job.yaml -n team-a
kubectl apply -f job.yaml -n team-b
```

Each namespace has:
- Isolated Secrets
- Isolated RBAC
- Isolated NetworkPolicy
- No pod-to-pod communication across namespaces (by default)

---

## 10. Performance Tuning

### Parallelization

Run multiple independent jobs:

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: opencode-batch-analysis
spec:
  parallelism: 5  # 5 pods in parallel
  completions: 10  # Total 10 pods to complete
  template:
    spec:
      # ... pod template ...
```

**Tradeoffs:**
- 5 pods = 5x faster but 5x more API calls
- Watch for rate limiting; consider API key pooling

### Caching

Reuse analysis results across runs:

```yaml
volumes:
  - name: analysis-cache
    persistentVolumeClaim:
      claimName: opencode-cache  # Shared PVC
```

**Note:** Cache invalidation must be explicit (Git hash tracking).

---

## 11. Security Best Practices

✓ **Do:**
- Use Kubernetes Secrets for API keys
- Mount Secrets as read-only tmpfs
- Run as non-root (UID 1000)
- Use `readOnlyRootFilesystem: true`
- Drop all Linux capabilities
- Enforce NetworkPolicy
- Use short-lived tokens (AWS STS)
- Rotate secrets quarterly

✗ **Don't:**
- Store secrets in ConfigMaps
- Use environment variables for credentials
- Run as root
- Disable `securityContext`
- Mount `/` as read-write
- Allow all egress traffic
- Use long-lived API keys
- Share API keys across teams

---

## 12. References

- [Kubernetes Security Best Practices](https://kubernetes.io/docs/concepts/security/)
- [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
- [NetworkPolicy Guide](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
- [RBAC Authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
- [Secret Management](https://kubernetes.io/docs/concepts/configuration/secret/)
- [Jobs and CronJobs](https://kubernetes.io/docs/concepts/workloads/controllers/job/)

---

**Questions?** File an issue at https://github.com/tslator/opencode-container/issues

