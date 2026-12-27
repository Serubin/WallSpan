#!/bin/bash
# A refused `apply` must leave state.json alone: absent stays absent, an existing one stays byte-identical.
#
# usage: Scripts/check-apply-refusal.sh [path-to-wallspan]
set -uo pipefail

BIN="${1:-.build/debug/wallspan}"
[ -x "$BIN" ] || { echo "not executable: $BIN" >&2; exit 1; }
BIN="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
export CFFIXED_USER_HOME="$SCRATCH" HOME="$SCRATCH"

STATE_DIR="$SCRATCH/Library/Application Support/wallspan"
STATE="$STATE_DIR/state.json"
BAD="$SCRATCH/bad.png"
printf 'notapng' > "$BAD"

fails=0
check() {
    if [ "$2" = 0 ]; then echo "  ok        $1"; else echo "  FAIL      $1"; fails=$((fails + 1)); fi
}

# Without a display the refusal would be no_displays, which proves nothing about state.
refuse() {
    out="$("$BIN" apply "$BAD" --json 2>&1)"; rc=$?
    [ "$rc" -ne 0 ];                                   check "$1: exits non-zero (exit $rc)" $?
    printf '%s' "$out" | grep -q '"internal_error"';   check "$1: error code is internal_error" $?
    printf '%s' "$out" | grep -q 'image has no readable dimensions'
    check "$1: refused for the undecodable image" $?
}

refuse "no state.json"
[ ! -e "$STATE" ]; check "no state.json: still absent" $?

mkdir -p "$STATE_DIR"
printf '%s' '{"originalWallpaper":[{"displayID":1,"path":"/before.png"}]}' > "$STATE"
cp "$STATE" "$SCRATCH/state.before"
refuse "seeded state.json"
cmp -s "$STATE" "$SCRATCH/state.before"; check "seeded state.json: byte-identical" $?

if [ "$fails" -ne 0 ]; then
    printf '%s\n' "$out" | head -5 | sed 's/^/            /'
    exit 1
fi
echo "apply refusal ok"
