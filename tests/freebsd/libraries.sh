#!/bin/sh
# Every program in Maia's FreeBSD images finds the libraries it loads, run
# after the tests that build them (.github/workflows/freebsd.yml): the base
# system they share is FreeBSD's image without the packages in
# freebsd/base-remove.list, and a program that needed one of those would
# fail only when it runs.
#
#   1  in each image, ldd finds every library of every program and shared
#      library, base system and /usr/local alike
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

results=""
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; results="$results
ok   - $*"; }
fail() { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; failures=$((failures + 1)); }
show() { sed 's/^/     /'; }

# Known, and not used by Maia: clamav-milter, which ClamAV's package
# installs, needs Sendmail's libmilter, which no FreeBSD image of the base
# system has. Maia's filter is maiad, not the milter.
known='/usr/local/sbin/clamav-milter: libmilter.so'

note "1. Libraries of every program"
for image in maia-database maia-cron maia-web maia-scan maia-mx; do
    if ! podman image exists "localhost/$image"; then
        fail "$image: no image (its test did not build it)"
        continue
    fi
    # shellcheck disable=SC2016 # the script runs in the container
    out=$(timeout --foreground -k 10 900 podman run --rm --entrypoint /bin/sh "localhost/$image" -c '
        n=$(find /bin /sbin /lib /libexec /usr/bin /usr/sbin /usr/lib /usr/libexec /usr/local \
                -type f \( -perm -100 -o -name "*.so*" \) | tee /tmp/files | wc -l)
        echo "files $n"
        tr "\n" "\0" </tmp/files | xargs -0 ldd 2>/dev/null \
            | awk "/:\$/ { f = \$0 } / not found/ { print \"missing\", f, \$1 }"' 2>&1)
    status=$?
    files=$(echo "$out" | awk '$1 == "files" { print $2 }')
    missing=$(echo "$out" | grep '^missing ' | sed 's/^missing //' | grep -v -F "$known" || true)
    if [ "$status" != 0 ] || [ -z "$files" ]; then
        echo "$out" | tail -n 5 | show
        fail "$image: ldd did not finish (exit $status)"
    elif [ -n "$missing" ]; then
        echo "$missing" | head -n 20 | show
        fail "$image: $(echo "$missing" | wc -l | tr -d ' ') libraries not found"
    else
        ok "$image: every library found, for $files files"
    fi
done

note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
