Bottom line

Permissive tool permissions are a reasonable choice for an intentionally autonomous coding container—but the current container exposes more than the project folder. The main remaining risks are credential theft, persistent modification of shared OpenCode state, project destruction, and network access—not necessarily escaping the container.

There is also an important finding: the repository’s current config/opencode.json already contains "permission": "allow". However, the Dockerfile currently pins OpenCode to 2.3.0, and the current OpenCode documentation specifies the V2 permissions array instead of the V1 permission field. That mismatch needs checking before concluding why your running environment still prompts. I inspected the repository files, not your running image or effective configuration. (Default config, Dockerfile, OpenCode permissions)

What the container actually protects

The launcher applies meaningful hardening:

Read-only root filesystem.
All Linux capabilities dropped.
Privilege escalation blocked.
Private PID and IPC namespaces.
CPU and memory limits.
No Docker/Podman socket mount in the normal launch command.

The Dockerfile also runs the application as a non-root user.

Allowing tools does not remove these kernel-enforced restrictions. A tool cannot ordinarily write into unmounted host directories simply because OpenCode approved its execution.

But those restrictions do not protect resources that are deliberately made available to the container.

Security concerns specific to this repository
1. The whole persistent state directory is writable—not just the project

The launcher mounts:

-v "$HOME/.opencode-container:/app:rw,Z"


Consequently, OpenCode can potentially modify anything in that directory that its UID can write, including:

Shared configuration and commands.
Caches and installed plugins.
Other projects’ session/state directories beneath projects/.
Launcher profiles and defaults.
Host-side helper files stored there.

The extra per-project mounts separate the locations OpenCode normally uses, but they do not provide cross-project security isolation, because the parent directory is also mounted at /app.

Consequence: an untrusted repository or malicious tool execution could leave changes that affect later sessions in other projects. Removing the container would not remove those changes.

2. The read-only secrets mount has a writable alternate path

This is the most significant mount issue I found.

The launcher mounts secrets read-only:

-v "$HOME/.opencode-container/secrets:/run/secrets:ro,Z"


But the same host directory is also reachable through the writable parent mount:

/run/secrets — read-only.
/app/secrets — reached through /app, mounted read-write.

Subject to ordinary file permissions, the second path permits modifying or deleting the same secret files. Making one bind mount read-only does not make alternate mounts of that data read-only.

Separately, bootstrap.py loads supported secrets into the process environment. Shell commands and their subprocesses therefore have access to those credentials.

Consequence: permissive execution can expose provider keys or any supplied AWS credentials. Read-only secret files prevent alteration through that particular mount; they do not prevent reading, exfiltration, or use.

3. Container isolation is not network isolation

The normal launcher does not configure an egress allowlist or disable networking.

An approved shell command can use the bundled Python or Node runtime to make network requests. Blocking a particular HTTP utility would not materially change that.

Possible consequences include:

Sending source code or credentials to an external endpoint.
Downloading and executing additional code.
Calling external APIs with available credentials.
Contacting reachable host or LAN services.

Leaving --host-access disabled is not a network security boundary. In this launcher, that option adds a convenient host alias; it does not establish or remove a firewall.

4. Project damage remains host damage

The workspace is a read-write bind mount, so destructive or incorrect operations affect the actual project files immediately.

Examples include:

Deleting uncommitted or ignored files.
Modifying Git metadata or history.
Inserting malicious build scripts or Git hooks.
Altering CI configuration or dependency definitions.

A particularly important distinction: code written inside the container may later execute outside it, when you run a modified script or build on the host.

Git helps review tracked changes, but it is not a complete backup for untracked data or damaged repository metadata.

5. Remote tools are outside the container’s filesystem boundary

The default configuration enables the remote Context7 MCP server.

A permissive policy may authorize tool requests to remote services without further acknowledgement. Those requests and their effects are governed by the remote service and supplied credentials, not by the local container filesystem restrictions.

The current config does not establish that Context7 has broad mutation privileges. The broader concern is that a blanket allow policy may also cover more powerful MCP tools added later.

6. Prompt injection becomes more consequential

Repository instructions, fetched documentation, dependency output, and tool responses can contain adversarial instructions.

With automatic approval, a successful prompt injection can move directly from “misleading the model” to executing commands with all the authority described above.

Approval prompts are an imperfect defense—especially when frequent prompts train you to click through—but removing them means deliberately relying more heavily on the container and credential boundaries.

7. Resource limits are incomplete

CPU and memory limits help, but the shown launcher does not impose a PID limit or storage quota on the writable host mounts.

A runaway command can therefore still consume host disk space, create excessive processes, or generate external API usage. The /tmp size limit does not limit writes to /workspace or /app.

My recommendation

I would support permissive routine tool execution for this project, but would not justify it as “the agent only has access to the project folder.” That is not true of the current mounts.

Before treating permissive mode as a safe default, I would prioritize:

Priority	Change	Reason
Highest	Replace the broad writable /app bind mount with explicit mounts for required state directories	Removes alternate access to secrets and other projects’ state
Highest	Supply only the credentials needed for that session, with narrow scope and provider-side limits	Reduces the impact of credential exposure
High	Keep host-executed helpers and launcher configuration outside agent-writable storage	Prevents persistent changes from influencing host-side behavior
High	Restrict outbound networking where the threat model requires it, including host/LAN destinations	Makes exfiltration and service access harder
High	Use a disposable working copy or independently backed-up workspace	Makes autonomous destructive mistakes recoverable
Medium	Keep approval requirements for powerful remote integrations and other consequential actions	Retains useful human checkpoints without approving every routine edit
Medium	Add PID/storage controls and verify resource-limit enforcement	Contains runaway workloads

Do not treat OpenCode path restrictions or command deny patterns as a substitute for these controls. If arbitrary shell execution is allowed, an interpreter or project script can access resources using the process’s actual filesystem and network permissions.

Why you may still see prompts

Two repository details warrant investigation:

Existing configurations are preserved. The launcher seeds missing config files but normally does not replace an existing ~/.opencode-container/config/opencode.json. Your persisted config may differ from the repository.
The configuration format is version-sensitive. The repository currently combines a V1-style permissive setting with a V2 OpenCode version pin. Agent-specific rules or other effective policy may also require approval.

I would verify the running version, loaded permission format, and one actual authorization prompt before changing anything. The launcher’s --print-config reports launcher options, not OpenCode’s effective tool-permission policy. Also, avoid using -u casually: it copies the repository config over existing config files, rather than changing only permissions.

Overall verdict: removing routine approval prompts is defensible for a trusted, recoverable workspace. With the current broad state mount, exposed credentials, and unrestricted network access, however, blanket approval is a convenience tradeoff—not a project-only sandbox guarantee.

