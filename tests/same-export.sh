#!/bin/sh
# tests/same-export.sh
#
# maia-export and setup/import-ssh.sh are Maia's own, and here as copies, so
# that they are at hand before any image is built. ./install --import uses them
# as well as ./maia-setup --import: they have to be the files of the Maia source
# that the Dockerfile names (MAIA_REPO, MAIA_REF). Needs git and the network.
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
status=0
for pair in maia-export:maia-export frontend/import-ssh.sh:setup/import-ssh.sh; do
    theirs=${pair%%:*} ours=${pair#*:}
    if ! git -C "$work/source" show "FETCH_HEAD:$theirs" >"$work/theirs" 2>/dev/null; then
        echo "ok   - $repo at $ref has no $theirs: nothing to compare"
    elif cmp -s "$work/theirs" "$root/$ours"; then
        echo "ok   - $ours is the one of $repo at $ref"
    else
        echo "FAIL - $ours is not $theirs of $repo at $ref. A change to it goes there first; then the copy here and MAIA_REF follow."
        diff "$work/theirs" "$root/$ours" | head -n 40 || true
        status=1
    fi
done
exit "$status"
