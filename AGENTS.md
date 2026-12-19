# AGENTS.md

OpenCode Container — containerized environment for running OpenCode CLI (Docker or Podman).

- When reporting information to me, be extremely concise and sacrifice grammar for the sake of concision.

## Canonical launcher

**`bin/opencode-container`** (recommended for users) — picks podman or docker (`$CONTAINER_ENGINE` overrides), uses `~/.opencode-container/` for persistence, current dir as workspace.

## Distroless runtime constraints

Final image is `gcr.io/distroless/base-debian13`:
- **No `/bin/bash`; `/bin/sh` (dash) is shipped** because OpenCode's shell tool and npm lifecycle scripts require it — cannot exec into production container
- To debug: `bin/oc-dev shell` (uses builder-tools stage with bash)
- Available commands: `sh mkdir find grep rg jq cat head tail sed awk echo ls cp mv rm chmod wc sort cut env pwd date dirname basename timeout`
- Python 3, Node 24, git, `bd`/`beads` (beads), `bdui` (beads-ui web server, `--bdui` launcher flag), `herdr`, `lazygit`, `ttt` (terminal editor), `plantuml` (official GraalVM native binary; no graphviz — prefer `-tsvg` and `!pragma layout smetana`), `uv`/`uvx` (Python package/project manager), and the pinned static `docker` CLI (talks to the host engine only in `--containers socket` mode) also available

## Development tests

- `bin/oc-dev test` — frozen `uv`/pytest sync plus host-side integration tests
- `bin/oc-dev test --e2e` — also run built-image E2E suites
- Python tests live in `tests/unit/`; shell integration/E2E tests live in
  `tests/integration/` and `tests/e2e/`
- `bootstrap.py` stays at the repository root and remains a standalone
  stdlib-only runtime script copied directly into the image

## Commit messages

Use conventional commits for persistent, searchable history:
- `feat:` new feature
- `fix:` bug fix
- `docs:` documentation only
- `chore:` maintenance, refactoring, build changes
- `refactor:` code change that neither fixes nor adds

Format: `type: short description` (under 72 chars). Example: `feat: add -w/--websearch flag to enable Exa web search`

<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:46cd31e7 -->
## Beads Issue Tracker

This project uses **bd (beads)** for issue tracking. Run `bd prime` to see full workflow context and commands.

### Quick Reference

```bash
bd ready              # Find available work
bd show <id>          # View issue details
bd update <id> --claim  # Claim work
bd close <id>         # Complete work
```

### Rules

- Use `bd` for ALL task tracking — do NOT use TodoWrite, TaskCreate, or markdown TODO lists
- Run `bd prime` for detailed command reference and session close protocol
- Use `bd remember` for persistent knowledge — do NOT use MEMORY.md files

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.

## Agent Context Profiles

The managed Beads block is task-tracking guidance, not permission to override repository, user, or orchestrator instructions.

- **Conservative (default)**: Use `bd` for task tracking. Do not run git commits, git pushes, or Dolt remote sync unless explicitly asked. At handoff, report changed files, validation, and suggested next commands.
- **Minimal**: Keep tool instruction files as pointers to `bd prime`; use the same conservative git policy unless active instructions say otherwise.
- **Team-maintainer**: Only when the repository explicitly opts in, agents may close beads, run quality gates, commit, and push as part of session close. A current "do not commit" or "do not push" instruction still wins.

## Session Completion

This protocol applies when ending a Beads implementation workflow. It is subordinate to explicit user, repository, and orchestrator instructions.

1. **File issues for remaining work** - Create beads for anything that needs follow-up
2. **Run quality gates** (if code changed) - Tests, linters, builds
3. **Update issue status** - Close finished work, update in-progress items
4. **Handle git/sync by active profile**:
   ```bash
   # Conservative/minimal/default: report status and proposed commands; wait for approval.
   git status

   # Team-maintainer opt-in only, unless current instructions forbid it:
   git pull --rebase
   bd dolt push
   git push
   git status
   ```
5. **Hand off** - Summarize changes, validation, issue status, and any blocked sync/commit/push step

**Critical rules:**
- Explicit user or orchestrator instructions override this Beads block.
- Do not commit or push without clear authority from the active profile or the current user request.
- If a required sync or push is blocked, stop and report the exact command and error.
<!-- END BEADS INTEGRATION -->
