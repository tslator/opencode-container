# Plan: config files for launcher options

## Motivation

Frequently-used launcher flags (`--herdr`, `--beads`, `--bdui`, `-w`,
`--memory`, ...) must be retyped on every invocation. The launcher already
supports env-var defaults for some of them (`OPENCODE_CONTAINER_HERDR`,
`MEMORY_LIMIT`, ...), but there is no file-based way to persist a preferred
option set, no per-project layering, and no env names for
`--websearch`/`--experimental`/`--host-access`.

Design goal: one flat `KEY=value` interface shared by flags, env vars, and
config files, with predictable precedence and zero new host dependencies
(no `jq`, no `python3`, no `source` of config content).

## Decisions

- **Format:** shell-style `KEY=value` (not INI). Flat keys only; keys mirror
  the env-var names exactly so there is one interface to document.
- **Project file name:** `opencode-container.conf` in the workspace (no
  leading dot).
- **Named profiles:** `--config NAME` maps to
  `~/.opencode-container/profiles/NAME.conf`; a value containing `/` is used
  as a path directly (relative or absolute, `~` expanded).
- **`$OPENCODE_CONTAINER_CONFIG`:** env var holding a *path* to the user
  default file; relocates `~/.opencode-container/launcher.conf` (standard
  Unix pattern, cf. `$GIT_CONFIG`). Optional to implement; the two
  auto-discovered files cover the core need.

## Precedence (highest wins)

```
CLI flags
  → --config FILE|NAME          (explicit profile)
  → $OPENCODE_CONTAINER_CONFIG  (relocated user default)
  → $PWD/opencode-container.conf        (per-project)
  → ~/.opencode-container/launcher.conf (user default)
  → environment variables
  → built-in defaults
```

A config file only sets a value that no higher tier has set. Because the CLI
parse loop runs last and overwrites unconditionally on match, "only set if
unset" logic is needed only between the file tiers and env vars.

## File format spec

Applies identically to `launcher.conf`, `opencode-container.conf`, and
profile files:

- `KEY=VALUE`, one per line; no spaces around `=` (trim them if present).
- `#` at start of line = comment; blank lines ignored.
- Values are literal strings: no quoting rules, no variable expansion, no
  command substitution (config is data, never executed).
- Unknown keys: warn to stderr, continue.

Recognized keys:

| Key | Equivalent flag |
| --- | --- |
| `OPENCODE_CONTAINER_HERDR=1` | `--herdr` |
| `OPENCODE_CONTAINER_BEADS=1` | `--beads` |
| `OPENCODE_CONTAINER_BDUI=1` | `--bdui` |
| `OPENCODE_CONTAINER_BDUI_PORT=N` | `--bdui-port N` |
| `OPENCODE_ENABLE_EXA=1` | `-w/--websearch` |
| `OPENCODE_EXPERIMENTAL=1` (+ `OPENCODE_ENABLE_EXPERIMENTAL_MODELS=1`) | `-e/--experimental` |
| `MEMORY_LIMIT=8g` | `--memory 8g` |
| `CPU_LIMIT=8` | `--cpus 8` |
| `OPENCODE_CONTAINER_HOST_ACCESS=1` | `--host-access` (new env name) |
| `OPENCODE_CONTAINER_DEVICES=/dev/ttyACM0` | `--device PATH` (comma-separated list) |

Example `~/.opencode-container/launcher.conf`:

```bash
# lines starting with # and blank lines are ignored
OPENCODE_CONTAINER_HERDR=1
OPENCODE_CONTAINER_BEADS=1
OPENCODE_ENABLE_EXA=1
MEMORY_LIMIT=8g
CPU_LIMIT=8
```

Example `$PWD/opencode-container.conf`:

```bash
OPENCODE_CONTAINER_BDUI=1
OPENCODE_CONTAINER_BDUI_PORT=3100
```

## Implementation (bin/opencode-container)

1. **Move `ocd_dir=` above the parse loop** (currently line 166) so config
   paths can be resolved during parsing.
2. **Refactor flag-only options to opt-in vars** so config values can be
   seeded and CLI flags override:
   - `-w/--websearch` → set `WEBSEARCH_OPTIN=1` instead of pushing
     `ENV_ARGS` immediately; build the `--env` args after parsing.
   - `-e/--experimental` → `EXPERIMENTAL_OPTIN=1`, same treatment.
   - `--host-access` → already `HOST_ACCESS`; add env default
     `OPENCODE_CONTAINER_HOST_ACCESS`.
3. **Pre-pass for `--config`:** scan `$@` for `--config VALUE` before the
   main loop, strip both words from `$@`, resolve to a path (name →
   `profiles/NAME.conf`; contains `/` → path). Error (exit 2) if the file
   does not exist.
4. **Loader function** `load_config FILE`: line loop (`while IFS= read -r`),
   skip blanks/comments, trim, `case` on known keys, set the corresponding
   var only when still unset (`[ -z "${VAR+x}" ]`). Warn on unknown keys.
   Never `source` the file.
5. **Call order** before the CLI parse loop:
   `load_config "$OPENCODE_CONTAINER_CONFIG"` (if set) →
   `load_config "$PWD/opencode-container.conf"` (if present) →
   `load_config "$ocd_dir/launcher.conf"` (if present) →
   `load_config "$CONFIG_FILE"` (explicit `--config`, wins over the above).
   Env-var seeding (`HERDR_OPTIN="${OPENCODE_CONTAINER_HERDR:-0}"` style)
   must run *after* the file tiers so files win over env, matching the
   precedence table; simplest is to have the loader write into a plain
   associative array and resolve tiers in one place.
6. **`init` subcommand:** seed `~/.opencode-container/launcher.conf` with a
   commented example (never overwrite) and create `profiles/`.
7. **`--print-config` flag (optional):** echo the effective merged options
   and which tier each came from; debug aid.

## Docs to update

- `usage()` heredoc: new `--config`, `--print-config`, project/user file
  paths, precedence summary, new env vars.
- Header comment block in `bin/opencode-container`.
- `README.md`: "Configuration files" section with the precedence table and
  key table.
- `AGENTS.md` distroless/env list if env vars are mentioned there.

## Tests

Extend `tests/integration/test_launcher.sh` (or a new `tests/integration/test_config.sh`):

- config file sets defaults; CLI flag overrides config file
- project file overrides user file; user file overrides env var
- `--config NAME` resolves under `profiles/`; `--config ./path` and
  `--config /abs/path` load directly; missing file exits 2
- unknown key warns but does not fail; comments/blank lines ignored
- `--websearch`/`--experimental`/`--host-access` still produce the same
  container args as before (regression)

## Rejected alternatives

- **INI with `[section]` profiles** — only pays off for multi-profile files;
  `profiles/` dir + flat files is simpler and equally effective.
- **Raw-flags file** (file contains `--herdr --beads -w`, prepended to
  `$@`) — zero new semantics, but no clean precedence and word-splitting
  hazards with spaces in paths.
- **Sourced shell file** — flexible, but executes arbitrary code and blurs
  config vs. script.
- **TOML/JSON** — need `python3`/`jq` on the host; overkill for ~10 flat keys.
- **Shell alias / exported env vars only** — works today for some flags, but
  per-machine, not shareable, no per-project layering, and doesn't cover
  `--websearch`/`--experimental`/`--host-access` until env names exist.
