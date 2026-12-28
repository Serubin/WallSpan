#!/bin/bash
# Lists workflow files a commit adds or changes relative to a base revision, as GitHub's release rule counts them.
#
# usage: Scripts/check-workflow-drift.sh --base REV SHA
#
# Exit 0 and no output: none. Exit 1: the paths, one per line. Exit 2: usage or git error.
set -euo pipefail

BASE=""
SHA=""

die() { echo "check-workflow-drift.sh: $*" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --base) [ $# -ge 2 ] || die "--base needs a revision"; BASE="$2"; shift 2 ;;
        -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
        -*) die "unknown option: $1" ;;
        *) [ -z "$SHA" ] || die "unexpected argument: $1"; SHA="$1"; shift ;;
    esac
done

[ -n "$BASE" ] || die "--base is required"
[ -n "$SHA" ] || die "a commit is required"
case "$BASE" in -*) die "--base must not start with -" ;; esac

BASE_SHA="$(git rev-parse --verify --quiet "$BASE^{commit}")" || die "cannot resolve base: $BASE"
COMMIT="$(git rev-parse --verify --quiet "$SHA^{commit}")" || die "cannot resolve commit: $SHA"

# Two-tree diff against the branch tip, not the merge-base. Renames count as additions;
# only pure deletions are dropped.
DRIFT="$(git diff --name-only --no-renames --diff-filter=d "$BASE_SHA" "$COMMIT" -- .github/workflows/)" \
    || die "git diff failed"

if [ -n "$DRIFT" ]; then
    printf '%s\n' "$DRIFT"
    exit 1
fi
