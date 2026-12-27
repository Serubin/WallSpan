#!/bin/bash
# A render process ends with its parent or on SIGTERM, and refuses a job from another build.
#
# usage: Scripts/check-render-lifecycle.sh [path-to-wallspan]
set -uo pipefail

BIN="${1:-.build/debug/wallspan}"
[ -x "$BIN" ] || { echo "not executable: $BIN" >&2; exit 1; }
BIN="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"
export BIN

SCRATCH="$(mktemp -d)"
PIDS=()
cleanup() {
    local p
    for p in ${PIDS[@]+"${PIDS[@]}"}; do alive "$p" && kill -KILL "$p" 2>/dev/null; done
    exec 3>&- 2>/dev/null
    rm -rf "$SCRATCH"
}
trap cleanup EXIT

fails=0
ok()   { echo "  ok        $*"; }
fail() { echo "  FAIL      $*"; fails=$((fails + 1)); }

# Alive means running: a zombie awaiting its parent's wait has already ended.
alive() {
    local st
    st="$(ps -o stat= -p "$1" 2>/dev/null)"
    [ -n "$st" ] && [ "${st#Z}" = "$st" ]
}

# Waits up to 5 seconds for pid $1 to be an exec'd wallspan.
wait_exec() {
    local i
    for i in $(seq 1 100); do
        case "$(ps -o comm= -p "$1" 2>/dev/null)" in *wallspan*) return 0 ;; esac
        sleep 0.05
    done
    return 1
}

# Waits up to 3 seconds for pid $1 to be gone, sending $2 to it every 100 ms when given.
gone_within_3s() {
    local i
    for i in $(seq 1 30); do
        alive "$1" || return 0
        [ -n "${2:-}" ] && kill "-$2" "$1" 2>/dev/null
        sleep 0.1
    done
    ! alive "$1"
}

fifo="$SCRATCH/stdin"
mkfifo "$fifo"
export fifo
# Holds the write end open, so a child reading the FIFO neither gets EOF nor blocks the open.
exec 3<>"$fifo"

echo "parent death:"
sh -c '"$BIN" _render-dynamic <"$fifo"; :' &
shell=$!; PIDS+=("$shell"); disown "$shell"
child=""
for _ in $(seq 1 100); do
    child="$(pgrep -P "$shell" | head -1)"
    [ -n "$child" ] && break
    sleep 0.05
done
if [ -z "$child" ]; then
    fail "the shell never started a child"
else
    PIDS+=("$child")
    if ! wait_exec "$child"; then
        fail "the child never became wallspan"
    else
        kill -KILL "$shell" 2>/dev/null
        if gone_within_3s "$child"; then ok "child $child ended within 3 s of its parent being killed"
        else fail "child $child outlived its parent"; fi
    fi
fi

echo "inherited SIG_IGN:"
sh -c 'trap "" TERM; exec "$BIN" _render-dynamic' <"$fifo" &
pid=$!; PIDS+=("$pid"); disown "$pid"
if ! wait_exec "$pid"; then
    fail "the process never became wallspan"
elif gone_within_3s "$pid" TERM; then
    ok "child $pid ended on SIGTERM although it started with SIGTERM ignored"
else
    fail "child $pid ignored SIGTERM"
fi

echo "foreign build:"
for job in '{"build":"00000000-0000-0000-0000-000000000000"}' '{}'; do
    out="$(printf '%s' "$job" | "$BIN" _render-dynamic 2>/dev/null)"; rc=$?
    if [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q '"code":"binary_replaced"'; then
        ok "refused $job with binary_replaced"
    else
        fail "$job: exit $rc: $out"
    fi
done

if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed"; exit 1; fi
echo "render lifecycle ok"
