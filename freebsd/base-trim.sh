#!/bin/sh
# Used while the FreeBSD images are built (the base-root stage of
# Containerfile.freebsd): removes the packages named in base-remove.list from
# the base system under ROOT, and nothing else. A listed package that a
# package not listed depends on stays, and the log says which and why: what
# is not listed is never removed. The C.UTF-8 locale, which Maia's scripts
# run in, is kept.
#   base-trim.sh ROOT LIST
set -eu
root=$1
list=$2
die() { echo "maia: $*" >&2; exit 1; }
p() { pkg --rootdir "$root" "$@"; }

want=""
while read -r name; do
    case "$name" in '' | '#'*) continue ;; esac
    if p info -e "$name"; then
        want="$want $name "
    else
        echo "maia: $name is not installed"
    fi
done <"$list"

for name in $want; do
    echo "maia: $name: needed by: $(p query '%rn' "$name" | tr '\n' ' ')"
done

# Drop what something outside the list depends on, until nothing changes:
# a package kept keeps what it depends on in turn.
changed=1
while [ "$changed" = 1 ]; do
    changed=0
    for name in $want; do
        for user in $(p query '%rn' "$name"); do
            case "$want" in *" $user "*) continue ;; esac
            echo "maia: keeping $name: $user depends on it"
            want=$(echo "$want" | sed "s/ $name / /")
            changed=1
            break
        done
    done
done
want=$(echo "$want" | tr -s ' ' | sed 's/^ //; s/ $//')
[ -n "$want" ] || { echo "maia: nothing to remove"; exit 0; }

# A package set is vital: pkg removes it only once it is not. pkg set does
# not follow --rootdir, so it is pointed at ROOT's package database itself.
# (Clearing the flag of a package that does not have it changes nothing.)
for name in $want; do
    pkg -o PKG_DBDIR="$root/var/db/pkg" set -y -v 0 "$name" >/dev/null
done

# plan NAME...: what pkg would remove for NAME...; sets $plan and $removed.
plan() {
    plan=$(p delete -n -y "$@" 2>&1) || { echo "$plan"; die "pkg cannot remove $*"; }
    removed=$(echo "$plan" | awk '/to be REMOVED/ { p = 1; next } p && /^[[:space:]]+[^[:space:]]+:/ { n = $1; sub(":", "", n); print n; next } p && /^[^[:space:]]/ { p = 0 }' | sort)
}
# outside: what of $removed is not in $want.
outside() { echo "$removed" | grep -v -x -F "$(echo "$want" | tr ' ' '\n')" || true; }
# shellcheck disable=SC2086
plan $want
# Still held as vital: a set has no files and nothing depends on it, so -f,
# which pkg takes for a vital package, removes it alone.
if echo "$plan" | grep -q '(vital)'; then
    for name in $want; do
        case "$name" in
            FreeBSD-set-*)
                [ -z "$(p query '%rn' "$name")" ] || continue
                p delete -f -y "$name"
                echo "maia: removed $name with -f: pkg held it as vital"
                want=$(echo " $want " | sed "s/ $name / /; s/^ //; s/ $//")
                ;;
        esac
    done
fi

# pkg also ties packages together by the libraries one needs from another,
# which the dependencies above do not show. Each listed package on its own:
# one whose removal takes a package not listed with it stays, until nothing
# changes.
changed=1
while [ "$changed" = 1 ]; do
    changed=0
    for name in $want; do
        plan "$name"
        extra=$(outside)
        [ -n "$extra" ] || continue
        echo "maia: keeping $name: pkg would also remove $(echo "$extra" | tr '\n' ' ')"
        want=$(echo " $want " | sed "s/ $name / /; s/^ //; s/ $//")
        changed=1
    done
done
[ -n "$want" ] || { echo "maia: nothing to remove"; exit 0; }
# shellcheck disable=SC2086
plan $want

# What pkg would remove is the list, and nothing more.
extra=$(outside)
left=$(echo "$want" | tr ' ' '\n' | grep -v -x -F "$removed" || true)
if [ -n "$extra" ] || [ -n "$left" ]; then
    echo "$plan"
    [ -z "$extra" ] || die "pkg would also remove: $(echo "$extra" | tr '\n' ' ')"
    die "pkg would leave in place: $(echo "$left" | tr '\n' ' ')"
fi

# C.UTF-8 belongs to FreeBSD-locales, and goes with it unless kept aside.
keep=usr/share/locale/C.UTF-8
saved=""
if [ -d "$root/$keep" ]; then
    saved=$(mktemp)
    tar -C "$root" -cf "$saved" "$keep"
fi
# shellcheck disable=SC2086
p delete -y $want
if [ -n "$saved" ]; then
    [ -d "$root/$keep" ] || { tar -C "$root" -xpf "$saved"; echo "maia: kept $keep"; }
    rm -f "$saved"
fi
echo "maia: removed from the base system: $(echo "$removed" | tr '\n' ' ')"
