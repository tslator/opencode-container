# Systemd Integration Guide

**Version:** 1.0  
**Last Updated:** 2026-11-30

---

## Overview

This guide explains how to run OpenCode Container as a systemd service. This enables:
- Automatic startup on host boot
- Persistent background services
- Scheduled analysis via timers (cron replacement)
- Restart policies and health monitoring
- Integration with system logging (journalctl)

---

## 1. Service Setup: One-Time Analysis

Create a systemd service to run OpenCode once:

### Service File

Create `~/.config/systemd/user/opencode-analyze.service`:

```ini
[Unit]
Description=OpenCode Container Code Analysis Service
Documentation=https://github.com/tslator/opencode-container
After=network-online.target docker.service  # For Docker backend

[Service]
Type=oneshot
ExecStart=/usr/local/bin/opencode-container --file %h/projects/mycode/main.py
Environment="CONTAINER_ENGINE=docker"
Environment="OPENCODE_WORKSPACE=%h/projects/mycode"
WorkingDirectory=%h

# Security: Run as regular user (not root)
User=%u
Group=%u
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=read-only
NoNewPrivileges=true
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6

# Output to system journal
StandardOutput=journal
StandardError=journal
SyslogIdentifier=opencode

# Failure handling
Restart=on-failure
RestartSec=10s
StartLimitInterval=60s
StartLimitBurst=3

[Install]
WantedBy=default.target
```

### Installation

```bash
# Create directory
mkdir -p ~/.config/systemd/user

# Copy service file
cp opencode-analyze.service ~/.config/systemd/user/

# Reload systemd
systemctl --user daemon-reload

# Enable and start
systemctl --user enable opencode-analyze.service
systemctl --user start opencode-analyze.service

# View status
systemctl --user status opencode-analyze.service
journalctl --user -u opencode-analyze.service -f  # Follow logs
```

---

## 2. Timer: Scheduled Analysis (systemd Cron)

Replace cron with systemd timers:

### Timer Unit

Create `~/.config/systemd/user/opencode-review.timer`:

```ini
[Unit]
Description=Daily OpenCode Code Review Timer
Documentation=https://github.com/tslator/opencode-container

[Timer]
# Run at 2 AM every day
OnCalendar=*-*-* 02:00:00
# Or: Use specific day of week
# OnCalendar=Mon-Fri *-*-* 09:00:00  (weekdays at 9 AM)

# Randomize by 1 minute to avoid thundering herd
RandomizedDelaySec=1min

# If system was off at scheduled time, run on boot
Persistent=true

# Run with 10-minute timeout
TimeoutStartSec=600s

[Install]
WantedBy=timers.target
```

### Service Unit

Create `~/.config/systemd/user/opencode-review.service`:

```ini
[Unit]
Description=Daily OpenCode Code Review
Documentation=https://github.com/tslator/opencode-container

[Service]
Type=oneshot
ExecStart=/usr/local/bin/opencode-container \
  --file %h/projects/repo \
  --prompt "Find and fix critical security issues"

Environment="CONTAINER_ENGINE=docker"
Environment="OPENCODE_WORKSPACE=%h/projects/repo"
WorkingDirectory=%h

# Security
User=%u
Group=%u
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=read-only
NoNewPrivileges=true

# Logging
StandardOutput=journal
StandardError=journal
SyslogIdentifier=opencode-review

# Failure handling
OnFailure=opencode-review-failure.service  # Optional: run on failure
Restart=on-failure
RestartSec=5s
```

### Failure Handler (Optional)

Create `~/.config/systemd/user/opencode-review-failure.service`:

```ini
[Unit]
Description=OpenCode Review Failure Handler
Documentation=https://github.com/tslator/opencode-container

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo "OpenCode review failed at $(date)" | mail -s "OpenCode Failure" %u@localhost'
StandardOutput=journal
StandardError=journal
```

### Installation

```bash
# Copy timer and service files
cp opencode-review.timer ~/.config/systemd/user/
cp opencode-review.service ~/.config/systemd/user/
cp opencode-review-failure.service ~/.config/systemd/user/

# Reload systemd
systemctl --user daemon-reload

# Enable and start the timer
systemctl --user enable opencode-review.timer
systemctl --user start opencode-review.timer

# View timer status
systemctl --user status opencode-review.timer
systemctl --user list-timers  # Show all active timers

# Check next run time
systemctl --user list-timers --all opencode-review.timer

# View logs from last run
journalctl --user -u opencode-review.service --since yesterday
```

---

## 3. Long-Running Service (Continuous Mode)

For persistent monitoring/agent-like services:

### Service File

Create `~/.config/systemd/user/opencode-agent.service`:

```ini
[Unit]
Description=OpenCode Container Continuous Agent
Documentation=https://github.com/tslator/opencode-container
After=network-online.target docker.service

[Service]
Type=simple
ExecStart=/usr/local/bin/opencode-container \
  --workspace %h/projects/repo \
  --watch \
  --prompt "Continuously suggest improvements"

Environment="CONTAINER_ENGINE=docker"
Environment="OPENCODE_CONTAINER_BEADS=1"  # Enable beads tracking
# Optional: pin the bd issue prefix (default: workspace folder name, then the
# git origin repo name; generic names like `repo` never become the prefix)
#Environment="OPENCODE_CONTAINER_BEADS_PREFIX=my-project"
Restart=on-failure
RestartSec=10s
StartLimitInterval=300s
StartLimitBurst=5

# Resource limits
MemoryLimit=2G
CPUQuota=100%

# Security
User=%u
Group=%u
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=read-only
NoNewPrivileges=true

# Logging
StandardOutput=journal
StandardError=journal
SyslogIdentifier=opencode-agent

# Health check: restart if /tmp/opencode-alive is stale
ExecHealthCheck=/bin/sh -c 'test -f /tmp/opencode-alive && find /tmp/opencode-alive -mmin -5 >/dev/null 2>&1 || exit 1'

[Install]
WantedBy=default.target
```

### Installation & Management

```bash
# Start service
systemctl --user start opencode-agent.service

# View real-time logs
journalctl --user -u opencode-agent.service -f

# Check status
systemctl --user status opencode-agent.service

# Stop service
systemctl --user stop opencode-agent.service

# View resource usage
systemctl --user show opencode-agent.service -p MemoryCurrent,CPUUsageNSec
```

---

## 4. Logging & Troubleshooting

### View Logs

```bash
# Last 50 lines
journalctl --user -u opencode-analyze.service -n 50

# Since specific time
journalctl --user -u opencode-analyze.service --since "2026-11-30 10:00:00"

# Follow in real-time
journalctl --user -u opencode-analyze.service -f

# View all services matching pattern
journalctl --user -t opencode

# Show boot logs
journalctl --user -b

# Priority levels
journalctl --user -u opencode-analyze.service -p err  # Errors only
journalctl --user -u opencode-analyze.service -p warning..err  # Warnings & errors
```

### Common Errors

**Error: "Cannot find container engine"**
```
journalctl: ExecStart=/usr/bin/opencode-container: No such file or directory
```
**Solution:** Ensure opencode-container is in PATH, or use absolute path:
```ini
ExecStart=/usr/local/bin/opencode-container
```

**Error: "Docker permission denied"**
```
docker: Got permission denied while trying to connect to the Docker daemon
```
**Solution:** Add user to docker group (or use rootless Docker):
```bash
sudo usermod -aG docker $USER
newgrp docker
```

**Error: "Timer never runs"**
```
journalctl: No entries for today
```
**Solution:** Check OnCalendar syntax and timer status:
```bash
systemctl --user status opencode-review.timer
systemctl --user list-timers --all
# Restart timer
systemctl --user restart opencode-review.timer
```

---

## 5. System-Wide Service (Root)

For system-level services (requires sudo):

### Service File

Create `/etc/systemd/system/opencode-container.service`:

```ini
[Unit]
Description=OpenCode Container Analysis Service
After=network-online.target docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/opencode-container --file /opt/code/main.py
Environment="CONTAINER_ENGINE=docker"
WorkingDirectory=/opt/code

# Run as unprivileged user (create `opencode` user first)
User=opencode
Group=opencode

StandardOutput=journal
StandardError=journal
SyslogIdentifier=opencode

Restart=on-failure
RestartSec=10s

[Install]
WantedBy=multi-user.target
```

### Installation (System-Level)

```bash
# Copy to system directory (requires sudo)
sudo cp opencode-container.service /etc/systemd/system/

# Reload systemd
sudo systemctl daemon-reload

# Enable and start
sudo systemctl enable opencode-container.service
sudo systemctl start opencode-container.service

# View status
sudo systemctl status opencode-container.service
sudo journalctl -u opencode-container.service -f
```

---

## 6. Environment Variables & Secrets

### Passing Secrets to Service

Option 1: EnvironmentFile

```ini
[Service]
EnvironmentFile=%h/.opencode-container-secrets.env
```

Create `~/.opencode-container-secrets.env` (a separate `KEY=value` file for
systemd; the launcher's own per-key store lives in
`~/.opencode-container-secrets/`):
```bash
ANTHROPIC_API_KEY=sk-ant-...
OPENAI_API_KEY=sk-...
```

**Security:** Set restrictive permissions:
```bash
chmod 600 ~/.opencode-container-secrets.env
```

Option 2: Credential Storage (Recommended)

Use systemd credential store:
```bash
# Create credential
systemd-creds encrypt ANTHROPIC_API_KEY sk-ant-... > /tmp/api_key.cred

# Use in service
[Service]
LoadCredential=api_key:/tmp/api_key.cred
ExecStart=/bin/sh -c '/usr/local/bin/opencode-container --key ${api_key}'
```

### Workspace Paths

Use expandable variables:
- `%u` — User login name
- `%h` — User home directory
- `%t` — Runtime directory (/run/user/UID)
- `%%` — Literal `%`

Example:
```ini
Environment="OPENCODE_WORKSPACE=%h/projects/mycode"
WorkingDirectory=%h
```

---

## 7. Systemd Service Templates

Create reusable templates for multiple projects:

### Template File

Create `~/.config/systemd/user/opencode-analyze@.service`:

```ini
[Unit]
Description=OpenCode Analysis for %i
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/opencode-container --file %h/projects/%i
Environment="OPENCODE_WORKSPACE=%h/projects/%i"
WorkingDirectory=%h

User=%u
Group=%u
StandardOutput=journal
StandardError=journal
Restart=on-failure

[Install]
WantedBy=default.target
```

### Usage

```bash
# Run for project "frontend"
systemctl --user start opencode-analyze@frontend.service

# Run for project "backend"
systemctl --user start opencode-analyze@backend.service

# View logs
journalctl --user -u 'opencode-analyze@*.service' -f
```

---

## 8. Health Monitoring

### Check Service Health

```bash
# Is service running?
systemctl --user is-active opencode-analyze.service

# Is service enabled?
systemctl --user is-enabled opencode-analyze.service

# Show detailed status
systemctl --user show opencode-analyze.service

# View startup time
systemctl --user show opencode-analyze.service -p ExecMainStartTimestamp,ExecMainExitTimestamp
```

### Monitor with systemd-watchdog

```ini
[Service]
Type=notify
Restart=always
WatchdogSec=30s
WatchdogSignal=SIGTERM
```

The service must call `systemd-notify WATCHDOG=1` regularly (not typical for one-shot jobs).

### Integration with Monitoring Tools

Forward logs to external system:
```bash
# Send logs to Grafana Loki
journalctl --user -u opencode-analyze.service -o json | \
  curl -X POST -H "Content-Type: application/json" \
  -d @- http://loki:3100/api/prom/push
```

---

## 9. Best Practices

✓ **Do:**
- Use `Type=oneshot` for analysis jobs
- Use `Type=simple` for long-running services
- Set `Restart=on-failure` for reliability
- Use `StandardOutput=journal` for centralized logging
- Protect secrets with restrictive file permissions
- Use `ProtectSystem` and `ProtectHome` for security
- Test with `--dry-run` before enabling
- Use timers instead of cron (better integration)

✗ **Don't:**
- Store secrets in service files (use EnvironmentFile)
- Run as root unless absolutely necessary
- Ignore failure logs
- Set `RestartSec=0` (causes rapid restart loops)
- Use `Type=simple` for one-shot tasks (zombies)
- Disable security options without justification

---

## 10. Comparison: systemd vs cron

| Feature | systemd Timer | cron |
|---------|---|---|
| **Syntax** | calendar expressions (clear) | cron syntax (cryptic) |
| **Logging** | journalctl (centralized) | /var/log/syslog (dispersed) |
| **Missed runs** | Persistent=true (catches up) | Requires anacron |
| **Dependencies** | After/Wants (explicit) | Implicit PATH issues |
| **Resource limits** | MemoryLimit, CPUQuota | None |
| **Health checks** | Service file integration | None |
| **Learning curve** | Moderate | Steep |

**Migration tip:** Use `systemd-cron` for crontab compatibility.

---

## 11. Troubleshooting Checklist

```bash
# Is systemd running?
systemctl --user status

# Is service installed?
systemctl --user list-unit-files | grep opencode

# Is service enabled?
systemctl --user is-enabled opencode-analyze.service

# Is service active?
systemctl --user is-active opencode-analyze.service

# Any startup errors?
systemctl --user status opencode-analyze.service

# View full logs
journalctl --user -u opencode-analyze.service -n all

# Reload if changes made
systemctl --user daemon-reload
systemctl --user restart opencode-analyze.service

# Debug timer
systemctl --user list-timers --all
systemctl --user status opencode-review.timer
```

---

## 12. References

- [systemd Manual](https://man.archlinux.org/man/systemd.1.en)
- [systemd.service(5)](https://man.archlinux.org/man/systemd.service.5.en)
- [systemd.timer(5)](https://man.archlinux.org/man/systemd.timer.5.en)
- [systemd-cron](https://github.com/systemd-cron/systemd-cron)
- [Understanding systemd (Red Hat)](https://access.redhat.com/articles/3359321)
- [journalctl Tips](https://www.freedesktop.org/software/systemd/man/journalctl.html)

---

**Questions?** File an issue at https://github.com/tslator/opencode-container/issues

