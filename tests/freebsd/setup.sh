#!/bin/sh
# maia-setup on FreeBSD, then the whole of Maia through "podman compose", as
# a user would run it: as root, on a host that freebsd/host-setup.sh has
# prepared (.github/workflows/freebsd.yml runs it last). Everything on this
# one host, with resolvers of your own for the mail server
# (MAIA_DNS_RESOLVERS). Delivered mail goes to tests/smtp-sink.py on this
# host (smtp.test).
#
#   1  maia-setup writes .env: compose.freebsd.yaml in COMPOSE_FILE, and no
#      compose.dns.yaml (the containers read MAIA_DNS_RESOLVERS from .env);
#      it finds the host prepared, and says nothing of preparing it
#   2  podman compose up -d --build starts all five; those with a health
#      check become healthy
#   3  maia-mx asks the resolver through dnsmasq of its own, and still finds
#      the other containers by name, as the others do
#   4  the web interface answers on MAIA_WEB_LISTEN
#   5  mail on MAIA_MX_LISTEN: a clean message delivered, a virus quarantined
#
# For the test only, compose.test.yaml (named in COMPOSE_FILE, which
# maia-setup keeps) keeps the filter off the network and tells maia-mx
# where smtp.test is.
#
# ok or FAIL for each check; the exit status is the number of FAILs.
set -u

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d /tmp/setup.XXXXXX)
checkout=$work/maia
opt=$work/opt
results=""
failures=0
times=""
admin=admin@example.com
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
compose() { ( cd "$checkout" && timeout -k 10 "${COMPOSE_TIMEOUT:-120}" podman compose "$@" ); }
cleanup() {
    COMPOSE_TIMEOUT=120 compose down -v >/dev/null 2>&1
    [ -z "$sink_pid" ] || kill "$sink_pid" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT
# Stopped by the workflow's time limit (SIGTERM): clean up all the same.
trap 'exit 143' INT TERM

egress=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2 }')
host_ip=$(ifconfig "$egress" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
resolver=$(awk '$1 == "nameserver" { print $2; exit }' /etc/resolv.conf)

wait_until() {
    _until=$(($(now) + $1)); shift
    until "$@"; do
        [ "$(now)" -lt "$_until" ] || return 1
        sleep 3
    done
}
cid() { podman ps -q --filter "label=com.docker.compose.service=$1" | head -n 1; }
sql() { podman exec -i "$(cid maia-database)" mariadb --batch --skip-column-names maia; }

pkg install -y python3 curl >/dev/null 2>&1 || true
# A copy of the checkout, as a user would have one: maia-setup links .env
# into it.
mkdir -p "$checkout"
(cd "$root" && tar -cf - --exclude .git .) | (cd "$checkout" && tar -xf -)
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/sink.key" -out "$work/sink.crt" \
    -subj "/CN=smtp.test" -days 2 2>/dev/null
python3 "$root/tests/smtp-sink.py" --cert "$work/sink.crt" --key "$work/sink.key" \
    >"$work/sink.log" 2>"$work/sink.err" &
sink_pid=$!
signatures=$work/clamav
mkdir -p "$signatures"
printf '44d88612fea8a8f36de82e1278abb02f:68:Maia-Test-Eicar\n' >"$signatures/maia-test.hdb"
chmod 0755 "$signatures"; chmod 0644 "$signatures"/*
cat >"$checkout/compose.test.yaml" <<EOF
services:
  maia-scan:
    environment:
      MAIA_CLAMAV_UPDATE: "0"
      MAIA_SA_UPDATE: "0"
      MAIA_SA_LOCAL_TESTS_ONLY: "1"
    volumes:
      - $signatures:/var/lib/clamav
  maia-mx:
    extra_hosts:
      - "smtp.test:$host_ip"
EOF
# The test's senders are at example.net, whose null MX the default sender
# check refuses: the same setting of your own as in tests/run.sh.
mkdir -p "$opt/mx"
printf '%s\n' 'smtpd_sender_restrictions = reject_non_fqdn_sender' >"$opt/mx/main.local.cf"

# --- 1 ------------------------------------------------------------------------------------
note "1. maia-setup"
if out=$("$checkout/maia-setup" --yes --no-up MAIA_DIR="$opt" \
        COMPOSE_PROFILES=database,mx,scan,web,cron COMPOSE_FILE=compose.test.yaml \
        MAIA_MX_HOSTNAME=mx.example.com MAIA_MAIL_DOMAIN=example.com \
        MAIA_DELIVER_HOST=smtp.test MAIA_DELIVER_PORT=2525 \
        MAIA_BASE_URL=https://mail.example.com/maia/ MAIA_ADMIN_EMAIL=maia@example.com \
        MAIA_MX_LISTEN=127.0.0.1:2025 MAIA_WEB_LISTEN=127.0.0.1:18083 \
        MAIA_WEB_HTTPS_LISTEN=127.0.0.1:6141 \
        "MAIA_DNS_RESOLVERS=$resolver" 2>&1); then
    ok "maia-setup --yes, on FreeBSD"
else
    echo "$out" | tail -n 10 | show
    fail "maia-setup"
    note "summary"; printf '%s\n' "$results" | sed '/^$/d'; exit "$failures"
fi
echo "$out" | grep -E 'podman compose|resolver' | show
echo "$out" | grep -q 'podman compose up -d --build' && ok "it says to start Maia with podman compose" \
    || fail "maia-setup does not say podman compose"
echo "$out" | grep -q 'Prepare this host' && fail "maia-setup says to prepare a host that is prepared" \
    || ok "it finds this host prepared (host-setup.sh --show), and says nothing of preparing it"
grep '^COMPOSE_FILE=' "$opt/.env" | show
grep -q "^COMPOSE_FILE=compose.yaml:compose.freebsd.yaml:compose.test.yaml$" "$opt/.env" \
    && ok "COMPOSE_FILE names compose.freebsd.yaml, and keeps compose.test.yaml" \
    || fail "COMPOSE_FILE"
if grep -q -x "MAIA_DNS_RESOLVERS=$resolver" "$opt/.env" && [ ! -e "$opt/compose.dns.yaml" ]; then
    ok "the resolver is in .env, and there is no compose.dns.yaml"
else
    grep '^MAIA_DNS_RESOLVERS' "$opt/.env" | show
    fail "MAIA_DNS_RESOLVERS in .env, or a compose.dns.yaml"
fi

# --- 2 ------------------------------------------------------------------------------------
note "2. podman compose up -d --build"
t=$(now)
if COMPOSE_TIMEOUT=1500 compose up -d --build >"$work/up.log" 2>&1; then
    ok "podman compose up -d --build"
else
    tail -n 30 "$work/up.log" | show
    fail "podman compose up -d --build"
fi
timed "podman compose up -d --build, the images mostly cached" "$t"
# maia-cron has no health check (as on Linux): it is to be running.
all_healthy() {
    for s in maia-database maia-mx maia-scan maia-web; do
        c=$(cid "$s")
        [ -n "$c" ] || return 1
        [ "$(podman inspect -f '{{.State.Health.Status}}' "$c" 2>/dev/null)" = healthy ] || return 1
    done
    [ "$(podman inspect -f '{{.State.Status}}' "$(cid maia-cron)" 2>/dev/null)" = running ]
}
t=$(now)
if wait_until 420 all_healthy; then
    timed "until all five were healthy" "$t"
    ok "all five containers run, and the four with a health check are healthy (maia_healthchecks)"
else
    for s in maia-database maia-mx maia-scan maia-web maia-cron; do
        echo "     $s: $(podman inspect -f '{{.State.Status}} {{.State.Health.Status}}' "$(cid "$s")" 2>/dev/null)"
    done
    fail "not all five are healthy"
fi

# --- 3 ------------------------------------------------------------------------------------
note "3. Names and resolvers"
mx=$(cid maia-mx)
podman logs "$mx" 2>&1 | grep -E '^maia: (DNS|database|mail server):' | show
_ns=$(podman exec "$mx" awk '$1 == "nameserver" { print $2 }' /etc/resolv.conf | tr '\n' ' ')
if [ "$_ns" = "127.0.0.1 " ] && podman exec "$mx" grep -q -x "server=$resolver" /etc/maia/dnsmasq.conf; then
    ok "maia-mx asks dnsmasq on 127.0.0.1, which forwards to $resolver"
else
    podman exec "$mx" cat /etc/resolv.conf | show
    fail "maia-mx's resolvers are $_ns"
fi
if podman exec "$mx" getent hosts maia-database >/dev/null 2>&1 && podman exec "$mx" getent hosts maia-scan >/dev/null 2>&1; then
    ok "and it finds maia-database and maia-scan by name"
else
    fail "maia-mx does not find maia-database and maia-scan by name"
fi
podman logs "$mx" 2>&1 | grep -q 'maia: database: mysql, maia@maia-database:3306/maia' \
    && ok "it reaches the database by its name" || fail "maia-mx does not use the database's name"
if podman exec "$(cid maia-web)" getent hosts maia-database >/dev/null 2>&1; then
    ok "the other containers still find each other by name"
else
    fail "maia-web does not find maia-database by name"
fi

# --- 4 ------------------------------------------------------------------------------------
note "4. The web interface"
login_form() { curl -fsS http://127.0.0.1:18083/maia/login.php 2>/dev/null | grep -q 'id="loginform"'; }
wait_until 60 login_form && ok "the login form, on MAIA_WEB_LISTEN (127.0.0.1:18083)" || fail "no login form on 127.0.0.1:18083"

# --- 5 ------------------------------------------------------------------------------------
note "5. Mail"
compose exec -T maia-cron maia-cron-run maiadbtool.pl --add-address "$admin" >/dev/null 2>&1 \
    || fail "maiadbtool.pl --add-address"
smtp() { timeout -k 5 300 python3 "$root/tests/send-mail.py" --protocol smtp --host 127.0.0.1 --port 2025 --to "$admin" --retries 10 "$@"; }
for kind in clean virus; do
    case "$kind" in clean) subject="Maia setup clean test" ;; *) subject="Maia setup EICAR test" ;; esac
    answer=$(smtp --kind "$kind" --subject "$subject" 2>&1)
    case "$answer" in
        "answer: 250"*) ok "the $kind message is accepted on MAIA_MX_LISTEN (127.0.0.1:2025)" ;;
        *) fail "the $kind message: $(echo "$answer" | tail -n 1)" ;;
    esac
done
delivered() { grep -q -F '"subject": "Maia setup clean test"' "$work/sink.log"; }
caught() {
    [ "$(echo "SELECT COUNT(*) FROM maia_mail m JOIN maia_mail_recipients r ON r.mail_id = m.id
               WHERE m.subject = 'Maia setup EICAR test' AND r.type = 'V';" | sql | tr -d '[:space:]')" = 1 ]
}
wait_until 120 delivered && ok "the clean message went through the filter and was delivered" \
    || { podman logs "$mx" 2>&1 | tail -n 10 | show; fail "the clean message was not delivered"; }
wait_until 120 caught && ok "the virus is in the quarantine" || fail "the virus is not in the quarantine"
grep -q -F '"subject": "Maia setup EICAR test"' "$work/sink.log" && fail "the virus was delivered" \
    || ok "and it was not delivered"

# --- 6 ------------------------------------------------------------------------------------
note "6. maia-setup --check --mail"
t=$(now)
looked=$("$checkout/maia-setup" --check --mail="$admin" 2>&1 </dev/null)
status=$?
timed "maia-setup --check --mail, all five containers" "$t"
echo "$looked" | show
flat=$(echo "$looked" | sed 's/^ *//' | tr -s ' \n' ' ')
case "$status" in 0 | 1 | 2) ok "maia-setup --check, with Podman, ends with $status" ;; *) fail "maia-setup --check ended with $status" ;; esac
for want in 'maia-database runs and is healthy' 'maia-mx runs and is healthy' 'maia-scan runs and is healthy' 'maia-web runs and is healthy' \
        'maia-cron runs' 'it answers: MariaDB' 'its layout is this version' 'mail that comes in goes to the filter' 'the filter answers at maia-scan:10024' \
        'the mail server that filtered mail goes to answers at smtp.test:2525' 'main.local.cf is in use as it is now' 'no mail waits in the queue' \
        "the schedule has all of Maia's jobs, and is in use as it is now" 'the login page answers at /maia' \
        'the quarantine has nothing that is past its' "answers maiad's account" 'in podman compose logs maia-scan' \
        'the clean message was scanned in' 'and delivered (smtp.test' 'the sample of spam (GTUBE) was found' 'the sample of a virus (EICAR) was found'; do
    case "$flat" in *"$want"*) ok "it says: $want" ;; *) fail "it does not say: $want" ;; esac
done
for not in 'going by the old values' 'built before the last change' 'another Maia source' 'older image than' 'could not be checked' 'is older than this check' \
        'changed since' 'was not looked at' 'docker compose' 'not sent:' 'nothing came of it' 'was not taken' 'spamassassin/local.cf' 'on the line above'; do
    case "$flat" in *"$not"*) fail "it says, of a host that was just set up: $not" ;; esac
done

note "time"
printf '%s\n' "$times" | sed '/^$/d'
note "summary"
printf '%s\n' "$results" | sed '/^$/d'
echo
if [ "$failures" = 0 ]; then echo "Every check passed."; else echo "$failures check(s) failed."; fi
exit "$failures"
