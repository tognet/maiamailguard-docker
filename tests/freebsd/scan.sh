#!/bin/sh
# maia-scan on FreeBSD, as root, on a host that freebsd/host-setup.sh has
# prepared (.github/workflows/freebsd.yml runs it after web.sh). Its database
# is the FreeBSD maia-database; the mail it lets through goes to
# tests/smtp-sink.py, run on this host and known to the containers as
# smtp.test. The checks follow the Linux ones in tests/run.sh.
#
# Kept away from the network, as on Linux: clamd gets two hand-made
# signatures (the EICAR test file, the text in the image's RAR self-test
# archive) in place of the real download, and SpamAssassin runs its local
# tests only.
#
#   1  maia-scan builds from Containerfile.freebsd, with its self-tests
#   2  it starts: clamd, then maiad; your folders get their starter files and
#      your SpamAssassin files are used
#   3  mail over LMTP: a clean message comes back out, the GTUBE spam and the
#      EICAR virus go to the quarantine and nowhere else; your own rule fires
#   4  each maiad process has its memory limit; SpamAssassin's rule updates
#      are in /var/lib/spamassassin
#   5  the health check, run by maia_healthchecks; a clean stop
#   6  through Docker Compose, with the database
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
image=localhost/maia-scan
db_image=localhost/maia-database
net=maia-scan-test
subnet=10.89.77.0/24
work=$(mktemp -d /tmp/scan.XXXXXX)
results=""
failures=0
times=""
pass=maia-test-password
admin=admin@example.com
sa_etc=/usr/local/etc/mail/spamassassin
PODMAN_COMPOSE_WARNING_LOGS=false
export PODMAN_COMPOSE_WARNING_LOGS

note() { printf '\n=== %s\n' "$*"; }
ok()   { printf 'ok   - %s\n' "$*"; results="$results
ok   - $*"; }
fail() { printf 'FAIL - %s\n' "$*"; results="$results
FAIL - $*"; failures=$((failures + 1)); }
show() { sed 's/^/     /'; }
now()  { date +%s; }
timed() { times="$times
     $1: $(($(now) - $2)) s"; }

sink_pid=""
cleanup() {
    (cd "$work/compose" 2>/dev/null && timeout -k 10 60 podman compose down -v >/dev/null 2>&1)
    podman rm -f -v db scan >/dev/null 2>&1
    podman volume rm -f maia-scan-test-db >/dev/null 2>&1
    podman network rm -f "$net" >/dev/null 2>&1
    [ -z "$sink_pid" ] || kill "$sink_pid" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')

# health NAME [SECONDS]: wait until the container reports healthy.
health() {
    _until=$(($(now) + ${2:-180}))
    while :; do
        _status=$(podman inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)
        [ "$_status" = healthy ] && break
        [ "$(podman inspect -f '{{.State.Status}}' "$1" 2>/dev/null)" = running ] || break
        [ "$(now)" -lt "$_until" ] || break
        sleep 3
    done
    echo "$_status"
}
# answering NAME SECONDS: until maia-scan-healthcheck passes (clamd and maiad
# both answer), or the container stops.
answering() {
    _until=$(($(now) + $2))
    while [ "$(now)" -lt "$_until" ]; do
        podman exec "$1" maia-scan-healthcheck >/dev/null 2>&1 && return 0
        [ "$(podman inspect -f '{{.State.Status}}' "$1" 2>/dev/null)" = running ] || return 1
        sleep 3
    done
    return 1
}
# wait_until SECONDS COMMAND...: until the command succeeds.
wait_until() {
    _until=$(($(now) + $1)); shift
    until "$@"; do
        [ "$(now)" -lt "$_until" ] || return 1
        sleep 2
    done
}
sql() { timeout -k 5 60 podman exec -i db mariadb --batch --skip-column-names maia; }
# sink_subject SUBJECT: tests/smtp-sink.py received a message with it.
sink_subject() { grep -q -F "\"subject\": \"$1\"" "$work/sink.log"; }
# quarantined SUBJECT TYPES: how many quarantine entries of those types.
quarantined() {
    echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id
           WHERE m.subject = '$1' AND r.type IN ($2);" | sql | tr -d '[:space:]'
}
spam_quarantined()  { [ "$(quarantined 'Maia GTUBE test' "'S','P'")" = 1 ]; }
virus_quarantined() { [ "$(quarantined 'Maia EICAR test' "'V'")" = 1 ]; }
clean_delivered()   { sink_subject 'Maia clean test'; }

# --- 1 ------------------------------------------------------------------------------------
note "1. Building maia-scan (and maia-database, for the database)"
pkg install -y python3 >/dev/null 2>&1 || true
t=$(now)
for target in maia-database maia-scan; do
    if (cd "$root" && timeout -k 10 1500 podman build --format docker --build-arg "MAIA_FREEBSD_PKG_MIRROR=${MAIA_FREEBSD_PKG_MIRROR:-}" --build-arg "FREEBSD_RELEASE=${FREEBSD_RELEASE:-15.1}" -f Containerfile.freebsd \
            --target "$target" -t "localhost/$target" .) >"$work/build-$target.log" 2>&1; then
        ok "$target builds"
    else
        tail -n 40 "$work/build-$target.log" | show
        fail "$target does not build"
        note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
    fi
done
timed "building maia-scan, with maia-database and perl-base cached" "$t"
grep -E -e '^package: ' -e '^maia: ' -e '^ClamAV [0-9]' -e '^#!/usr/bin/perl' \
    "$work/build-maia-scan.log" | sort -u | show
podman image ls --format '{{.Repository}}:{{.Tag}} {{.Size}}' "$image" | show
# What the build took out (freebsd/maia-trim), and where the size is: the
# build's own report (Containerfile.freebsd).
grep -E '^maia: (removing|keeping|common files|every program)' "$work/build-maia-scan.log" | sed 's/^maia: //' | show
grep '^size: ' "$work/build-maia-scan.log" | sed 's/^size: //' | show

# --- the database, a mail server to hand mail back to, and your folders ----------------------
podman network create --subnet "$subnet" "$net" >/dev/null
podman volume create maia-scan-test-db >/dev/null
# The starting values, and the first domain, are written when the schema is
# first loaded, as in tests/run.sh.
podman run -d --name db --network "$net" -v maia-scan-test-db:/var/lib/mysql \
    -e MAIA_DB_PASSWORD="$pass" -e MAIA_ADMIN_EMAIL=maia@example.com -e MAIA_MAIL_DOMAIN=example.com \
    -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 "$db_image" >/dev/null
# The sink also listens with TLS, so it wants a certificate; this test hands
# mail back to it in plain text only.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/sink.key" -out "$work/sink.crt" \
    -subj "/CN=smtp.test" -days 2 2>/dev/null
python3 "$root/tests/smtp-sink.py" --cert "$work/sink.crt" --key "$work/sink.key" \
    >"$work/sink.log" 2>"$work/sink.err" &
sink_pid=$!
status=$(health db 300)
[ "$status" = healthy ] || { podman logs db 2>&1 | tail -n 20 | show; fail "the database is '$status'"; }

signatures=$work/clamav
mkdir -p "$signatures"
printf '44d88612fea8a8f36de82e1278abb02f:68:Maia-Test-Eicar\n' >"$signatures/maia-test.hdb"
cat "$root/scan/selftest/rar-member.hdb" >>"$signatures/maia-test.hdb"
chmod 0755 "$signatures"; chmod 0644 "$signatures"/*

# The folders for your own files, as compose.yaml mounts them from /opt/maia:
# "scan" empty, as on a first start; "spamassassin" with a local.cf whose
# rule fires on the spam test message.
own=$work/own
mkdir -p "$own/scan" "$own/spamassassin"
cat >"$own/spamassassin/local.cf" <<'CF'
header   MAIA_TEST_OWN_RULE Subject =~ /Maia GTUBE test/
describe MAIA_TEST_OWN_RULE A rule from the administrator's own local.cf
score    MAIA_TEST_OWN_RULE 0.1
CF
chmod 0755 "$own" "$own/scan" "$own/spamassassin"; chmod 0644 "$own/spamassassin"/*

# --- 2 ------------------------------------------------------------------------------------
note "2. Starting the filter"
t=$(now)
podman run -d --name scan --network "$net" --add-host "smtp.test:$host_ip" \
    -e MAIA_DB_TYPE=mysql -e MAIA_DB_HOST=db -e MAIA_DB_PASSWORD="$pass" \
    -e MAIA_BAYES_USER=testscan -e MAIA_MAIL_DOMAIN=example.com \
    -e MAIA_CLAMAV_UPDATE=0 -e MAIA_SA_UPDATE=0 -e MAIA_SA_LOCAL_TESTS_ONLY=1 \
    -e MAIA_SCAN_LOG_LEVEL=2 -e MAIA_SCAN_CHECK_SECONDS=2 \
    -e MAIA_REINJECT_HOST=smtp.test -e MAIA_REINJECT_PORT=2525 \
    -e MAIA_SCAN_ALLOW="$subnet" -e MAIA_DIR=/opt/maia \
    -v "$signatures:/var/lib/clamav" \
    -v "$own/scan:/etc/maia/scan" -v "$own/spamassassin:/etc/maia/spamassassin" \
    "$image" >/dev/null
if answering scan 420; then
    timed "maia-scan, until clamd and maiad answered" "$t"
    ok "clamd and maiad start and answer (maia-scan-healthcheck)"
else
    podman logs scan 2>&1 | tail -n 40 | show
    fail "the filter did not start answering"
    note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
fi
log=$(podman logs scan 2>&1)
echo "$log" | grep -E '^maia' | show
echo "$log" | grep -q 'maia-scan: clamd is ready' && ok "clamd loaded the signatures and answers" \
    || fail "no 'clamd is ready' in the log"
if [ -s "$own/scan/maiad.local.conf" ] && echo "$log" | grep -q 'new file /opt/maia/scan/maiad.local.conf'; then
    ok "the empty scan folder got its starter file, named in the log by its path on the host"
else
    fail "no starter maiad.local.conf in the scan folder"
fi
if podman exec scan grep -q MAIA_TEST_OWN_RULE "$sa_etc/local.cf"; then
    ok "your local.cf is in SpamAssassin's folder ($sa_etc)"
else
    fail "your local.cf is not in $sa_etc"
fi

# --- 3 ------------------------------------------------------------------------------------
note "3. Mail over LMTP"
if out=$(podman exec scan maia-as-maia /var/lib/maia/scripts/maiadbtool.pl --add-address "$admin" 2>&1); then
    ok "maiadbtool.pl --add-address $admin"
else
    echo "$out" | tail -n 5 | show
    fail "maiadbtool.pl --add-address"
fi
scan_ip=$(podman inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' scan)
lmtp() { timeout -k 5 300 python3 "$root/tests/send-mail.py" --host "$scan_ip" --port 10024 --to "$admin" "$@"; }
for kind in clean spam virus; do
    case "$kind" in clean) subject="Maia clean test" ;; spam) subject="Maia GTUBE test" ;; *) subject="Maia EICAR test" ;; esac
    answer=$(lmtp --kind "$kind" --subject "$subject" 2>&1)
    case "$answer" in
        *"answer: 250"*) ok "the $kind message is accepted from the host, over LMTP ($scan_ip:10024)" ;;
        *) echo "$answer" | tail -n 3 | show; fail "the $kind message: $answer" ;;
    esac
done
if wait_until 120 clean_delivered; then
    ok "the clean message came back out to the mail server"
else
    tail -n 3 "$work/sink.log" | show
    fail "the clean message did not reach the re-injection listener"
fi
if wait_until 120 spam_quarantined; then
    ok "the GTUBE message is in the spam quarantine"
else
    fail "the GTUBE message is not in the spam quarantine"
fi
if wait_until 120 virus_quarantined; then
    ok "the EICAR message is in the virus quarantine"
else
    fail "the EICAR message is not in the virus quarantine"
fi
if sink_subject 'Maia GTUBE test' || sink_subject 'Maia EICAR test'; then
    fail "the spam or the virus message was delivered"
else
    ok "neither the spam nor the virus message was delivered"
fi
own_rule=$(echo "SELECT COUNT(*) FROM maia_sa_rules_triggered t JOIN maia_sa_rules r ON r.id = t.rule_id
                    JOIN maia_mail m ON m.id = t.mail_id
                   WHERE r.rule_name = 'MAIA_TEST_OWN_RULE' AND m.subject = 'Maia GTUBE test';" | sql | tr -d '[:space:]')
[ "$own_rule" = 1 ] && ok "the rule from your own local.cf fired on that message" \
    || fail "your own rule did not fire (count: $own_rule)"
podman logs scan 2>&1 | grep -i -E 'Blocked|Passed|INFECTED|SPAM' | tail -n 4 | show

# --- 4 ------------------------------------------------------------------------------------
note "4. Memory limit; SpamAssassin's rule updates"
# procstat -l prints the limit in its own units: a process given 1G with
# ulimit, as maia-scan-run does, shows what to expect.
limits=$(podman exec -i scan sh -s <<'EOF'
. /usr/local/lib/maia/platform.sh
vm() { awk '$3 == "vmemoryuse" { print $4 $5 }'; }
echo "expected $(bash -c 'ulimit -v 1048576; exec procstat -l $$' | vm)"
for p in $(maia_pids_of maiad); do echo "maiad $p $(procstat -l "$p" | vm)"; done
EOF
)
echo "$limits" | show
expected=$(echo "$limits" | awk '$1 == "expected" { print $2 }')
count=$(echo "$limits" | awk '$1 == "maiad"' | wc -l | tr -d ' ')
others=$(echo "$limits" | awk -v want="$expected" '$1 == "maiad" && $3 != want' | wc -l | tr -d ' ')
if [ -n "$expected" ] && [ "$count" -gt 0 ] && [ "$others" = 0 ]; then
    ok "every maiad process ($count) is limited to 1G of memory, $expected (MAIA_SCAN_TASK_MEMORY)"
else
    fail "maiad's memory limit: $count processes, $others not at $expected"
fi
if [ "$(podman exec scan readlink /var/db/spamassassin)" = /var/lib/spamassassin ] \
        && podman exec scan sh -c 'ls -d /var/lib/spamassassin/*/updates_spamassassin_org' >/dev/null 2>&1; then
    ok "SpamAssassin's rules are in /var/lib/spamassassin (its volume, as on Linux), where /var/db/spamassassin leads"
else
    fail "SpamAssassin's rules are not in /var/lib/spamassassin"
fi

# --- 5 ------------------------------------------------------------------------------------
note "5. Health; stopping"
status=$(health scan 120)
[ "$status" = healthy ] && ok "healthy, with nobody calling the check (maia_healthchecks)" \
    || fail "the container's health is '$status'"
t=$(now)
timeout -k 10 90 podman stop -t 60 scan >/dev/null 2>&1
timed "podman stop" "$t"
code=$(podman inspect -f '{{.State.ExitCode}}' scan)
if [ "$code" = 0 ]; then
    ok "it stops cleanly (exit 0)"
else
    podman logs scan 2>&1 | tail -n 6 | show
    fail "podman stop: exit code $code"
fi
podman rm -f -v scan >/dev/null 2>&1

# --- 6 ------------------------------------------------------------------------------------
note "6. Through Docker Compose, with the database"
podman rm -f -v db >/dev/null 2>&1
mkdir -p "$work/compose/opt/scan" "$work/compose/opt/spamassassin" "$work/compose/opt/keys"
cp "$root/compose.yaml" "$root/compose.freebsd.yaml" "$work/compose/"
# For the test only: the same settings as above, and the test signatures in
# place of the ClamAV volume, so that nothing is downloaded.
cat >"$work/compose/compose.test.yaml" <<EOF
services:
  maia-scan:
    environment:
      MAIA_CLAMAV_UPDATE: "0"
      MAIA_SA_UPDATE: "0"
      MAIA_SA_LOCAL_TESTS_ONLY: "1"
    volumes:
      - $signatures:/var/lib/clamav
EOF
cat >"$work/compose/.env" <<EOF
COMPOSE_PROFILES=database,scan
COMPOSE_FILE=compose.yaml:compose.freebsd.yaml:compose.test.yaml
MAIA_DIR=$work/compose/opt
MAIA_DB_PASSWORD=$pass
MAIA_SMTP_HOST=smtp.test
MAIA_DATABASE_IMAGE=$db_image
MAIA_SCAN_IMAGE=$image
EOF
t=$(now)
if (cd "$work/compose" && timeout -k 10 300 podman compose up -d) >"$work/up.log" 2>&1; then
    ok "podman compose up -d starts maia-database, then maia-scan once it is healthy"
else
    tail -n 20 "$work/up.log" | show
    fail "podman compose up -d"
fi
cid=$(podman ps -q --filter label=com.docker.compose.service=maia-scan | head -n 1)
if [ -n "$cid" ] && answering "$cid" 420; then
    timed "Compose, until maia-scan answered" "$t"
    ok "under Compose, clamd and maiad answer"
else
    podman logs "$cid" 2>&1 | tail -n 20 | show
    fail "under Compose, maia-scan did not start answering"
fi
[ -s "$work/compose/opt/scan/maiad.local.conf" ] \
    && ok "the scan folder under MAIA_DIR has its starter file" || fail "nothing was put in MAIA_DIR/scan"
[ "$(podman inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$cid" 2>/dev/null)" = always ] \
    && ok "restart: always, from compose.freebsd.yaml" || fail "the restart policy is not always"
(cd "$work/compose" && timeout -k 10 120 podman compose down -v) >/dev/null 2>&1

note "time"
printf '%s\n' "$times" | sed '/^$/d'
note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
