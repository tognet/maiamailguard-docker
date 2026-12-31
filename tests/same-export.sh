#!/bin/sh
# tests/same-export.sh
#
# maia-export is Maia's own, and here as a copy, so that it is at hand before
# any image is built. Both ./install --import and ./maia-setup --import read
# what it writes: the copy has to be the file of the Maia source that the
# Dockerfile names (MAIA_REPO, MAIA_REF). Needs git and the network.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
arg() { sed -n "s/^ARG $1=//p" "$root/Dockerfile" | head -n 1; }
repo=$(arg MAIA_REPO) ref=$(arg MAIA_REF)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git init -q "$work/source"
n=1
until git -C "$work/source" fetch -q --depth 1 "$repo" "$ref"; do
    [ $n -lt 5 ] || { echo "FAIL - $repo could not be fetched"; exit 1; }
    sleep $((n * 5)); n=$((n + 1))
done
if ! git -C "$work/source" show FETCH_HEAD:maia-export >"$work/theirs" 2>/dev/null; then
    echo "ok   - $repo at $ref has no maia-export: nothing to compare"
elif cmp -s "$work/theirs" "$root/maia-export"; then
    echo "ok   - maia-export is the one of $repo at $ref"
else
    echo "FAIL - maia-export is not the one of $repo at $ref. A change to it goes there first; then the copy here and MAIA_REF follow."
    diff "$work/theirs" "$root/maia-export" | head -n 40
    exit 1
fi
