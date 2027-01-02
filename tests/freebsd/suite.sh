#!/bin/sh
# tests/freebsd/suite.sh KIND
#
# The test suite of the Linux images, tests/run.sh, on FreeBSD: with Podman
# and the FreeBSD images (Containerfile.freebsd), against the database KIND
# that run.sh takes (maia-database, mariadb, postgres, postgres-text).
# tests/platform.sh has what differs between the two systems.
#
# For a fresh FreeBSD machine that is thrown away afterwards, such as the
# virtual machine of the "freebsd" workflow: run as root, from the top of the
# source tree, after a ZFS dataset is mounted at /var/db/containers (the
# workflow makes one).
#
#   1  the host: freebsd/host-setup.sh, and what the suite needs besides:
#      bash, curl, Python, and GNU's tools, which the suite is written for
#   2  the images, built under the names run.sh uses (maia-web:ci and so
#      on), and the suite's own helper images (tests/freebsd/Containerfile.test);
#      for maia-database also the filter with DCC built in (maia-scan-dcc:ci),
#      as the Linux workflow builds it
#   3  what the Maia source provides, as the Linux workflow works it out
#   4  tests/run.sh KIND, with watch.sh beside it: when the tests have been
#      quiet for six minutes, that shows what the machine is doing and ends
#      them (MAIA_TESTS_QUIET_LIMIT, in seconds, sets another limit)
#
# MAIA_REPO and MAIA_REF, when set, build from that Maia source in place of
# the pinned one. MAIA_FREEBSD_PKG_MIRROR, when set, is the package mirror
# every image is built with (freebsd/pkg-mirrors.sh finds the fastest). MAIA_TESTS_STRICT is 1 for the pinned source unless set:
# a test left out because the Maia source lacks what it tests fails the run.
#
# The exit status is run.sh's: the number of its failures, or 1 when the
# host or an image could not be made, or the tests were ended for hanging.
set -u

kind=${1:?usage: tests/freebsd/suite.sh maia-database|mariadb|postgres|postgres-text}
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d /tmp/suite.XXXXXX)
trap 'rm -rf "$work"' EXIT

note() { printf '\n=== %s\n' "$*"; }
show() { sed 's/^/     /'; }
now() { date +%s; }
start=$(now)

# --- 1 ------------------------------------------------------------------------------------
note "1. The host"
if ! sh "$root/freebsd/host-setup.sh" >"$work/host-setup.log" 2>&1; then
    tail -n 30 "$work/host-setup.log" | show
    echo "FAIL - freebsd/host-setup.sh"
    exit 1
fi
grep '^maia-host:' "$work/host-setup.log" | tail -n 6 | show
if ! pkg install -y bash curl python3 coreutils gsed gnugrep findutils >"$work/pkg.log" 2>&1; then
    tail -n 20 "$work/pkg.log" | show
    echo "FAIL - the packages the suite needs"
    exit 1
fi
podman --version | show
echo "     bash $(bash -c 'echo $BASH_VERSION'), $(python3 --version), $(gsed --version | head -n 1)"
service maia_healthchecks status | show

# --- 2 ------------------------------------------------------------------------------------
note "2. The images"
source_args=""
if [ -n "${MAIA_REPO:-}" ]; then source_args="--build-arg MAIA_REPO=$MAIA_REPO"; fi
if [ -n "${MAIA_REF:-}" ]; then source_args="$source_args --build-arg MAIA_REF=$MAIA_REF"; fi
if [ -n "$source_args" ]; then
    echo "     building from:$source_args"
else
    grep -E '^ARG MAIA_(REPO|REF)=' "$root/Containerfile.freebsd" | show
fi
echo "     packages from: ${MAIA_FREEBSD_PKG_MIRROR:-pkg.FreeBSD.org} (MAIA_FREEBSD_PKG_MIRROR)"
# The helper images' context: the repository's .dockerignore leaves tests out.
helpers=$work/helpers
mkdir -p "$helpers"
cp "$root/freebsd/pkg-repos.conf" "$root/freebsd/pkg-mirror.sh" "$root/tests/freebsd/helpers/"* "$helpers/"
# FreeBSD's maia-mx reads one kind of database, the one it is built for
# (postfix-mysql or postfix-pgsql; Debian's reads both): this run's.
case "$kind" in
    postgres*) mx_args="--build-arg MAIA_DB_TYPE=pgsql" ;;
    *) mx_args="--build-arg MAIA_DB_TYPE=mysql" ;;
esac
# build FILE TARGET MINUTES [CONTEXT]: one image, as TARGET:ci.
build() {
    _t=$(now)
    _args=$source_args
    if [ "$2" = maia-mx ]; then _args="$_args $mx_args"; fi
    # shellcheck disable=SC2086  # the build arguments are meant to be split
    if (cd "$root" && timeout -k 10 $(($3 * 60)) podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f "$1" \
            $_args --target "$2" -t "$2:ci" "${4:-.}") >"$work/build-$2.log" 2>&1; then
        echo "     $2: built in $(($(now) - _t)) s"
    else
        tail -n 40 "$work/build-$2.log" | show
        echo "FAIL - $2 does not build"
        exit 1
    fi
}
for target in maia-database maia-mx maia-web maia-cron maia-scan; do
    build Containerfile.freebsd "$target" 40
done
# The helpers take one to six minutes, but up to 30 are allowed: FreeBSD's
# PostgreSQL package alone brings LLVM and GCC (some 460 MB), and a slow
# package mirror is not a failure of what is tested.
build tests/freebsd/Containerfile.test maia-test-python 30 "$helpers"
build tests/freebsd/Containerfile.test maia-test-dovecot 30 "$helpers"
case "$kind" in
    mariadb) build tests/freebsd/Containerfile.test maia-test-mariadb 30 "$helpers" ;;
    postgres*) build tests/freebsd/Containerfile.test maia-test-postgres 30 "$helpers" ;;
esac
# The filter once more with DCC built in, the way someone can build it for
# their own use, for run.sh's DCC tests (with maia-database, as on Linux).
# DCC's source comes from its authors' site while building: when that cannot
# be reached, run.sh says DCC was not tested and goes on. A build that fails
# for any other reason fails the suite.
if [ "$kind" = maia-database ]; then
    # FreeBSD's package repository has no DCC: its license keeps the port
    # (mail/dcc-dccd) from being built into packages.
    echo "     FreeBSD's packages named dcc*: $(pkg search -q -x '^dcc' 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"
    _t=$(now)
    # shellcheck disable=SC2086  # the build arguments are meant to be split
    if (cd "$root" && timeout -k 10 1800 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
            $source_args --build-arg MAIA_BUILD_DCC=1 --target maia-scan -t maia-scan-dcc:ci .) \
            >"$work/build-maia-scan-dcc.log" 2>&1; then
        echo "     maia-scan with DCC: built in $(($(now) - _t)) s"
        grep -e '^maia: this image has DCC' -e '^[0-9]*\.[0-9]*\.[0-9]*$' "$work/build-maia-scan-dcc.log" | sort -u | show
    elif grep -q '^fetch: .*dcc' "$work/build-maia-scan-dcc.log"; then
        grep '^fetch: ' "$work/build-maia-scan-dcc.log" | show
        echo "     DCC's source could not be downloaded: run.sh says DCC is not tested"
    else
        tail -n 40 "$work/build-maia-scan-dcc.log" | show
        echo "FAIL - maia-scan with DCC does not build"
        exit 1
    fi
    SCAN_DCC_IMAGE=maia-scan-dcc:ci
    export SCAN_DCC_IMAGE
fi
grep -h -e '^package: ' -e '^maia: ' "$work"/build-maia-*.log | sort -u | show
podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' | grep ':ci ' | show

# --- 3 ------------------------------------------------------------------------------------
note "3. What the Maia source provides"
if [ -z "${MAIA_TESTS_STRICT:-}" ]; then
    if [ -z "$source_args" ]; then MAIA_TESTS_STRICT=1; else MAIA_TESTS_STRICT=0; fi
fi
export MAIA_TESTS_STRICT
echo "     MAIA_TESTS_STRICT=$MAIA_TESTS_STRICT"
sevenzip=$(podman run --rm --entrypoint sh maia-scan:ci -c 'grep -c "^[$]sevenzip" /usr/share/maia/maiad.conf.tmpl' || true)
bytea=$(podman run --rm --entrypoint sh maia-web:ci -c 'grep -c STRINGIFY_FETCHES /var/www/maia/maia_db.php' || true)
podman run --rm --entrypoint sh maia-scan:ci -c \
    'ls -l /usr/local/bin/unrar /usr/local/bin/7z* 2>/dev/null; file --version | head -n 1; perl -T -c /usr/local/sbin/maiad; cat /usr/share/maia/upstream-source 2>/dev/null' 2>&1 | show
if [ "${sevenzip:-0}" -ge 1 ]; then
    SCAN_7ZIP_IMAGE=maia-scan:ci; export SCAN_7ZIP_IMAGE
    echo "     maiad has the 7-Zip decoder"
else
    echo "     maiad has no 7-Zip decoder: that test is left out"
fi
if [ "${bytea:-0}" -ge 1 ]; then
    WEB_FORK_IMAGE=maia-web:ci; export WEB_FORK_IMAGE
    echo "     the web interface reads bytea"
else
    echo "     the web interface does not read bytea: that test is left out"
fi
if [ "$MAIA_TESTS_STRICT" = 1 ] && { [ "${sevenzip:-0}" -lt 1 ] || [ "${bytea:-0}" -lt 1 ]; }; then
    echo "FAIL - the Maia source is expected to have both"
    exit 1
fi

# --- 4 ------------------------------------------------------------------------------------
note "4. tests/run.sh $kind"
echo "     $(($(now) - start)) s so far"
t=$(now)
# The output goes through a pipe into a file as well, for watch.sh, so
# run.sh's status is kept in a file: the pipe's would be tee's. The trace has
# a file of its own, since on standard error it would end up in what the
# tests capture. (bash opens it: FreeBSD's sh takes no file number above 9.)
: >"$work/output"
{
    # shellcheck disable=SC2016  # expanded by that bash
    bash -c 'exec 19>"$1"; shift; export BASH_XTRACEFD=19; exec bash -x "$@"' _ \
        "$work/trace" "$root/tests/run.sh" "$kind" &
    echo $! >"$work/pid"
    wait $!
    echo $? >"$work/status"
} 2>&1 | tee "$work/output" &
tests=$!
while [ ! -s "$work/pid" ]; do sleep 1; done
sh "$root/tests/freebsd/watch.sh" "$kind" "$work/output" "$work/trace" "$(cat "$work/pid")" &
watcher=$!
wait "$tests"
touch "$work/output.done"
wait "$watcher"
status=$(cat "$work/status" 2>/dev/null)
status=${status:-1}
note "time"
echo "     tests/run.sh $kind: $(($(now) - t)) s; all of it: $(($(now) - start)) s"
exit "$status"
