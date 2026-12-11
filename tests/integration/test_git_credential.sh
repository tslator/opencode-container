#!/usr/bin/env bash
# Host-side tests for the git credential helper (rootfs/usr/local/bin/
# git-credential-opencode). Exercises the helper directly with a POSIX shell
# (dash when available — the distroless image only ships /bin/sh) and a
# GITHUB_TOKEN_FILE pointing at a temp file instead of /run/secrets.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPER="$ROOT_DIR/rootfs/usr/local/bin/git-credential-opencode"
SHELL_BIN="$(command -v dash 2>/dev/null || command -v sh)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT

printf 'ghp_testtoken' > "$TEST_DIR/github_token"

fails=0
# check NAME CMD... — PASS when CMD exits 0.
check() {
    local name="$1"; shift
    if "$@" >/dev/null 2>&1; then
        echo "PASS: $name"
    else
        echo "FAIL: $name"
        fails=$((fails + 1))
    fi
}

# ask OP TOKEN_FILE [ENV=VAL...] — run the helper for WANT_HOST, print stdout.
ask() {
    local op="$1" token_file="$2"; shift 2
    printf 'protocol=https\nhost=%s\n\n' "${WANT_HOST:-github.com}" \
      | env GITHUB_TOKEN_FILE="$token_file" "$@" "$SHELL_BIN" "$HELPER" "$op"
}

# --- get for github.com serves username + token ---------------------------------
out="$(ask get "$TEST_DIR/github_token")"
check "get github.com emits username" \
    test "$(printf '%s\n' "$out" | sed -n '1p')" = "username=x-access-token"
check "get github.com emits token as password" \
    test "$(printf '%s\n' "$out" | sed -n '2p')" = "password=ghp_testtoken"
check "token emitted without trailing newline" \
    test "$(printf '%s\n' "$out" | grep -c '')" -eq 2

# --- other hosts get nothing ------------------------------------------------------
out="$(WANT_HOST=gitlab.com; ask get "$TEST_DIR/github_token")"
check "get for other host is silent" test -z "$out"

# --- store/erase are no-ops --------------------------------------------------------
check "store is a no-op" test -z "$(ask store "$TEST_DIR/github_token")"
check "erase is a no-op" test -z "$(ask erase "$TEST_DIR/github_token")"
check "missing op is a no-op" test -z "$(ask "" "$TEST_DIR/github_token")"

# --- missing or empty token file stays silent ---------------------------------------
check "missing token file is silent" test -z "$(ask get "$TEST_DIR/nonexistent")"
: > "$TEST_DIR/empty_token"
check "empty token file is silent" test -z "$(ask get "$TEST_DIR/empty_token")"

# --- GITHUB_CREDENTIAL_HOST retargets (GHE) ------------------------------------------
out="$(WANT_HOST=ghe.example.com; ask get "$TEST_DIR/github_token" GITHUB_CREDENTIAL_HOST=ghe.example.com)"
check "GITHUB_CREDENTIAL_HOST serves the GHE host" \
    test "$(printf '%s\n' "$out" | sed -n '2p')" = "password=ghp_testtoken"
out="$(WANT_HOST=github.com; ask get "$TEST_DIR/github_token" GITHUB_CREDENTIAL_HOST=ghe.example.com)"
check "retargeted helper ignores github.com" test -z "$out"

# --- trailing newline in the token file is stripped -----------------------------------
printf 'ghp_testtoken\n\n' > "$TEST_DIR/github_token_nl"
out="$(ask get "$TEST_DIR/github_token_nl")"
check "trailing newlines stripped from token file" \
    test "$(printf '%s\n' "$out" | sed -n '2p')" = "password=ghp_testtoken"

# --- stdin without terminating blank line (EOF-terminated) still answers --------------
out="$(printf 'protocol=https\nhost=github.com\n' \
  | env GITHUB_TOKEN_FILE="$TEST_DIR/github_token" "$SHELL_BIN" "$HELPER" get)"
check "EOF-terminated attribute stream works" \
    test "$(printf '%s\n' "$out" | sed -n '2p')" = "password=ghp_testtoken"

[ "$fails" -eq 0 ] || { echo "git credential helper: $fails check(s) failed" >&2; exit 1; }
echo "git credential helper checks passed"
