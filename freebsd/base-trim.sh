#!/bin/sh
# Used while the FreeBSD images are built (the base-root stage of
# Containerfile.freebsd): removes the packages named in base-remove.list from
# the base system under ROOT, and nothing else. pkg would also remove what
# depends on them; when that is more than the list, this stops and says
# what, so that a package that depends on one of them is never removed
# unnoticed. The C.UTF-8 locale, which Maia's scripts run in, is kept.
#   base-trim.sh ROOT LIST
set -eu
root=$1
list=$2
die() { echo "maia: $*" >&2; exit 1; }

want=""
while read -r p; do
    case "$p" in '' | '#'*) continue ;; esac
    if pkg --rootdir "$root" info -e "$p"; then
        want="$want $p"
    else
        echo "maia: $p is not installed"
    fi
done <"$list"
[ -n "$want" ] || exit 0

# What pkg would remove: the list, and whatever depends on it.
# shellcheck disable=SC2086
plan=$(pkg --rootdir "$root" delete -n -y $want 2>&1) || { echo "$plan"; die "pkg cannot remove these"; }
removed=$(echo "$plan" | awk '/to be REMOVED/ { p = 1; next } p && /^[[:space:]]+[^[:space:]]+:/ { n = $1; sub(":", "", n); print n; next } p && /^[^[:space:]]/ { p = 0 }' | sort)
extra=$(echo "$removed" | grep -v -x -F "$(echo "$want" | tr ' ' '\n' | sed '/^$/d')" || true)
if [ -n "$extra" ]; then
    echo "$plan"
    die "removing base-remove.list would also remove: $(echo "$extra" | tr '\n' ' '); they depend on what is listed; keep it, or list them too."
fi
[ -n "$removed" ] || { echo "$plan"; die "pkg plans to remove nothing; its output has changed"; }

# C.UTF-8 belongs to FreeBSD-locales, and goes with it unless kept aside.
keep=usr/share/locale/C.UTF-8
saved=""
if [ -d "$root/$keep" ]; then
    saved=$(mktemp)
    tar -C "$root" -cf "$saved" "$keep"
fi
# shellcheck disable=SC2086
pkg --rootdir "$root" delete -y $want
if [ -n "$saved" ]; then
    [ -d "$root/$keep" ] || { tar -C "$root" -xpf "$saved"; echo "maia: kept $keep"; }
    rm -f "$saved"
fi
echo "maia: removed from the base system: $(echo "$removed" | tr '\n' ' ')"
