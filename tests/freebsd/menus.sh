#!/bin/sh
# maia-setup's questions on FreeBSD, asked as a person at the terminal sees
# them, as root, without changing this host:
#
#   1  the menus, drawn by bsddialog from FreeBSD's base system:
#      tests/setup-menus.py, every screen in turn, the question about
#      preparing the host for Podman included
#   2  the questions as plain text, answered through a pipe: what is
#      proposed from this host (its memory), and what is written
#
# Stand-ins from tests/stand-ins.sh come first in PATH for Podman, pfctl,
# kldstat and freebsd/host-setup.sh (MAIA_SETUP_HOST_SETUP): this machine's
# own Podman is never asked to start anything, and its pf is never looked at.
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d /tmp/menus.XXXXXX)
results=""
failures=0

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; results="$results
ok   - $*"; }
fail() { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; failures=$((failures + 1)); }
show() { sed 's/^/     /'; }

trap 'rm -rf "$work"' EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

# (Perl for maia-export, which every old host of Maia's has.)
pkg install -y python3 perl5 >/dev/null 2>&1 || true
stub=$work/stub
# shellcheck source=../stand-ins.sh
. "$root/tests/stand-ins.sh"
PATH="$stub:$PATH"
export PATH

# --- 1 ------------------------------------------------------------------------------------
note "1. The menus, with bsddialog"
if command -v bsddialog >/dev/null 2>&1; then
    ok "bsddialog is in the base system: $(bsddialog --version 2>&1 | head -n 1)"
else
    fail "there is no bsddialog on this machine"
fi
# The proposals the test expects are those for a host with 8 GB.
out=$(MENU_PROGRAM=bsddialog HOST_SETUP_STANDIN="$stub/host-setup" MAIA_SETUP_HOST_MEMORY_MB=8192 \
    MAIA_SETUP_DEFAULT_DIR="$work/default" DOCKER_LOG="$work/menus.log" \
    timeout -k 10 600 python3 "$root/tests/setup-menus.py" "$root/maia-setup" "$work/menus" 2>&1)
printf '%s\n' "$out" | grep -v -e '^ok   - ' -e '^FAIL - ' | show
printf '%s\n' "$out" | grep -e '^ok   - ' -e '^FAIL - ' >"$work/menu-results"
while IFS= read -r _line; do
    case "$_line" in
        "ok   - "*) ok "bsddialog: ${_line#ok   - }" ;;
        *) fail "bsddialog: ${_line#FAIL - }" ;;
    esac
done <"$work/menu-results"
_count=$(wc -l <"$work/menu-results" | tr -d ' ')
[ "$_count" -ge 18 ] || fail "tests/setup-menus.py gave $_count results, not the 18 it has"

# --- 2 ------------------------------------------------------------------------------------
note "2. The questions as plain text"
plain=$work/plain
mkdir -p "$plain"
cp "$root/compose.yaml" "$root/compose.multihost.yaml" "$plain/"
# Enter takes what is offered. Answers, in order: how this host begins (a
# new Maia); layout; server name; domain;
# final server; its port; DNS resolvers; the filter's memory ceiling; its
# process count; web address; port 6141 (closed, by number); logins; IMAP
# server; login name (by number); outgoing server; encryption; port; login;
# password; sender; time zone; write. The host is prepared (the stand-in
# says so), so there is no question about it.
if printf '%s\n' "" "" "mx.example.org" "" "" "10025" "" "3G" "" "mailcp.example.org" "2" "" "" "2" \
        "smtp.example.org" "" "" "maia" "pass word" "" "UTC" "" \
        | HOST_STATE=prepared MAIA_SETUP_HOST_SETUP="$stub/host-setup" DOCKER_LOG="$plain/log" \
          MAIA_SETUP_DEFAULT_DIR="$work/default" \
          timeout -k 10 120 "$root/maia-setup" --no-up --dir "$plain" MAIA_DIR="$plain/opt" >"$plain/out" 2>&1; then
    ok "the questions can be answered one after the other"
else
    tail -n 20 "$plain/out" | show
    fail "the plain questions"
fi
value() { sed -n "s/^$1=//p" "$plain/opt/.env" | sed -e "s/^'\(.*\)'\$/\1/"; }
mb=$(($(sysctl -n hw.physmem) / 1048576))
gb=$(awk -v mb="$mb" 'BEGIN { printf "%.1f GB", mb / 1024 }')
if grep -q "This host has $gb of memory" "$plain/out"; then
    ok "the memory ceiling is proposed from this host's memory ($gb, from hw.physmem)"
else
    grep -i 'memory' "$plain/out" | show
    fail "the memory question does not give this host's memory ($gb)"
fi
for _want in MAIA_MX_HOSTNAME=mx.example.org MAIA_DELIVER_PORT=10025 MAIA_SCAN_MEMORY=3G \
        MAIA_BASE_URL=https://mailcp.example.org/maia MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141 \
        "MAIA_SMTP_PASSWORD=pass word" TZ=UTC COMPOSE_FILE=compose.yaml:compose.freebsd.yaml; do
    if [ "$(value "${_want%%=*}")" = "${_want#*=}" ]; then
        ok "written: $_want"
    else
        fail "${_want%%=*} is '$(value "${_want%%=*}")', expected '${_want#*=}'"
    fi
done
if [ "$(stat -f %Lp "$plain/opt/.env" 2>/dev/null)" = 600 ] && grep -q 'podman compose up -d --build' "$plain/out" \
        && [ "$(cat "$plain/log")" = "host-setup --show (without .env)" ]; then
    ok ".env is for its owner only, the next steps say podman compose, and the host was only looked at"
else
    tail -n 12 "$plain/out" | show
    fail ".env's mode, the next steps, or what was run: $(cat "$plain/log" 2>/dev/null)"
fi

note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
