#!/bin/bash
# Checks check-workflow-drift.sh offline, against a throwaway repo.
#
# usage: Scripts/test-workflow-drift.sh
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/check-workflow-drift.sh"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
fails=0

# No user's signing setup or commit-msg hook may reach the fixture commits.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c commit.gpgsign=false -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@example.invalid "$@"; }

cd "$SCRATCH" && g init -q -b main repo && cd repo || exit 1
mkdir -p .github/workflows src
echo a > .github/workflows/release.yml
echo a > .github/workflows/tap.yml
echo a > src/file
echo a > moved
g add -A && g commit -q -m base
BASE="$(git rev-parse HEAD)"

# variant NAME COMMANDS...: a commit off the base with the commands applied.
variant() {
    local name="$1"; shift
    g checkout -q -b "$name" "$BASE"
    "$@"
    g add -A && g commit -q --allow-empty -m "$name"
    git rev-parse HEAD
}

# expect NAME WANT [OUTPUT_PATTERN] -- ARGS...: WANT is the exit code.
expect() {
    local name="$1" want="$2" pattern="$3"; shift 4
    local out got
    out="$("$SCRIPT" "$@" 2>/dev/null)"; got=$?
    if [ "$got" = "$want" ] && { [ -z "$pattern" ] || grep -Fxq -- "$pattern" <<<"$out"; }; then
        echo "  ok    $name -> $got"
    else
        echo "  FAIL  $name -> $got [$out], expected $want ${pattern:+containing $pattern}"
        fails=$((fails + 1))
    fi
}

same="$(variant same true)"
outside="$(variant outside sh -c 'echo b > src/file')"
modified="$(variant modified sh -c 'echo b > .github/workflows/release.yml')"
added="$(variant added sh -c 'echo b > .github/workflows/new.yml')"
renamed="$(variant renamed git mv moved .github/workflows/moved.yml)"
mode="$(variant mode chmod +x .github/workflows/tap.yml)"
symlink="$(variant symlink sh -c 'rm .github/workflows/tap.yml && ln -s release.yml .github/workflows/tap.yml')"
nested="$(variant nested sh -c 'mkdir -p .github/workflows/sub && echo b > .github/workflows/sub/x.yml')"
deleted="$(variant deleted git rm -q .github/workflows/tap.yml)"

expect "identical workflow files" 0 "" -- --base "$BASE" "$same"
expect "file outside workflows changed" 0 "" -- --base "$BASE" "$outside"
expect "workflow modified" 1 .github/workflows/release.yml -- --base "$BASE" "$modified"
expect "workflow added" 1 .github/workflows/new.yml -- --base "$BASE" "$added"
expect "file renamed into workflows" 1 .github/workflows/moved.yml -- --base "$BASE" "$renamed"
expect "workflow mode changed" 1 .github/workflows/tap.yml -- --base "$BASE" "$mode"
expect "workflow replaced by symlink" 1 .github/workflows/tap.yml -- --base "$BASE" "$symlink"
expect "nested workflow added" 1 .github/workflows/sub/x.yml -- --base "$BASE" "$nested"
expect "workflow only deleted" 0 "" -- --base "$BASE" "$deleted"
expect "unknown commit" 2 "" -- --base "$BASE" 0000000000000000000000000000000000000000
expect "unknown base" 2 "" -- --base 0000000000000000000000000000000000000000 "$same"
expect "missing commit" 2 "" -- --base "$BASE"
expect "missing base" 2 "" -- "$same"
expect "no arguments" 2 "" --
expect "commit starting with -" 2 "" -- --base "$BASE" --output=x
expect "base starting with -" 2 "" -- --base -x "$same"

if [ "$fails" -gt 0 ]; then
    echo "$fails check-workflow-drift check(s) failed" >&2
    exit 1
fi
echo "check-workflow-drift ok"
