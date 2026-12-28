#!/usr/bin/env bash
# Builds everything and runs the tests, with as little compute as possible when several checkouts of this
# repository are being worked on at once.
#
#   scripts/check.sh                  build with warnings as errors, then run every test
#   scripts/check.sh --filter Walk    any `swift test` arguments; the result is not remembered
#   scripts/check.sh --force          run even if exactly these files already passed
#
# - One check at a time on this Mac. Others wait: builds that overlap slow each other down far more.
# - Always the same build flags, because changing them recompiles everything.
# - A full pass is remembered by the content of the files, so other checkouts and reviewers of the same code
#   get the answer at once. Failures are never remembered.
set -euo pipefail

cd "$(dirname "$0")/.."
cache="${SWEEPIT_CHECK_CACHE:-$HOME/Library/Caches/sweepit-check}"
mkdir -p "$cache"

force=""
if [[ "${1:-}" == "--force" ]]; then
    force=1
    shift
fi

# Tracked, changed and new files alike, plus the compiler. Leaves the real git index alone.
fingerprint() {
    local index
    index="$(mktemp -t sweepit-check)"
    cp "$(git rev-parse --git-path index)" "$index"
    GIT_INDEX_FILE="$index" git add -A -- Sources Tests Package.swift Package.resolved scripts/check.sh
    {
        GIT_INDEX_FILE="$index" git ls-files -s -- Sources Tests Package.swift Package.resolved scripts/check.sh
        xcrun swift --version 2>/dev/null
        sw_vers -buildVersion
    } | shasum -a 256 | cut -d' ' -f1
    rm -f "$index"
}

print_known_pass() {
    [[ $# -eq 1 && -z "$force" && -f "$cache/$1" ]] || return 1
    echo "Already passed with exactly these files: $(cat "$cache/$1")"
    echo "Run scripts/check.sh --force to test again."
}

if [[ $# -eq 0 ]]; then
    before="$(fingerprint)"
    if print_known_pass "$before"; then exit 0; fi
fi

# The system releases the lock when this process ends, however it ends.
# Perl, because waiting with `lockf` on an open file keeps a CPU core busy.
lock() { perl -MFcntl=:flock -e 'open(my $f, ">&=", 9) or die $!; exit(flock($f, eval shift) ? 0 : 1)' "$1"; }
exec 9>>"$cache/lock"
if ! lock 'LOCK_EX | LOCK_NB'; then
    echo "Waiting for another check on this Mac to finish…"
    lock LOCK_EX
    # It may have been checking the same files.
    if [[ $# -eq 0 ]] && print_known_pass "$before"; then exit 0; fi
fi

# 9>&-: build helpers that outlive this script must not keep the lock.
swift test --disable-index-store -Xswiftc -warnings-as-errors "$@" 9>&-

if [[ $# -eq 0 && "$(fingerprint)" == "$before" ]]; then
    echo "$(date '+%Y-%m-%d %H:%M'), commit $(git rev-parse --short HEAD), in $PWD" > "$cache/$before"
    find "$cache" -type f -mtime +14 ! -name lock -delete
fi
