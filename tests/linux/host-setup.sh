#!/bin/sh
# tests/linux/host-setup.sh
#
# linux/host-setup.sh on a real Linux system, as root, in a container of
# that system: the build workflow runs one for each system it installs Docker
# on, and for hosts that have something already. Docker's packages come from
# Docker's repositories as they are today. A container has no systemd: the
# packages are installed, and the service step only says how to start it.
#
#   BEFORE  a command run first, for a host that has something already (the
#           system's own docker.io, Podman)
#   EXPECT  docker (the default): --show changes nothing and lists the
#           commands; a run installs Docker with Compose and Buildx, from
#           Docker's repository (on Arch, Arch's packages); --show then has
#           nothing left, and a second run changes nothing
#           system: the same, with Compose from the system's own packages
#           and no Docker repository added
#           stop: --show and a run both stop before changing anything
#           (status 3), and say what to do by hand
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
script=$root/linux/host-setup.sh
expect=${EXPECT:-docker}
work=$(mktemp -d)
failures=0

ok()   { printf 'ok   - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; failures=$((failures + 1)); }
show() { sed 's/^/     /' "$1"; }
note() { printf '\n=== %s\n' "$*"; }

# state: the packages installed and the package sources, to tell whether
# anything changed.
state() {
    {
        ls -la /etc/apt/sources.list.d /etc/apt/keyrings /etc/yum.repos.d 2>/dev/null
        if command -v dpkg-query >/dev/null 2>&1; then dpkg-query -W
        elif command -v rpm >/dev/null 2>&1; then rpm -qa | sort
        elif command -v pacman >/dev/null 2>&1; then pacman -Q
        fi
    } | cksum
}
# commands FILE: the lines of --show's output that are commands.
commands() { grep -v -e '^#' -e '^[[:space:]]*$' "$1"; }
# docker_pkg: the package the docker command is from.
docker_pkg() {
    _p=$(command -v docker) || return 0
    dpkg-query -S "$_p" 2>/dev/null | sed -n '1s/: .*//p'
    rpm -qf --qf '%{NAME}\n' "$_p" 2>/dev/null | grep -v ' '
    pacman -Qqo "$_p" 2>/dev/null
}
# docker_repo: is Docker's repository named in the package sources?
docker_repo() {
    grep -rqs 'download\.docker\.com' /etc/apt/sources.list /etc/apt/sources.list.d /etc/yum.repos.d
}

note "$(. /etc/os-release && echo "$PRETTY_NAME"), expecting: $expect"
if [ -n "${BEFORE:-}" ]; then
    if sh -c "$BEFORE" >"$work/before.log" 2>&1; then
        ok "first: $BEFORE"
    else
        tail -n 20 "$work/before.log" | sed 's/^/     /'
        fail "first: $BEFORE"
    fi
fi

note "--show"
before=$(state)
sh "$script" --show >"$work/show.log" 2>&1
status=$?
show "$work/show.log"
if [ "$(state)" = "$before" ]; then ok "--show changes nothing"; else fail "--show changed the packages or their sources"; fi
if [ "$expect" = stop ]; then
    if [ "$status" = 3 ] && grep -q '^# Docker: ' "$work/show.log" && grep -q 'would stop here' "$work/show.log"; then
        ok "--show says it would stop, and why (status 3)"
    else
        fail "--show: status $status, expected 3 with a reason"
    fi
    note "a run"
    sh "$script" >"$work/run.log" 2>&1
    status=$?
    show "$work/run.log"
    if [ "$status" = 3 ] && [ "$(state)" = "$before" ] && grep -q 'Nothing has been changed' "$work/run.log"; then
        ok "a run stops before changing anything (status 3), and says what to do by hand"
    else
        fail "a run: status $status, or something changed"
    fi
    rm -rf "$work"
    exit "$failures"
fi
if [ "$status" = 0 ] && grep -q '^# Docker: ' "$work/show.log" && [ -n "$(commands "$work/show.log")" ]; then
    ok "--show lists the commands, and says what it found (status 0)"
else
    fail "--show: status $status, or no commands, or nothing said of Docker"
fi

note "a run"
sh "$script" >"$work/run.log" 2>&1
status=$?
show "$work/run.log"
if [ "$status" = 0 ]; then ok "a run ends well"; else fail "a run ended with status $status"; fi
docker --version >"$work/v" 2>&1 && ok "docker: $(cat "$work/v")" || fail "docker --version: $(cat "$work/v")"
docker compose version >"$work/v" 2>&1 && ok "docker compose: $(cat "$work/v")" || fail "docker compose version: $(cat "$work/v")"
if docker buildx version >"$work/v" 2>&1; then
    ok "docker buildx: $(cat "$work/v")"
elif [ "$expect" = system ]; then
    echo "     (no Buildx from this system's packages: $(cat "$work/v"))"
else
    fail "docker buildx version: $(cat "$work/v")"
fi
. /etc/os-release
case "$expect:$ID" in
    docker:arch)
        if ! docker_repo && pacman -Q docker docker-compose docker-buildx >/dev/null 2>&1; then
            ok "from Arch's own packages"
        else
            fail "not from Arch's own packages"
        fi
        ;;
    docker:*)
        if docker_repo && [ "$(docker_pkg)" = docker-ce-cli ]; then
            ok "from Docker's repository: the docker command is docker-ce-cli's"
        else
            fail "Docker's repository is not named, or the docker command is from '$(docker_pkg)'"
        fi
        ;;
    system:*)
        if docker_repo; then
            fail "Docker's repository was added beside this system's own Docker"
        else
            ok "no Docker repository beside this system's own Docker ($(docker_pkg))"
        fi
        ;;
esac

note "again"
after=$(state)
sh "$script" --show >"$work/show2.log" 2>&1
status=$?
if [ "$status" = 0 ] && [ -z "$(commands "$work/show2.log")" ]; then
    ok "--show afterwards has nothing left to do"
else
    show "$work/show2.log"
    fail "--show afterwards: status $status, or commands are still listed"
fi
sh "$script" >"$work/run2.log" 2>&1
status=$?
if [ "$status" = 0 ] && [ "$(state)" = "$after" ]; then
    ok "a second run changes nothing"
else
    show "$work/run2.log"
    fail "a second run: status $status, or it changed something"
fi

rm -rf "$work"
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
