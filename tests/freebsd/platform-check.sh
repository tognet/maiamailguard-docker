#!/bin/sh
# Runs inside a container of the FreeBSD base image, as root
# (tests/freebsd/groundwork.sh starts it): do the helpers in platform.sh and
# maia-as-maia do on FreeBSD what the scripts need? Prints ok or FAIL lines;
# the exit status is the number of FAILs.
set -u
failures=0
ok()   { echo "ok   - $*"; }
fail() { echo "FAIL - $*"; failures=$((failures + 1)); }
check() { _what=$1; shift; if "$@"; then ok "$_what"; else fail "$_what"; fi; }

. /usr/local/lib/maia/common.sh

check "MAIA_OS is FreeBSD" [ "$MAIA_OS" = FreeBSD ]
check "the shared helpers load in bash too" bash -c '. /usr/local/lib/maia/common.sh; [ "$MAIA_OS" = FreeBSD ]'
check "/bin/bash runs bash" sh -c '/bin/bash -c "[ -n \"\$BASH_VERSION\" ]"'
check "/usr/bin/perl runs Perl" /usr/bin/perl -e 'exit 0'
check "/run is there" [ -d /run ]
check "the CA bundle is where MAIA_CA_BUNDLE says ($MAIA_CA_BUNDLE)" [ -s "$MAIA_CA_BUNDLE" ]
check "time zones are there" [ -f /usr/share/zoneinfo/UTC ]
check "Maia's templates and schemas are there" sh -c 'test -r /var/lib/maia/templates/digest.tpl && test -s /usr/share/maia/schema/maia-mysql.sql'
echo "     upstream source: $(cat /usr/share/maia/upstream-source)"

# --- times -------------------------------------------------------------------------
for tz in UTC America/New_York; do
    export TZ=$tz
    today=$(maia_time_at 03:30)
    tomorrow=$(maia_time_at 03:30 tomorrow)
    want_today=$(perl -MPOSIX=mktime -e '@t = localtime; @t[0,1,2] = (0,30,3); print mktime(@t)')
    want_tomorrow=$(perl -MPOSIX=mktime -e '@t = localtime; @t[0,1,2] = (0,30,3); $t[3]++; $t[8] = -1; print mktime(@t)')
    check "maia_time_at 03:30 is today at 03:30:00 ($tz)" [ "$today" = "$want_today" ]
    check "maia_time_at 03:30 tomorrow is tomorrow at 03:30:00 ($tz)" [ "$tomorrow" = "$want_tomorrow" ]
    check "maia_clock gives 03:30 back ($tz)" [ "$(maia_clock "$today")" = 03:30 ]
done
unset TZ

# --- processes -----------------------------------------------------------------------
# maiad is a Perl script, so on FreeBSD its command name may be perl's.
mkdir -p /tmp/fake
# As maiad starts: #!/usr/bin/perl -T
printf '#!/usr/bin/perl -T\nsleep 30;\n' >/tmp/fake/maiad
printf '#!/bin/sh\nsleep 30\n' >/tmp/fake/maiad-helper
printf '#!/bin/sh\nsleep 30\n' >/tmp/fake/other
chmod 0755 /tmp/fake/*
/tmp/fake/maiad & a=$!
/tmp/fake/maiad-helper & b=$!
/tmp/fake/other & c=$!
sleep 1
found=$(maia_pids_of maiad | sort -n | tr '\n' ' ')
echo "     maiad $a, maiad-helper $b, other $c; maia_pids_of maiad: $found"
ps -ax -o pid,comm,args | grep -e "$a " -e "$b " -e "$c " | grep -v grep | sed 's/^/     /'
check "maia_pids_of finds a Perl script named maiad, started as perl -T" sh -c "echo ' $found' | grep -q ' $a '"
check "maia_pids_of finds a shell script whose name starts with maiad" sh -c "echo ' $found' | grep -q ' $b '"
check "maia_pids_of leaves other processes out" sh -c "! echo ' $found' | grep -q ' $c '"
kill "$a" "$b" "$c" 2>/dev/null

# --- the rest of platform.sh ------------------------------------------------------------
if maia_has_ipv6; then v6=yes; else v6=no; fi
ok "maia_has_ipv6 runs (says $v6)"
printf 'a 1\nb 2\n' >/tmp/sed-test
maia_sed_i 's/^a .*/a 9/' /tmp/sed-test
check "maia_sed_i changes a file in place" [ "$(cat /tmp/sed-test)" = "$(printf 'a 9\nb 2')" ]
# maia_log_prefix, which maia-cron-run puts in front of a job's output: two
# jobs that write to the container log at the same moment, through one pipe,
# keep their lines whole. (FreeBSD's sed -u, used before, wrote a line and
# its newline separately, and the lines of two jobs ran into each other.)
check "maia_log_prefix puts the name in front of a line" [ "$(echo x | maia_log_prefix job)" = "[job] x" ]
rm -f /tmp/log-pipe /tmp/log-lines; mkfifo /tmp/log-pipe
cat /tmp/log-pipe >/tmp/log-lines &
reader=$!
exec 5>/tmp/log-pipe
writers=""
for w in one two three; do
    ( i=0; while [ "$i" -lt 500 ]; do echo "line $i of $w"; i=$((i + 1)); done | maia_log_prefix "$w" >&5 ) &
    writers="$writers $!"
done
# shellcheck disable=SC2086  # one process ID each
wait $writers
exec 5>&-
wait "$reader"
check "three jobs writing at once keep their 1500 lines whole" \
    [ "$(grep -c -E '^\[(one|two|three)\] line [0-9]+ of (one|two|three)$' /tmp/log-lines)" = 1500 ]

# --- maia-as-maia ---------------------------------------------------------------------
pw groupadd maia
pw useradd maia -g maia -d /var/lib/maia -s /usr/sbin/nologin
pw groupadd clamav -M maia
mkdir -p /var/lib/maia
check "maia-as-maia runs as maia" [ "$(maia-as-maia id -un)" = maia ]
check "with maia's group" [ "$(maia-as-maia id -gn)" = maia ]
check "and maia's other groups" sh -c 'maia-as-maia id -Gn | tr " " "\n" | grep -qx clamav'
env=$(FOO=bar maia-as-maia env | cut -d= -f1 | sort | tr '\n' ' ')
check "with HOME, LANG and PATH only (got: $env)" [ "$env" = "HOME LANG PATH " ]
check "HOME is maia's" [ "$(maia-as-maia sh -c 'echo $HOME')" = /var/lib/maia ]
check "the working directory is the one it was started in" [ "$(cd /var/lib/maia && maia-as-maia pwd)" = /var/lib/maia ]
maia-as-maia sh -c 'exit 7'
check "the exit status is the command's" [ "$?" = 7 ]
check "arguments with spaces stay whole" [ "$(maia-as-maia sh -c 'printf "%s|" "$@"' x 'a b' c)" = 'a b|c|' ]
check "--keep-env keeps the environment" [ "$(FOO=bar maia-as-maia --keep-env sh -c 'echo $FOO')" = bar ]
check "--keep-env still runs as maia" [ "$(maia-as-maia --keep-env id -un)" = maia ]
echo secret >/tmp/root-only; chmod 0600 /tmp/root-only
check "a root-only file stays closed to it" sh -c '! maia-as-maia cat /tmp/root-only >/dev/null 2>&1'

# --- maia_install_key, as the entrypoints use it ----------------------------------------
echo 'not a real key' >/tmp/key; chmod 0600 /tmp/key
# shellcheck disable=SC2034 # read by maia_install_key
( MAIA_KEY_FILE=/tmp/key; maia_install_key maia ) 2>/dev/null
check "maia_install_key makes maia's own copy, 0400" [ "$(stat -f '%Su %Lp' /run/maia-key/blowfish.key 2>/dev/null)" = "maia 400" ]
check "which maia can read" [ "$(maia-as-maia cat /run/maia-key/blowfish.key)" = 'not a real key' ]

# --- cron --------------------------------------------------------------------------------
timeout 3 cron -n >/dev/null 2>&1
status=$?
if [ "$status" = 124 ]; then
    ok "cron -n stays in the foreground (maia-cron's entrypoint needs that)"
else
    fail "cron -n exited at once with status $status"
    timeout 3 cron -f >/dev/null 2>&1; echo "     (cron -f: status $?)"
fi
pkill -x cron 2>/dev/null

echo
if [ "$failures" = 0 ]; then echo "platform check: every check passed"; else echo "platform check: $failures failed"; fi
exit "$failures"
