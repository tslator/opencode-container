#!/usr/bin/env python3

import json
import os
import re
import shutil
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path


SECRETS_DIR = Path("/run/secrets")
WORKSPACE_DIR = Path("/workspace")
# Commands vendored from my-skills (see Dockerfile "COPY vendor/my-skills").
# Symlinking the whole directory into the global commands dir namespaces them
# as /my-skills-commands/<name>, so host-defined commands in
# ~/.opencode-container/config/commands/ can never collide with them.
VENDOR_COMMANDS_TARGET = Path("/opt/my-skills/commands")
VENDOR_COMMANDS_LINK_NAME = "my-skills-commands"
HERDR_SERVER_TIMEOUT_SECONDS = 15.0
SUPPORTED_SECRET_NAMES = {
    "ANTHROPIC_API_KEY",
    "OPENAI_API_KEY",
    "CONTEXT7_API_KEY",
    "GOOGLE_APPLICATION_CREDENTIALS",
    "AWS_ACCESS_KEY_ID",
    "AWS_SECRET_ACCESS_KEY",
    # Also consumed by the image's git credential helper directly from
    # /run/secrets/github_token; the export covers non-git uses (curl, APIs).
    "GITHUB_TOKEN",
}
AUDIT_LOG_ENABLED = os.environ.get("OPENCODE_AUDIT_LOG") == "1"

# herdr JSON response field names (for workspace creation responses)
HERDR_RESPONSE_RESULT = "result"
HERDR_RESPONSE_ROOT_PANE = "root_pane"
HERDR_RESPONSE_PANE_ID = "pane_id"
HERDR_RESPONSE_TAB = "tab"
HERDR_RESPONSE_TAB_ID = "tab_id"
HERDR_STATUS_RUNNING = "status: running"
# Display names for the herdr panes. The spaces pane is labelled with the host
# project folder name (OPENCODE_CONTAINER_WS_NAME, set by the launcher or
# --name). The agents pane shows the agent's handle, which other agents and
# skills target, so it stays a stable role name instead of the folder name
# (OPENCODE_CONTAINER_AGENT_NAME overrides).
HERDR_DEFAULT_WS_LABEL = "workspace"
HERDR_DEFAULT_AGENT_NAME = "orchestrator"
# Top-level TOML key herdr checks to decide whether to show its first-run
# onboarding screen (then the settings integrations prompt).
HERDR_ONBOARDING_KEY = re.compile(r"^onboarding\s*=")


def disable_herdr_onboarding(config_path: Path) -> None:
    """Default herdr's first-run dialogs off in the ephemeral config.

    herdr shows the onboarding screen and integrations prompt whenever the
    top-level `onboarding` key is missing or true, and stores the dismissal
    in config.toml. The container's herdr config lives under ephemeral /tmp
    (only the user's persisted file is copied forward), so that dismissal is
    lost on every launch. Prepend `onboarding = false` unless the user
    already set the key at top level; top-level keys must precede any
    [table], so prepending is always valid TOML.
    """
    try:
        text = config_path.read_text(encoding="utf-8") if config_path.is_file() else ""
    except OSError:
        return
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("["):
            break  # first table reached: no top-level onboarding key above it
        if HERDR_ONBOARDING_KEY.match(stripped):
            return
    try:
        config_path.write_text(f"onboarding = false\n{text}", encoding="utf-8")
    except OSError:
        pass


def audit_log(event: str, **kwargs: object) -> None:
    """Log audit event to XDG_STATE_HOME/opencode/audit.log in JSON format.
    
    Disabled by default; enable with OPENCODE_AUDIT_LOG=1 environment variable.
    Useful for compliance (HIPAA, SOC2) and incident investigation.
    
    Args:
        event: Event name (e.g., 'secrets_loaded', 'bootstrap_start')
        **kwargs: Additional event data to log
    """
    if not AUDIT_LOG_ENABLED:
        return
    
    xdg_state = Path(os.environ.get("XDG_STATE_HOME", str(Path.home() / ".local" / "state")))
    audit_dir = xdg_state / "opencode"
    audit_file = audit_dir / "audit.log"
    
    try:
        audit_dir.mkdir(parents=True, exist_ok=True)
        
        entry = {
            "timestamp": datetime.utcnow().isoformat() + "Z",
            "event": event,
            "pid": os.getpid(),
            "user": os.environ.get("USER", "unknown"),
            **kwargs,
        }
        
        with open(audit_file, "a", encoding="utf-8") as f:
            json.dump(entry, f)
            f.write("\n")
    except IOError as e:
        # Transient filesystem errors (disk full, permission denied on write).
        # Log to stderr but don't block bootstrap.
        print(f"warning: audit logging failed (I/O error): {e}", file=sys.stderr)
    except (OSError, ValueError, json.JSONDecodeError) as e:
        # Persistent errors (bad path, unicode issues, JSON encoding).
        # Log to stderr but don't block bootstrap.
        error_type = type(e).__name__
        print(f"warning: audit logging failed ({error_type}): {e}", file=sys.stderr)


def env_var_name(secret_name: str) -> str:
    return secret_name.upper().replace("-", "_").replace(".", "_")


def load_secrets(secrets_dir: Path = SECRETS_DIR, environ: dict[str, str] | None = None) -> None:
    if not secrets_dir.is_dir():
        return

    environ = os.environ if environ is None else environ
    seen: dict[str, str] = {}  # normalized env var -> original filename
    loaded_secrets: list[str] = []
    
    for entry in secrets_dir.iterdir():
        if not entry.is_file():
            continue

        name = env_var_name(entry.name)
        if name not in SUPPORTED_SECRET_NAMES:
            continue
        if name in seen:
            raise RuntimeError(f"secret name collision: {seen[name]} and {entry.name} -> {name}")

        seen[name] = entry.name
        value = entry.read_text(encoding="utf-8").rstrip("\r\n")
        environ[name] = value
        loaded_secrets.append(name)
    
    if loaded_secrets:
        audit_log("secrets_loaded", count=len(loaded_secrets), secrets=loaded_secrets)


# bd issue prefixes must be lowercase alphanumerics and hyphens, start with a
# letter, and end with a hyphen (bd validates the same rules).
BEADS_PREFIX_CHARS = re.compile(r"[^a-z0-9-]+")
BEADS_PREFIX_START = re.compile(r"^[a-z]")
# Names that say nothing about the project. Every workspace mounts at
# /workspace, so bd's own directory-name default is always `workspace`; treat
# such generic folder names as unusable and fall through to the next source.
BEADS_PREFIX_GENERIC = frozenset(
    {"workspace", "work", "src", "app", "code", "dev", "project", "repo", "home"}
)


def sanitize_beads_prefix(raw: str) -> str:
    """Normalize a name into a bd issue prefix ('my-proj' -> 'my-proj-').

    Returns "" when the name cannot produce a valid prefix (empty, non-ASCII,
    starts with a digit, or is a generic container name).
    """
    raw = raw.strip()
    if not raw.isascii():
        return ""
    value = BEADS_PREFIX_CHARS.sub("-", raw.lower()).strip("-")
    if not value or not BEADS_PREFIX_START.match(value):
        return ""
    if value in BEADS_PREFIX_GENERIC:
        return ""
    return f"{value}-"


def git_origin_name(workspace: Path, run=subprocess.run) -> str:
    """Repo name from the workspace's `origin` remote ("" when unavailable)."""
    try:
        result = run(
            ["git", "-C", str(workspace), "remote", "get-url", "origin"],
            capture_output=True,
            text=True,
            check=False,
            timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return ""
    if getattr(result, "returncode", 1) != 0:
        return ""
    url = (result.stdout or "").strip()
    if not url:
        return ""
    tail = re.split(r"[/:]", url.rstrip("/"))[-1]
    return tail[:-4] if tail.endswith(".git") else tail


def beads_issue_prefix(
    environ: dict[str, str],
    workspace: Path,
    run=subprocess.run,
) -> str:
    """Pick the `bd init --prefix` value for this workspace ("" = let bd decide).

    The container always mounts the host project at /workspace, so bd's
    directory-name default is always `workspace` regardless of the project.
    Sources, highest first: an explicit override, the host folder name the
    launcher forwards, the git origin repo name, then the in-container name.
    """
    host_path = environ.get("OPENCODE_WORKSPACE_HOST_PATH", "")
    sources = [
        environ.get("OPENCODE_CONTAINER_BEADS_PREFIX", ""),
        environ.get("OPENCODE_CONTAINER_WS_NAME", ""),
        lambda: git_origin_name(workspace, run=run),
        Path(host_path).name if host_path else "",
        workspace.name,
    ]
    for source in sources:
        candidate = source() if callable(source) else source
        prefix = sanitize_beads_prefix(candidate)
        if prefix:
            return prefix
    return ""


def beads_auto_init(
    environ: dict[str, str] | None = None,
    run=subprocess.run,
    which=shutil.which,
    workspace: Path = WORKSPACE_DIR,
    probe=subprocess.run,
) -> None:
    """Run `bd init` once per workspace when opted in via OPENCODE_CONTAINER_BEADS=1.

    `bd init` is idempotent, but the .beads/ existence check keeps repeat
    launches free and avoids rewriting project AGENTS.md on every run.
    Failures warn but never block OpenCode. `probe` runs the read-only git
    lookup used to derive the issue prefix, so tests can stub it separately.
    """
    environ = os.environ if environ is None else environ
    if environ.get("OPENCODE_CONTAINER_BEADS") != "1":
        return
    if not workspace.is_dir() or (workspace / ".beads").exists():
        return
    if which("bd") is None:
        audit_log("beads_init_skipped", reason="bd not on PATH")
        print("warning: OPENCODE_CONTAINER_BEADS=1 but bd is not on PATH", file=sys.stderr)
        return
    cmd = ["bd", "init", "--quiet", "--role=maintainer"]
    prefix = beads_issue_prefix(environ, workspace, run=probe)
    if prefix:
        cmd.append(f"--prefix={prefix}")
    result = run(cmd, cwd=str(workspace), check=False)
    if getattr(result, "returncode", 0) != 0:
        audit_log("beads_init_failed", returncode=result.returncode)
        print(f"warning: bd init exited with status {result.returncode}", file=sys.stderr)
    else:
        audit_log("beads_init_success", prefix=prefix)


def link_vendor_commands(
    environ: dict[str, str] | None = None,
    target: Path | None = None,
) -> None:
    """Expose my-skills commands as /my-skills-commands/<name> in OpenCode.

    OpenCode only discovers global commands from $XDG_CONFIG_HOME/opencode/
    commands/, which is bind-mounted from the host and therefore host-owned.
    Symlinking the image-baked, root-owned command dir into it under a fixed
    link name keeps the vendored commands read-only and namespaced, with no
    merging against host commands. The link is stored on the host volume and
    only resolves in-container, where /opt/my-skills exists. Warn-never-block:
    a bad link state must not stop OpenCode from starting.
    """
    environ = os.environ if environ is None else environ
    target = VENDOR_COMMANDS_TARGET if target is None else target
    if not target.is_dir():
        return
    link = (
        Path(environ.get("XDG_CONFIG_HOME", str(Path.home() / ".config")))
        / "opencode"
        / "commands"
        / VENDOR_COMMANDS_LINK_NAME
    )
    try:
        if link.is_symlink():
            if link.readlink() != target:
                audit_log("vendor_commands_link_mismatch", link=str(link), current_target=str(link.readlink()), expected_target=str(target))
                print(
                    f"warning: {link} points to {link.readlink()}, expected {target}; "
                    "leaving as-is",
                    file=sys.stderr,
                )
            else:
                audit_log("vendor_commands_link_valid", link=str(link), target=str(target))
            return
        if link.exists():
            audit_log("vendor_commands_link_blocked", link=str(link), reason="already exists as file or directory")
            print(
                f"warning: {link} is a real file or directory; vendor commands not linked",
                file=sys.stderr,
            )
            return
        link.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(target, link)
        audit_log("vendor_commands_link_created", link=str(link), target=str(target))
    except OSError as error:
        audit_log("vendor_commands_link_error", link=str(link), target=str(target), error=str(error))
        print(f"warning: could not link vendor commands: {error}", file=sys.stderr)


# Subcommands that accept --standalone/--server (server-backed clients).
# Others (auth, session, pair, acp, mcp, plugin, ...) reject the flag.
STANDALONE_CAPABLE_COMMANDS = {"run", "mini", "stats", "api", "reload", "models"}


def standalone_args(args: list[str]) -> list[str]:
    """Default OpenCode to a private server instead of the shared background service.

    All containers share the state volume, so concurrent instances would fight
    over the single service.json registration: each server sees the other's
    serviceID and shuts down ("managed service registration replaced"), and
    herdr respawns the crashing CLI in a restart loop. A private server per
    container avoids the shared registration entirely. Skipped when the user
    already chose --standalone or --server, or when the subcommand rejects
    the flag.
    """
    if "--standalone" in args or "--server" in args:
        return args
    if args and not args[0].startswith("-") and args[0] not in STANDALONE_CAPABLE_COMMANDS:
        return args
    return ["--standalone", *args]


def start_herdr(
    args: list[str],
    environ: dict[str, str] | None = None,
    run=subprocess.run,
    popen=subprocess.Popen,
    sleep=time.sleep,
    which=shutil.which,
    execvp=os.execvp,
    workspace: Path = WORKSPACE_DIR,
    get_terminal_size=os.get_terminal_size,
) -> bool:
    """Start OpenCode inside a herdr pane and attach the client.

    Enabled with OPENCODE_CONTAINER_HERDR=1. Skipped when already inside a
    herdr pane (HERDR_ENV=1). Any startup failure falls back to running
    OpenCode directly.
    """
    environ = os.environ if environ is None else environ
    if environ.get("OPENCODE_CONTAINER_HERDR") != "1" or environ.get("HERDR_ENV") == "1":
        return False
    if which("herdr") is None:
        audit_log("herdr_skipped", reason="herdr not on PATH")
        print("warning: OPENCODE_CONTAINER_HERDR=1 but herdr is not on PATH", file=sys.stderr)
        return False
    try:
        size = get_terminal_size()
        if size.columns < 2 or size.lines < 2:
            audit_log("herdr_skipped", reason="terminal too small")
            return False
    except OSError:
        audit_log("herdr_skipped", reason="could not get terminal size")
        return False

    cwd = str(workspace) if workspace.is_dir() else str(Path.home())
    try:
        # Keep herdr state (session.json, sockets, snapshots) on the container's
        # ephemeral /tmp instead of the persisted volume: each container run gets
        # a fresh server, so restored workspaces would only be zombies of dead
        # containers. The user's config.toml is copied forward so keybindings
        # survive. Panes still reach the server via injected HERDR_SOCKET_PATH.
        herdr_home = Path(environ.get("TMPDIR", "/tmp")) / "herdr-config"
        (herdr_home / "herdr").mkdir(parents=True, exist_ok=True)
        persisted_config = (
            Path(environ.get("XDG_CONFIG_HOME", str(Path.home() / ".config")))
            / "herdr"
            / "config.toml"
        )
        if persisted_config.is_file():
            shutil.copy(persisted_config, herdr_home / "herdr" / "config.toml")
        disable_herdr_onboarding(herdr_home / "herdr" / "config.toml")
        environ["XDG_CONFIG_HOME"] = str(herdr_home)

        # The herdr CLI never auto-starts the server; run it headless in a
        # detached session so it outlives this bootstrap process via exec.
        server_log = Path(environ.get("TMPDIR", "/tmp")) / "herdr-server.log"
        popen(
            ["herdr", "server"],
            stdout=subprocess.DEVNULL,
            stderr=open(server_log, "wb"),
            start_new_session=True,
        )
        deadline = time.monotonic() + HERDR_SERVER_TIMEOUT_SECONDS
        while True:
            # `herdr status server` exits 0 even when the server is down;
            # only its stdout is authoritative.
            status = run(["herdr", "status", "server"], capture_output=True, text=True, check=False)
            if HERDR_STATUS_RUNNING in getattr(status, "stdout", ""):
                break
            if time.monotonic() > deadline:
                raise RuntimeError(f"herdr server did not become ready (see {server_log})")
            sleep(0.2)
        created = run(
            [
                "herdr",
                "workspace",
                "create",
                "--cwd",
                cwd,
                "--label",
                environ.get("OPENCODE_CONTAINER_WS_NAME") or HERDR_DEFAULT_WS_LABEL,
                "--no-focus",
            ],
            capture_output=True,
            text=True,
            check=True,
        )
        response_data = json.loads(created.stdout)
        pane_id = response_data[HERDR_RESPONSE_RESULT][HERDR_RESPONSE_ROOT_PANE][HERDR_RESPONSE_PANE_ID]
        # The tab strip labels its first tab "1" by default; rename it so the
        # OpenCode tab is easy to spot. Set OPENCODE_CONTAINER_TAB_LABEL="" to
        # keep herdr's default. Failures only warn: a missing label must never
        # block the launch.
        tab_id = response_data[HERDR_RESPONSE_RESULT][HERDR_RESPONSE_TAB][HERDR_RESPONSE_TAB_ID]
        tab_label = environ.get("OPENCODE_CONTAINER_TAB_LABEL", "main session")
        if tab_label:
            renamed = run(
                ["herdr", "tab", "rename", tab_id, tab_label],
                capture_output=True,
                text=True,
                check=False,
            )
            if getattr(renamed, "returncode", 0) != 0:
                detail = (getattr(renamed, "stderr", "") or getattr(renamed, "stdout", "") or "").strip()
                audit_log("herdr_tab_rename_failed", returncode=renamed.returncode, detail=detail[:200])
                print(f"warning: herdr tab rename failed (status {renamed.returncode}): {detail[:200]}",
                      file=sys.stderr)
        agent_name = environ.get("OPENCODE_CONTAINER_AGENT_NAME") or HERDR_DEFAULT_AGENT_NAME
        start = ["herdr", "agent", "start", agent_name, "--kind", "opencode", "--pane", pane_id]
        if args:
            start += ["--", *args]
        run(start, check=True)
        audit_log("herdr_startup_success")
    except subprocess.CalledProcessError as error:
        audit_log("herdr_startup_failed", error_type="CalledProcessError", error=str(error))
        print(f"warning: herdr startup failed: command failed ({error}); starting opencode directly", file=sys.stderr)
        return False
    except (json.JSONDecodeError, KeyError, RuntimeError) as error:
        error_type = type(error).__name__
        audit_log("herdr_startup_failed", error_type=error_type, error=str(error))
        print(f"warning: herdr startup failed: {error_type} ({error}); starting opencode directly", file=sys.stderr)
        return False

    execvp("herdr", ["herdr"])
    # NOTE: execvp() replaces the process, so this return is unreachable in production.
    # It is present for test compatibility with mocked execvp.
    return True


def start_bdui(
    environ: dict[str, str] | None = None,
    run=subprocess.run,
    which=shutil.which,
    workspace: Path = WORKSPACE_DIR,
) -> None:
    """Start the beads-ui web server when opted in via OPENCODE_CONTAINER_BDUI=1.

    bdui daemonizes and keeps its pid/log in the container's ephemeral /tmp
    (XDG_RUNTIME_DIR is unset here), so each container run gets a fresh server
    and the launcher only has to publish the port. Failures warn but never
    block OpenCode.
    """
    environ = os.environ if environ is None else environ
    if environ.get("OPENCODE_CONTAINER_BDUI") != "1":
        return
    if which("bdui") is None:
        audit_log("bdui_skipped", reason="bdui not on PATH")
        print("warning: OPENCODE_CONTAINER_BDUI=1 but bdui is not on PATH", file=sys.stderr)
        return
    cwd = str(workspace) if workspace.is_dir() else str(Path.home())
    result = run(
        ["bdui", "start", "--host", "0.0.0.0"],
        cwd=cwd,
        capture_output=True,
        text=True,
        check=False,
    )
    if getattr(result, "returncode", 0) != 0:
        detail = (getattr(result, "stderr", "") or getattr(result, "stdout", "") or "").strip()
        audit_log("bdui_startup_failed", returncode=result.returncode, detail=detail[:200])
        print(f"warning: bdui start failed (status {result.returncode}): {detail[:200]}",
              file=sys.stderr)
    else:
        audit_log("bdui_startup_success")
        print("bdui: beads-ui server listening on 0.0.0.0:3000")


def bootstrap(
    args: list[str],
    execvp=os.execvp,
    environ: dict[str, str] | None = None,
    secrets_dir: Path = SECRETS_DIR,
    workspace: Path = WORKSPACE_DIR,
) -> None:
    environ = os.environ if environ is None else environ
    
    audit_log("bootstrap_start", args=args)
    
    # Create healthcheck marker to signal successful bootstrap
    healthcheck_marker = Path("/tmp/opencode-alive")
    healthcheck_marker.touch(exist_ok=True)
    
    try:
        load_secrets(secrets_dir, environ)
        link_vendor_commands(environ)
        beads_auto_init(environ, workspace=workspace)
        start_bdui(environ, workspace=workspace)
        args = standalone_args(args)
        audit_log("bootstrap_complete", args=args)
        if start_herdr(args, environ, execvp=execvp, workspace=workspace):
            return
        execvp("opencode", ["opencode", *args])
    except Exception as e:
        audit_log("bootstrap_error", error=str(e), error_type=type(e).__name__)
        raise


def main() -> None:
    bootstrap(sys.argv[1:])


if __name__ == "__main__":
    main()
